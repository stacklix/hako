import Foundation

struct VLogsAgentContext: Codable, Equatable, Sendable {
    var query = VLogsQuery()
    var analysis: VLogsAnalysisRequest?
    var title: String { query.scopeLabel + " · " + (query.fixedWindow == nil ? query.range.title : "固定时间范围") }
    func frozen(now: Date = .now) throws -> Self {
        var value = self
        if analysis?.usesQueryTime != true, value.query.fixedWindow == nil {
            value.query.fixedWindow = VLogsWindow(range: query.range, now: now)
        }
        if var request = value.analysis, !request.usesQueryTime {
            request.fixedWindow = try request.fixedWindow ?? value.query.fixedWindow ?? request.queryWindow(now: now)
            value.analysis = request
            value.query.fixedWindow = request.fixedWindow
        }
        return value
    }
}

/// Raw, bounded server rows are retained independently from the model's explanation.
struct VLogsAgentResult: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case logs, analysis, count }
    struct Batch: Codable, Sendable {
        let query: VLogsAnalysisQuery
        let current: [[String: String]]
        let previous: [[String: String]]
    }
    var id = UUID()
    let kind: Kind
    var query: VLogsQuery
    var request: VLogsAnalysisRequest?
    var presentation = VLogsAnalysisPresentation()
    var rows: [[String: String]] = []
    var batches: [Batch] = []
    var timelineRows: [[String: String]] = []
    var total: Int64?
    var notice: String?
    var duration: TimeInterval = 0
    var updated = Date.now
    var routeTitle = ""
    var timeZoneID = TimeZone.current.identifier
    var context: VLogsAgentContext { .init(query: query, analysis: request) }
    var title: String { kind == .count ? "请求数量统计" : kind == .logs ? "日志查询结果" : presentation.displayTitle }
    func chartResult() throws -> VLogsAnalysisResult? {
        guard kind != .count else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        if let request {
            return try VLogsAnalysisResult(batches: batches.map { .init(query: $0.query, current: $0.current, previous: $0.previous) },
                request: request, window: request.queryWindow(now: updated), duration: duration, routeTitle: routeTitle, calendar: calendar)
        }
        guard !timelineRows.isEmpty else { return nil }
        return try VLogsAnalysisResult(current: timelineRows, request: .init(logsQL: query.expression),
            window: query.fixedWindow, duration: duration, routeTitle: routeTitle, calendar: calendar)
    }
    func modelPayload() throws -> String {
        var value: [String: Any] = ["result_id": id.uuidString, "kind": kind.rawValue,
            "loaded_rows": kind == .count ? 1 : kind == .logs ? rows.count : batches.reduce(0) { $0 + $1.current.count + $1.previous.count },
            "raw_logs_shared": false]
        if let window = query.fixedWindow {
            value["start"] = VLogsFormat.timestamp(window.start); value["end"] = VLogsFormat.timestamp(window.end)
        }
        if let total { value["total_matches"] = total }
        if kind == .logs {
            value["notice"] = "日志原文仅在本机卡片展示，模型未读取原文，不能据此分析或引用具体日志内容。"
            value["distribution"] = timelineRows.compactMap { row -> [String: String]? in
                guard let time = row["_time"], VLogsFormat.date(time) != nil,
                      let raw = row["hits"], let count = Int64(raw), count >= 0 else { return nil }
                return ["_time": time, "hits": String(count)]
            }
        } else if kind == .analysis {
            value["comparison"] = request?.comparison.rawValue
            let labels = Dictionary(uniqueKeysWithValues: modelCategoryLabels.map { (Self.categoryKey($0.field, $0.value), $0.id) })
            value["batches"] = batches.map { batch -> [String: Any] in
                guard VLogsAgentPrivacy.isNumericAggregation(batch.query.logsQL) else {
                    return ["name": batch.query.name, "shared": false, "notice": "此查询未确认是数值聚合，返回内容仅本机展示。"]
                }
                return ["name": batch.query.name, "shared": true,
                    "current": modelRows(batch.current, measure: modelMeasure(batch), labels: labels),
                    "previous": modelRows(batch.previous, measure: modelMeasure(batch), labels: labels)]
            }
            value["notice"] = "仅提供数值聚合；文本分组以 group_N 编号替代，真实值及对应关系仅本机展示。"
        }
        let text = try VLogsAgentTools.json(value)
        guard text.utf8.count <= 256_000 else { throw VLogsFailure(message: "本次结果过大，请减少条数、聚合维度或缩小时间范围。") }
        return text
    }
    var modelCategoryLabels: [(id: String, field: String, value: String)] {
        var seen = Set<String>(), labels: [(id: String, field: String, value: String)] = []
        for batch in batches where VLogsAgentPrivacy.isNumericAggregation(batch.query.logsQL) {
            let measure = modelMeasure(batch)
            for row in batch.current + batch.previous {
                for key in row.keys.sorted() {
                    guard key != measure, let raw = row[key], !sharesModelNumberOrTime(key: key, raw: raw, measure: measure) else { continue }
                    let identity = Self.categoryKey(key, raw)
                    if seen.insert(identity).inserted { labels.append(("group_\(labels.count + 1)", key, raw)) }
                }
            }
        }
        return labels
    }
    static func categoryKey(_ field: String, _ value: String) -> String { VLogsQuery.quote(field) + ":" + VLogsQuery.quote(value) }
    private func modelRows(_ rows: [[String: String]], measure: String?, labels: [String: String]) -> [[String: String]] {
        return rows.map { row in
            row.reduce(into: [String: String]()) { result, item in
                let (key, raw) = item
                if sharesModelNumberOrTime(key: key, raw: raw, measure: measure) { result[key] = raw }
                else if key != measure { result[key] = labels[Self.categoryKey(key, raw)] }
            }
        }
    }
    private func sharesModelNumberOrTime(key: String, raw: String, measure: String?) -> Bool {
        if key == "_time", VLogsFormat.date(raw) != nil { return true }
        if key == presentation.x || presentation.groups.contains(key) { return false }
        return key == measure && Double(raw)?.isFinite == true
    }
    private func modelMeasure(_ batch: Batch) -> String? {
        let rows = batch.current + batch.previous
        let fields = Set(rows.flatMap { $0.keys }).sorted().filter { field in
            guard field != presentation.x, !presentation.groups.contains(field) else { return false }
            let values = rows.compactMap { $0[field] }.filter { !$0.isEmpty }
            return !values.isEmpty && values.allSatisfy { Double($0)?.isFinite == true }
        }
        if let field = presentation.metrics?[batch.query.id], fields.contains(field) { return field }
        if let field = presentation.y, fields.contains(field) { return field }
        return fields.first { $0.hasPrefix("count(") || $0.hasPrefix("sum(") } ?? fields.first
    }
}

struct VLogsAgentConversation: Codable {
    struct Message: Identifiable, Codable, AssistantReplyMessage {
        var id = UUID()
        let text: String
        let isUser: Bool
        var html: AssistantHTML?
        var context: VLogsAgentContext?
        var result: VLogsAgentResult?
        init(id: UUID = UUID(), text: String, isUser: Bool, html: AssistantHTML? = nil,
             context: VLogsAgentContext? = nil, result: VLogsAgentResult? = nil) {
            self.id = id; self.text = text; self.isUser = isUser; self.html = html; self.context = context; self.result = result
        }
        init(replyID: UUID, text: String, html: AssistantHTML?) { self.init(id: replyID, text: text, isUser: false, html: html) }
    }
    let messages: [Message]
    let history: Data
    let context: VLogsAgentContext
    let modelKey: String?
}

typealias VLogsAgentToolCall = AssistantToolCall<VLogsAgentToolPresentation>
typealias VLogsAgentStream = AssistantStream<VLogsAgentConversation.Message>
typealias VLogsAgentFiles = AssistantConversationFiles<VLogsAgentConversation, VLogsAgentToolCall>

enum VLogsAgentToolPresentation: AssistantToolPresentation {
    static func title(_ name: String) -> String {
        switch name {
        case "load_skills": "加载技能"
        case "read_tool_history": "回读会话工具结果"
        case "count_logs": "统计请求数量"
        case "query_logs": "检索日志"
        case "analyze_logs": "统计与对比分析"
        case "inspect_fields": "读取字段与取值"
        case "read_log_context": "读取同流上下文"
        default: "日志查询工具"
        }
    }
    static func icon(_ name: String) -> String { name == "analyze_logs" ? "chart.xyaxis.line" : "doc.text.magnifyingglass" }
    static func summary(_ record: VLogsAgentToolCall) -> String {
        if let names = record.payload["loaded"] as? [String] { return names.joined(separator: "、") }
        if let total = record.payload["total_matches"] as? NSNumber { return total.stringValue + " 条匹配" }
        return record.inputs.map(\.value).prefix(2).joined(separator: " · ")
    }
    static func outputs(_ record: VLogsAgentToolCall) -> [AssistantToolField] {
        var fields: [AssistantToolField] = []
        if let total = record.payload["total_matches"] { fields.append(.init(label: "完整匹配总数", value: String(describing: total))) }
        if let count = record.payload["loaded_rows"] { fields.append(.init(label: "本次返回行数", value: String(describing: count))) }
        if let notice = record.payload["notice"] as? String { fields.append(.init(label: "结果说明", value: notice)) }
        return fields.isEmpty ? [.init(label: "执行结果", value: "已返回，详见原始结果。")]: fields
    }
}
