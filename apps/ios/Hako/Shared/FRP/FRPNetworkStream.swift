#if canImport(Network)
import Foundation
import Network
import Security

// Resumes once even when ready/failure/cancellation race on different queues.
private final class FRPContinuation<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }
    func resume(_ result: Result<Value, Error>) {
        let value = lock.withLock { let value = continuation; continuation = nil; return value }
        value?.resume(with: result)
    }
}

final class FRPNetworkStream: FRPStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "me.stackli.hako.frp.stream")
    private let lock = NSLock()
    private var eof = false
    private var diagnostics: FRPDiagnostics?
    init(connection: NWConnection) { self.connection = connection }
    convenience init(configuration: FRPConfiguration, diagnostics: FRPDiagnostics? = nil) throws {
        let parameters = try Self.parameters(for: configuration, diagnostics: diagnostics)
        guard let port = NWEndpoint.Port(rawValue: UInt16(configuration.serverPort)) else { throw FRPFailure("frps 端口无效。") }
        self.init(connection: NWConnection(host: NWEndpoint.Host(configuration.serverHost), port: port, using: parameters))
        self.diagnostics = diagnostics
    }
    static func parameters(for configuration: FRPConfiguration, diagnostics: FRPDiagnostics? = nil) throws -> NWParameters {
        try configuration.validate()
        // An explicit choice, never a fallback after TLS failure.
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true // Interactive STCP/SOCKS handshakes consist of small writes.
        guard configuration.useTLS else { return NWParameters(tls: nil, tcp: tcp) }
        let tls = NWProtocolTLS.Options()
        let name = configuration.tlsServerName.isEmpty ? configuration.serverHost : configuration.tlsServerName
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, name)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        var anchor: SecCertificate?
        if configuration.verifyTLSCertificate && !configuration.trustedCAPEM.isEmpty {
            let pem = configuration.trustedCAPEM
            let begin = "-----BEGIN CERTIFICATE-----", end = "-----END CERTIFICATE-----"
            guard pem.components(separatedBy: begin).count == 2, pem.components(separatedBy: end).count == 2,
                  let left = pem.range(of: begin), let right = pem.range(of: end), left.upperBound < right.lowerBound,
                  let data = Data(base64Encoded: String(pem[left.upperBound..<right.lowerBound]).filter { !$0.isWhitespace }),
                  let certificate = SecCertificateCreateWithData(nil, data as CFData) else {
                throw FRPFailure("自定义 CA 必须是单张 PEM 根证书。")
            }
            anchor = certificate
        }
        // Preserve SSL hostname validation and system trust when no private anchor is configured.
        let trustedAnchor = anchor
        let verifyCertificate = configuration.verifyTLSCertificate
        sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, verifyCertificate)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                diagnostics?.set(.transport, .passed, "已收到服务端 TLS 证书，TCP 通道已建立。")
                // User-selected encryption-only mode, equivalent to frpc InsecureSkipVerify.
                // It applies solely to this frps NWConnection, never to target URLSession TLS.
                guard verifyCertificate else {
                    diagnostics?.set(.tls, .running, "证书校验已关闭；等待 TLS 握手完成，不验证 frps 身份。")
                    complete(true)
                    return
                }
                diagnostics?.set(.tls, .running, "正在验证证书链、有效期和 TLS 主机名。")
                let value = sec_trust_copy_ref(trust).takeRetainedValue()
                let policy = SecPolicyCreateSSL(true, name as CFString)
                let policyResult = SecTrustSetPolicies(value, policy)
                var anchorsResult = errSecSuccess, onlyResult = errSecSuccess
                if let trustedAnchor {
                    anchorsResult = SecTrustSetAnchorCertificates(value, [trustedAnchor] as CFArray)
                    onlyResult = SecTrustSetAnchorCertificatesOnly(value, true)
                }
                var error: CFError?
                let accepted = policyResult == errSecSuccess && anchorsResult == errSecSuccess && onlyResult == errSecSuccess
                    && SecTrustEvaluateWithError(value, &error)
                if !accepted {
                    let code = error.map { Int32(CFErrorGetCode($0)) } ?? policyResult
                    diagnostics?.set(.tls, .failed, Self.securityMessage(code))
                }
                complete(accepted)
            }, DispatchQueue(label: "me.stackli.hako.frp.trust"))
        // Ordinary TLS ClientHello, equivalent to disableCustomTLSFirstByte=true.
        // frps bindPort must not be shared with its vhostHTTPSPort.
        return NWParameters(tls: tls, tcp: tcp)
    }
    func start() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                let once = FRPContinuation<Void>(continuation)
                connection.stateUpdateHandler = { [diagnostics] state in
                    switch state {
                    case .ready: once.resume(.success(()))
                    case .waiting(let error):
                        diagnostics?.set(.transport, .running, "等待网络恢复：\(Self.networkMessage(error))")
                    case .failed(let error):
                        if case .tls = error {
                            let detail = diagnostics?.snapshot[.tls].state == .failed ? diagnostics!.snapshot[.tls].detail : Self.networkMessage(error)
                            once.resume(.failure(FRPStageFailure(stage: .tls, detail: detail)))
                        } else { once.resume(.failure(FRPFailure(Self.networkMessage(error)))) }
                    case .cancelled: once.resume(.failure(CancellationError()))
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
            try Task.checkCancellation()
        } onCancel: { self.cancel() }
    }
    func read(maximum: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if lock.withLock({ eof }) { return Data() }
            return try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, complete, error in
                    if complete { self.lock.withLock { self.eof = true } }
                    if let error { continuation.resume(throwing: FRPFailure(Self.networkMessage(error))) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
        } onCancel: { self.cancel() }
    }
    func write(_ data: Data) async throws { try await send(data, complete: false) }
    func finishWriting() async throws { try await send(nil, complete: true) }
    private func send(_ data: Data?, complete: Bool) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, contentContext: .defaultStream, isComplete: complete, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: FRPFailure(Self.networkMessage(error))) } else { continuation.resume() }
                })
            }
        } onCancel: { self.cancel() }
    }
    func cancel() { connection.cancel() }
    static func securityMessage(_ code: Int32) -> String {
        let reason: String
        switch code {
        case errSSLXCertChainInvalid, errSSLUnknownRootCert, errSSLNoRootCert, errSecNotTrusted:
            reason = "证书不受信任或证书链不完整；请配置受信任的 frps 证书或私有 CA"
        case errSSLCertExpired, errSecCertificateExpired: reason = "服务端证书已过期"
        case errSSLCertNotYetValid, errSecCertificateNotValidYet: reason = "服务端证书尚未生效"
        case errSSLHostNameMismatch, errSecHostNameMismatch: reason = "证书名称与 TLS 主机名不匹配"
        case errSecInvalidSubjectName: reason = "服务端证书主题名称无效，请检查 frps 的证书配置"
        default: reason = "TLS 握手或证书校验失败"
        }
        return "\(reason)（Security \(code)）。"
    }
    static func networkMessage(_ error: NWError) -> String {
        switch error {
        case .tls(let code): return securityMessage(code)
        case .dns(let code): return "DNS 解析失败（DNS \(code)）。"
        case .wifiAware: return "系统报告 Wi-Fi Aware 网络错误。"
        case .posix(let code):
            let reason: String
            switch code {
            case .ECONNREFUSED: reason = "连接被拒绝，请检查 frps 监听端口"
            case .ETIMEDOUT: reason = "网络连接超时"
            case .ENETUNREACH, .EHOSTUNREACH: reason = "网络或主机不可达"
            case .ECONNRESET: reason = "对端重置连接"
            case .ENOTCONN, .EPIPE: reason = "连接已关闭"
            case .EACCES, .EPERM: reason = "系统拒绝网络访问，请检查网络权限"
            default: reason = "网络传输失败"
            }
            return "\(reason)（POSIX \(code.rawValue)）。"
        @unknown default: return "系统报告未知网络错误。"
        }
    }
    deinit { connection.cancel() }
}
#endif
