import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MihomoFailure: LocalizedError, Sendable {
    let message: String
    var status: Int? = nil
    var outcomeUnknown = false
    var errorDescription: String? { message }
}

struct MihomoHeader: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name = ""
    var value = ""
    static let appAuthenticationNames: Set<String> = ["x-app-id", "x-app-token"]
    var isAppAuthentication: Bool { Self.appAuthenticationNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
}

struct MihomoAPIHeaders: Codable, Equatable, Sendable {
    var values: [MihomoHeader] = []
    var enabled = true
    var routeAuthenticationEnabled: Bool?

    func normalized() throws -> Self {
        var result = self
        if enabled { result.values = try MihomoEndpoint.validateHeaders(values) }
        return result
    }
}

struct MihomoEndpoint: Codable, Equatable, Sendable {
    var core = ""
    var control = ""
    var coreHTTP = MihomoAPIHeaders()
    var controlHTTP = MihomoAPIHeaders()
    var headerSecrets: [String] { (coreHTTP.values + controlHTTP.values).map(\.value) }
    init(core: String = "", control: String = "", coreHTTP: MihomoAPIHeaders = .init(), controlHTTP: MihomoAPIHeaders = .init()) {
        self.core = core; self.control = control; self.coreHTTP = coreHTTP; self.controlHTTP = controlHTTP
    }
    private enum CodingKeys: String, CodingKey { case core, control, coreHTTP, controlHTTP }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        core = try values.decode(String.self, forKey: .core)
        control = try values.decode(String.self, forKey: .control)
        // User explicitly chose to discard old shared Header values while retaining addresses and Bearer credentials.
        coreHTTP = try values.decodeIfPresent(MihomoAPIHeaders.self, forKey: .coreHTTP) ?? .init()
        controlHTTP = try values.decodeIfPresent(MihomoAPIHeaders.self, forKey: .controlHTTP) ?? .init()
    }
    var configured: Bool { !core.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !control.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    func normalized(allowHTTP: Bool) throws -> Self {
        var result = self
        result.core = try Self.address(core, allowHTTP: allowHTTP)
        result.control = try Self.address(control, allowHTTP: allowHTTP)
        result.coreHTTP = try coreHTTP.normalized()
        result.controlHTTP = try controlHTTP.normalized()
        return result
    }
    static let reservedHeaders: Set<String> = ["authorization", "host", "content-length", "content-type", "accept", "connection", "transfer-encoding", "cookie", "x-proxy"]
    static func validateHeaders(_ headers: [MihomoHeader]) throws -> [MihomoHeader] {
        let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var names = Set<String>()
        return try headers.map { header in
            var value = header; value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.name.isEmpty, value.name.unicodeScalars.allSatisfy(allowed.contains),
                  !reservedHeaders.contains(value.name.lowercased()), names.insert(value.name.lowercased()).inserted,
                  !value.value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                throw MihomoFailure(message: "Header 名称无效、重复或保留；值不能含控制字符。")
            }
            return value
        }
    }
    private static func address(_ input: String, allowHTTP: Bool) throws -> String {
        guard var url = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw MihomoFailure(message: "请填写内核和配置管理的完整 HTTP(S) 根地址，不含凭据、查询参数或接口路径。")
        }
        guard scheme != "http" || allowHTTP else { throw MihomoFailure(message: "使用 HTTP 前请允许不加密连接。") }
        url.scheme = scheme
        while url.path.hasSuffix("/") { url.path.removeLast() }
        guard let value = url.url else { throw MihomoFailure(message: "连接地址无效。") }
        return value.absoluteString
    }
}

struct MihomoConnection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name = "我的 Mihomo"
    var routeInstanceID: String?
    var routeOwner: String { "mihomo:" + id }
    func routeIdentity(_ service: String) -> HakoRouteIdentity {
        HakoRouteIdentity(application: .init(id: "mihomo", name: "Mihomo 管理"),
            service: .init(id: service, name: service == "core" ? "内核 API" : "配置管理 API"),
            instance: .init(id: routeInstanceID ?? "", name: name), includesServiceID: true,
            serviceOrder: service == "core" ? 0 : 1)
    }
    func routeDefinitions() throws -> [HakoRouteApplication] {
        try ["core", "control"].map { try routeIdentity($0).definition(iconAsset: "MihomoIcon") }
    }
    var secret = ""
    var controlToken = ""
    var publicEnabled = false
    var internet = MihomoEndpoint()
    var local = MihomoEndpoint()
    var localUsesProxy = false
    var allowHTTP = false
    func normalized() throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.routeInstanceID = routeInstanceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw MihomoFailure(message: "请填写实例名称。") }
        for token in [secret, controlToken] {
            guard !token.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                throw MihomoFailure(message: "凭据不能包含换行或控制字符。")
            }
        }
        if publicEnabled {
            if internet.configured { value.internet = try internet.normalized(allowHTTP: allowHTTP) }
            else {
                value.internet.coreHTTP = try internet.coreHTTP.normalized()
                value.internet.controlHTTP = try internet.controlHTTP.normalized()
            }
        }
        if local.configured { value.local = try local.normalized(allowHTTP: allowHTTP) }
        guard publicEnabled || local.configured else { throw MihomoFailure(message: "请配置公网或内网的两组 API 地址。") }
        guard !localUsesProxy || local.configured else { throw MihomoFailure(message: "使用代理前请填写内网地址。") }
        return value
    }
    func forTest(local testingLocal: Bool) throws -> Self {
        var value = self
        if testingLocal {
            guard local.configured else { throw MihomoFailure(message: "请先填写内网地址。") }
            value.publicEnabled = false; value.internet = MihomoEndpoint()
            value.localUsesProxy = localUsesProxy && !publicEnabled
        } else {
            guard publicEnabled else { throw MihomoFailure(message: "请开启公网连接。") }
            value.local = MihomoEndpoint(); value.localUsesProxy = false
        }
        return try value.normalized()
    }
}

// JSON stays within this module; unknown response fields are never written back.
enum MihomoJSON: Codable, Equatable, Sendable {
    case object([String: Self]), array([Self]), string(String), number(Double), bool(Bool), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: Self].self) { self = .object(v) }
        else { self = .array(try c.decode([Self].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    subscript(_ key: String) -> Self { object[key] ?? .null }
    var object: [String: Self] { if case .object(let v) = self { return v }; return [:] }
    var array: [Self]? { if case .array(let v) = self { return v }; return nil }
    var text: String {
        switch self {
        case .string(let v): return v
        case .number(let v): return v.rounded() == v ? String(format: "%.0f", v) : String(v)
        default: return ""
        }
    }
    var number: Double? { if case .number(let v) = self { return v }; return nil }
    var int: Int? { guard let n = number, n.isFinite, n > Double(Int.min), n < Double(Int.max) else { return nil }; return Int(n) }
    var flag: Bool { self == .bool(true) }
    static func fields(_ values: [String: String]) -> Self { .object(values.mapValues(Self.string)) }
}

struct MihomoProfile: Identifiable, Equatable, Sendable {
    var raw: MihomoJSON
    var id: String { raw["id"].text }
    var name: String { raw["name"].text }
    var remote: Bool { raw["type"].text == "remote" }
    var layer: Bool { ["merge", "script"].contains(raw["type"].text) }
    var active: Bool { raw["active"].flag }
    var enabled: Bool { raw["enabled"] != .bool(false) }
    var interval: Int? { raw["updateInterval"].int }
    var intervalText: String { interval.map { $0 > 0 ? "每 \($0) 分钟" : "关闭" } ?? "未设置（服务端未返回）" }
    func participates(in activeID: String?) -> Bool {
        layer && enabled && (raw["baseProfileId"].text.isEmpty || raw["baseProfileId"].text == activeID)
    }
    var quota: String {
        let info = raw["subscriptionInfo"]
        guard let total = info["total"].number, total > 0, let upload = info["upload"].number, let download = info["download"].number else { return "服务端未提供流量配额" }
        return "剩余 \(MihomoFormat.bytes(max(0, total - upload - download))) / \(MihomoFormat.bytes(total))"
    }
    var expires: String {
        guard let n = raw["subscriptionInfo"]["expire"].number, n > 0 else { return "未提供到期时间" }
        return Date(timeIntervalSince1970: n).formatted(date: .abbreviated, time: .omitted) + " 到期"
    }
}

enum MihomoFormat {
    static func uptime(_ state: MihomoJSON, now: Date = .now) -> String? {
        guard state["status"].text == "running", let start = state["startedAt"].number, start.isFinite, start > 0 else { return nil }
        let elapsed = floor(now.timeIntervalSince1970 - start / 1000)
        guard elapsed.isFinite, elapsed >= 0, elapsed < Double(Int.max) else { return nil }
        let total = Int(elapsed), days = total / 86400, hours = total / 3600 % 24, minutes = total / 60 % 60, seconds = total % 60
        if days > 0 { return "\(days) 天 \(hours) 小时 \(minutes) 分 \(seconds) 秒" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分 \(seconds) 秒" }
        if minutes > 0 { return "\(minutes) 分 \(seconds) 秒" }
        return "\(seconds) 秒"
    }
    static func bytes(_ n: Double) -> String {
        guard n.isFinite, n >= 0 else { return "—" }
        if n == 0 { return "0 B" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(min(n, Double(Int64.max / 2))))
    }
    static func date(_ milliseconds: Double?) -> String {
        guard let milliseconds, milliseconds > 0 else { return "未提供" }
        return Date(timeIntervalSince1970: milliseconds / 1000).formatted(date: .abbreviated, time: .shortened)
    }
}
