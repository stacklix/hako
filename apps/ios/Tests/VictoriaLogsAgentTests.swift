import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor VLogsAgentBackend: FRPHTTPAccess {
    let id = UUID()
    var queries: [[String: String]] = []
    var failure = false
    var countRows = [["total": "42"]]
    func prepareConnection() -> UUID { id }
    func connectionID() -> UUID { id }
    func fail(_ value: Bool) { failure = value }
    func counts(_ value: [[String: String]]) { countRows = value }
    func captured() -> [[String: String]] { queries }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) async throws -> (Data, URLResponse) {
        precondition(id == connectionID && request.httpMethod == "POST")
        precondition(request.url?.path == "/select/logsql/query")
        let body = URLComponents(string: "https://fixture/?" + String(decoding: request.httpBody!, as: UTF8.self))!
        let args = Dictionary(uniqueKeysWithValues: body.queryItems!.map { ($0.name, $0.value ?? "") })
        queries.append(args)
        let expression = args["query"] ?? ""
        if expression.contains("slow") { try await Task.sleep(nanoseconds: 5_000_000_000) }
        let rows: [[String: String]]
        if expression.hasSuffix("\n| stats count() as total") { rows = countRows }
        else if expression.contains("field_names") { rows = [["name": "server", "hits": "1280"], ["name": "service", "hits": "1280"]] }
        else if expression.contains("stats by (\"service\")") { rows = [["service": "api", "hits": "1280"]] }
        else if expression.contains("as events") {
            let count = args["start"] == "2026-12-05T14:00:00.000Z" ? "1280" : "320"
            let time = args["start"] == "2026-12-05T14:00:00.000Z" ? "2026-12-05T14:00:00Z" : "2026-12-05T13:00:00Z"
            rows = [["_time": time, "events": count]]
        } else if expression.contains("stats by (_time:") { rows = [["_time": "2026-12-05T14:00:00Z", "server": "ecs", "status": "504", "hits": "1280"]] }
        else { rows = [["_time": "2026-12-05T14:30:00Z", "_stream_id": "stream\"42", "_msg": "upstream timed out", "server": "ecs", "status": "504"]] }
        let bytes = try rows.map { try JSONSerialization.data(withJSONObject: $0) }.reduce(into: Data()) { $0.append($1); $0.append(10) }
        return (bytes, HTTPURLResponse(url: request.url!, statusCode: failure ? 503 : 200, httpVersion: nil, headerFields: nil)!)
    }
}

extension VictoriaLogsTests {
    @MainActor static func agentQueries() async throws {
        let skills = VLogsAgentTools.skills()
        precondition(skills.available.map(\.name) == ["load_skills", "count_logs"])
        precondition((try? skills.load(["skills": ["analysis", "macro"]])) == nil && skills.loaded.isEmpty)
        _ = try skills.load(["skills": ["analysis"]])
        precondition(skills.loaded == ["analysis", "logsql"] && !skills.available.contains { $0.name == "query_logs" })
        _ = try skills.load(["skills": ["diagnosis", "analysis"]])
        precondition(skills.available.map(\.name) == ["load_skills"] + VLogsAgentTools.all.map(\.name))
        precondition(VLogsAgentTools.skills().loaded.isEmpty)
        let now = VLogsFormat.date("2026-12-05T15:00:00Z")!
        let window = VLogsWindow(range: .hour, now: now)
        let selected = VLogsAgentContext(query: VLogsQuery(sources: ["ecs"], status: "5xx", range: .hour, fixedWindow: window))
        let privacy = VLogsAgentPrivacy(request: URLRequest(url: URL(string: "https://fixture.invalid")!), secrets: ["a", "assistant", "private-secret-42"])
        let envelope = try privacy.json("[{\"role\":\"assistant\",\"content\":\"private-secret-42 a status\"}]", protocolEnvelope: true)
        let protected = AssistantToolJSON.decode(envelope) as! [[String: Any]]
        precondition(protected[0]["role"] as? String == "assistant" && !(protected[0]["content"] as! String).contains("private-secret-42"))
        precondition(privacy.text("status range") == "status range")
        var memory = AssistantQueryMemory()
        var hidden = VLogsAgentToolCall(call: .init(id: "a", name: "query_logs", arguments: [:]),
            inputs: [.init(label: "本地", value: "private-caption")])
        hidden.finish(result: #"{"error":"private-local-error"}"#, elapsed: 0)
        var counts = VLogsAgentToolCall(call: .init(id: "b", name: "count_logs", arguments: [:]), inputs: [])
        counts.finish(result: #"{"total_matches":17,"query":"private-secret-42"}"#, elapsed: 0)
        memory.remember(hidden)
        memory.remember(counts)
        let local = [hidden.id: hidden, counts.id: counts]
        for index in 0...2 {
            let args = index == 0 ? [:] : ["id": index]
            let data = try memory.read(args, records: local, pageBytes: 512, visible: privacy.visibleHistory)
            precondition(!data.contains("private-"))
            if index == 2 { precondition(data.contains("17")) }
        }
        let isolated = AssistantQueryMemory()
        precondition((try? isolated.read(["id": 1], records: local, pageBytes: 512, visible: privacy.visibleHistory)) == nil)
        let frozen = try selected.frozen(now: now.addingTimeInterval(100))
        precondition(frozen.query.fixedWindow == window)
        let next = try VLogsAgentTools.selection(["range": "24h"], current: selected, now: now)
        precondition(next.range == .day && next.sources == ["ecs"] && next.status == "5xx" && next.fixedWindow?.end == now)
        precondition(selected.query.fixedWindow == window)
        requireFailure { _ = try VLogsAgentTools.integer(["limit": true], "limit", default: 30, range: 1...100) }
        requireFailure { _ = try VLogsAgentTools.integer(["limit": 1.5], "limit", default: 30, range: 1...100) }
        requireFailure { _ = try VLogsAgentTools.selection(["start": "2026-12-05T15:00:00Z"], current: selected) }
        requireFailure { _ = try VLogsAgentTools.selection(["start": "2026-12-05T16:00:00Z", "end": "2026-12-05T15:00:00Z"], current: selected) }
        requireFailure { _ = try VLogsAgentTools.analysisRequest(["queries": []], current: selected) }
        requireFailure { _ = try VLogsAgentTools.analysisRequest(["queries": [["name": "x", "logsQL": "*"], ["name": "x", "logsQL": "*"]]], current: selected) }
        let backend = VLogsAgentBackend()
        let operation = VLogsOperation(endpoint: VLogsEndpoint(address: "https://logs.invalid"), authentication: "none", username: "", password: "", token: "", session: .shared,
            route: FRPHTTPRoute(access: backend, id: backend.id), routeTitle: "fixture")
        func call(_ name: String, _ args: [String: Any] = [:]) -> LanguageModelCall { .init(id: UUID().uuidString, name: name, arguments: args, rawArguments: nil) }
        let malformed: [String: Any] = ["range": "1h", "start": "2026-12-06T15:57:11.250Z"]
        for name in ["inspect_fields", "count_logs"] {
            let before = await backend.captured().count
            let response = try await VLogsAgentToolCall.perform(.init(call: call(name, malformed), inputs: []), update: { _ in }, errorResult: { error in
                guard let timeError = error as? VLogsAgentTimeError else { throw error }
                return try VLogsAgentTools.json(timeError.payload)
            }) {
                try await VLogsAgentTools.execute(call(name, malformed), operation: operation, current: selected, results: [], now: now).0
            }
            let feedback = try VLogsAgentPrivacy.modelToolOutput(response)
            precondition(feedback.contains("conflicting_time_arguments") && feedback.contains("range") && feedback.contains("1h"))
            let after = await backend.captured().count
            precondition(before == after)
            _ = try await VLogsAgentTools.execute(call(name, ["range": "1h"]), operation: operation, current: selected, results: [], now: now)
        }
        let absolute = try VLogsAgentTools.selection(["start": "2026-12-05T14:00:00Z", "end": "2026-12-05T15:00:00Z"], current: selected, now: now)
        precondition(absolute.fixedWindow == window)
        for args: [String: Any] in [["start": "2026-12-05T14:00:00Z"], ["end": "2026-12-05T15:00:00Z"]] {
            do { _ = try VLogsAgentTools.selection(args, current: selected); preconditionFailure("Incomplete time accepted") }
            catch { precondition(error as? VLogsAgentTimeError == .missingBoundary) }
        }
        for format in [LanguageModelFormat.openAI, .responses, .anthropic] {
            let definition = VLogsAgentTools.count.definition(for: format)
            let function = definition["function"] as? [String: Any] ?? definition
            let schema = (function["parameters"] ?? function["input_schema"]) as! [String: Any]
            precondition((schema["oneOf"] as? [[String: Any]])?.count == 3)
        }
        let spoofed = try VLogsAgentPrivacy.modelToolOutput("{\"error\":\"private-body-991\",\"code\":\"conflicting_time_arguments\"}")
        precondition(!spoofed.contains("private-body-991") && spoofed.contains("range"))
        let (_, page) = try await VLogsAgentTools.execute(call("query_logs"), operation: operation, current: selected, results: [], now: now)
        let logs = page!
        let privateRows = VLogsAgentResult(kind: .logs, query: selected.query,
            rows: [["_time": "2026-12-05T14:30:00Z", "_msg": "private-secret-42", "request.headers.User-Agent": "local-browser-735", "request.uri": "/private-path-735"]],
            timelineRows: [["_time": "2026-12-05T14:00:00Z", "hits": "12", "_msg": "timeline-private-735"]], notice: "private-notice-735")
        let safeRows = privacy.result(privateRows)
        precondition(safeRows.id == privateRows.id && safeRows.kind == .logs && safeRows.query.range == .hour)
        precondition(safeRows.rows[0]["_time"] == privateRows.rows[0]["_time"] && safeRows.rows[0]["_msg"]?.contains("private-secret-42") == false)
        precondition(logs.rows.count == 1 && logs.total == 1280 && logs.query.fixedWindow == window)
        let logChart = try logs.chartResult()
        precondition(logChart?.rows.count == 60)
        precondition(logChart?.rows.compactMap { Int($0.fields["hits"] ?? "") }.reduce(0, +) == 1280)
        let payload = AssistantToolJSON.decode(try logs.modelPayload()) as! [String: Any]
        precondition(payload["loaded_rows"] as? Int == 1 && payload["total_matches"] as? Int == 1280)
        let privatePayload = try privateRows.modelPayload()
        for marker in ["private-secret-42", "local-browser-735", "/private-path-735", "timeline-private-735", "private-notice-735"] { precondition(!privatePayload.contains(marker)) }
        precondition(privatePayload.contains("12") && !privatePayload.contains("records"))
        let saved = try PropertyListEncoder().encode(VLogsAgentConversation(messages: [.init(text: "查询", isUser: true, context: frozen), .init(text: "日志", isUser: false, result: logs)], history: Data("[]".utf8), context: selected, modelKey: "fixture"))
        let restored = try PropertyListDecoder().decode(VLogsAgentConversation.self, from: saved)
        precondition(restored.messages[1].result?.query == logs.query && restored.messages[1].result?.total == 1280)
        let query = "server:=\"ecs\" status:range[500,600) | stats by (_time:5m) count() as events"
        let (_, chart) = try await VLogsAgentTools.execute(call("analyze_logs", ["queries": [["name": "错误", "logsQL": query]], "comparison": "previousPeriod", "chart": "折线", "title": "错误趋势"]), operation: operation, current: selected, results: [], now: now)
        let analysis = try chart!.chartResult()!
        precondition(analysis.rows.count == 2 && analysis.comparisonWindow == window.previous)
        precondition(analysis.rows.first { !$0.previous }?.fields["events"] == "1280")
        precondition(analysis.rows.first { $0.previous }?.fields["events"] == "320")
        let encoded = try PropertyListEncoder().encode(chart!)
        let restoredChart = try PropertyListDecoder().decode(VLogsAgentResult.self, from: encoded).chartResult()
        precondition(restoredChart?.comparisonWindow == window.previous)
        let (context, localContext) = try await VLogsAgentTools.execute(call("read_log_context", ["result_id": logs.id.uuidString, "record_index": 0]), operation: operation, current: selected, results: [logs])
        precondition(!context.contains("upstream timed out") && !context.contains("stream\\\"42") && !context.contains("records"))
        precondition(localContext?.rows.first?["_msg"] == "upstream timed out")
        precondition(localContext?.notice?.contains("同流不代表同一请求") == true)
        let captured = await backend.captured(), contextQuery = captured.last!
        precondition(contextQuery["query"] == VLogsQuery.streamExpression("stream\"42"))
        precondition(contextQuery["start"] == "2026-12-05T14:29:30.000Z" && contextQuery["end"] == "2026-12-05T14:30:30.000Z")
        for args: [String: Any] in [["result_id": UUID().uuidString, "record_index": 0], ["result_id": logs.id.uuidString, "record_index": 4]] {
            do { _ = try await VLogsAgentTools.execute(call("read_log_context", args), operation: operation, current: selected, results: [logs]); preconditionFailure("Invalid evidence accepted") } catch { }
        }
        let (fields, _) = try await VLogsAgentTools.execute(call("inspect_fields"), operation: operation, current: selected, results: [])
        precondition(fields.contains("service"))
        let (values, localValues) = try await VLogsAgentTools.execute(call("inspect_fields", ["field": "service"]), operation: operation, current: selected, results: [])
        precondition(!values.contains("api") && values.contains("group_1") && values.contains("1280"))
        precondition(localValues?.batches.first?.current.first?["service"] == "api")
        let statisticalQuery = VLogsAnalysisQuery(name: "分组统计", logsQL: "* | stats by (category) count() as events")
        let statisticalRequest = VLogsAnalysisRequest(logsQL: statisticalQuery.logsQL)
        let statistical = VLogsAgentResult(kind: .analysis, query: selected.query, request: statisticalRequest,
            presentation: .init(chart: .bar, x: "category", y: "events"), batches: [.init(query: statisticalQuery,
                current: [["category": "private-category-735", "events": "21", "numeric_category": "99887766"], ["category": "123456789", "events": "2"]],
                previous: [["category": "private-category-735", "events": "7"]])])
        let statisticalPayload = try statistical.modelPayload()
        precondition(!statisticalPayload.contains("private-category-735") && !statisticalPayload.contains("123456789") && !statisticalPayload.contains("99887766"))
        precondition(statisticalPayload.contains("group_1") && statisticalPayload.contains("group_2") && statisticalPayload.contains("21"))
        precondition(statistical.modelCategoryLabels[0].value == "private-category-735")
        precondition(VLogsAgentResult.categoryKey("a\u{0}b", "c") != VLogsAgentResult.categoryKey("a", "b\u{0}c"))
        let rawQuery = VLogsAnalysisQuery(name: "原文", logsQL: "* | fields _msg")
        let rawAnalysis = VLogsAgentResult(kind: .analysis, query: selected.query,
            batches: [.init(query: rawQuery, current: [["_msg": "private-body-735"]], previous: [])])
        let rawPayload = try rawAnalysis.modelPayload()
        precondition(!rawPayload.contains("private-body-735") && rawPayload.contains("false"))
        for query in ["* | stats values(_msg) as logs", "* | stats first(_msg) as content", "_msg:=\"| stats count()\"", "* # | stats count()"] {
            precondition(!VLogsAgentPrivacy.isNumericAggregation(query))
        }
        precondition(VLogsAgentPrivacy.isNumericAggregation("* | stats by (_time:5m, service) count() as events"))
        let privateError = try VLogsAgentPrivacy.modelToolOutput("{\"error\":\"private-error-735\"}")
        precondition(!privateError.contains("private-error-735"))
        let inherited = VLogsAgentContext(query: .init(sources: ["ecs"], range: .day, fixedWindow: VLogsWindow(range: .day, now: now)))
        let (fieldPayload, _) = try await VLogsAgentTools.execute(call("inspect_fields", ["range": "1h"]), operation: operation, current: inherited, results: [], now: now)
        let inspection = AssistantToolJSON.decode(fieldPayload) as! [String: Any]
        precondition(inspection["start"] as? String == "2026-12-05T14:00:00.000Z")
        let beforeCount = await backend.captured().count
        let filter = "server:=\"ecs\" user_agent:* NOT user_agent:~\"(?i)hako\""
        let (countPayload, countResult) = try await VLogsAgentTools.execute(call("count_logs", ["logsQL": filter, "range": "1h"]), operation: operation, current: inherited, results: [], now: now)
        precondition(countResult?.kind == .count && countResult?.total == 42 && countResult?.rows.isEmpty == true)
        precondition(countResult?.query.fixedWindow == window && countResult?.query.expression == filter)
        let countChart = try countResult?.chartResult()
        precondition(countChart == nil)
        let countData = AssistantToolJSON.decode(countPayload) as! [String: Any]
        precondition(countData["total_matches"] as? Int == 42 && countData["records"] == nil && countData["batches"] == nil)
        let countRequests = await backend.captured()
        precondition(countRequests.count == beforeCount + 1 && countRequests.last?["query"] == filter + "\n| stats count() as total")
        precondition(countRequests.last?["start"] == "2026-12-05T14:00:00.000Z" && countRequests.last?["end"] == "2026-12-05T15:00:00.000Z")
        let savedCount = try PropertyListDecoder().decode(VLogsAgentResult.self, from: PropertyListEncoder().encode(countResult!))
        precondition(savedCount.kind == .count && savedCount.total == 42 && savedCount.query.fixedWindow == window)
        precondition(privacy.result(countResult!).total == 42)
        await backend.counts([["total": "0"]])
        let (_, zeroCount) = try await VLogsAgentTools.execute(call("count_logs"), operation: operation, current: selected, results: [])
        precondition(zeroCount?.total == 0)
        for invalid in [[], [["total": "-1"]], [["total": "NaN"]], [["other": "0"]], [["total": "9223372036854775808"]], [["total": "1"], ["total": "2"]]] {
            await backend.counts(invalid)
            do { _ = try await VLogsAgentTools.execute(call("count_logs"), operation: operation, current: selected, results: []); preconditionFailure("Invalid count accepted") } catch { }
        }
        await backend.fail(true)
        var failed: VLogsAgentToolCall?
        let failure = try await VLogsAgentToolCall.perform(.init(call: call("query_logs"), inputs: []), update: { failed = $0 }) {
            try await VLogsAgentTools.execute(call("query_logs"), operation: operation, current: selected, results: []).0
        }
        precondition(failed?.state == .failed && failure.contains("error") && !failure.contains("total_matches"))
        let countFailure = try await VLogsAgentToolCall.perform(.init(call: call("count_logs"), inputs: []), update: { _ in }) {
            try await VLogsAgentTools.execute(call("count_logs"), operation: operation, current: selected, results: []).0
        }
        precondition(countFailure.contains("error") && !countFailure.contains("total_matches"))
        await backend.fail(false)
        var cancelled: VLogsAgentToolCall?
        let task = Task { @MainActor in
            try await VLogsAgentToolCall.perform(.init(call: call("query_logs"), inputs: []), update: { cancelled = $0 }) {
                try await VLogsAgentTools.execute(call("query_logs", ["logsQL": "slow"]), operation: operation, current: selected, results: []).0
            }
        }
        try await Task.sleep(nanoseconds: 30_000_000); task.cancel()
        do { _ = try await task.value; preconditionFailure("Cancellation swallowed") } catch is CancellationError { }
        precondition(cancelled?.state == .cancelled && cancelled?.restored().state == .cancelled)
        do { _ = try await VLogsAgentTools.execute(call("write_logs"), operation: operation, current: selected, results: []); preconditionFailure("Write tool accepted") } catch { }
        print("VictoriaLogs assistant: scope snapshots, total/sample separation, comparison, persistence, evidence, discovery, failures and cancellation passed")
    }
}
