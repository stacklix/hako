import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor VLogsAgentBackend: FRPHTTPAccess {
    let id = UUID()
    var queries: [[String: String]] = []
    var failure = false
    func prepareConnection() -> UUID { id }
    func connectionID() -> UUID { id }
    func fail(_ value: Bool) { failure = value }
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
        if expression.contains("field_names") { rows = [["name": "server", "hits": "1280"], ["name": "service", "hits": "1280"]] }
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
        let now = VLogsFormat.date("2026-12-05T15:00:00Z")!
        let window = VLogsWindow(range: .hour, now: now)
        let selected = VLogsAgentContext(query: VLogsQuery(sources: ["ecs"], status: "5xx", range: .hour, fixedWindow: window))
        let privacy = VLogsAgentPrivacy(request: URLRequest(url: URL(string: "https://fixture.invalid")!), secrets: ["a", "assistant", "private-secret-42"])
        let envelope = try privacy.json("[{\"role\":\"assistant\",\"content\":\"private-secret-42 a status\"}]", protocolEnvelope: true)
        let protected = AssistantToolJSON.decode(envelope) as! [[String: Any]]
        precondition(protected[0]["role"] as? String == "assistant" && !(protected[0]["content"] as! String).contains("private-secret-42"))
        precondition(privacy.text("status range") == "status range")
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
        let (_, page) = try await VLogsAgentTools.execute(call("query_logs"), operation: operation, current: selected, results: [], now: now)
        let logs = page!
        let privateRows = VLogsAgentResult(kind: .logs, query: selected.query, rows: [["_time": "2026-12-05T14:30:00Z", "_msg": "private-secret-42"]])
        let safeRows = privacy.result(privateRows)
        precondition(safeRows.id == privateRows.id && safeRows.kind == .logs && safeRows.query.range == .hour)
        precondition(safeRows.rows[0]["_time"] == privateRows.rows[0]["_time"] && safeRows.rows[0]["_msg"]?.contains("private-secret-42") == false)
        precondition(logs.rows.count == 1 && logs.total == 1280 && logs.query.fixedWindow == window)
        let logChart = try logs.chartResult()
        precondition(logChart?.rows.count == 60)
        precondition(logChart?.rows.compactMap { Int($0.fields["hits"] ?? "") }.reduce(0, +) == 1280)
        let payload = AssistantToolJSON.decode(try logs.modelPayload()) as! [String: Any]
        precondition(payload["loaded_rows"] as? Int == 1 && payload["total_matches"] as? Int == 1280)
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
        let (context, _) = try await VLogsAgentTools.execute(call("read_log_context", ["result_id": logs.id.uuidString, "record_index": 0]), operation: operation, current: selected, results: [logs])
        precondition(context.contains("同流不代表同一请求"))
        let captured = await backend.captured(), contextQuery = captured.last!
        precondition(contextQuery["query"] == VLogsQuery.streamExpression("stream\"42"))
        precondition(contextQuery["start"] == "2026-12-05T14:29:30.000Z" && contextQuery["end"] == "2026-12-05T14:30:30.000Z")
        for args: [String: Any] in [["result_id": UUID().uuidString, "record_index": 0], ["result_id": logs.id.uuidString, "record_index": 4]] {
            do { _ = try await VLogsAgentTools.execute(call("read_log_context", args), operation: operation, current: selected, results: [logs]); preconditionFailure("Invalid evidence accepted") } catch { }
        }
        let (fields, _) = try await VLogsAgentTools.execute(call("inspect_fields"), operation: operation, current: selected, results: [])
        precondition(fields.contains("service"))
        let (values, _) = try await VLogsAgentTools.execute(call("inspect_fields", ["field": "service"]), operation: operation, current: selected, results: [])
        precondition(values.contains("api"))
        await backend.fail(true)
        var failed: VLogsAgentToolCall?
        let failure = try await VLogsAgentToolCall.perform(.init(call: call("query_logs"), inputs: []), update: { failed = $0 }) {
            try await VLogsAgentTools.execute(call("query_logs"), operation: operation, current: selected, results: []).0
        }
        precondition(failed?.state == .failed && failure.contains("error") && !failure.contains("total_matches"))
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
