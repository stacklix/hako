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
    enum Kind: String, Codable, Sendable { case logs, analysis }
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
    var title: String { kind == .logs ? "日志查询结果" : presentation.displayTitle }
    func chartResult() throws -> VLogsAnalysisResult? {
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
            "logsQL": query.expression, "loaded_rows": kind == .logs ? rows.count : batches.reduce(0) { $0 + $1.current.count + $1.previous.count }, "route": routeTitle]
        if let window = query.fixedWindow {
            value["start"] = VLogsFormat.timestamp(window.start); value["end"] = VLogsFormat.timestamp(window.end)
        }
        if let total { value["total_matches"] = total }
        if let notice { value["notice"] = notice }
        if kind == .logs {
            value["records"] = rows.enumerated().map { index, row in
                ["record_index": index, "fields": row.mapValues { String($0.prefix(2_000)) },
                 "truncated_fields": row.filter { $0.value.count > 2_000 }.map(\.key).sorted()] as [String: Any]
            }
            value["distribution"] = timelineRows
        } else {
            value["comparison"] = request?.comparison.rawValue
            value["batches"] = batches.map { ["name": $0.query.name, "logsQL": $0.query.logsQL,
                "current": $0.current, "previous": $0.previous] as [String: Any] }
        }
        let text = try VLogsAgentTools.json(value)
        guard text.utf8.count <= 256_000 else { throw VLogsFailure(message: "本次结果过大，请减少条数、聚合维度或缩小时间范围。") }
        return text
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
        case "query_logs": "检索日志"
        case "analyze_logs": "统计与对比分析"
        case "inspect_fields": "读取字段与取值"
        case "read_log_context": "读取同流上下文"
        default: "日志查询工具"
        }
    }
    static func icon(_ name: String) -> String { name == "analyze_logs" ? "chart.xyaxis.line" : "doc.text.magnifyingglass" }
    static func summary(_ record: VLogsAgentToolCall) -> String {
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
