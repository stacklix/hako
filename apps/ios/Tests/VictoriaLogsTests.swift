import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor VLogsStreamingStub: FRPHTTPLineAccess {
    let id = UUID()
    var queries: [String] = []
    func prepareConnection() -> UUID { id }
    func connectionID() -> UUID { id }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) throws -> (Data, URLResponse) { throw URLError(.unsupportedURL) }
    func lines(for request: URLRequest, connectionID: UUID, receive: @escaping @Sendable (String) async throws -> Void) async throws {
        precondition(connectionID == id && request.url?.path == "/select/logsql/tail")
        let form = URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!
        queries.append(form.queryItems!.first { $0.name == "query" }!.value!)
        try await receive("{\"_time\":\"2026-11-30T12:00:00.123456789Z\",\"_msg\":\"repeat\",\"server\":\"worker-17\"}")
        try await receive("{\"_time\":\"2026-11-30T12:00:00.123456789Z\",\"_msg\":\"repeat\",\"server\":\"worker-17\"}")
    }
}
private actor VLogsReceived {
    var rows: [VLogsRecord] = []
    func add(_ row: VLogsRecord) { rows.append(row) }
}
private final class VLogsPrivacyMock: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"_msg\":\"private-log-content-417\",\"_time\":\"2026-11-30T12:00:00Z\"}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
private final class VLogsStorage: SecretStorage {
    var data: Data?
    var fail = false
    func read(account: String) throws -> Data? { if fail { throw URLError(.cannotOpenFile) }; return data }
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws { if fail { throw URLError(.cannotWriteToFile) }; self.data = data }
    func delete(account: String) throws { data = nil }
    func accounts() throws -> [String] { ["configuration"] }
}

@main struct VictoriaLogsTests {
    static func main() async throws {
        try RouteTokenFixture.install(publicAddress: "https://logs.example.test/base")
        try models(); try composedFilters(); try await synchronizedSearchRequests(); try overviewModels(); try searchSnapshots(); try await overviewRequests(); try await searchTimelineRequests(); try domainGrouping(); try requestAndResponse(); try await rawQueries(); try await routing(); try await streaming(); try await privacy(); try credentials()
        try analysisModels(); try await analysisRequests(); try mergedDomains()
        try userAgentGroups()
        try await agentQueries()
        #if canImport(Combine)
        await storeQueryLifecycle()
        #endif
        print("VictoriaLogs: escaping, dynamic sources, counts, NDJSON, authentication, pagination window, route isolation, pinned streaming, duplicate events and storage failure checks passed")
    }
    static func requireFailure(_ operation: () throws -> Void) { do { try operation(); preconditionFailure("Expected rejection") } catch { } }
    #if canImport(Combine)
    @MainActor static func storeQueryLifecycle() {
        let store = VLogsStore()
        let initial = store.searchRevision
        store.setRange(.hour)
        precondition(store.query.range == .hour && store.searchRevision != initial)
        let unchanged = store.searchRevision
        store.setRange(.hour)
        precondition(store.searchRevision == unchanged)
        store.setSource("new-source")
        precondition(store.query.sources == ["new-source"] && store.searchRevision != unchanged)
        store.setSource("replacement")
        precondition(store.query.sources == ["replacement"])
        store.setSource("replacement")
        precondition(store.query.sources == ["replacement"])
        store.setSource("")
        precondition(store.query.sources == [""])
        store.setSource(nil)
        precondition(store.query.sources == nil && store.query.sourceExpression == "*")
        store.query = VLogsQuery(domain: "example.test", grouping: .init(defaultKind: .service))
        precondition(store.query.grouping == store.configuration.grouping)
        store.query.keyword = "nested update"
        precondition(store.query.keyword == "nested update")
        store.live = true
        store.query.fixedWindow = VLogsWindow(range: .hour)
        precondition(!store.live)
        store.resetFilters()
        precondition(store.query.domain == nil && store.query.fixedWindow == nil)
        store.query = VLogsQuery(sources: ["edge"], keyword: "parent query", range: .hour)
        let parentQuery = store.query, parentRevision = store.searchRevision
        let window = VLogsWindow(start: Date(timeIntervalSince1970: 10), end: Date(timeIntervalSince1970: 20))
        let group = VLogsGroup(kind: .domain, value: "app.example.test", count: 12)
        let grouped = store.overviewQuery(window: window, group: group)
        precondition(grouped.sources == ["edge"] && grouped.range == .hour && grouped.fixedWindow == window)
        precondition(grouped.domain == group.value && grouped.keyword.isEmpty)
        for (status, range) in [("4xx", "status:range[400,499)"), ("5xx", "status:range[500,600)")] {
            let failed = store.overviewQuery(window: window, status: status)
            precondition(failed.status == status && failed.sources == ["edge"] && failed.fixedWindow == window && failed.domain == nil)
            precondition(failed.expression.contains(range))
        }
        let stream = VLogsStream(id: "stream\"id", labels: "", source: "edge", count: 12)
        precondition(store.overviewQuery(window: window, stream: stream).streamID == stream.id)
        let field = store.overviewQuery(window: window, field: "request.method", value: "GET")
        precondition(field.usesLogsQL && field.expression.contains("\"request.method\":=\"GET\"") && field.fixedWindow == window)
        for value in ["", "Custom UA \"quoted\" \\ | stats count()"] {
            let agent = store.overviewQuery(window: window, field: "user_agent", value: value)
            precondition(agent.sources == parentQuery.sources && agent.fixedWindow == window)
            precondition(agent.expression == agent.sourceExpression + " \"user_agent\":=" + VLogsQuery.quote(value))
        }
        var configuration = VLogsConfiguration()
        configuration.grouping = .init(defaultKind: .domain, sources: ["edge": .service])
        let child = VLogsStore(configuration: configuration, query: grouped)
        precondition(child.query.grouping == configuration.grouping && child.query.fixedWindow == window)
        child.setSource("another-source")
        child.query.keyword = "child query"
        precondition(store.query == parentQuery && store.searchRevision == parentRevision)
        print("VictoriaLogs store: initialization, source/range changes, configuration binding and fixed windows passed")
    }
    #endif
    static func overviewModels() throws {
        let window = VLogsWindow(start: Date(timeIntervalSince1970: 2), end: Date(timeIntervalSince1970: 17))
        precondition(window.previous.end == window.start && window.previous.start.timeIntervalSince1970 == -13)
        let metrics = try VLogsOverviewMetrics(current: [["total": "30", "streams": "2"]], previous: [["total": "20"]], window: window)
        precondition(metrics.rate == 2 && metrics.change == 0.5 && metrics.streams == 2)
        let zero = try VLogsOverviewMetrics(current: [["total": "0", "streams": "0"]], previous: [["total": "0"]], window: window)
        precondition(zero.change == nil && zero.rate == 0)
        requireFailure { _ = try VLogsOverviewMetrics(current: [["total": "1", "streams": "2"]], previous: [["total": "0"]], window: window) }
        let timeline = try VLogsTimeline(rows: [
            ["_time": "1970-01-01T00:00:00Z", "server": "ecs", "status": "500", "hits": "2"],
            ["_time": "1970-01-01T00:00:00Z", "server": "nas", "status": "200", "hits": "3"],
            ["_time": "1970-01-01T00:00:10Z", "server": "worker-17", "status": "101", "hits": "4"]
        ], window: window, step: 5)
        for grouping in VLogsTimelineGrouping.allCases {
            let points = try timeline.points(grouping: grouping)
            precondition(points.reduce(0, { $0 + $1.count }) == 9)
            precondition(points.allSatisfy { $0.start >= window.start && $0.end <= window.end && $0.start < $0.end })
            precondition(Set(points.map(\.bucket)).count == 4 && points.filter { $0.bucket == 1 }.allSatisfy { $0.count == 0 })
            let bars = try VLogsTimeline.bars(points)
            for bucket in Set(points.map(\.bucket)) {
                let stack = bars.filter { $0.point.bucket == bucket }
                precondition(stack.first?.lower == 0)
                precondition(stack.last?.upper == points.filter { $0.bucket == bucket }.reduce(0, { $0 + $1.count }))
                for pair in zip(stack, stack.dropFirst()) { precondition(pair.0.upper == pair.1.lower) }
            }
            precondition(bars.allSatisfy { $0.upper - $0.lower == $0.point.count && $0.start >= $0.point.start && $0.end <= $0.point.end && $0.start < $0.end })
        }
        let sourcePoints = try timeline.points(grouping: .source)
        precondition(sourcePoints.contains { $0.series == "worker-17" && $0.count == 4 })
        let empty = try VLogsTimeline(rows: [], window: window, step: 5).points(grouping: .none)
        precondition(empty.count == 4 && empty.allSatisfy { $0.count == 0 })
        requireFailure { _ = try VLogsTimeline(rows: [["_time": "1970-01-01T00:00:01Z", "hits": "1"]], window: window, step: 5) }
        requireFailure { _ = try VLogsAggregate.sum([Int64.max, 1]) }
        for range in VLogsRange.allCases { precondition(range.timelineSteps.contains(range.timelineDefaultStep) && range.seconds / Double(range.timelineSteps[0]) <= 1000) }
        let query = VLogsQuery(sources: ["ecs"], fixedWindow: window, streamID: "abc\" | stats count()")
        precondition(query.expression.contains("_stream_id:\"abc\\\"") && !query.expression.contains("_stream_id:="))
        let restored = try JSONDecoder().decode(VLogsQuery.self, from: JSONEncoder().encode(query))
        precondition(restored == query)
    }
    static func overviewRequests() async throws {
        var c = connection(); c.publicEnabled = false
        let proxy = ConnectionFRPStub { request in
            let parameters = Dictionary(uniqueKeysWithValues: URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!.queryItems!.map { ($0.name, $0.value!) })
            let query = parameters["query"]!, response: String
            if query.contains("count_uniq") { response = "{\"total\":\"30\",\"streams\":\"2\"}" }
            else if query.contains("stats count() as total") { response = "{\"total\":\"20\"}" }
            else if query.contains("field_names") { response = "{\"name\":\"request.host\",\"hits\":\"30\"}" }
            else if query.contains("stats by (\"user_agent\")") {
                let rows = [["user_agent": "", "hits": "2"], ["user_agent": "Hako/1.0", "hits": "20"], ["user_agent": "Browser/1.0 (Device; OS) \"quoted\"", "hits": "8"]]
                response = try rows.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n")
            }
            else if query.contains("_stream_id, _stream") { response = "{\"_stream_id\":\"demo\",\"_stream\":\"{server=ecs}\",\"server\":\"ecs\",\"hits\":\"30\"}" }
            else if query.contains("server, service, request.host") { response = "{\"server\":\"ecs\",\"service\":\"configured-service\",\"request.host\":\"ignored.test\",\"hits\":\"30\"}" }
            else if query.contains("_time:5s") { response = "{\"_time\":\"1970-01-01T00:00:00Z\",\"hits\":\"30\",\"server\":\"ecs\",\"status\":\"200\"}" }
            else {
                precondition(query.contains("\"x\\\" | stats count()\""))
                response = "{\"x\\\" | stats count()\":\"value\",\"hits\":\"30\"}"
            }
            return (Data(response.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let op = try await VLogsClient(connection: c, frp: proxy).operation()
        let window = VLogsWindow(start: Date(timeIntervalSince1970: 2), end: Date(timeIntervalSince1970: 17))
        let query = VLogsQuery(sources: ["ecs"]).sourceExpression
        let metrics = try await op.overviewMetrics(query: query, window: window)
        precondition(metrics.total == 30 && metrics.previousTotal == 20 && metrics.streams == 2)
        let fields = try await op.overviewFields(query: query, window: window)
        let streams = try await op.overviewStreams(query: query, window: window)
        let groups = try await op.groups(query: query, window: window, grouping: .init(defaultKind: .domain, sources: ["ecs": .service]))
        precondition(groups == [.init(kind: .service, value: "configured-service", count: 30)])
        let timeline = try await op.timeline(query: query, window: window, step: 5)
        let values = try await op.overviewValues(field: "x\" | stats count()", query: query, window: window)
        let agents = try await op.overviewValues(field: "user_agent", query: query, window: window)
        let inventory = try await op.overviewUserAgents(query: query, window: window)
        precondition(inventory.total == 30 && inventory.agents == agents)
        precondition(inventory.browsers.map(\.count) == [28, 2])
        precondition(agents.map(\.count) == [20, 8, 2] && agents.map(\.value) == ["Hako/1.0", "Browser/1.0 (Device; OS) \"quoted\"", ""])
        precondition(fields.first?.value == "request.host" && streams.first?.id == "demo" && values.first?.value == "value")
        precondition(timeline.cells.first?.count == 30)
        let requests = await proxy.requests
        let forms = requests.map { Dictionary(uniqueKeysWithValues: URLComponents(string: "https://test/?" + String(decoding: $0.httpBody!, as: UTF8.self))!.queryItems!.map { ($0.name, $0.value!) }) }
        precondition(forms.contains { $0["end"] == VLogsFormat.timestamp(window.start) && $0["start"] == VLogsFormat.timestamp(window.previous.start) })
        precondition(forms.allSatisfy { $0["query"]!.hasPrefix(query) && $0["allow_partial_response"] == "0" })
        precondition(forms.contains { $0["query"] == query + " | stats by (\"user_agent\") count() as hits" && $0["limit"] == "10001" && $0["start"] == VLogsFormat.timestamp(window.start) && $0["end"] == VLogsFormat.timestamp(window.end) })
    }
    static func connection() -> VLogsConnection {
        VLogsConnection(publicEnabled: true,
            internet: .init(address: "https://logs.example.test/base", headers: [.init(name: "X-Public", value: "public-only")]),
            local: .init(address: "http://192.0.2.2:7200", headers: [.init(name: "X-Local", value: "local-only")]), localUsesProxy: true, allowHTTP: true)
    }
    static func searchSnapshots() throws {
        let window = VLogsWindow(start: Date(timeIntervalSince1970: 2), end: Date(timeIntervalSince1970: 17))
        let row = ["_time": "1970-01-01T00:00:05Z", "_msg": "request"]
        let queries = [
            VLogsQuery(sources: ["ecs", "worker-17"], domain: "api.example.test", level: "error", status: "5xx", keyword: "a+b", streamID: "demo"),
            VLogsQuery(sources: ["nas"], service: "backup", keyword: "snapshot"),
            VLogsQuery(logsQL: "server:=\"ecs\"\n| filter status:=\"500\" | fields _time, status"),
        ]
        for query in queries {
            let snapshot = VLogsSearchSnapshot(query: query, window: window, rows: [row])
            precondition(snapshot.supportsTimeline)
            let narrowed = snapshot.narrowing(to: .init(start: .init(timeIntervalSince1970: 0), end: .init(timeIntervalSince1970: 10)))!
            var expected = query; expected.fixedWindow = .init(start: window.start, end: .init(timeIntervalSince1970: 10))
            precondition(narrowed == expected && narrowed.expression == query.expression)
            precondition(snapshot.narrowing(to: .init(start: window.end, end: window.end.addingTimeInterval(10))) == nil)
            precondition(snapshot.narrowing(to: .init(start: window.end, end: window.start)) == nil)
            precondition(snapshot != VLogsSearchSnapshot(query: query, window: window, rows: [row]))
        }
        let raw = VLogsQuery(logsQL: "* | stats count() as total")
        precondition(!VLogsSearchSnapshot(query: raw, window: window, rows: [["total": "9729"]]).supportsTimeline)
        precondition(!VLogsSearchSnapshot(query: .init(logsQL: "* | fields _time"), window: window, rows: [["_time": "invalid"]]).supportsTimeline)
        precondition(VLogsSearchSnapshot(query: .init(), window: window, rows: []).supportsTimeline)
    }
    static func searchTimelineRequests() async throws {
        var c = connection(); c.publicEnabled = false
        let proxy = ConnectionFRPStub { request in
            // More matching logs than the loaded page: total must come from this aggregate.
            let body = "{\"_time\":\"1970-01-01T00:00:00Z\",\"server\":\"ecs\",\"status\":\"500\",\"hits\":\"9729\"}"
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let operation = try await VLogsClient(connection: c, frp: proxy).operation()
        let window = VLogsWindow(start: .init(timeIntervalSince1970: 2), end: .init(timeIntervalSince1970: 17))
        let queries = [
            VLogsQuery(sources: ["ecs"], domain: "api.example.test", level: "error", status: "5xx", keyword: "quoted \" text", fixedWindow: window, streamID: "stream"),
            VLogsQuery(sources: ["nas"], service: "backup", keyword: "a+b"),
            VLogsQuery(logsQL: "server:=\"ecs\"\n| filter status:=\"500\" | fields _time, server, status"),
            VLogsQuery(logsQL: "* | sort by (_time desc) | limit 10"),
        ]
        for query in queries {
            let timeline = try await operation.timeline(query: query.validatedExpression(), window: window, step: 5)
            precondition(timeline.total == 9729)
            for grouping in VLogsTimelineGrouping.allCases {
                let total = try timeline.points(grouping: grouping).reduce(Int64(0)) { $0 + $1.count }
                precondition(total == timeline.total)
            }
        }
        let requests = await proxy.requests
        precondition(requests.count == queries.count)
        for (query, request) in zip(queries, requests) {
            let form = Dictionary(uniqueKeysWithValues: URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!.queryItems!.map { ($0.name, $0.value!) })
            precondition(form["query"] == query.expression + "\n| stats by (_time:5s, server, status) count() as hits")
            precondition(form["start"] == VLogsFormat.timestamp(window.start) && form["end"] == VLogsFormat.timestamp(window.end))
            precondition(form["limit"] == "10001" && form["allow_partial_response"] == "0")
        }
    }
    static func models() throws {
        var q = VLogsQuery(sources: ["worker-17", "x\") | stats count() #"], service: "a\"\n| limit 1", keyword: "a+b.[x]")
        precondition(q.expression.contains("worker-17") && q.expression.contains("\\\""))
        precondition(q.expression.contains("\\n") && !q.expression.contains("\n"))
        precondition(q.expression.contains("\\\\+"))
        q.sources = nil; precondition(q.sourceExpression == "*")
        q.sources = []; precondition(q.sourceExpression != "*")
        q.status = "5xx"; precondition(q.expression.contains("status:range[500,600)"))
        q.status = "4xx"; precondition(q.expression.contains("status:range[400,499)"))
        q.status = "499"; precondition(q.expression.contains("status:=\"499\""))
        q.status = "401"; precondition(q.expression.contains("status:=\"401\""))
        let summary = VLogsSummary(statuses: [
            .init(value: "101", count: 2), .init(value: "200", count: 3), .init(value: "399", count: 1),
            .init(value: "400", count: 1), .init(value: "401", count: 4), .init(value: "404", count: 2),
            .init(value: "498", count: 1), .init(value: "499", count: 12), .init(value: "500", count: 1), .init(value: "", count: 1)
        ])
        precondition(summary.total == 28 && summary.success == 3 && summary.upgraded == 2 && summary.errors == 1 && summary.clientErrors == 8)
        precondition(VLogsTimelineGrouping.status.series(source: "", status: "498") == "4xx")
        precondition(VLogsTimelineGrouping.status.series(source: "", status: "499") == "499 客户端断开")
        precondition(VLogsFormat.date("2026-11-30T12:00:00.123456789Z") != nil)
        precondition(VLogsFormat.date("2026-11-30T12:00:00Z") != nil)
        var c = connection(); c.internet.address = "https://user:pass@logs.test"; requireFailure { _ = try c.normalized() }
        c = connection(); c.internet.headers = [.init(name: "Authorization", value: "x")]; requireFailure { _ = try c.normalized() }
        c = connection(); c.internet.headers = [.init(name: "X-A", value: "1"), .init(name: "x-a", value: "2")]; requireFailure { _ = try c.normalized() }
        c = connection(); c.allowHTTP = false; requireFailure { _ = try c.normalized() }
        c = connection(); c.publicEnabled = false; c.internet.address = "disabled malformed"; _ = try c.normalized()
        let local = try connection().forTest(local: true); precondition(!local.publicEnabled && !local.localUsesProxy)
        let internet = try connection().forTest(local: false); precondition(!internet.local.configured)
    }
    static func operation(_ endpoint: VLogsEndpoint, authentication: String = "none", username: String = "", password: String = "", token: String = "") -> VLogsOperation {
        .init(endpoint: endpoint, authentication: authentication, username: username, password: password, token: token, session: .shared, route: nil, routeTitle: "Test")
    }
    static func domainGrouping() throws {
        let grouping = VLogsGrouping(defaultKind: .domain, sources: ["nas": .service, "worker-17": .service])
        let groups = try VLogsGroup.grouped([
            ["server": "ecs", "request.host": "same", "service": "ignored", "hits": "2"],
            ["server": "ecs", "request.host": "same", "service": "another", "hits": "3"],
            ["server": "ecs", "service": "ignored", "hits": "1"],
            ["server": "nas", "request.host": "first.test", "service": "same", "hits": "4"],
            ["server": "worker-17", "request.host": "second.test", "service": "same", "hits": "6"]
        ], grouping: grouping)
        precondition(groups.count == 3 && groups.reduce(0, { $0 + $1.count }) == 16)
        precondition(groups.first { $0.kind == .domain && $0.value == "same" }?.count == 5)
        precondition(groups.first { $0.kind == .service && $0.value == "same" }?.count == 10)
        precondition(groups.first { $0.kind == .domain && $0.value.isEmpty }?.label == "未标注域名")
        let ecs = VLogsRecord(fields: ["server": "ecs", "request.host": "app.example.test", "service": "old-service"])
        precondition(ecs.group(using: grouping).label == "app.example.test" && ecs.group(using: grouping).field == "request.host")
        let nas = VLogsRecord(fields: ["server": "nas", "request.host": "app.example.test", "service": "qinglong"])
        precondition(nas.group(using: grouping).label == "qinglong" && nas.group(using: grouping).field == "service")
        let missing = VLogsRecord(fields: ["server": "ecs", "service": "old-service"])
        precondition(missing.group(using: grouping).label == "未标注域名")
        let domain = VLogsQuery(domain: "a\" | stats count()", grouping: grouping)
        precondition(domain.expression.contains("NOT server:in(\"nas\", \"worker-17\")") && domain.expression.contains("\"request.host\":~"))
        precondition(domain.groupSelection != VLogsQuery(service: "a\" | stats count()").groupSelection)
        precondition(VLogsQuery(sources: ["ecs"], grouping: grouping).groupTitle == "域名")
        precondition(VLogsQuery(sources: ["nas"], grouping: grouping).groupTitle == "服务")
        precondition(VLogsQuery(grouping: grouping).groupTitle == "服务与域名")
        let changed = VLogsGrouping(defaultKind: .service, sources: ["nas": .domain, "": .domain, "future-source": .domain])
        precondition(nas.group(using: changed).field == "request.host" && ecs.group(using: changed).field == "service")
        precondition(VLogsRecord(fields: [:]).group(using: changed).label == "未标注域名")
        let rows = [
            ["server": "nas", "request.host": "same", "service": "same", "hits": "3"],
            ["server": "unconfigured", "request.host": "same", "service": "same", "hits": "4"],
            ["server": "future-source", "request.host": "same", "service": "different", "hits": "5"],
            ["service": "ignored", "hits": "2"]
        ]
        let changedGroups = try VLogsGroup.grouped(rows, grouping: changed)
        precondition(changedGroups.count == 3 && changedGroups.reduce(0, { $0 + $1.count }) == 14)
        precondition(changedGroups.first { $0.id == "domain:same" }?.count == 8)
        precondition(changedGroups.first { $0.id == "service:same" }?.count == 4)
        precondition(changedGroups.first { $0.id == "domain:" }?.count == 2)
        for row in rows {
            let record = VLogsRecord(fields: row)
            precondition(changedGroups.contains { $0.id == record.group(using: changed).id })
        }
        let defaults = VLogsGrouping()
        precondition(defaults.kind(source: "nas") == defaults.kind(source: "ecs"))
        precondition(defaults.kind(source: "new") == .domain)
        precondition(defaults.filter(kind: .service, value: "x").contains("(* AND NOT *)"))
        let injected = VLogsGrouping(defaultKind: .domain, sources: ["source\" | stats count()": .service])
        precondition(injected.filter(kind: .service, value: "x").contains("source\\\" | stats count()"))
        var configuration = VLogsConfiguration()
        configuration.grouping = changed
        let restored = try JSONDecoder().decode(VLogsConfiguration.self, from: JSONEncoder().encode(configuration))
        precondition(restored == configuration)
        var configuredQuery = VLogsQuery(sources: ["nas"], domain: "same", grouping: grouping)
        let originalExpression = configuredQuery.expression
        configuredQuery.grouping = changed
        precondition(configuredQuery.groupTitle == "域名" && configuredQuery.expression != originalExpression)
        requireFailure { _ = try VLogsGroup.grouped([["hits": "-1"]], grouping: grouping) }
        requireFailure { _ = try VLogsGroup.grouped([["hits": String(Int64.max)], ["hits": "1"]], grouping: grouping) }
    }
    static func mergedDomains() throws {
        let grouping = VLogsGrouping(defaultKind: .domain, sources: ["nas": .service])
        let rows = [
            ["server": "edge", "request.host": "Mag.test", "hits": "2"],
            ["server": "edge", "request.host": "Mag.test:443", "hits": "3"],
            ["server": "ecs", "request.host": "mag.test:80", "hits": "5"],
            ["request.host": "mag.test:8443", "hits": "7"],
            ["server": "nas", "request.host": "mag.test", "service": "mag.test:443", "hits": "11"],
            ["request.host": "mag.test.evil", "hits": "13"],
            ["request.host": "[::1]:443", "hits": "17"],
            ["request.host": "[::1]", "hits": "19"]
        ]
        let groups = try VLogsGroup.grouped(rows, grouping: grouping)
        precondition(groups.count == 4 && groups.reduce(0, { $0 + $1.count }) == 77)
        precondition(groups.first { $0.id == "domain:mag.test" }?.count == 17)
        precondition(groups.first { $0.id == "domain:[::1]" }?.count == 36)
        precondition(groups.first { $0.id == "service:mag.test:443" }?.count == 11)
        let record = VLogsRecord(fields: rows[1])
        precondition(record.group(using: grouping).value == "mag.test" && record["request.host"] == "Mag.test:443")
        for (input, expected) in [("mag.test:443", "mag.test"), ("[2001:db8::1]:8443", "[2001:db8::1]"), ("2001:db8::1", "2001:db8::1"), (":443", ":443"), ("mag.test:abc", "mag.test:abc"), ("mag.test:", "mag.test:"), ("[::1]:bad", "[::1]:bad")] {
            precondition(VLogsDomain.host(input) == expected)
        }
        func pattern(_ authority: String) throws -> NSRegularExpression {
            let expression = VLogsDomain.expression(authority)
            let json = String(expression.dropFirst("\"request.host\":~".count))
            return try NSRegularExpression(pattern: JSONDecoder().decode(String.self, from: Data(json.utf8)))
        }
        let domain = try pattern("Mag.test:443")
        for raw in ["mag.test", "Mag.test:443", "mag.test:80", "MAG.TEST:8443"] {
            precondition(domain.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil)
        }
        for raw in ["mag.test.evil", "othermag.test", "magXtest", "mag.test:bad"] {
            precondition(domain.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) == nil)
        }
        let ipv6 = try pattern("[::1]:443"), literal = try pattern("a\" | stats count()")
        precondition(ipv6.firstMatch(in: "[::1]:8443", range: NSRange(location: 0, length: 10)) != nil)
        let injected = "a\" | stats count()"
        precondition(literal.firstMatch(in: injected, range: NSRange(injected.startIndex..., in: injected)) != nil)
        precondition(VLogsDomain.expression("") == "\"request.host\":=\"\"")
        var filters = VLogsFilters(); filters[.groups].values = ["domain:Mag.test:443", "domain:mag.test", "service:mag.test:443"]
        let query = VLogsQuery(domain: "MAG.TEST:80", filters: filters)
        precondition(query.groupSelection == "domain:mag.test")
        precondition(query.editableFilters[.groups].values == ["domain:mag.test", "service:mag.test:443"])
        precondition(VLogsFilterValue(values: ["domain:Mag.test:443"]).summary(.groups) == "mag.test")
    }
    static func requestAndResponse() throws {
        let op = operation(try connection().normalized().internet, authentication: "basic", username: "user", password: "pass")
        let request = try op.request(parameters: ["query": "server:=\"a+b&c\"", "start": "2026-11-30T12:00:00+08:00", "limit": "200", "offset": "200"])
        precondition(request.url?.path == "/base/select/logsql/query" && request.url?.query == nil && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "X-Local") == nil && request.value(forHTTPHeaderField: "X-Public") == "public-only")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Basic dXNlcjpwYXNz")
        let form = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(form.contains("%2B") && form.contains("%26") && form.contains("allow_partial_response=0") && form.contains("offset=200"))
        let userAgent = "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; ChatGPT-User/1.0; +https://openai.com/bot)"
        let agentQuery = "* \"user_agent\":=" + VLogsQuery.quote(userAgent)
        let agentRequest = try op.request(parameters: ["query": agentQuery])
        let agentForm = String(decoding: agentRequest.httpBody!, as: UTF8.self)
        precondition(!agentForm.contains(";"), "Form values must escape semicolons rejected by Go ParseQuery")
        precondition(agentForm.contains("%3B") && agentForm.contains("%2B"))
        let decodedForm = URLComponents(string: "https://test/?" + agentForm)!
        precondition(decodedForm.queryItems?.first { $0.name == "query" }?.value == agentQuery)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let decoded = try VLogsOperation.decode(Data("{\"_msg\":\"a\",\"extra\":\"b\"}\r\n{\"_msg\":\"a\"}\n".utf8), response: response)
        precondition(decoded.count == 2 && decoded[0]["extra"] == "b")
        requireFailure { _ = try VLogsOperation.decode(Data("{\"_msg\":\"valid\"}\nnot json".utf8), response: response) }
        requireFailure { _ = try VLogsOperation.decode(Data("{\"number\":12}".utf8), response: response) }
        requireFailure { _ = try VLogsOperation.decode(Data(repeating: 65, count: 8 * 1024 * 1024 + 1), response: response) }
        for status in [302, 401, 403, 500] {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            requireFailure { _ = try VLogsOperation.decode(Data("secret-response".utf8), response: response) }
        }
    }
    static func rawQueries() async throws {
        let text = "server:=\"ecs\" \"request.uri\":~\"a+b&中文\"\n| stats by (status) count() as requests\n| sort by (requests desc)"
        let query = VLogsQuery(sources: ["nas"], service: "ignored", level: "warn", status: "500", keyword: "ignored", logsQL: text)
        precondition(query.usesLogsQL && query.input == text && query.scopeLabel == "LogsQL")
        let validated = try query.validatedExpression()
        precondition(validated == text)
        requireFailure { _ = try VLogsQuery(logsQL: " \n\t").validatedExpression() }
        let all = try VLogsQuery(logsQL: "*").validatedExpression()
        precondition(all == "*")
        precondition(!VLogsQuery(keyword: text).usesLogsQL && VLogsQuery(keyword: text).expression != text)
        var c = connection(); c.publicEnabled = false
        let proxy = ConnectionFRPStub { request in
            let form = URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!
            let parameters = Dictionary(uniqueKeysWithValues: form.queryItems!.map { ($0.name, $0.value!) })
            precondition(parameters["query"] == text && parameters["limit"] == "4" && parameters["offset"] == nil)
            precondition(parameters["start"] != nil && parameters["end"] != nil)
            let data = Data("{\"status\":\"200\",\"requests\":\"9\"}\n{\"status\":\"201\",\"requests\":\"7\"}\n{\"status\":\"500\",\"requests\":\"3\"}\n{\"status\":\"401\",\"requests\":\"1\"}\n".utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let op = try await VLogsClient(connection: c, frp: proxy).operation()
        let rows = try await op.rows(query: query.validatedExpression(), window: VLogsWindow(range: .hour), limit: 2, offset: 2)
        precondition(rows.map { $0["requests"] } == ["3", "1"] && rows.allSatisfy { $0["_time"] == nil })
        do { _ = try await op.rows(query: "*", window: VLogsWindow(range: .hour), limit: 2, offset: 10_000); preconditionFailure("Unbounded prefix accepted") } catch { }
    }
    static func routing() async throws {
        let local = try await VLogsClient(connection: connection(), isLocal: { true }).operation()
        precondition(local.route == nil && local.endpoint.address.contains("192.0.2.2"))
        precondition(local.session.configuration.connectionProxyDictionary == nil,
                     "Trusted LAN queries and cloned tail sessions must retain the system HTTP/PAC policy")
        let internet = try await VLogsClient(connection: connection(), isLocal: { false }).operation()
        precondition(internet.route == nil && internet.endpoint.address.contains("logs.example.test"))
        var c = connection(); c.publicEnabled = false
        let proxy = ConnectionFRPStub { request in
            precondition(request.value(forHTTPHeaderField: "X-Local") == "local-only" && request.value(forHTTPHeaderField: "X-Public") == nil)
            return (Data("{\"server\":\"new-source\",\"hits\":\"7\"}\n".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let operation = try await VLogsClient(connection: c, frp: proxy).operation()
        precondition(operation.route != nil)
        let window = VLogsWindow(range: .day, now: Date(timeIntervalSince1970: 1_800_000_000))
        let values = try await operation.facets(field: "server", query: "*", window: window)
        precondition(values.first?.value == "new-source" && values.first?.count == 7)
        _ = try await operation.rows(query: "*", window: window, limit: 200, offset: 200)
        let requests = await proxy.requests
        let body0 = String(decoding: requests[0].httpBody!, as: UTF8.self), body1 = String(decoding: requests[1].httpBody!, as: UTF8.self)
        let end0 = body0.components(separatedBy: "&").first { $0.hasPrefix("end=") }
        precondition(body1.components(separatedBy: "&").contains(end0!))
        await proxy.rotate()
        do { _ = try await operation.rows(query: "*", window: window, limit: 1); preconditionFailure("Rotated session accepted") } catch { }
        c.localUsesProxy = false
        do { _ = try await VLogsClient(connection: c).operation(); preconditionFailure("Untrusted local address accepted") } catch { }
    }
    static func streaming() async throws {
        var c = connection(); c.publicEnabled = false
        let stream = VLogsStreamingStub()
        let op = try await VLogsClient(connection: c, frp: stream).operation()
        let received = VLogsReceived()
        try await op.tail(query: VLogsQuery(sources: ["worker-17"])) { await received.add($0) }
        let rows = await received.rows
        precondition(rows.count == 2 && rows[0].id != rows[1].id && rows[0].fields == rows[1].fields)
        let raw = "server:=\"ecs\" AND status:range[500,600)"
        try await op.tail(query: VLogsQuery(logsQL: raw)) { _ in }
        let queries = await stream.queries
        precondition(queries.last == raw)
    }
    static func privacy() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [VLogsPrivacyMock.self]
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var c = connection(); c.authentication = "bearer"; c.token = "private-token-417"
        let op = try await VLogsClient(connection: c, session: session).operation()
        _ = try await op.rows(query: VLogsQuery(keyword: "private-search-417").expression, window: VLogsWindow(range: .hour), limit: 2)
        _ = try await op.rows(query: VLogsQuery(logsQL: "\"private-raw-query-417\" | stats count()").expression, window: VLogsWindow(range: .hour), limit: 2)
        let entries = HakoLogStore.shared.snapshot().entries.filter { $0.source == .victoriaLogs && $0.detail.contains("logs.example.test") }
        precondition(!entries.isEmpty)
        for entry in entries {
            for value in ["private-token-417", "private-search-417", "private-raw-query-417", "private-log-content-417", "public-only"] { precondition(!entry.detail.contains(value)) }
        }
    }
    static func credentials() throws {
        let storage = VLogsStorage(); var configuration = VLogsConfiguration()
        configuration.connection = connection(); configuration.favorites = [.init(name: "All", query: VLogsQuery()), .init(name: "Domain", query: VLogsQuery(domain: "app.example.test")), .init(name: "LogsQL", query: VLogsQuery(logsQL: "* | stats by (server) count() as requests"))]
        configuration.grouping = VLogsGrouping(defaultKind: .domain, sources: ["custom-source": .service])
        try VLogsCredentials.save(configuration, storage: storage)
        let restored = try VLogsCredentials.load(storage: storage)
        precondition(restored == configuration)
        let previous = storage.data; storage.fail = true
        requireFailure { _ = try VLogsCredentials.load(storage: storage) }
        requireFailure { try VLogsCredentials.save(VLogsConfiguration(), storage: storage) }
        precondition(previous == storage.data)
    }
}
