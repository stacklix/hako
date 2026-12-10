import Foundation

// The core answers system DNS inside the tunnel, then restores the domain name
// in SOCKS5 CONNECT. Neither lookup nor TCP forwarding needs a UDP association.
enum ProxyDNSConfiguration {
    static let address = "198.18.0.2"
    static let mappedNetwork = "198.19.0.0"
    static let mappedNetmask = "255.255.0.0"
    static let cacheSize = 4096

    static var tunnelConfiguration: String {
        """
        mapdns:
          address: \(address)
          port: 53
          network: \(mappedNetwork)
          netmask: \(mappedNetmask)
          cache-size: \(cacheSize)
        """
    }
}

enum ProxyScope: String, Codable, CaseIterable, Identifiable {
    case local, publicServer
    var id: Self { self }
    var title: String { self == .local ? "内网" : "公网" }
}

enum ProxyConnectionMode: String, Codable, CaseIterable, Identifiable {
    case automatic, ordered, specified
    var id: Self { self }
    var title: String { switch self { case .automatic: "自动"; case .ordered: "顺序"; case .specified: "指定" } }
    var detail: String {
        switch self {
        case .automatic: "按内网 IPv6、内网 IPv4、公网 IPv6、公网 IPv4 依次尝试，同级按列表顺序连接。"
        case .ordered: "按客户端列表从上到下依次尝试，使用第一个可连接的代理。"
        case .specified: "只连接指定的客户端，失败时不尝试其他代理。"
        }
    }
}

enum ProxyAddressType: String, Codable, CaseIterable, Identifiable {
    case ipv4, ipv6
    var id: Self { self }
    var title: String { self == .ipv4 ? "IPv4" : "IPv6" }
    func matches(_ host: String) -> Bool {
        guard let address = ProxyIPAddress(host) else { return !host.contains(":") }
        return address.bytes.count == (self == .ipv4 ? 4 : 16)
    }
}

// A one-shot observation from the host, sent with startVPNTunnel rather than
// persisted in the profile. It only fills a missing initial Wi-Fi observation;
// a known SSID or a non-Wi-Fi path always takes precedence.
struct ProxyTunnelStartContext {
    private static let trustedKey = "hako.proxy.start.trustedWiFi"
    private static let dateKey = "hako.proxy.start.observedAt"
    let trustedWiFi: Bool
    let observedAt: Date

    init(trustedWiFi: Bool, observedAt: Date = Date()) {
        self.trustedWiFi = trustedWiFi; self.observedAt = observedAt
    }

    init?(options: [String: NSObject]?) {
        guard let trusted = options?[Self.trustedKey] as? NSNumber,
              trusted == 0 || trusted == 1,
              let timestamp = options?[Self.dateKey] as? NSNumber,
              timestamp.doubleValue.isFinite else { return nil }
        self.init(trustedWiFi: trusted.boolValue, observedAt: Date(timeIntervalSince1970: timestamp.doubleValue))
    }

    var options: [String: NSObject] {
        [Self.trustedKey: NSNumber(value: trustedWiFi),
         Self.dateKey: NSNumber(value: observedAt.timeIntervalSince1970)]
    }

    func isCurrent(at date: Date) -> Bool {
        let age = date.timeIntervalSince(observedAt)
        return age >= 0 && age <= 30
    }
}

enum ProxyProtocol: String, Codable, CaseIterable, Identifiable {
    case socks5, trojan, shadowsocks
    var id: Self { self }
    var title: String { switch self { case .socks5: "SOCKS5"; case .trojan: "Trojan"; case .shadowsocks: "Shadowsocks" } }
    var detail: String {
        switch self {
        case .socks5: "通用代理协议，不提供传输加密"
        case .trojan: "通过 TLS 加密连接，并验证服务器身份"
        case .shadowsocks: "使用共享密码与所选算法加密传输"
        }
    }
}

enum ProxyShadowsocksCipher: String, Codable, CaseIterable, Identifiable {
    case chacha20Poly1305 = "chacha20-ietf-poly1305"
    case aes128GCM = "aes-128-gcm"
    case aes256GCM = "aes-256-gcm"
    var id: Self { self }
    var keySize: Int { self == .aes128GCM ? 16 : 32 }
}

struct ProxyTrojanSettings: Codable, Equatable {
    var port = ""
    var password = ""
    var serverName = ""
}

struct ProxyShadowsocksSettings: Codable, Equatable {
    var port = ""
    var password = ""
    var cipher = ProxyShadowsocksCipher.chacha20Poly1305
}

struct ProxyEndpoint: Codable, Equatable {
    var host = ""
    var port = ""
    var authentication = false
    var username = ""
    var password = ""
    var protocolKind = ProxyProtocol.socks5
    var trojan = ProxyTrojanSettings()
    var shadowsocks = ProxyShadowsocksSettings()
    var connectionPort: String {
        get { switch protocolKind { case .socks5: port; case .trojan: trojan.port; case .shadowsocks: shadowsocks.port } }
        set { switch protocolKind { case .socks5: port = newValue; case .trojan: trojan.port = newValue; case .shadowsocks: shadowsocks.port = newValue } }
    }
    var connectionPassword: String {
        get { switch protocolKind { case .socks5: password; case .trojan: trojan.password; case .shadowsocks: shadowsocks.password } }
        set { switch protocolKind { case .socks5: password = newValue; case .trojan: trojan.password = newValue; case .shadowsocks: shadowsocks.password = newValue } }
    }
    var tlsServerName: String { trojan.serverName.isEmpty ? host : trojan.serverName }
    var address: String { host.contains(":") ? "[\(host)]:\(connectionPort)" : "\(host):\(connectionPort)" }
    var authenticationEnabled: Bool { protocolKind != .socks5 || authentication }
    func hasInsecurePassword(in scope: ProxyScope) -> Bool {
        scope == .publicServer && protocolKind == .socks5 && authentication && !password.isEmpty
    }

    func validated() throws -> Self {
        var value = self
        value.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        value.connectionPort = connectionPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.host.isEmpty, value.host.utf8.count <= 253, !value.host.contains(where: { $0.isWhitespace || $0 == "\0" }),
              !value.host.contains("/"), !value.host.contains("@"), !value.host.contains("["), !value.host.contains("]"),
              let portNumber = UInt16(value.connectionPort), portNumber > 0 else {
            throw ProxyFailure("请填写有效的代理地址和端口（1–65535），地址不包含协议、路径或方括号。")
        }
        guard protocolKind != .socks5 || !authentication || (!username.isEmpty && !password.isEmpty && !username.contains("\0") && !password.contains("\0") && username.utf8.count <= 255 && password.utf8.count <= 255) else {
            throw ProxyFailure("SOCKS5 用户名和密码均须填写，且分别不超过 255 字节。")
        }
        if protocolKind != .socks5 {
            guard !connectionPassword.isEmpty, !connectionPassword.contains("\0"), connectionPassword.utf8.count <= 4096 else {
                throw ProxyFailure("请填写\(protocolKind.title) 密码，且不超过 4096 字节。")
            }
        }
        if protocolKind == .trojan {
            value.trojan.serverName = trojan.serverName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = value.trojan.serverName
            guard name.utf8.count <= 253, !name.contains(where: { $0.isWhitespace || $0 == "\0" }),
                  !name.contains("/"), !name.contains("@"), !name.contains("["), !name.contains("]") else {
                throw ProxyFailure("请填写有效的 TLS 服务器名称，不包含协议或路径。")
            }
        }
        return value
    }

    // JSON quoted scalars are valid YAML; credentials cannot introduce YAML keys.
    func tunnelConfiguration(resolvedHost: String) throws -> String {
        let value = try validated()
        guard value.protocolKind == .socks5 else { throw ProxyFailure("加密代理须通过本地协议转换层连接。") }
        func quoted(_ text: String) -> String { String(data: try! JSONEncoder().encode(text), encoding: .utf8)! }
        return """
        tunnel:
          mtu: 1500
          ipv4: 198.18.0.1
          ipv6: 'fd00:6861:6b6f::1'
        socks5:
          address: \(quoted(resolvedHost))
          port: \(value.port)
          udp: 'udp'
        \(value.authentication ? "  username: " + quoted(value.username) + "\n  password: " + quoted(value.password) : "")
        \(ProxyDNSConfiguration.tunnelConfiguration)
        misc:
          task-stack-size: 24576
          tcp-buffer-size: 4096
          max-session-count: 256
          connect-timeout: 10000
          read-write-timeout: 60000
          log-file: null
          log-level: error
        """
    }
}

struct ProxyClient: Codable, Equatable, Identifiable {
    let id: UUID
    let scope: ProxyScope
    var name: String
    var endpoint: ProxyEndpoint
    var addressType: ProxyAddressType

    init(id: UUID = UUID(), scope: ProxyScope, name: String = "", endpoint: ProxyEndpoint = ProxyEndpoint(), addressType: ProxyAddressType = .ipv4) {
        self.id = id; self.scope = scope; self.name = name; self.endpoint = endpoint; self.addressType = addressType
    }
    func validated() throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty, value.name.count <= 40,
              !value.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ProxyFailure("请填写客户端名称，最多 40 个字符。")
        }
        value.endpoint = try endpoint.validated()
        guard addressType.matches(value.endpoint.host) else {
            throw ProxyFailure("代理地址与所选的 \(addressType.title) 地址类型不符。")
        }
        return value
    }
}

struct ProxyConfiguration: Codable, Equatable {
    var mode = ProxyConnectionMode.automatic
    private(set) var clients: [ProxyClient] = []
    private(set) var selectedID: UUID?
    var trustedSSIDs: [String] = []

    var selectedClient: ProxyClient? { clients.first { $0.id == selectedID } }
    func connectionCandidates() throws -> [ProxyClient] {
        let value = try validated()
        if mode == .specified {
            guard let client = value.selectedClient else { throw ProxyFailure("请指定一个代理客户端。") }
            return [client]
        }
        guard !value.clients.isEmpty else { throw ProxyFailure("请先添加代理客户端。") }
        if mode == .ordered { return value.clients }
        // Stable within each priority: the user's list order breaks ties.
        return value.clients.enumerated().sorted {
            func priority(_ client: ProxyClient) -> Int {
                (client.scope == .local ? 0 : 2) + (client.addressType == .ipv6 ? 0 : 1)
            }
            let first = priority($0.element), second = priority($1.element)
            return first == second ? $0.offset < $1.offset : first < second
        }.map(\.element)
    }
    mutating func add(_ client: ProxyClient) throws {
        guard !clients.contains(where: { $0.id == client.id }) else { throw ProxyFailure("客户端标识已存在。") }
        clients.append(try client.validated())
    }
    mutating func update(_ client: ProxyClient) throws {
        guard let index = clients.firstIndex(where: { $0.id == client.id }) else { throw ProxyFailure("客户端已不存在，请重新打开列表。") }
        guard clients[index].scope == client.scope else { throw ProxyFailure("无法更改客户端的网络归属。") }
        clients[index] = try client.validated()
    }
    mutating func reorder(_ ids: [UUID]) throws {
        guard ids.count == clients.count, Set(ids) == Set(clients.map(\.id)) else { throw ProxyFailure("客户端列表已变化，请重新排序。") }
        let entries = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
        clients = ids.compactMap { entries[$0] }
    }
    mutating func remove(_ id: UUID) {
        clients.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }
    mutating func select(_ id: UUID) throws {
        guard clients.contains(where: { $0.id == id }) else { throw ProxyFailure("请选择列表中的代理客户端。") }
        selectedID = id
    }
    func validated() throws -> Self {
        var value = self
        guard Set(clients.map(\.id)).count == clients.count else { throw ProxyFailure("客户端标识重复。") }
        value.clients = try clients.map { try $0.validated() }
        if selectedID != nil, selectedClient == nil { throw ProxyFailure("指定的客户端无效，请重新选择。") }
        return value
    }
    func changesConnection(comparedTo previous: Self) -> Bool {
        guard mode == previous.mode, trustedSSIDs == previous.trustedSSIDs,
              let next = try? connectionCandidates(), let old = try? previous.connectionCandidates(),
              next.count == old.count else { return true }
        return zip(next, old).contains {
            $0.id != $1.id || $0.scope != $1.scope || $0.addressType != $1.addressType || $0.endpoint != $1.endpoint
        }
    }
    func isTrustedNetwork(ssid: String?, wifi: Bool, startContext: ProxyTunnelStartContext? = nil, at date: Date = Date()) -> Bool {
        if wifi, ssid?.isEmpty != false,
           let startContext, startContext.isCurrent(at: date) {
            return startContext.trustedWiFi
        }
        return wifi && ssid.map { value in !value.isEmpty && trustedSSIDs.contains { $0.utf8.elementsEqual(value.utf8) } } == true
    }
}

struct ProxyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
