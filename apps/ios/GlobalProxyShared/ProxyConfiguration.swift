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
    case automatic, local, publicServer
    var id: Self { self }
    var title: String { switch self { case .automatic: "自动"; case .local: "内网"; case .publicServer: "公网" } }
    func scope(trusted: Bool) -> ProxyScope {
        switch self { case .automatic: trusted ? .local : .publicServer; case .local: .local; case .publicServer: .publicServer }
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

    init(id: UUID = UUID(), scope: ProxyScope, name: String = "", endpoint: ProxyEndpoint = ProxyEndpoint()) {
        self.id = id; self.scope = scope; self.name = name; self.endpoint = endpoint
    }
    func validated() throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty, value.name.count <= 40,
              !value.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ProxyFailure("请填写客户端名称，最多 40 个字符。")
        }
        value.endpoint = try endpoint.validated()
        return value
    }
}

struct ProxyConfiguration: Codable, Equatable {
    var mode = ProxyConnectionMode.automatic
    private(set) var clients: [ProxyClient] = []
    private(set) var selectedLocalID: UUID?
    private(set) var selectedPublicID: UUID?
    var trustedSSIDs: [String] = []

    func clients(in scope: ProxyScope) -> [ProxyClient] { clients.filter { $0.scope == scope } }
    func selectedClient(in scope: ProxyScope) -> ProxyClient? {
        let id = scope == .local ? selectedLocalID : selectedPublicID
        return clients.first { $0.id == id && $0.scope == scope }
    }
    mutating func add(_ client: ProxyClient) throws {
        guard !clients.contains(where: { $0.id == client.id }) else { throw ProxyFailure("客户端标识已存在。") }
        let value = try client.validated()
        clients.append(value)
        if selectedClient(in: client.scope) == nil { try select(client.id, in: client.scope) }
    }
    mutating func update(_ client: ProxyClient) throws {
        guard let index = clients.firstIndex(where: { $0.id == client.id }) else { throw ProxyFailure("客户端已不存在，请重新打开列表。") }
        guard clients[index].scope == client.scope else { throw ProxyFailure("无法更改客户端的网络归属。") }
        clients[index] = try client.validated()
    }
    mutating func remove(_ id: UUID) {
        clients.removeAll { $0.id == id }
        if selectedLocalID == id { selectedLocalID = nil }
        if selectedPublicID == id { selectedPublicID = nil }
    }
    mutating func select(_ id: UUID, in scope: ProxyScope) throws {
        guard clients.contains(where: { $0.id == id && $0.scope == scope }) else { throw ProxyFailure("请选择\(scope.title)列表中的客户端。") }
        if scope == .local { selectedLocalID = id } else { selectedPublicID = id }
    }
    func validated() throws -> Self {
        var value = self
        guard Set(clients.map(\.id)).count == clients.count else { throw ProxyFailure("客户端标识重复。") }
        value.clients = try clients.map { try $0.validated() }
        for scope in ProxyScope.allCases {
            if (scope == .local ? selectedLocalID : selectedPublicID) != nil, selectedClient(in: scope) == nil {
                throw ProxyFailure("\(scope.title)选中的客户端无效，请重新选择。")
            }
        }
        return value
    }
    func changesConnection(comparedTo previous: Self, activeScope: ProxyScope) -> Bool {
        mode != previous.mode || trustedSSIDs != previous.trustedSSIDs
            || selectedClient(in: activeScope)?.endpoint != previous.selectedClient(in: activeScope)?.endpoint
    }
    func scope(ssid: String?, wifi: Bool, startContext: ProxyTunnelStartContext? = nil, at date: Date = Date()) -> ProxyScope {
        mode.scope(trusted: isTrustedNetwork(ssid: ssid, wifi: wifi, startContext: startContext, at: date))
    }
    func isTrustedNetwork(ssid: String?, wifi: Bool, startContext: ProxyTunnelStartContext? = nil, at date: Date = Date()) -> Bool {
        if wifi, ssid?.isEmpty != false,
           let startContext, startContext.isCurrent(at: date) {
            return startContext.trustedWiFi
        }
        return wifi && ssid.map { value in !value.isEmpty && trustedSSIDs.contains { $0.utf8.elementsEqual(value.utf8) } } == true
    }

    func validatedEndpoint(for scope: ProxyScope) throws -> ProxyEndpoint {
        guard let client = selectedClient(in: scope) else {
            let selection: String
            if mode == .automatic {
                selection = scope == .local
                    ? "自动模式已识别到可信 Wi-Fi，当前使用内网入口。"
                    : "自动模式未识别到可信 Wi-Fi，当前使用公网入口。"
            } else {
                selection = "当前使用\(scope.title)入口。"
            }
            let guidance = mode == .automatic && scope == .publicServer
                ? "请在代理客户端列表中添加并选择公网客户端；若要使用内网代理，请将连接方式改为「内网」，或在 Hako 设置中将当前 Wi-Fi 加入可信 Wi-Fi。"
                : "请在代理客户端列表中添加并选择\(scope.title)客户端。"
            throw ProxyFailure(selection + guidance)
        }
        do { return try client.endpoint.validated() }
        catch { throw ProxyFailure("\(scope.title)代理配置无效：" + error.localizedDescription) }
    }
}

struct ProxyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
