import Foundation

struct FinanceMonitorInstrument: Codable, Equatable, Sendable {
    var id = ""
    var market: String
    var symbol: String
    var exchange: String
    var name: String
    var currency: String
    var assetType: String

    init(_ watch: ReferenceWatch) {
        market = watch.marketGroup == "A" ? "CN_A" : watch.marketGroup
        symbol = watch.symbol.uppercased(); exchange = watch.exchange.uppercased()
        if market == "CN_A" { exchange = String(symbol.split(separator: ".").last ?? "") }
        if market == "HK" { exchange = "HK" }
        name = watch.name; currency = watch.currency; assetType = watch.isETF ? "etf" : "stock"
    }
    func matches(_ watch: ReferenceWatch) -> Bool {
        let other = Self(watch)
        return market == other.market && symbol == other.symbol && exchange == other.exchange
    }
}
enum FinanceMonitorKind: String, CaseIterable, Identifiable, Sendable {
    case price, change
    var id: Self { self }
    var title: String { self == .price ? "价格" : "当日涨跌幅" }
}
struct FinanceMonitorRule: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var instrument: FinanceMonitorInstrument
    var condition = "lt"
    var price = ""
    var importance = "normal"
    var frequency = "daily"
    var enabled = true
    var note = ""
    var revision: Int64 = 0
    var effectiveFrom = ""
    var completedAt: Int64 = 0
    var kind: FinanceMonitorKind {
        get { ["rise", "fall"].contains(condition) ? .change : .price }
        set { condition = newValue == .change ? "fall" : "lt" }
    }
    var conditionText: String {
        switch condition { case "lt": "小于"; case "gt": "大于"; case "rise": "涨幅超过"; default: "跌幅超过" }
    }
    var importanceText: String { importance == "critical" ? "极其重要" : "普通" }
    var frequencyText: String { frequency == "once" ? "仅提醒一次" : "每个交易日一次" }
    var summary: String { (kind == .price ? "价格" : "当日") + conditionText + " " + price + (kind == .change ? "%" : " " + instrument.currency) }
    var validPrice: Bool {
        guard price.range(of: #"^(0|[1-9][0-9]{0,8})(\.[0-9]{1,6})?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")), value > 0,
              ["lt", "gt", "rise", "fall"].contains(condition), condition != "fall" || value < 100 else { return false }
        return true
    }
}
struct FinanceMonitorCheck: Decodable, Identifiable, Sendable {
    let id: String
    let instrument: FinanceMonitorInstrument
    let tradeDate: String
    let scheduledAt: Int64
    let claimedAt: Int64
    let finishedAt: Int64
    let status: String
    let expiresAt: Int64
    let price: String
    let previousClose: String
    let changePercent: String
    let quoteKind: String
    let source: String
    let sourceTime: String
    let error: String
    let rules: [FinanceMonitorRule]
    let attempt: Int
    var statusText: String {
        switch status { case "completed": "已检查"; case "claimed": "检查中"; case "pending": "等待青龙重试"; case "uncertain": "结果未确认"; case "no_data": "暂无当日有效数据"; default: "检查失败" }
    }
    var retryable: Bool { ["failed", "no_data", "uncertain"].contains(status) && expiresAt > Int64(Date().timeIntervalSince1970 * 1000) }
}
struct FinanceMonitorHit: Decodable, Identifiable, Sendable {
    let rule: FinanceMonitorRule
    let covered: [FinanceMonitorRule]
    var id: String { rule.id }
}
struct FinanceMonitorDelivery: Decodable, Identifiable, Sendable {
    let id: String
    let eventId: String
    let channel: String
    let status: String
    let attempt: Int
    let updatedAt: Int64
    let error: String
    var title: String { channel == "bark" ? "Bark Critical Alert" : "Hako 通知" }
    var statusText: String {
        switch status {
        case "accepted": "已受理"
        case "queued": "等待发送"
        case "processing", "sending": "发送中"
        case "failed": "发送失败"
        case "unknown": "结果未确认"
        case "expired": "已过期"
        default: "等待更新"
        }
    }
    var retryable: Bool { channel == "bark" && ["failed", "unknown"].contains(status) }
}
struct FinanceMonitorEvent: Decodable, Identifiable, Sendable {
    let id: String
    let checkId: String
    let instrument: FinanceMonitorInstrument
    let tradeDate: String
    let price: String
    let previousClose: String
    let changePercent: String
    let quoteKind: String
    let sourceTime: String
    let importance: String
    let title: String
    let body: String
    let createdAt: Int64
    var readAt: Int64
    let hits: [FinanceMonitorHit]
    let deliveries: [FinanceMonitorDelivery]
}
struct FinanceMonitorWorker: Decodable, Identifiable, Sendable {
    let id: String
    let lastSeen: Int64
    let version: String
}
struct FinanceMonitorSnapshot: Decodable, Sendable {
    let protocolVersion: Int
    var rules: [FinanceMonitorRule]
    let checks: [FinanceMonitorCheck]
    var notifications: [FinanceMonitorEvent]
    var nextCursor: String
    var unreadCount: Int
    let workers: [FinanceMonitorWorker]
    let applications: [FinanceMonitorApplication]
    let calendarRequests: [FinanceMonitorCalendarRequest]
    let apnsConfigured: Bool
    let deviceRegistered: Bool
    let serverTime: Int64
}
struct FinanceMonitorCalendarRequest: Decodable, Identifiable, Sendable {
    let market: String
    let year: Int
    var id: String { market + String(year) }
    var title: String { (market == "CN_A" ? "A 股" : market == "US" ? "美股" : "港股") + " · " + String(year) }
}
struct FinanceMonitorApplication: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let enabled: Bool
    let financeMonitorEnabled: Bool
}
enum FinanceMonitorFormatting {
    static func quoteTime(_ value: String, market: String) -> String {
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: value) else { return "—" }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: market == "US" ? "America/New_York" : market == "HK" ? "Asia/Hong_Kong" : "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date) + (market == "US" ? " · 美东时间" : market == "HK" ? " · 香港时间" : " · 北京时间")
    }
    static func time(_ milliseconds: Int64) -> String {
        guard milliseconds > 0 else { return "尚未执行" }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(date: .numeric, time: .shortened)
    }
    static func error(_ code: String) -> String {
        switch code {
        case "provider_permission": "行情接口权限不足"
        case "provider_unavailable": "行情服务暂时不可用"
        case "date_unconfirmed": "无法确认行情属于当日，已跳过通知"
        case "no_data": "数据源未返回有效数据"
        case "invalid_price": "行情价格无效，已跳过通知"
        case "previous_close_missing": "缺少有效昨收，仅检查价格规则"
        case "stale_quote": "行情时间过旧，已跳过通知"
        case "slot_expired": "本轮检查已过期，等待下一轮"
        case "credentials_missing": "青龙缺少行情凭据或接口地址"
        case "bark_rejected": "Bark 未受理本次请求"
        case "bark_unavailable": "Bark 服务暂时不可用"
        case "receipt_unconfirmed": "推送结果未确认，请先核对设备后再手动重试"
        default: code.isEmpty ? "" : code
        }
    }
}
