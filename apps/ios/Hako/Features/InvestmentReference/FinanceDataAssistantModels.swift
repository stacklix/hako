import Foundation

struct FinanceDataConversation: Codable {
    struct Message: Identifiable, Codable, AssistantReplyMessage {
        var id = UUID()
        let text: String
        let isUser: Bool
        var html: AssistantHTML?
        init(id: UUID = UUID(), text: String, isUser: Bool, html: AssistantHTML? = nil) {
            self.id = id; self.text = text; self.isUser = isUser; self.html = html
        }
        init(replyID: UUID, text: String, html: AssistantHTML?) { self.init(id: replyID, text: text, isUser: false, html: html) }
    }
    let messages: [Message]
    let history: Data
    let modelKey: String?
    var memory: AssistantQueryMemory?
}

typealias FinanceDataStream = AssistantStream<FinanceDataConversation.Message>
typealias FinanceDataToolCall = AssistantToolCall<FinanceDataToolPresentation>
typealias FinanceDataFiles = AssistantConversationFiles<FinanceDataConversation, FinanceDataToolCall>

enum FinanceDataToolPresentation: AssistantToolPresentation {
    static func title(_ name: String) -> String {
        switch name {
        case "load_skills": "加载技能"
        case "read_tool_history": "回读会话工具结果"
        case "list_data_sources": "查看可用数据"
        case "read_cached_data": "查询本机金融数据"
        case "query_reference_api": "查询参考数据 API"
        case "query_market_prices": "查询行情"
        case "analyze_query_result": "计算查询结果"
        default: "数据查询"
        }
    }
    static func icon(_ name: String) -> String { name == "analyze_query_result" ? "function" : "doc.text.magnifyingglass" }
    static func summary(_ record: FinanceDataToolCall) -> String {
        if let names = record.payload["loaded"] as? [String] { return names.joined(separator: "、") }
        if let source = record.payload["source"] as? String, let count = record.payload["returned_rows"] as? Int { return source + " · \(count) 条" }
        return record.inputs.map(\.value).joined(separator: " · ")
    }
    static func outputs(_ record: FinanceDataToolCall) -> [AssistantToolField] {
        var fields: [AssistantToolField] = []
        for (key, label) in [("source", "数据来源"), ("fetched_at", "获取时间"), ("returned_rows", "返回行数"), ("notice", "数据范围")] {
            if let value = record.payload[key] { fields.append(.init(label: label, value: String(describing: value))) }
        }
        return fields.isEmpty ? [.init(label: "执行结果", value: "详见返回数据")]: fields
    }
}

