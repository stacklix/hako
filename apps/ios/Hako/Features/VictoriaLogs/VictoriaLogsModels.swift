import Foundation

struct VLogsFailure: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

struct VLogsHeader: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name = ""
    var value = ""
}

struct VLogsEndpoint: Codable, Equatable, Sendable {
    var address = ""
    var headers: [VLogsHeader] = []
    var headersEnabled = true
    var routeAuthenticationEnabled: Bool?
    var configured: Bool { !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    static let reservedHeaders: Set<String> = ["authorization", "host", "content-length", "content-type", "accept", "connection", "transfer-encoding", "cookie"]
    func normalized(allowHTTP: Bool, validateAddress: Bool = true) throws -> Self {
        var result = self
        if validateAddress {
        guard var url = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw VLogsFailure(message: "请填写完整的 VictoriaLogs HTTP(S) 根地址，不含账号、查询参数或接口路径。")
        }
        guard scheme != "http" || allowHTTP else { throw VLogsFailure(message: "使用 HTTP 前请允许不加密连接。") }
        url.scheme = scheme
        while url.path.hasSuffix("/") { url.path.removeLast() }
        guard let normalized = url.url else { throw VLogsFailure(message: "连接地址无效。") }
        result.address = normalized.absoluteString
        }
        if headersEnabled {
            let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
            var names = Set<String>()
            result.headers = try headers.map { header in
                var h = header; h.name = h.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !h.name.isEmpty, h.name.unicodeScalars.allSatisfy(allowed.contains),
                      !Self.reservedHeaders.contains(h.name.lowercased()), names.insert(h.name.lowercased()).inserted,
                      !h.value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                    throw VLogsFailure(message: "请求头名称无效、重复或保留；值不能包含控制字符。")
                }
                return h
            }
        }
        return result
    }
}

struct VLogsConnection: Codable, Equatable, Sendable {
    var routeIdentity: HakoRouteIdentity {
        HakoRouteIdentity(application: .init(id: "victoria-logs", name: "日志"), service: .init(id: "api", name: "日志查询 API"))
    }
    func routeDefinitions() throws -> [HakoRouteApplication] { [try routeIdentity.definition(iconAsset: "VictoriaLogsIcon")] }
    var name = "日志平台"
    var publicEnabled = false
    var internet = VLogsEndpoint()
    var local = VLogsEndpoint()
    var localUsesProxy = false
    var allowHTTP = false
    var authentication = "none"
    var username = ""
    var password = ""
    var token = ""
    func normalized() throws -> Self {
        var value = self; value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw VLogsFailure(message: "请填写连接名称。") }
        guard ["none", "basic", "bearer"].contains(authentication),
              ![username, password, token].contains(where: { $0.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) }),
              !username.contains(":") else { throw VLogsFailure(message: "认证方式或凭据格式无效。") }
        if authentication == "basic", username.isEmpty { throw VLogsFailure(message: "请填写 Basic Auth 用户名。") }
        if authentication == "bearer", token.isEmpty { throw VLogsFailure(message: "请填写 Bearer Token。") }
        if publicEnabled { value.internet = try internet.normalized(allowHTTP: allowHTTP, validateAddress: internet.configured) }
        if local.configured { value.local = try local.normalized(allowHTTP: allowHTTP) }
        guard publicEnabled || local.configured else { throw VLogsFailure(message: "请启用公网连接或填写内网地址。") }
        guard !localUsesProxy || local.configured else { throw VLogsFailure(message: "使用内网代理前，请填写内网地址。") }
        return value
    }
    func forTest(local testingLocal: Bool) throws -> Self {
        var value = self
        if testingLocal {
            guard local.configured else { throw VLogsFailure(message: "请先填写内网地址。") }
            value.publicEnabled = false; value.internet = VLogsEndpoint()
            value.localUsesProxy = localUsesProxy && !publicEnabled
        } else {
            guard publicEnabled else { throw VLogsFailure(message: "请开启公网连接。") }
            value.local = VLogsEndpoint(); value.localUsesProxy = false
        }
        return try value.normalized()
    }
}

enum VLogsRange: String, Codable, CaseIterable, Identifiable, Sendable {
    case fiveMinutes = "5m", quarterHour = "15m", hour = "1h", day = "24h", threeDays = "72h", week = "7d"
    var id: String { rawValue }
    var title: String { switch self { case .fiveMinutes: "最近 5 分钟"; case .quarterHour: "最近 15 分钟"; case .hour: "最近 1 小时"; case .day: "最近 24 小时"; case .threeDays: "最近 3 天"; case .week: "最近 7 天" } }
    var seconds: TimeInterval { switch self { case .fiveMinutes: 300; case .quarterHour: 900; case .hour: 3600; case .day: 86400; case .threeDays: 259200; case .week: 604800 } }
}

struct VLogsWindow: Codable, Hashable, Sendable {
    let start: Date
    let end: Date
    init(range: VLogsRange, now: Date = .now) { start = now.addingTimeInterval(-range.seconds); end = now }
    init(start: Date, end: Date) { self.start = start; self.end = end }
    var previous: Self { Self(start: start.addingTimeInterval(-end.timeIntervalSince(start)), end: start) }
    var title: String { start.formatted(date: .abbreviated, time: .standard) + " – " + end.formatted(date: .abbreviated, time: .standard) }
}

struct VLogsQuery: Codable, Equatable, Hashable, Sendable {
    // nil means all, including sources ingested after this query was saved.
    var sources: [String]? = nil
    var service: String? = nil
    var domain: String? = nil
    var level: String? = nil
    var status: String? = nil
    var keyword = ""
    var range = VLogsRange.day
    var logsQL: String? = nil
    var fixedWindow: VLogsWindow? = nil
    var streamID: String? = nil
    var filters: VLogsFilters? = nil
    var grouping: VLogsGrouping? = nil
    var displayGrouping: VLogsGrouping { grouping ?? VLogsGrouping() }
    var usesLogsQL: Bool { logsQL != nil }
    var input: String { logsQL ?? keyword }
    var scopeLabel: String { usesLogsQL ? "LogsQL" : sourceLabel }
    static func quote(_ text: String) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(data: try! encoder.encode(text), encoding: .utf8)!
    }
    static func streamExpression(_ id: String) -> String { "_stream_id:" + quote(id) }
    var sourceLabel: String {
        guard let sources else { return "全部来源" }
        if sources.count == 1 { return sources[0].isEmpty ? "未标注来源" : sources[0] }
        return "\(sources.count) 个来源"
    }
    var sourceExpression: String {
        guard let sources else { return "*" }
        guard !sources.isEmpty else { return "(* AND NOT *)" }
        return "server:in(" + sources.sorted().map(Self.quote).joined(separator: ", ") + ")"
    }
    var expression: String {
        if let logsQL { return logsQL.trimmingCharacters(in: .whitespacesAndNewlines) }
        var terms = [sourceExpression]
        if let filters, !filters.activeKeys.isEmpty { terms.append((try? filters.expression(grouping: displayGrouping)) ?? "(* AND NOT *)") }
        if let streamID { terms.append(Self.streamExpression(streamID)) }
        if let domain { terms.append(displayGrouping.filter(kind: .domain, value: domain)) }
        if let service { terms.append(displayGrouping.filter(kind: .service, value: service)) }
        if let level { terms.append("level:=" + Self.quote(level)) }
        if let status { terms.append(VLogsStatusCode.rangeExpression(for: status) ?? "status:=" + Self.quote(status)) }
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty {
            let pattern = Self.quote("(?i)" + NSRegularExpression.escapedPattern(for: keyword))
            terms.append("(_msg:~\(pattern) OR \"request.uri\":~\(pattern) OR \"request.host\":~\(pattern))")
        }
        return terms.joined(separator: " ")
    }
    func validatedExpression() throws -> String {
        if !usesLogsQL { _ = try filters?.expression(grouping: displayGrouping) }
        let value = expression
        guard !value.isEmpty else { throw VLogsFailure(message: "请输入 LogsQL 查询语句；查询全部日志可输入 *。") }
        return value
    }
    var groupSelection: String? {
        if let domain { return VLogsGroup.Kind.domain.rawValue + ":" + VLogsDomain.host(domain) }
        return service.map { VLogsGroup.Kind.service.rawValue + ":" + $0 }
    }
    var groupTitle: String {
        let kinds = sources.map { Set($0.map { displayGrouping.kind(source: $0) }) }
            ?? Set([displayGrouping.defaultKind] + Array(displayGrouping.sources.values))
        return kinds.count == 1 ? (kinds.first == .service ? "服务" : "域名") : "服务与域名"
    }
}

struct VLogsFacet: Identifiable, Equatable, Sendable {
    let value: String
    let count: Int64
    var id: String { value }
    var label: String { value.isEmpty ? "未标注" : value }
}

enum VLogsDomain {
    static func host(_ authority: String) -> String {
        let value = authority.lowercased()
        if value.hasPrefix("[") {
            guard let end = value.firstIndex(of: "]") else { return value }
            let tail = value[value.index(after: end)...]
            if tail.isEmpty || tail.first == ":" && port(tail.dropFirst()) { return String(value[...end]) }
            return value
        }
        guard let separator = value.lastIndex(of: ":"), separator != value.startIndex,
              !value[..<separator].contains(":"), port(value[value.index(after: separator)...]) else { return value }
        return String(value[..<separator])
    }
    private static func port(_ value: Substring) -> Bool { !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) } }
    static func expression(_ authority: String) -> String {
        let value = host(authority)
        guard !value.isEmpty else { return "\"request.host\":=\"\"" }
        let suffix = !value.contains(":") || value.hasPrefix("[") && value.hasSuffix("]") ? "(?::[0-9]+)?" : ""
        let pattern = "(?i)^" + NSRegularExpression.escapedPattern(for: value) + suffix + "$"
        return "\"request.host\":~" + VLogsQuery.quote(pattern)
    }
}

struct VLogsGrouping: Codable, Equatable, Hashable, Sendable {
    var defaultKind = VLogsGroup.Kind.domain
    var sources: [String: VLogsGroup.Kind] = [:]
    func kind(source: String?) -> VLogsGroup.Kind { sources[source ?? ""] ?? defaultKind }
    func filter(kind: VLogsGroup.Kind, value: String) -> String {
        let exceptions = sources.filter { $0.value != defaultKind }.keys.sorted()
        let scope: String
        if exceptions.isEmpty { scope = kind == defaultKind ? "*" : "(* AND NOT *)" }
        else { scope = (kind == defaultKind ? "NOT " : "") + "server:in(" + exceptions.map(VLogsQuery.quote).joined(separator: ", ") + ")" }
        let filter = kind == .service ? "service:=" + VLogsQuery.quote(value) : VLogsDomain.expression(value)
        return scope + " " + filter
    }
}

struct VLogsGroup: Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case service, domain
        var title: String { self == .service ? "服务" : "请求域名" }
    }
    let kind: Kind
    let value: String
    let count: Int64
    var id: String { kind.rawValue + ":" + value }
    var field: String { kind == .domain ? "request.host" : "service" }
    var label: String { value.isEmpty ? (kind == .domain ? "未标注域名" : "未标注服务") : value }
    static func grouped(_ rows: [[String: String]], grouping: VLogsGrouping = VLogsGrouping()) throws -> [Self] {
        var groups: [String: Self] = [:]
        for row in rows {
            guard let raw = row["hits"], let count = Int64(raw), count >= 0 else { throw VLogsFailure(message: "服务与域名统计格式错误。") }
            let kind = grouping.kind(source: row["server"])
            let rawValue = row[kind == .domain ? "request.host" : "service"] ?? ""
            let value = kind == .domain ? VLogsDomain.host(rawValue) : rawValue
            let id = kind.rawValue + ":" + value
            let (total, overflow) = (groups[id]?.count ?? 0).addingReportingOverflow(count)
            guard !overflow else { throw VLogsFailure(message: "统计数量超出可显示范围。") }
            groups[id] = Self(kind: kind, value: value, count: total)
        }
        return groups.values.sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
    }
}

struct VLogsSummary: Equatable, Sendable {
    var statuses: [VLogsFacet] = []
    var groups: [VLogsGroup] = []
    var total: Int64 { statuses.reduce(0) { $0 + $1.count } }
    func count(_ test: (String) -> Bool) -> Int64 { statuses.filter { test($0.value) }.reduce(0) { $0 + $1.count } }
    var success: Int64 { count { (200..<300).contains(Int($0) ?? -1) } }
    var upgraded: Int64 { count { $0 == "101" } }
    var errors: Int64 { count { (500..<600).contains(Int($0) ?? -1) } }
    var clientErrors: Int64 { count { VLogsStatusCode.clientErrors.contains(Int($0) ?? -1) } }
}

struct VLogsRecord: Identifiable, Equatable, Sendable {
    let id = UUID()
    let fields: [String: String]
    let time: Date?
    let byteCount: Int
    init(fields: [String: String]) {
        self.fields = fields; self.time = VLogsFormat.date(fields["_time"] ?? "")
        self.byteCount = fields.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
    }
    subscript(_ key: String) -> String { fields[key] ?? "" }
    var source: String { self["server"].isEmpty ? "未标注来源" : self["server"] }
    var message: String { self["_msg"] }
    func group(using grouping: VLogsGrouping) -> VLogsGroup {
        let kind = grouping.kind(source: fields["server"])
        let raw = self[kind == .domain ? "request.host" : "service"]
        return VLogsGroup(kind: kind, value: kind == .domain ? VLogsDomain.host(raw) : raw, count: 1)
    }
    var prettyJSON: String {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

enum VLogsFormat {
    static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
    static func milliseconds(_ value: String) -> String {
        guard let n = Double(value), n.isFinite, n >= 0 else { return "—" }
        return String(format: "%.1f ms", n * 1000)
    }
}

struct VLogsFavorite: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    var query: VLogsQuery
}

struct VLogsConfiguration: Codable, Equatable {
    var connection: VLogsConnection?
    var favorites: [VLogsFavorite] = []
    var defaultRange = VLogsRange.day
    var pageSize = 200
    var grouping: VLogsGrouping?
}
