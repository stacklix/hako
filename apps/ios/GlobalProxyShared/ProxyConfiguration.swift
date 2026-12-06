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

struct ProxyEndpoint: Codable, Equatable {
    var host = ""
    var port = "7890"
    var authentication = false
    var username = ""
    var password = ""
    var address: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    func validated() throws -> Self {
        var value = self
        value.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        value.port = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.host.isEmpty, value.host.utf8.count <= 253, !value.host.contains(where: { $0.isWhitespace || $0 == "\0" }),
              !value.host.contains("/"), !value.host.contains("@"), !value.host.contains("["), !value.host.contains("]"),
              let portNumber = UInt16(value.port), portNumber > 0 else {
            throw ProxyFailure("请填写有效的代理地址和端口（1–65535），地址不包含协议、路径或方括号。")
        }
        guard !authentication || (!username.isEmpty && !password.isEmpty && !username.contains("\0") && !password.contains("\0") && username.utf8.count <= 255 && password.utf8.count <= 255) else {
            throw ProxyFailure("SOCKS5 用户名和密码均须填写，且分别不超过 255 字节。")
        }
        return value
    }

    // JSON quoted scalars are valid YAML; credentials cannot introduce YAML keys.
    func tunnelConfiguration(resolvedHost: String) throws -> String {
        let value = try validated()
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

struct ProxyConfiguration: Codable, Equatable {
    var mode = ProxyConnectionMode.automatic
    var local = ProxyEndpoint()
    var publicServer = ProxyEndpoint()
    var trustedSSIDs: [String] = []
    subscript(_ scope: ProxyScope) -> ProxyEndpoint {
        get { scope == .local ? local : publicServer }
        set { if scope == .local { local = newValue } else { publicServer = newValue } }
    }
    func scope(ssid: String?, wifi: Bool, startContext: ProxyTunnelStartContext? = nil, at date: Date = Date()) -> ProxyScope {
        if mode == .automatic, wifi, ssid?.isEmpty != false,
           let startContext, startContext.isCurrent(at: date) {
            return mode.scope(trusted: startContext.trustedWiFi)
        }
        return mode.scope(trusted: wifi && ssid.map { value in !value.isEmpty && trustedSSIDs.contains { $0.utf8.elementsEqual(value.utf8) } } == true)
    }

    func validatedEndpoint(for scope: ProxyScope) throws -> ProxyEndpoint {
        guard !self[scope].host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let selection: String
            if mode == .automatic {
                selection = scope == .local
                    ? "自动模式已识别到可信 Wi-Fi，当前使用内网入口。"
                    : "自动模式未识别到可信 Wi-Fi，当前使用公网入口。"
            } else {
                selection = "当前使用\(scope.title)入口。"
            }
            let guidance = mode == .automatic && scope == .publicServer
                ? "请在代理设置中填写公网地址和端口；若要使用已填写的内网代理，请将连接方式改为「内网」，或在 Hako 设置中将当前 Wi-Fi 加入可信 Wi-Fi。"
                : "请在代理设置中填写\(scope.title)地址和端口。"
            throw ProxyFailure(selection + guidance)
        }
        do { return try self[scope].validated() }
        catch { throw ProxyFailure("\(scope.title)代理配置无效：" + error.localizedDescription) }
    }
}

struct ProxyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
