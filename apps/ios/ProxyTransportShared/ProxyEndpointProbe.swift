import Foundation
import Network
import Security

// SOCKS5 verifies its negotiation. Trojan verifies system TLS trust and SNI.
// Shadowsocks has no server greeting: AEAD is verified on each received frame.
final class ProxyEndpointProbe {
    private let endpoint: ProxyEndpoint
    private let addressType: ProxyAddressType
    private let queue: DispatchQueue
    private let requiredInterface: NWInterface?
    private var connection: NWConnection?
    private var reply: ((Result<String, Error>) -> Void)?
    private var timeout: DispatchWorkItem?
    private var waitingError: NWError?
    private var resolved = ""
    init(endpoint: ProxyEndpoint, addressType: ProxyAddressType, queue: DispatchQueue, requiredInterface: NWInterface? = nil) {
        self.endpoint = endpoint; self.addressType = addressType; self.queue = queue; self.requiredInterface = requiredInterface
    }
    func cancel() { finish(.failure(ProxyFailure("连接已取消。"))) }
    func start(_ completion: @escaping (Result<String, Error>) -> Void) {
        reply = completion
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let error = self.waitingError.map(self.connectionFailure) ?? ProxyFailure("\(self.endpoint.protocolKind.title)服务器连接超时。")
            self.finish(.failure(error))
        }
        self.timeout = timeout; queue.asyncAfter(deadline: .now() + 12, execute: timeout)
        let parameters: NWParameters
        if endpoint.protocolKind == .trojan {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, endpoint.tlsServerName)
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else { parameters = .tcp }
        parameters.requiredInterface = requiredInterface
        guard let number = UInt16(endpoint.connectionPort), let port = NWEndpoint.Port(rawValue: number) else {
            finish(.failure(ProxyFailure("代理端口无效。"))); return
        }
        // Keep system DNS and address racing, restricted to the user's family.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = addressType == .ipv6 ? .v6 : .v4
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.reply != nil else { return }
            switch state {
            case .ready:
                guard let address = Self.numericAddress(connection.currentPath?.remoteEndpoint) else {
                    self.finish(.failure(ProxyFailure("已连接代理服务器，但无法读取实际服务器 IP 地址。"))); return
                }
                self.resolved = address; self.waitingError = nil
                if self.endpoint.protocolKind == .socks5 { self.greet() }
                else { self.finish(.success(address)) }
            case .waiting(let error): self.waitingError = error
            case .failed(let error): self.finish(.failure(self.connectionFailure(error)))
            default: break
            }
        }
        connection.start(queue: queue)
    }
    private func greet() {
        let method: UInt8 = endpoint.authentication ? 2 : 0
        send(Data([5, 1, method])) { self.read(2) { data in
            guard data == Data([5, method]) else { self.finish(.failure(ProxyFailure("服务器不支持所选 SOCKS5 认证方式。"))); return }
            if !self.endpoint.authentication { self.finish(.success(self.resolved)); return }
            let user = Data(self.endpoint.username.utf8), password = Data(self.endpoint.password.utf8)
            self.send(Data([1, UInt8(user.count)]) + user + Data([UInt8(password.count)]) + password) {
                self.read(2) { response in
                    if response == Data([1, 0]) { self.finish(.success(self.resolved)) }
                    else { self.finish(.failure(ProxyFailure("SOCKS5 身份认证失败，请检查用户名和密码。"))) }
                }
            }
        } }
    }
    private func send(_ bytes: Data, then: @escaping () -> Void) {
        connection?.send(content: bytes, completion: .contentProcessed { error in
            guard self.reply != nil else { return }
            if error != nil { self.finish(.failure(ProxyFailure("SOCKS5 握手发送失败。"))) } else { then() }
        })
    }
    private func read(_ count: Int, collected: Data = Data(), then: @escaping (Data) -> Void) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: count - collected.count) { data, _, complete, error in
            guard self.reply != nil else { return }
            let value = collected + (data ?? Data())
            if value.count == count { then(value) }
            else if complete || error != nil { self.finish(.failure(ProxyFailure("SOCKS5 服务器提前关闭了握手连接。"))) }
            else { self.read(count, collected: value, then: then) }
        }
    }
    private func finish(_ result: Result<String, Error>) {
        guard let reply else { return }; self.reply = nil
        timeout?.cancel(); timeout = nil; connection?.stateUpdateHandler = nil; connection?.cancel(); connection = nil
        reply(result)
    }
    private static func numericAddress(_ endpoint: NWEndpoint?) -> String? {
        guard let endpoint, case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return address.debugDescription
        case .ipv6(let address): return address.debugDescription
        default: return nil
        }
    }
    private func connectionFailure(_ error: NWError) -> ProxyFailure {
        switch error {
        case .dns:
            return ProxyFailure("系统无法解析代理域名 \(endpoint.host)：\(error.localizedDescription)")
        case .tls:
            return ProxyFailure("Trojan TLS 连接失败，请检查服务器名称和证书：\(error.localizedDescription)")
        case .posix:
            return ProxyFailure("无法连接 \(endpoint.protocolKind.title) 服务器：\(error.localizedDescription)")
        default:
            return ProxyFailure("代理服务器连接失败：\(error.localizedDescription)")
        }
    }
}
