import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension VictoriaLogsTests {
    static func composedFilters() throws {
        precondition(VLogsStatusCode.classes == ["1xx", "2xx", "3xx", "4xx", "5xx"])
        let clientErrors = try VLogsFilterValue(values: ["4xx"]).expression(.statuses)
        precondition(clientErrors == "(status:range[400,499))")
        var statuses = VLogsFilterValue(values: ["5xx"])
        try statuses.addStatus(" 401 ")
        try statuses.addStatus("404")
        try statuses.addStatus("401")
        precondition(statuses.values == ["5xx", "401", "404"])
        let statusExpression = try statuses.expression(.statuses)
        precondition(statusExpression == "(\"status\":=\"401\" OR \"status\":=\"404\" OR status:range[500,600))")
        for value in ["100", "199", "200", "499", "599"] { precondition(try! VLogsStatusCode.exact(value) == value) }
        let selectedStatuses = statuses
        for value in ["", "99", "600", "0401", "4xx", "４０１", "401,404", "401 | limit 1"] {
            requireFailure { try statuses.addStatus(value) }
            precondition(statuses == selectedStatuses)
        }
        var full = VLogsFilterValue(values: (100...199).map(String.init))
        requireFailure { try full.addStatus("200") }
        precondition(full.values.count == 100)
        try full.addStatus("100")
        precondition(full.values.count == 100)
        precondition(VLogsQuery.quote("/api/") == "\"/api/\"")
        precondition(tryPrefix() == "\"request.uri\":=\"/api/\"*")
        var filters = VLogsFilters()
        filters[.groups].values = ["domain:api.example.test", "service:backup"]
        filters[.statuses].values = ["5xx", "401"]
        filters[.methods].values = ["GET", "POST"]
        filters[.duration] = VLogsFilterValue(operation: .atLeast, text: "500")
        filters[.size] = VLogsFilterValue(operation: .between, text: "100", upper: "1024")
        filters[.path] = VLogsFilterValue(operation: .contains, text: "a+b\" | stats count()")
        filters[.clientIP] = VLogsFilterValue(operation: .empty)
        filters[.streams].values = ["a\" | limit 1"]
        let grouping = VLogsGrouping(defaultKind: .domain, sources: ["nas": .service])
        var query = VLogsQuery(sources: ["ecs", "nas"], keyword: "request", grouping: grouping)
        query.applyFilters(filters)
        let expression = try query.validatedExpression()
        precondition(expression.contains("NOT server:in(\"nas\") \"request.host\":~") && expression.contains("server:in(\"nas\") service:=\"backup\""))
        precondition(expression.contains("\"status\":=\"401\" OR status:range[500,600)"))
        precondition(expression.contains("\"duration\":>=0.5") && expression.contains("\"size\":range[102400.0,1048576.0]"))
        precondition(expression.contains("\"request.client_ip\":\"\"") && expression.contains("_stream_id:\"a\\\""))
        precondition(expression.contains("a\\\\+b\\\"") && !expression.contains("a+b\" | stats"))
        precondition(query.editableFilters.activeKeys.count == 8)
        let restored = try JSONDecoder().decode(VLogsQuery.self, from: JSONEncoder().encode(query))
        precondition(restored == query && restored.expression == expression)
        let simple = VLogsQuery(domain: "api.example.test", level: "error", status: "5xx", streamID: "stream")
        var edited = simple; edited.applyFilters(simple.editableFilters)
        precondition(edited.service == nil && edited.domain == nil && edited.status == nil && edited.streamID == nil)
        precondition(edited.editableFilters.activeKeys.count == 4 && edited.editableFilters[.groups].values == ["domain:api.example.test"])
        precondition(edited.expression.contains("\"request.host\":~"))
        let narrowed = VLogsSearchSnapshot(query: query, window: .init(range: .day), rows: []).narrowing(to: .init(range: .hour))!
        precondition(narrowed.filters == query.filters && narrowed.expression == query.expression)
        for value in ["-1", "nan", "inf", "1e309"] {
            filters[.duration] = VLogsFilterValue(operation: .atLeast, text: value)
            requireFailure { _ = try filters.expression() }
        }
        filters[.duration] = VLogsFilterValue(operation: .between, text: "1000", upper: "100")
        requireFailure { _ = try filters.expression() }
        filters[.duration] = VLogsFilterValue(operation: .between, text: "", upper: "100")
        requireFailure { _ = try filters.expression() }
        filters[.duration] = VLogsFilterValue(operation: .atLeast, text: "500")
        filters[.groups].values = ["injected:foo | limit 1"]
        requireFailure { _ = try filters.expression() }
        for key in VLogsFilterKey.allCases where key.text {
            let empty = try VLogsFilterValue(operation: .empty).expression(key)
            let notEmpty = try VLogsFilterValue(operation: .notEmpty).expression(key)
            precondition(notEmpty == "NOT " + empty)
            let prefix = try VLogsFilterValue(operation: .prefix, text: "/api/\"x").expression(key)
            precondition(prefix.hasSuffix("\\\"x\"*"))
        }
    }
    private static func tryPrefix() -> String { try! VLogsFilterValue(operation: .prefix, text: "/api/").expression(.path) }
    static func synchronizedSearchRequests() async throws {
        var c = connection(); c.publicEnabled = false
        let window = VLogsWindow(start: .init(timeIntervalSince1970: 2), end: .init(timeIntervalSince1970: 17))
        let stub = ConnectionFRPStub { request in
            let form = Dictionary(uniqueKeysWithValues: URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!.queryItems!.map { ($0.name, $0.value!) })
            let query = form["query"]!
            let body = query.contains("stats by (_time:") ? "{\"_time\":\"1970-01-01T00:00:00Z\",\"hits\":\"9729\"}" : "{\"_time\":\"1970-01-01T00:00:03Z\",\"_msg\":\"request\"}"
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        var query = VLogsQuery(keyword: "api")
        var filters = VLogsFilters(); filters[.methods].values = ["GET"]; filters[.duration] = .init(operation: .atLeast, text: "500"); query.applyFilters(filters)
        let operation = try await VLogsClient(connection: c, frp: stub).operation()
        let result = try await operation.search(query: query, window: window, limit: 2, step: 5)
        precondition(result.rows.count == 1 && result.timeline?.total == 9729 && result.snapshot.window == window && result.snapshot.query == query)
        let requests = await stub.requests
        precondition(requests.count == 2)
        let forms = requests.map { Dictionary(uniqueKeysWithValues: URLComponents(string: "https://test/?" + String(decoding: $0.httpBody!, as: UTF8.self))!.queryItems!.map { ($0.name, $0.value!) }) }
        precondition(forms.allSatisfy { $0["start"] == VLogsFormat.timestamp(window.start) && $0["end"] == VLogsFormat.timestamp(window.end) && $0["query"]!.hasPrefix(query.expression) })
        let aggregateStub = ConnectionFRPStub { request in
            (Data("{\"total\":\"9729\"}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let aggregate = try await VLogsClient(connection: c, frp: aggregateStub).operation().search(query: .init(logsQL: "* | stats count() as total"), window: window, limit: 2, step: 5)
        let aggregateRequests = await aggregateStub.requests
        precondition(aggregateRequests.count == 1 && aggregate.timeline == nil && !aggregate.snapshot.supportsTimeline)
        let failing = ConnectionFRPStub { request in
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            let isTimeline = body.contains("stats")
            return (Data((isTimeline ? "rejected" : "{\"_time\":\"1970-01-01T00:00:03Z\"}").utf8), HTTPURLResponse(url: request.url!, statusCode: isTimeline ? 400 : 200, httpVersion: nil, headerFields: nil)!)
        }
        let partial = try await VLogsClient(connection: c, frp: failing).operation().search(query: query, window: window, limit: 2, step: 5)
        precondition(partial.rows.count == 1 && partial.timeline == nil && partial.timelineError != nil)
        let cancelled = ConnectionFRPStub { _ in throw CancellationError() }
        do { _ = try await VLogsClient(connection: c, frp: cancelled).operation().search(query: query, window: window, limit: 2, step: 5); preconditionFailure("Cancelled searches must not publish a result") }
        catch { precondition(HTTPTransport.isTaskCancellation(error)) }
    }
}
