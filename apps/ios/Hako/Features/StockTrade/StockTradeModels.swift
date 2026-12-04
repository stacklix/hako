import Foundation

enum StockTradeEntryState: Equatable {
    case connection, loading, login, content

    static func resolve(configured: Bool, hasSession: Bool, hasSnapshot: Bool,
                        initialActivationPending: Bool, busy: Bool, hasError: Bool,
                        explicitlyLoggedOut: Bool) -> Self {
        guard configured else { return .connection }
        if !hasSnapshot && !hasError && !explicitlyLoggedOut && (initialActivationPending || busy) {
            return .loading
        }
        return hasSession ? .content : .login
    }
}

enum StockTradeResultsState: Equatable {
    case loaded, loading, missing, unavailable

    static func resolve(hasSnapshot: Bool, busy: Bool, missingSnapshot: Bool, hasError: Bool) -> Self {
        if hasSnapshot { return .loaded }
        if busy { return .loading }
        if missingSnapshot { return .missing }
        if hasError { return .unavailable }
        // Not loaded (including an interrupted first read) is not a confirmed empty result.
        return .loading
    }
}

// Original rule payloads are intentionally retained: the Python backend owns
// scoring, risk gates and their snake_case fields, not the phone.
enum StockTradeValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), array([Self]), object([String: Self]), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self), v.isFinite { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([Self].self) { self = .array(v) }
        else { self = .object(try c.decode([String: Self].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    var text: String {
        switch self {
        case .string(let s): s
        case .number(let n): n.formatted(.number.precision(.fractionLength(0...3)))
        case .bool(let b): b ? "是" : "否"
        case .array(let a): a.map(\.text).joined(separator: " · ")
        case .object(let o): o.keys.sorted().map { "\($0)：\(o[$0]!.text)" }.joined(separator: "；")
        case .null: "—"
        }
    }
    var number: Double? { if case .number(let v) = self { return v }; return nil }
    var object: [String: Self] { if case .object(let v) = self { return v }; return [:] }
}

struct StockTradeRecord: Codable, Equatable, Identifiable, Sendable {
    let fields: [String: StockTradeValue]
    init(fields: [String: StockTradeValue]) { self.fields = fields }
    init(from decoder: Decoder) throws { fields = try decoder.singleValueContainer().decode([String: StockTradeValue].self) }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(fields) }
    subscript(_ field: String) -> StockTradeValue { fields[field] ?? .null }
    func string(_ field: String) -> String { if case .string(let v) = self[field] { return v }; return "" }
    var symbol: String { string("symbol") }
    var name: String { string("name").isEmpty ? symbol : string("name") }
    var id: String { string("alertId").isEmpty ? (string("monitorId").isEmpty ? symbol : string("monitorId")) : string("alertId") }
    var rank: Double? { self["rank_score"].number }
    var reason: String {
        let text = string("rank_reason")
        return text.isEmpty ? string("comment") : text
    }
    var emailStatus: String { Self.emailLabel(self["channels"].object["email"]?.object["status"]?.text) }
    static func emailLabel(_ value: String?) -> String {
        switch value {
        case "sent": "邮件已发送"
        case "pending": "邮件等待发送"
        case "failed": "邮件失败 · 等待后台重试"
        case nil, "—": "邮件状态未提供"
        default: "邮件：" + (value ?? "—")
        }
    }
    var monitorLabel: String {
        switch string("status") {
        case "watch": "规则观察"
        case "open": "模拟持有"
        case "closed": "模拟结束"
        default: "规则状态未提供"
        }
    }
}

struct StockTradePage<Item: Decodable & Sendable>: Decodable, Sendable {
    let snapshotId, revision, publishedAt: String
    let dataAsOf: String?
    let stale: Bool
    let items: [Item]
    let nextCursor: String?
    let total: Int
    let mode: String?
}

struct StockTradeDetail: Decodable, Sendable {
    let snapshotId, revision, publishedAt: String
    let dataAsOf: String?
    let stale: Bool
    let item: StockTradeRecord
}

struct StockTradeRun: Decodable, Sendable {
    let snapshotId, revision, publishedAt, dataAsOf, runId, status: String
    let stale: Bool
    let candidateCount, reviewCount, recommendationCount: Int
    let thresholds: [String: StockTradeValue]
}

struct StockTradeMeta: Decodable, Sendable {
    struct Auth: Decodable, Equatable, Sendable {
        let configured: Bool
        let issuer, clientId, applicationOrigin: String
        let refreshSupported, deviceBoundRefresh: Bool
        let sessionAuthority: String
    }
    let apiVersion, timezone: String
    let auth: Auth
    let features: [String: StockTradeValue]

    func validated(issuer: String) throws -> Self {
        guard auth.configured else { throw StockTradeFailure.api(status: 503, code: "auth_not_configured", requestID: "", retryable: false) }
        guard apiVersion == "1", timezone == "Asia/Shanghai", auth.refreshSupported,
              auth.deviceBoundRefresh, auth.sessionAuthority == "cerno",
              !auth.clientId.isEmpty, auth.clientId.utf8.count <= 256,
              !auth.clientId.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              StockTradeConnection.httpsOrigin(auth.applicationOrigin) != nil,
              let expectedIssuer = StockTradeConnection.httpsOrigin(issuer),
              StockTradeConnection.httpsOrigin(auth.issuer) == expectedIssuer else { throw StockTradeFailure.authorizationMismatch }
        return self
    }
}

struct StockTradeBar: Decodable, Equatable, Identifiable, Sendable {
    let date: String
    let open, high, low, close, volume: Double
    let amount: Double?
    let isComplete: Bool
    let firstTradeDate, lastTradeDate: String?
    let lines: [String: Double?]
    var id: String { date }
    var valid: Bool {
        [open, high, low, close, volume].allSatisfy(\.isFinite)
            && low > 0 && low <= min(open, close) && high >= max(open, close) && volume >= 0
            && lines.values.compactMap { $0 }.allSatisfy(\.isFinite)
    }
}

struct StockTradeBars: Decodable, Sendable {
    let snapshotId, revision, publishedAt, dataAsOf, symbol, period, adjustment, adjustmentBasis: String
    let stale, adjustmentVerified, isComplete: Bool
    let weeklyAnchor: String?
    let units: [String: StockTradeValue]
    let coverageStart, coverageEnd, order: String
    let items: [StockTradeBar]
    let nextCursor: String?
    let total: Int
    func validated(symbol expected: String, period expectedPeriod: String, snapshot: String) throws -> Self {
        guard symbol == expected, period == expectedPeriod, snapshotId == snapshot,
              order == "date_desc", adjustment == "qfq", adjustmentBasis == "source_cache",
              units["price"]?.text == "CNY", units["volume"]?.text == "hand",
              units["sharesPerHand"]?.number == 100, units["amount"]?.text == "CNY_thousand",
              expectedPeriod != "1w" || weeklyAnchor == "W-FRI",
              items.allSatisfy(\.valid),
              items.allSatisfy({ Set($0.lines.keys) == Set(expectedPeriod == "1d" ? ["short", "long"] : ["ma5", "ma10", "ma20", "ma60"]) }),
              Set(items.map(\.date)).count == items.count,
              zip(items, items.dropFirst()).allSatisfy({ $0.date > $1.date }) else {
            throw StockTradeFailure.invalidResponse
        }
        return self
    }
}

enum StockTradePool: String, CaseIterable, Identifiable {
    case recommendations, candidates, near_miss, strong_watchlist, aggressive_watchlist, above_threshold, excluded_details
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recommendations: "正式推荐"
        case .candidates: "全部候选"
        case .near_miss: "近门槛观察"
        case .strong_watchlist: "强势观察"
        case .aggressive_watchlist: "进取观察"
        case .above_threshold: "达到分数门槛"
        case .excluded_details: "排除明细"
        }
    }
    var explanation: String {
        switch self {
        case .recommendations:
            "通过本轮评分、排序、市场与风险门槛后，按后台排名和推荐名额选出的股票。没有符合条件的股票时可以为空，不会为凑名额而放宽条件。"
        case .candidates:
            "本轮初选命中的全部候选股票。进入候选只代表符合初选条件，不代表已通过复评或正式推荐门槛。"
        case .near_miss:
            "已通过复评、达到近门槛观察的评分与排序要求，但未进入正式推荐的股票。仍可能受到市场或风险条件限制，需结合排除原因查看。"
        case .strong_watchlist:
            "未进入正式推荐，但满足强势观察池评分、排序、市场与风险要求的股票，用于继续观察后续表现。进入此范围不等于正式推荐。"
        case .aggressive_watchlist:
            "不在正式推荐和强势观察池中，按进取观察规则保留的股票，包括接近推荐门槛或符合特定形态观察条件的情况。需继续核对风险和确认条件。"
        case .above_threshold:
            "满足正式推荐入池条件的全部股票，尚未按推荐名额截取，因此可能比正式推荐更多。虽然名称是「达到分数门槛」，实际也包含排序、市场与风险等要求。"
        case .excluded_details:
            "已完成复评但未进入本轮正式推荐的股票，附有未达标或排除原因。可能是分数、市场、风险条件不满足，也可能只是未排进推荐名额，并非全部存在硬性风险。"
        }
    }
}

struct StockTradeUser: Codable, Equatable, Sendable { let id, issuer, subject, username: String }
struct StockTradeSession: Codable, Sendable {
    let accessToken, tokenType, expiresAt: String
    let deviceId, deviceToken: String
    let user: StockTradeUser
    var renewable: Bool {
        deviceId.utf8.count == 32 && deviceId.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && (32...128).contains(deviceToken.utf8.count)
            && deviceToken.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
    var valid: Bool { renewable && tokenType == "Bearer" && !accessToken.isEmpty && accessToken.utf8.count <= 4096 && accessToken.utf8.allSatisfy { (33...126).contains($0) } && StockTradeTime.date(expiresAt).map { $0 > .now } == true }
}
struct StockTradeLoginStart: Decodable, Sendable {
    let loginId, requestId, issuer, clientId, application, applicationOrigin, nonce, expiresAt, codeChallenge, codeChallengeMethod: String
}

struct StockTradeConnection: Codable, Hashable, Sendable {
    var publicEnabled = false
    var routeAuthenticationEnabled: Bool?
    var routeIdentity: HakoRouteIdentity {
        .init(application: .init(id: "cerno", name: "Cerno"), service: .init(id: "api", name: "Cerno API"))
    }
    func routeDefinitions() throws -> [HakoRouteApplication] {
        [try routeIdentity.definition(iconAsset: "StockTradeIcon")]
    }
    var localAddress: String?
    var allowHTTP: Bool?
    var usesPublicConnection: Bool { publicEnabled }
    var identityBase: String { "cerno\n" + (localAddress ?? "") }
    func normalized() throws -> Self {
        var result = self
        let localText = (localAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if localText.isEmpty { result.localAddress = nil }
        else {
            guard let value = Self.baseURL(localText, allowHTTP: allowHTTP == true) else { throw StockTradeFailure.configuration }
            result.localAddress = value
        }
        guard usesPublicConnection || result.localAddress != nil else { throw StockTradeFailure.configuration }
        return result
    }
    func route(isLocal: Bool) throws -> StockTradeRoute {
        let value = try normalized()
        if isLocal {
            guard let address = value.localAddress else { throw StockTradeFailure.localAddressRequired }
            return StockTradeRoute(address: address, local: true)
        }
        guard value.usesPublicConnection else { throw StockTradeFailure.publicConnectionDisabled }
        let selected = try HakoRouteTokens.publicConnection()
        guard let address = Self.httpsBaseURL(selected.address) else { throw StockTradeFailure.configuration }
        return StockTradeRoute(address: address, local: false, title: selected.name)
    }
    static func httpsBaseURL(_ text: String) -> String? {
        baseURL(text, allowHTTP: false)
    }
    static func baseURL(_ text: String, allowHTTP: Bool) -> String? {
        guard !text.contains(where: { $0.isWhitespace || $0.isNewline }), !text.contains("\\"),
              var parts = URLComponents(string: text), parts.query == nil, parts.fragment == nil else { return nil }
        var path = parts.percentEncodedPath
        guard !path.contains("//") else { return nil }
        if path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = ""
        let root: String
        if parts.scheme?.lowercased() == "http", allowHTTP,
           let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil,
           parts.port.map({ (1...65535).contains($0) }) ?? true {
            let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            root = "http://" + address + (parts.port == nil || parts.port == 80 ? "" : ":\(parts.port!)")
        } else {
            guard let value = parts.string.flatMap(Self.httpsOrigin) else { return nil }
            root = value
        }
        if path.isEmpty { return root }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var segments: [String] = []
        for segment in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            guard let decoded = String(segment).removingPercentEncoding, !decoded.isEmpty,
                  decoded != ".", decoded != "..",
                  !decoded.contains(where: { "/\\%?#".contains($0) || $0.isWhitespace || $0.isNewline }),
                  !decoded.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let encoded = decoded.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            segments.append(encoded)
        }
        return root + "/" + segments.joined(separator: "/")
    }
    static func httpsOrigin(_ text: String) -> String? {
        guard let p = URLComponents(string: text), p.scheme?.lowercased() == "https",
              let host = p.host?.lowercased(), !host.isEmpty, p.user == nil, p.password == nil,
              p.path.isEmpty || p.path == "/", p.query == nil, p.fragment == nil,
              p.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "https://" + address + (p.port == nil || p.port == 443 ? "" : ":\(p.port!)")
    }
}

struct StockTradeRoute: Hashable, Sendable {
    let address: String
    let local: Bool
    var title = "内网直连"
    // A display-name edit does not change the backend or invalidate an in-flight operation.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.address == rhs.address && lhs.local == rhs.local }
    func hash(into hasher: inout Hasher) { hasher.combine(address); hasher.combine(local) }
}

enum StockTradeTime {
    static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
    static func display(_ text: String) -> String {
        guard let date = date(text) else { return text.isEmpty ? "未提供" : text }
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}

enum StockTradeFailure: Error, LocalizedError {
    case configuration, invalidResponse, sessionRequired, changedContext, requestInterrupted
    case localAddressRequired, publicConnectionDisabled, authorizationMismatch
    case api(status: Int, code: String, requestID: String, retryable: Bool)
    var errorDescription: String? {
        switch self {
        case .configuration: "请在主应用选择有效的公网 HTTPS 地址，或填写内网地址；内网 HTTP 需开启不加密连接。地址不要包含账号、查询参数、片段或路径跳转。"
        case .localAddressRequired: "当前处于可信内网，请先配置 Cerno 内网地址；不会改用公网。"
        case .publicConnectionDisabled: "当前不在可信内网，公网连接未启用；请开启公网连接或连接可信内网。"
        case .authorizationMismatch: "后台授权配置与当前 Hako 服务器或已连接的 Cerno 应用不一致，已停止使用会话凭据。"
        case .invalidResponse: "Cerno 响应与接口契约不符，已停止使用这份数据。"
        case .sessionRequired: "Cerno 会话已失效，请重新使用 Hako 登录。"
        case .changedContext: "账号或连接已切换，请重新进入。"
        case .requestInterrupted: "请求意外中断，请刷新状态后重试。"
        case .api(let status, let code, let id, _):
            switch code {
            case "login_finished": "登录兑换已结束或结果不确定，请重新登录。"
            case "login_expired", "hako_request_unavailable": "登录请求已过期，请重新登录。"
            case "hako_binding_mismatch", "hako_invalid_response": "应用登记与登录响应不一致，请检查后台配置。"
            case "hako_unavailable": "暂时无法核验 Hako 授权，请稍后重试。"
            case "auth_not_configured": "Cerno 后台尚未配置 Hako 登录。"
            case "snapshot_unavailable": "Cerno 尚未发布完整选股快照，可从工作台启动完整选股并发布。"
            case "workflow_disabled": "Cerno 数据执行端尚未启用手动任务，请检查后台配置。"
            case "workflow_starting": "后台执行服务正在启动，请稍后重试同一请求。"
            case "workflow_active": "已有任务执行中。请查看任务记录；重复请求不会创建新任务。"
            case "strategy_conflict": "策略配置已被更新，请重新读取后操作。"
            case "strategy_invalid": "策略参数不正确，请检查数值范围和周期顺序。"
            case "strategy_unavailable": "后台策略配置暂不可用，请稍后重试。"
            case "task_not_found": "此任务不存在，请刷新任务记录。"
            case "monitor_unavailable": "Cerno 尚未发布规则监控快照，请先在后台发布监控数据，再刷新。"
            case "snapshot_expired": "此快照已不可用，请刷新首屏。"
            case "stock_not_found": "此快照没有该股票的行情。"
            case "review_not_found": "此运行没有该股票的复评。"
            case "rate_limited", "login_capacity": "请求过于频繁，请稍后重试。"
            default: "Cerno 请求失败（\(status) · \(code)），关联号：\(id)。"
            }
        }
    }
    var invalidatesSession: Bool {
        if case .api(let status, _, _, _) = self { return status == 401 }
        return false
    }
}

enum StockTradeChartData {
    static func movingAverage(_ bars: [StockTradeBar], count: Int) -> [Double?] {
        guard count > 0 else { return Array(repeating: nil, count: bars.count) }
        var sum = 0.0
        return bars.indices.map { index in
            sum += bars[index].close
            if index >= count { sum -= bars[index - count].close }
            return index + 1 >= count ? sum / Double(count) : nil
        }
    }
    static func range(_ bars: [StockTradeBar]) -> ClosedRange<Double> {
        let low = bars.map(\.low).min() ?? 0, high = bars.map(\.high).max() ?? 1
        let padding = max((high - low) * 0.08, max(abs(high) * 0.002, 0.01))
        return (low - padding)...(high + padding)
    }
}


struct StockTradeNotificationPreferences: Codable, Equatable {
    var email = true
    var daily = true
    var rule = true
    var risk = true
    var health = false
    var tradingDays = true
    var quiet = true
    var quietStart = 22 * 60
    var quietEnd = 8 * 60
    var duplicateMinutes = 30
    var valid: Bool {
        (0..<1440).contains(quietStart) && (0..<1440).contains(quietEnd)
            && (!quiet || quietStart != quietEnd) && [15, 30, 60].contains(duplicateMinutes)
    }
}
