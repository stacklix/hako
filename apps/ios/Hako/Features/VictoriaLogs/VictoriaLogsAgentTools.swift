import Foundation
import CoreFoundation

enum VLogsAgentTimeError: String, LocalizedError {
    case mixedModes = "conflicting_time_arguments"
    case missingBoundary = "incomplete_time_window"
    case invalidWindow = "invalid_time_window"
    var errorDescription: String? {
        switch self {
        case .mixedModes: "时间参数冲突：range 不能与 start/end 同时传入。最近一小时只传 {\"range\":\"1h\"}。"
        case .missingBoundary: "时间参数不完整：start 和 end 必须同时提供。相对时间请只传 range。"
        case .invalidWindow: "时间窗口无效：start/end 必须是有效 ISO8601 时间，且 start 早于 end。"
        }
    }
    var payload: [String: Any] { ["error": errorDescription!, "code": rawValue, "retryable": true] }
}

enum VLogsAgentTools {
    // Relative, absolute, or inherited time; never combine the modes.
    private static let timeVariants: [[String: Any]] = [
        ["required": ["range"], "not": ["anyOf": [["required": ["start"]], ["required": ["end"]]]]],
        ["required": ["start", "end"], "not": ["required": ["range"]]],
        ["not": ["anyOf": [["required": ["range"]], ["required": ["start"]], ["required": ["end"]]]]]
    ]
    private static let timeProperties: [String: [String: Any]] = [
        "logsQL": ["type": "string", "description": "完整 LogsQL；省略则使用当前查询。替换时须保留用户未要求移除的筛选。"],
        "range": ["type": "string", "enum": VLogsRange.allCases.map(\.rawValue), "description": "相对时间模式：最近一小时仅传 range=1h，不要传 start 或 end；覆盖当前固定窗口。与 start/end 互斥。"],
        "start": ["type": "string", "description": "绝对时间模式的 ISO8601 起点，必须同时提供 end，且不得提供 range。不要自行计算最近一小时的起点，应仅传 range=1h。"],
        "end": ["type": "string", "description": "绝对时间模式的 ISO8601 终点，必须同时提供 start，且不得提供 range。"]]
    static let query = LanguageModelTool(name: "query_logs", description: "只读查询日志并在本机展示原文。模型仅收到结果 ID、加载条数、完整总数及时间分布，不收到任何原文或请求头。不能引用或推断本机记录的具体内容。",
        properties: timeProperties.merging(["limit": ["type": "integer", "minimum": 1, "maximum": 100]], uniquingKeysWith: { _, b in b }), required: [], parameterVariants: timeVariants)
    static let count = LanguageModelTool(name: "count_logs", description: "用户只问数量、多少条或请求数时优先使用。服务端精确计数，直接返回一个整数，不读取日志样本、不生成图表。logsQL 应填写完整日志筛选，不要添加 stats、limit、分页等管道；已有管道时统计的是管道输出行数。明确提供用户要求的 range 或 start/end。",
        properties: timeProperties, required: [], parameterVariants: timeVariants)
    static let analyze = LanguageModelTool(name: "analyze_logs", description: "执行完整窗口的服务端聚合，返回真实统计行和图表。支持最多 6 组 LogsQL 及前一周期/前一天对比。先读取实际字段，禁止用样本推算总数、错误率或根因。",
        properties: timeProperties.merging([
            "queries": ["type": "array", "minItems": 1, "maxItems": 6, "items": ["type": "object", "properties": ["name": ["type": "string"], "logsQL": ["type": "string"]], "required": ["name", "logsQL"], "additionalProperties": false]],
            "comparison": ["type": "string", "enum": VLogsAnalysisComparison.allCases.map(\.rawValue)],
            "use_query_time": ["type": "boolean", "description": "由 QL 指定时间。开启时不叠加全局窗口与时段对比。"],
            "chart": ["type": "string", "enum": VLogsAnalysisChart.allCases.map(\.rawValue)],
            "title": ["type": "string"]], uniquingKeysWith: { _, b in b }), required: [], parameterVariants: timeVariants)
    static let fields = LanguageModelTool(name: "inspect_fields", description: "读取指定查询窗口的字段名；指定 field 时，取值在本机展示，模型仅收到分组编号及条数。字段未知时探查一次即可。支持 range/start/end，最多展示前50项。",
        properties: timeProperties.merging(["field": ["type": "string"]], uniquingKeysWith: { _, b in b }), required: [], parameterVariants: timeVariants)
    static let context = LanguageModelTool(name: "read_log_context", description: "使用 query_logs 返回的 result_id 和 record_index，在本机展示同流前后30秒、最多200条上下文。模型仅收到加载条数，不收到原文。同流不等于同一请求。",
        properties: ["result_id": ["type": "string"], "record_index": ["type": "integer", "minimum": 0]], required: ["result_id", "record_index"])
    @MainActor static func skills() -> AssistantQuerySkills {
        AssistantQuerySkills([
            .init("logs", "日志记录和同流上下文",
                  "query_logs 生成本机原文卡片。用返回的 result_id 和 record_index 读取同流上下文。同流不代表同一请求。", tools: [query.name, context.name]),
            .init("logsql", "编写 LogsQL、字段探查和复杂筛选",
                  "未知字段先 inspect_fields，已知字段直接复用。保留未要求移除的筛选。区分 User-Agent 精确不等于与不包含，说明是否计入缺失或空值。", tools: [fields.name]),
            .init("analysis", "完整窗口聚合、趋势、分组及对比图表",
                  "按完整窗口调用 analyze_logs。queries 填完整聚合，如 * | stats by (_time:5m) count() as events。最多六组，共用横轴。用原生图表，不能从样本推算总量、比例或因果。", tools: [analyze.name], requires: ["logsql"]),
            .init("diagnosis", "异常排查及验证",
                  "对照正常窗口，分解时间和分组，区分事实、可能原因及下一步验证。原文只供用户本机核对，不能编造证据。", requires: ["analysis", "logs"])
        ], tools: all, common: [count.name])
    }

    static var all: [LanguageModelTool] { [count, query, analyze, fields, context] }
    static func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self) }
    static func invalid() -> VLogsFailure { .init(message: "日志工具参数无效，请明确查询条件后重试。") }
    static func integer(_ args: [String: Any], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = args[key] else { return fallback }
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
              n.doubleValue.rounded() == n.doubleValue, n.doubleValue >= Double(range.lowerBound), n.doubleValue <= Double(range.upperBound) else { throw invalid() }
        return n.intValue
    }
    static func selection(_ args: [String: Any], current: VLogsAgentContext, now: Date = .now) throws -> VLogsQuery {
        if args["range"] != nil && (args["start"] != nil || args["end"] != nil) { throw VLogsAgentTimeError.mixedModes }
        if (args["start"] != nil) != (args["end"] != nil) { throw VLogsAgentTimeError.missingBoundary }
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
                  let a = VLogsFormat.date(start), let b = VLogsFormat.date(end), a < b else { throw VLogsAgentTimeError.invalidWindow }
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
        case count.name: permitted = Set(timeProperties.keys)
        case query.name: permitted = Set(timeProperties.keys).union(["limit"])
        case analyze.name: permitted = Set(timeProperties.keys).union(["queries", "comparison", "chart", "title", "use_query_time"])
        case fields.name: permitted = Set(timeProperties.keys).union(["field"])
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
            let local = VLogsAgentResult(kind: .logs, query: .init(range: saved.query.range, logsQL: VLogsQuery.streamExpression(row["_stream_id"]), fixedWindow: window),
                rows: rows, notice: "同流不代表同一请求。上下文原文仅在本机展示，最多 200 条。", routeTitle: operation.routeTitle)
            return (try local.modelPayload(), local)
        }
        if call.name == fields.name {
            let selected = try selection(args, current: current, now: now), window = selected.fixedWindow!
            let facets: [VLogsFacet]
            if let value = args["field"] {
                guard let field = value as? String, !field.isEmpty, field.count <= 200 else { throw invalid() }
                facets = try await operation.overviewValues(field: field, query: selected.expression, window: window)
            } else { facets = try await operation.overviewFields(query: selected.expression, window: window) }
            var local: VLogsAgentResult?
            let items: [[String: Any]]
            if let field = args["field"] as? String {
                let measure = field == "hits" ? "_hako_hits" : "hits"
                let expression = selected.expression + "\n| stats by (" + VLogsQuery.quote(field) + ") count() as " + measure
                let rows = facets.prefix(50).map { [field: $0.value, measure: String($0.count)] }
                let request = VLogsAnalysisRequest(logsQL: expression, range: selected.range, fixedWindow: window)
                var result = VLogsAgentResult(kind: .analysis, query: selected, request: request,
                    presentation: .init(title: "字段取值（仅本机）", chart: .table, x: field, y: measure),
                    batches: [.init(query: request.queries[0], current: rows, previous: [])], routeTitle: operation.routeTitle)
                result.notice = "字段实际取值仅在本机展示；模型只能看到分组编号及条数。"
                local = result
                let labels = Dictionary(uniqueKeysWithValues: result.modelCategoryLabels.map { (VLogsAgentResult.categoryKey($0.field, $0.value), $0.id) })
                items = Array(facets.prefix(50)).enumerated().map { index, facet in
                    ["group": labels[VLogsAgentResult.categoryKey(field, facet.value)] ?? "group_\(index + 1)", "hits": facet.count]
                }
            } else { items = facets.prefix(50).map { ["field": $0.value, "hits": $0.count] } }
            let payload = try json(["start": VLogsFormat.timestamp(window.start), "end": VLogsFormat.timestamp(window.end),
                "total_items": facets.count, "has_more": facets.count > 50, "items": items, "raw_logs_shared": false])
            guard payload.utf8.count <= 256_000 else { throw VLogsFailure(message: "字段取值过大，请缩小来源或时间范围。") }
            return (payload, local)
        }
        let started = Date.now, selected = try selection(args, current: current, now: now)
        var result: VLogsAgentResult
        if call.name == count.name {
            let rows = try await operation.rows(query: selected.expression + "\n| stats count() as total", window: selected.fixedWindow!, limit: 2)
            guard rows.count == 1, let raw = rows[0]["total"], !raw.isEmpty,
                  raw.utf8.allSatisfy({ (48...57).contains($0) }), let total = Int64(raw) else {
                throw VLogsFailure(message: "计数结果格式无效，无法确定请求数量；不能把失败当作 0 条。")
            }
            result = .init(kind: .count, query: selected, total: total)
        } else if call.name == query.name {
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
