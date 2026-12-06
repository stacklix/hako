import Foundation
import CoreFoundation

enum VLogsAgentTools {
    private static let timeProperties: [String: [String: Any]] = [
        "logsQL": ["type": "string", "description": "完整 LogsQL；省略则使用当前查询。替换时须保留用户未要求移除的筛选。"],
        "range": ["type": "string", "enum": VLogsRange.allCases.map(\.rawValue)],
        "start": ["type": "string", "description": "可选 ISO8601 起点，与 end 同时提供。"],
        "end": ["type": "string", "description": "可选 ISO8601 终点，与 start 同时提供。"]]
    static let query = LanguageModelTool(name: "query_logs", description: "只读查询真实日志，返回结果 ID、样本与完整时间分布。完整总数只在分布统计成功时提供；不能把样本数当总数。",
        properties: timeProperties.merging(["limit": ["type": "integer", "minimum": 1, "maximum": 100]], uniquingKeysWith: { _, b in b }), required: [])
    static let analyze = LanguageModelTool(name: "analyze_logs", description: "执行完整窗口的服务端聚合，返回真实统计行和图表。支持最多 6 组 LogsQL 及前一周期/前一天对比。先读取实际字段，禁止用样本推算总数、错误率或根因。",
        properties: timeProperties.merging([
            "queries": ["type": "array", "minItems": 1, "maxItems": 6, "items": ["type": "object", "properties": ["name": ["type": "string"], "logsQL": ["type": "string"]], "required": ["name", "logsQL"], "additionalProperties": false]],
            "comparison": ["type": "string", "enum": VLogsAnalysisComparison.allCases.map(\.rawValue)],
            "use_query_time": ["type": "boolean", "description": "由 QL 指定时间。开启时不叠加全局窗口与时段对比。"],
            "chart": ["type": "string", "enum": VLogsAnalysisChart.allCases.map(\.rawValue)],
            "title": ["type": "string"]], uniquingKeysWith: { _, b in b }), required: [])
    static let fields = LanguageModelTool(name: "inspect_fields", description: "读取当前查询窗口的实际字段；指定 field 时返回该字段的真实取值及条数。仅展示前 50 项，注明完整项数。",
        properties: ["field": ["type": "string"]], required: [])
    static let context = LanguageModelTool(name: "read_log_context", description: "使用 query_logs 返回的 result_id 和 record_index，读取该记录同流前后 30 秒，最多 200 条。同流不等于同一请求链路。",
        properties: ["result_id": ["type": "string"], "record_index": ["type": "integer", "minimum": 0]], required: ["result_id", "record_index"])
    static var all: [LanguageModelTool] { [query, analyze, fields, context] }
    static func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self) }
    static func invalid() -> VLogsFailure { .init(message: "日志工具参数无效，请明确查询条件后重试。") }
    static func integer(_ args: [String: Any], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = args[key] else { return fallback }
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
              n.doubleValue.rounded() == n.doubleValue, n.doubleValue >= Double(range.lowerBound), n.doubleValue <= Double(range.upperBound) else { throw invalid() }
        return n.intValue
    }
    static func selection(_ args: [String: Any], current: VLogsAgentContext, now: Date = .now) throws -> VLogsQuery {
        var query = current.query
        if let value = args["logsQL"] {
            guard let text = value as? String, text.utf8.count <= 32_000 else { throw invalid() }
            query.logsQL = text
        }
        if let value = args["range"] {
            guard let text = value as? String, let range = VLogsRange(rawValue: text) else { throw invalid() }
            query.range = range; query.fixedWindow = nil
        }
        if args["start"] != nil || args["end"] != nil {
            guard let start = args["start"] as? String, let end = args["end"] as? String,
                  let a = VLogsFormat.date(start), let b = VLogsFormat.date(end), a < b else { throw invalid() }
            query.fixedWindow = .init(start: a, end: b)
        }
        if query.fixedWindow == nil { query.fixedWindow = VLogsWindow(range: query.range, now: now) }
        guard let window = query.fixedWindow, window.start.timeIntervalSince1970.isFinite, window.end.timeIntervalSince1970.isFinite, window.start < window.end else { throw invalid() }
        _ = try query.validatedExpression()
        return query
    }
    static func analysisRequest(_ args: [String: Any], current: VLogsAgentContext, now: Date = .now) throws -> VLogsAnalysisRequest {
        let selected = try selection(args, current: current, now: now)
        var request = current.analysis ?? VLogsAnalysisRequest(logsQL: selected.expression)
        if args["range"] != nil || args["start"] != nil { request.queryTime = false }
        if let raw = args["use_query_time"] {
            guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw invalid() }
            request.queryTime = value.boolValue
        }
        request.range = selected.range
        if !request.usesQueryTime { request.fixedWindow = selected.fixedWindow }
        if let values = args["queries"] {
            guard args["logsQL"] == nil, let list = values as? [[String: Any]], !list.isEmpty, list.count <= 6 else { throw invalid() }
            let queries = try list.map { row -> VLogsAnalysisQuery in
                guard Set(row.keys) == ["name", "logsQL"], let name = row["name"] as? String,
                      let text = row["logsQL"] as? String, text.utf8.count <= 32_000 else { throw invalid() }
                return .init(name: name, logsQL: text)
            }
            request.logsQL = queries[0].logsQL; request.queryName = queries[0].name; request.additionalQueries = Array(queries.dropFirst())
        } else if args["logsQL"] != nil { request.logsQL = selected.expression; request.additionalQueries = nil; request.queryName = nil }
        if let value = args["comparison"] {
            guard let name = value as? String, let comparison = VLogsAnalysisComparison(rawValue: name) else { throw invalid() }
            request.comparison = comparison
        }
        _ = try request.validatedQueries(); _ = try request.queryWindow(now: now)
        return request
    }
    static func execute(_ call: LanguageModelCall, operation: VLogsOperation, current: VLogsAgentContext,
                        results: [VLogsAgentResult], now: Date = .now) async throws -> (String, VLogsAgentResult?) {
        guard let args = call.arguments else { throw invalid() }
        let permitted: Set<String>
        switch call.name {
        case query.name: permitted = Set(timeProperties.keys).union(["limit"])
        case analyze.name: permitted = Set(timeProperties.keys).union(["queries", "comparison", "chart", "title", "use_query_time"])
        case fields.name: permitted = ["field"]
        case context.name: permitted = ["result_id", "record_index"]
        default: throw invalid()
        }
        guard Set(args.keys).isSubset(of: permitted) else { throw invalid() }
        if call.name == context.name {
            guard let id = args["result_id"] as? String, let saved = results.first(where: { $0.id.uuidString == id }), saved.kind == .logs else { throw invalid() }
            let index = try integer(args, "record_index", default: -1, range: 0...max(0, saved.rows.count - 1))
            guard saved.rows.indices.contains(index) else { throw invalid() }
            let row = VLogsRecord(fields: saved.rows[index])
            guard !row["_stream_id"].isEmpty, let date = row.time else { throw VLogsFailure(message: "记录缺少时间或日志流 ID，无法读取上下文。") }
            let window = VLogsWindow(start: date.addingTimeInterval(-30), end: date.addingTimeInterval(30))
            let rows = try await operation.rows(query: VLogsQuery.streamExpression(row["_stream_id"]), window: window, limit: 200)
            let data = try json(["result_id": id, "record_index": index, "records": rows, "limit": 200, "notice": "同流不代表同一请求，最多返回 200 条。"])
            guard data.utf8.count <= 256_000 else { throw VLogsFailure(message: "上下文过大，请在日志详情中按需查看。") }
            return (data, nil)
        }
        if call.name == fields.name {
            let selected = try selection([:], current: current, now: now), window = selected.fixedWindow!
            let facets: [VLogsFacet]
            if let value = args["field"] {
                guard let field = value as? String, !field.isEmpty, field.count <= 200 else { throw invalid() }
                facets = try await operation.overviewValues(field: field, query: selected.expression, window: window)
            } else { facets = try await operation.overviewFields(query: selected.expression, window: window) }
            let payload = try json(["total_items": facets.count, "has_more": facets.count > 50, "items": facets.prefix(50).map { ["value": $0.value, "hits": $0.count] as [String: Any] }])
            guard payload.utf8.count <= 256_000 else { throw VLogsFailure(message: "字段取值过大，请缩小来源或时间范围。") }
            return (payload, nil)
        }
        let started = Date.now, selected = try selection(args, current: current, now: now)
        var result: VLogsAgentResult
        if call.name == query.name {
            let count = try integer(args, "limit", default: 30, range: 1...100)
            let page = try await operation.search(query: selected, window: selected.fixedWindow!, limit: count, step: selected.range.timelineDefaultStep)
            result = .init(kind: .logs, query: selected, rows: page.rows, total: page.timeline?.total,
                notice: page.timelineError ?? (page.snapshot.supportsTimeline ? nil : "结果无有效日志时间字段，无法统计时间分布或完整日志总数。"))
            if let timeline = page.timeline {
                result.timelineRows = try timeline.points(grouping: .none).map { ["_time": VLogsFormat.timestamp($0.start), "hits": String($0.count)] }
                result.presentation = .init(title: "日志分布", chart: .bar, x: "_time", y: "hits")
            }
        } else {
            let request = try analysisRequest(args, current: current, now: now)
            let data = try await operation.analysis(request, now: now)
            var query = selected; query.logsQL = request.logsQL; query.fixedWindow = data.window
            result = .init(kind: .analysis, query: query, request: request, presentation: data.inferredPresentation())
            result.batches = data.queries.map { item in .init(query: item, current: data.rows.filter { $0.queryID == item.id && !$0.previous }.map(\.fields), previous: data.rows.filter { $0.queryID == item.id && $0.previous }.map(\.fields)) }
            if let raw = args["chart"] {
                guard let name = raw as? String, let chart = VLogsAnalysisChart(rawValue: name) else { throw invalid() }
                result.presentation.chart = chart
            }
            if let raw = args["title"] {
                guard let title = raw as? String, title.count <= 100 else { throw invalid() }
                result.presentation.title = title
            }
        }
        result.duration = Date.now.timeIntervalSince(started); result.routeTitle = operation.routeTitle
        return (try result.modelPayload(), result)
    }
}
