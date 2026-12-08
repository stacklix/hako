import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum MihomoListenerType: String, CaseIterable, Identifiable, Sendable {
    case socks, trojan, shadowsocks, http, mixed
    var id: String { rawValue }
    var title: String {
        switch self { case .socks: return "SOCKS5"; case .trojan: return "Trojan"; case .shadowsocks: return "Shadowsocks"; case .http: return "HTTP"; case .mixed: return "Mixed" }
    }
    var hasUDP: Bool { self == .socks || self == .mixed || self == .shadowsocks }
    var hasOptionalTLS: Bool { self == .socks || self == .http || self == .mixed }
}
enum MihomoListenerRouting: String, CaseIterable, Identifiable, Sendable {
    case global, proxy, rule
    var id: String { rawValue }
    var title: String { switch self { case .global: return "全局规则"; case .proxy: return "指定代理"; case .rule: return "指定子规则" } }
}
enum MihomoListenerAuthentication: String, CaseIterable, Identifiable, Sendable {
    case inherit, none, custom
    var id: String { rawValue }
    var title: String { switch self { case .inherit: return "继承全局认证"; case .none: return "无需认证"; case .custom: return "自定义用户" } }
}
struct MihomoListenerUser: Equatable, Identifiable, Sendable {
    var id = UUID()
    var username = ""
    var password = ""
    var original: MihomoJSON = .object([:])
    var value: MihomoJSON {
        var fields = original.object
        fields["username"] = .string(username); fields["password"] = .string(password)
        return .object(fields)
    }
}

struct MihomoListenerForm: Equatable, Sendable {
    static let ciphers = ["chacha20-ietf-poly1305", "aes-128-gcm", "aes-256-gcm"]
    static func randomPassword() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var random = SystemRandomNumberGenerator()
        return String((0..<32).map { _ in alphabet[Int.random(in: alphabet.indices, using: &random)] })
    }
    var original: MihomoJSON = .object([:])
    var originalName: String?
    var name = ""
    var type = MihomoListenerType.socks
    var listen = "127.0.0.1"
    var port = ""
    var udp = true
    var routing = MihomoListenerRouting.global
    var proxy = ""
    var rule = ""
    var authentication = MihomoListenerAuthentication.inherit
    var users: [MihomoListenerUser] = []
    var cipher = ciphers[0]
    var password = ""
    var tls = false
    var frontTLS = false
    var certificate = ""
    var privateKey = ""

    init() { }
    init(_ raw: MihomoJSON) throws {
        guard let type = MihomoListenerType(rawValue: raw["type"].text), raw["port"].int != nil else {
            throw MihomoFailure(message: "此监听器的类型或多端口配置暂不支持表单编辑，可删除后重新添加。")
        }
        // Advanced authentication/security must not be silently replaced by a basic form.
        let advanced = ["reality-config", "shadow-tls", "restls", "jls", "ech-key", "ss-option"]
        guard !advanced.contains(where: { raw[$0] != .null }),
              type != .shadowsocks || (Self.ciphers.contains(raw["cipher"].text) && raw["users"] == .null) else {
            throw MihomoFailure(message: "此监听器使用高级加密或认证配置，请在配置管理端编辑。")
        }
        original = raw; originalName = raw["name"].text; name = raw["name"].text; self.type = type
        listen = raw["listen"].text.isEmpty ? "0.0.0.0" : raw["listen"].text; port = raw["port"].text
        udp = raw["udp"] == .bool(true)
        proxy = raw["proxy"].text; rule = raw["rule"].text
        routing = !proxy.isEmpty ? .proxy : !rule.isEmpty ? .rule : .global
        if raw["users"] != .null {
            guard let values = raw["users"].array, values.allSatisfy({ $0["password"] != .null }) else {
                throw MihomoFailure(message: "监听器用户列表格式不支持表单编辑。")
            }
            authentication = values.isEmpty ? .none : .custom
            users = values.map { .init(username: $0["username"].text, password: $0["password"].text, original: $0) }
        }
        if type == .shadowsocks { cipher = raw["cipher"].text; password = raw["password"].text }
        certificate = raw["certificate"].text; privateKey = raw["private-key"].text
        tls = !certificate.isEmpty || !privateKey.isEmpty
        frontTLS = raw["allow-insecure"] == .bool(true)
    }
    func value() throws -> MihomoJSON {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedName.contains(","), !trimmedName.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw MihomoFailure(message: "请填写监听器名称，不能包含逗号或换行。")
        }
        guard let portNumber = Int(port), (1...65535).contains(portNumber), port.allSatisfy(\.isNumber) else {
            throw MihomoFailure(message: "端口须为 1–65535 的单个整数。")
        }
        let address = listen.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MihomoListenAddress(address) != nil else { throw MihomoFailure(message: "请填写有效的 IPv4 或 IPv6 监听地址。") }
        let changedType = originalName != nil && original["type"].text != type.rawValue
        var fields = original.object
        if changedType {
            // Switching protocol is explicit; retain only protocol-independent options.
            fields = fields.filter { ["name", "type", "listen", "port", "rule", "proxy", "inbound-tfo", "inbound-mptcp"].contains($0.key) }
        }
        fields["name"] = .string(trimmedName); fields["type"] = .string(type.rawValue)
        fields["listen"] = .string(address); fields["port"] = .number(Double(portNumber))
        if type.hasUDP { fields["udp"] = .bool(udp) }
        fields.removeValue(forKey: "proxy"); fields.removeValue(forKey: "rule")
        if routing == .proxy {
            guard !proxy.isEmpty else { throw MihomoFailure(message: "请选择目标代理或分组。") }
            fields["proxy"] = .string(proxy)
        } else if routing == .rule {
            guard !rule.isEmpty else { throw MihomoFailure(message: "请选择已定义的子规则。") }
            fields["rule"] = .string(rule)
        }
        if type == .shadowsocks {
            guard Self.ciphers.contains(cipher), !password.isEmpty else { throw MihomoFailure(message: "请选择加密方式并填写密码。") }
            fields["cipher"] = .string(cipher); fields["password"] = .string(password)
        } else {
            if type == .trojan || authentication == .custom {
                guard !users.isEmpty, users.allSatisfy({ !$0.password.isEmpty && (type == .trojan || !$0.username.isEmpty) }) else {
                    throw MihomoFailure(message: type == .trojan ? "请添加用户并填写密码。" : "请添加用户并填写用户名和密码。")
                }
                let names = users.map(\.username).filter { !$0.isEmpty }
                guard Set(names).count == names.count, Set(users.map(\.password)).count == users.count || type != .trojan else {
                    throw MihomoFailure(message: "用户名不能重复，Trojan 用户的密码也不能重复。")
                }
                fields["users"] = .array(users.map(\.value))
            } else if authentication == .none { fields["users"] = .array([]) }
            else { fields.removeValue(forKey: "users") }
        }
        if type == .trojan || type.hasOptionalTLS {
            let needsCertificate = type == .trojan ? !frontTLS : tls
            if needsCertificate {
                guard !certificate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MihomoFailure(message: "请同时填写服务端证书和私钥路径。")
                }
                fields["certificate"] = .string(certificate); fields["private-key"] = .string(privateKey)
            } else { fields.removeValue(forKey: "certificate"); fields.removeValue(forKey: "private-key") }
            if type == .trojan { fields["allow-insecure"] = .bool(frontTLS) }
        }
        return .object(fields)
    }
}

private struct MihomoListenAddress {
    var bytes: Data
    var wildcard: Bool
    init?(_ text: String) {
        var ipv4 = in_addr(), ipv6 = in6_addr()
        if text.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            bytes = withUnsafeBytes(of: ipv4) { Data($0) }; wildcard = bytes.allSatisfy { $0 == 0 }
        } else if text.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            bytes = withUnsafeBytes(of: ipv6) { Data($0) }; wildcard = bytes.allSatisfy { $0 == 0 }
            if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 { bytes = Data(bytes.suffix(4)) }
        } else { return nil }
    }
    func overlaps(_ other: Self) -> Bool { wildcard || other.wildcard || bytes == other.bytes }
}

extension MihomoGroupDocument {
    var listeners: [MihomoJSON] { data["listeners"].array ?? [] }
    var listenerSubRules: [String] { data["sub-rules"].object.keys.sorted() }
    var listenerPolicies: [String] { Array(Set(memberNames + ["REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL"])).sorted() }
    private func checkedListeners() throws -> [MihomoJSON] {
        guard data["listeners"] == .null || data["listeners"].array != nil,
              listeners.allSatisfy({ !$0["name"].text.isEmpty }),
              Set(listeners.map { $0["name"].text }).count == listeners.count else {
            throw MihomoFailure(message: "监听器列表格式或名称存在冲突，请先在配置管理端处理。")
        }
        return listeners
    }
    mutating func saveListener(_ form: MihomoListenerForm) throws {
        let value = try form.value(), name = value["name"].text
        var values = try checkedListeners()
        let index = form.originalName.flatMap { old in values.firstIndex { $0["name"].text == old } }
        if form.originalName != nil {
            guard let index, values[index] == form.original else { throw MihomoFailure(message: "监听器草稿已变化，请重新打开。") }
            if name != form.originalName { try requireUnreferencedListener(form.originalName!) }
        }
        guard !values.enumerated().contains(where: { $0.offset != index && $0.element["name"].text == name }) else {
            throw MihomoFailure(message: "监听器名称已存在。")
        }
        if form.routing == .proxy, !listenerPolicies.contains(form.proxy) { throw MihomoFailure(message: "目标代理或分组已不存在。") }
        if form.routing == .rule, !listenerSubRules.contains(form.rule) { throw MihomoFailure(message: "目标子规则已不存在。") }
        try validateListenerBind(value, excluding: index)
        if let index { values[index] = value } else { values.append(value) }
        var root = data.object; root["listeners"] = .array(values); data = .object(root)
    }
    mutating func removeListener(_ name: String, expected: MihomoJSON) throws {
        var values = try checkedListeners()
        guard let index = values.firstIndex(where: { $0["name"].text == name }), values[index] == expected else {
            throw MihomoFailure(message: "监听器草稿已变化，请重新打开。")
        }
        try requireUnreferencedListener(name)
        values.remove(at: index)
        var root = data.object; root["listeners"] = .array(values); data = .object(root)
    }
    private func requireUnreferencedListener(_ name: String) throws {
        func references(_ value: MihomoJSON) -> Bool {
            if let array = value.array { return array.contains(where: references) }
            if !value.object.isEmpty { return value.object.values.contains(where: references) }
            // Match direct and nested IN-NAME conditions, including whitespace.
            let pattern = "(?:^|[,(])\\s*IN-NAME\\s*,\\s*" + NSRegularExpression.escapedPattern(for: name) + "\\s*(?=[,)])"
            return value.text.range(of: pattern, options: .regularExpression) != nil
        }
        guard !references(data["rules"]), !references(data["sub-rules"]) else {
            throw MihomoFailure(message: "规则通过 IN-NAME 引用了此监听器。请先修改引用，再重命名或删除。")
        }
    }
    private func validateListenerBind(_ value: MihomoJSON, excluding index: Int?) throws {
        guard let port = value["port"].int, let address = MihomoListenAddress(value["listen"].text) else { return }
        func includes(_ raw: MihomoJSON) -> Bool {
            if raw.int == port { return true }
            return raw.text.split(separator: ",").contains { part in
                if Int(part.trimmingCharacters(in: .whitespaces)) == port { return true }
                let ends = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                return ends.count == 2 && ends[0] <= port && port <= ends[1]
            }
        }
        for (offset, other) in listeners.enumerated() where offset != index && includes(other["port"]) {
            let otherAddress = MihomoListenAddress(other["listen"].text.isEmpty ? "0.0.0.0" : other["listen"].text)
            if otherAddress == nil || address.overlaps(otherAddress!) {
                throw MihomoFailure(message: "监听地址和端口与「\(other["name"].text)」冲突。")
            }
        }
        for key in ["port", "socks-port", "mixed-port", "redir-port", "tproxy-port"] where includes(data[key]) {
            throw MihomoFailure(message: "端口与全局 \(key) 配置冲突，请选择其他端口。")
        }
        for key in ["external-controller", "external-controller-tls", "dns"] {
            let raw = key == "dns" ? data[key]["listen"].text : data[key].text
            guard let last = raw.lastIndex(of: ":"), Int(raw[raw.index(after: last)...]) == port else { continue }
            let host = String(raw[..<last]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            if host.isEmpty || MihomoListenAddress(host).map({ address.overlaps($0) }) != false {
                throw MihomoFailure(message: "端口与 \(key) 监听配置冲突。")
            }
        }
    }
}
