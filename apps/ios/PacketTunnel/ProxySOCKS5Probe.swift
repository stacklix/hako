import Foundation
import Network
import Darwin

// Negotiate the actual SOCKS5 authentication before reporting a VPN connection.
final class ProxySOCKS5Probe {
    private let endpoint: ProxyEndpoint
    private let queue: DispatchQueue
    private var connection: NWConnection?
    private var reply: ((Result<String, Error>) -> Void)?
    private var timeout: DispatchWorkItem?
    private var resolved = ""
    init(endpoint: ProxyEndpoint, queue: DispatchQueue) { self.endpoint = endpoint; self.queue = queue }
    func cancel() { finish(.failure(ProxyFailure("连接已取消。"))) }
    func start(_ completion: @escaping (Result<String, Error>) -> Void) {
        reply = completion
        let timeout = DispatchWorkItem { [weak self] in self?.finish(.failure(ProxyFailure("SOCKS5 服务器连接超时。"))) }
        self.timeout = timeout; queue.asyncAfter(deadline: .now() + 12, execute: timeout)
        // Resolver may block; keep it off the provider's state queue.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Self.resolve(self.endpoint.host)
            self.queue.async {
                guard self.reply != nil else { return }
                guard let address = result else { self.finish(.failure(ProxyFailure("无法解析代理服务器地址。"))); return }
                self.resolved = address
                let connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: UInt16(self.endpoint.port)!)!, using: .tcp)
                self.connection = connection
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self, self.reply != nil else { return }
                    switch state {
                    case .ready: self.greet()
                    case .failed: self.finish(.failure(ProxyFailure("无法连接 SOCKS5 服务器，请检查代理地址、端口和网络。")))
                    default: break
                    }
                }
                connection.start(queue: self.queue)
            }
        }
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
            if error != nil { self.finish(.failure(ProxyFailure("SOCKS5 握手发送失败。"))) } else { then() }
        })
    }
    private func read(_ count: Int, collected: Data = Data(), then: @escaping (Data) -> Void) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: count - collected.count) { data, _, complete, error in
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
    private static func resolve(_ host: String) -> String? {
        var hints = addrinfo(); hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0, let first else { return nil }
        defer { freeaddrinfo(first) }
        var pointer: UnsafeMutablePointer<addrinfo>? = first
        while let item = pointer {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(item.pointee.ai_addr, item.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: buffer)
            }
            pointer = item.pointee.ai_next
        }
        return nil
    }
}
