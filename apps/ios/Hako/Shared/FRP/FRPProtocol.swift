import Foundation

struct FRPFailure: Error, LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum FRPStage: String, CaseIterable, Sendable {
    case configuration, transport, tls, multiplexing, login, version, heartbeat, listener, stcp, socks, target
    var title: String {
        switch self {
        case .configuration: return "配置检查"
        case .transport: return "TCP / DNS 建连"
        case .tls: return "TLS 握手 / 证书验证"
        case .multiplexing: return "TCP 多路复用"
        case .login: return "frps Token 登录"
        case .version: return "服务端版本"
        case .heartbeat: return "控制心跳"
        case .listener: return "本地回环监听"
        case .stcp: return "STCP 握手"
        case .socks: return "被访问端 SOCKS5"
        case .target: return "内网 HTTP / HTTPS"
        }
    }
}

enum FRPStepState: String, Sendable { case pending = "未开始", running = "进行中", passed = "已通过", failed = "失败", skipped = "未启用", cancelled = "已停止" }
struct FRPStep: Equatable, Sendable {
    var state: FRPStepState = .pending
    var detail = ""
    var startedAt: Date?
    var elapsed: TimeInterval?
}
struct FRPDiagnosticSnapshot: Equatable, Sendable {
    var revision = 0
    var steps: [FRPStage: FRPStep] = [:]
    var ended: String?
    subscript(_ stage: FRPStage) -> FRPStep { steps[stage] ?? FRPStep() }
}
struct FRPStageFailure: Error, LocalizedError, Sendable {
    let stage: FRPStage
    let detail: String
    var errorDescription: String? { "\(stage.title)：\(detail)" }
}

// One recorder per connection attempt, shared by native transport, visitor and host.
// Synchronous snapshots plus revisions prevent queued UI callbacks from reordering progress.
final class FRPDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var value = FRPDiagnosticSnapshot()
    private let observer: @Sendable (FRPDiagnosticSnapshot) -> Void
    init(observer: @escaping @Sendable (FRPDiagnosticSnapshot) -> Void = { _ in }) { self.observer = observer }
    var snapshot: FRPDiagnosticSnapshot { lock.withLock { value } }
    func set(_ stage: FRPStage, _ state: FRPStepState, _ detail: String = "") {
        let result: FRPDiagnosticSnapshot? = lock.withLock {
            guard value.ended == nil else { return nil }
            var step = value[stage]
            if state == .pending { step = FRPStep() }
            else if state == .running {
                if step.state != .running { step.startedAt = Date() }
                step.elapsed = nil
            }
            else if let start = step.startedAt { step.elapsed = Date().timeIntervalSince(start) }
            step.state = state; step.detail = detail
            value.steps[stage] = step; value.revision += 1
            return value
        }
        if let result { observer(result) }
    }
    func close(_ reason: String) {
        let result = lock.withLock {
            guard value.ended == nil else { return value }
            for stage in FRPStage.allCases where value[stage].state == .running {
                var step = value[stage]; step.state = .cancelled
                if let start = step.startedAt { step.elapsed = Date().timeIntervalSince(start) }
                step.detail = step.detail.isEmpty ? reason : step.detail + "；" + reason
                value.steps[stage] = step
            }
            value.ended = reason; value.revision += 1; return value
        }
        observer(result)
    }
    func run<T: Sendable>(_ stage: FRPStage, timeout: Double? = nil, detail: String = "",
                          operation: @escaping @Sendable () async throws -> T) async throws -> T {
        set(stage, .running, detail)
        do {
            let result: T
            if let timeout { result = try await frpDeadline(timeout, context: stage.title, operation: operation) }
            else { result = try await operation() }
            set(stage, .passed)
            return result
        } catch {
            if error is CancellationError { set(stage, .cancelled, "操作已取消。"); throw error }
            let failure: FRPStageFailure
            if stage == .transport, snapshot[.tls].state == .failed {
                failure = FRPStageFailure(stage: .tls, detail: snapshot[.tls].detail)
            } else if let staged = error as? FRPStageFailure { failure = staged }
            else {
                var detail = Self.message(error)
                if stage == .transport, !snapshot[stage].detail.isEmpty { detail += " 最后状态：\(snapshot[stage].detail)" }
                if stage == .transport, snapshot[.tls].state == .running, snapshot[.transport].state != .passed {
                    detail += " 系统尚未报告 ready；证书回调之前无法单独确认 TCP 与 TLS。"
                }
                failure = FRPStageFailure(stage: stage, detail: detail)
            }
            set(failure.stage, .failed, failure.detail)
            if failure.stage != stage, snapshot[stage].state != .passed { set(stage, .cancelled, "因\(failure.stage.title)失败而停止。") }
            throw failure
        }
    }
    static func message(_ error: Error) -> String {
        if let value = error as? FRPStageFailure { return value.errorDescription! }
        if let value = error as? FRPFailure { return value.message }
        if error is CancellationError { return "操作已取消。" }
        let value = error as NSError
        // Never display localizedDescription/userInfo: they can embed URLs and credentials.
        if value.domain == NSURLErrorDomain {
            let reason: String
            switch value.code {
            case -999: reason = "请求已取消"
            case -1001: reason = "请求超时"
            case -1003, -1006: reason = "目标域名解析失败"
            case -1004: reason = "无法连接内网目标"
            case -1005: reason = "连接中断"
            case -1009: reason = "网络不可用"
            case -1200: reason = "目标 TLS 握手失败"
            case -1201: reason = "目标证书已过期"
            case -1202, -1203: reason = "目标证书不受信任或名称不匹配"
            case -1022: reason = "系统 App Transport Security 拒绝请求"
            default: reason = "HTTP 请求失败"
            }
            return "\(reason)（NSURLErrorDomain \(value.code)）。"
        }
        return "操作失败（系统错误码 \(value.code)）。"
    }
}

// FRP v1 wire format, pinned to frp 0.72.0 and golib 0.8.2.
struct FRPConfiguration: Codable, Equatable, Sendable {
    var serverHost = ""
    var serverPort = 7000
    // An omitted option uses the default (TLS on); false explicitly selects plain TCP.
    var tlsEnabled: Bool?
    var useTLS: Bool {
        get { tlsEnabled ?? true }
        set { tlsEnabled = newValue }
    }
    // Only an explicit false opts out of frps identity verification.
    var tlsVerificationEnabled: Bool?
    var verifyTLSCertificate: Bool {
        get { tlsVerificationEnabled ?? true }
        set { tlsVerificationEnabled = newValue }
    }
    var tlsServerName = ""
    var trustedCAPEM = ""
    var user = ""
    // Exact registered proxy name, including the publishing frpc user's prefix when configured.
    var proxyName = ""
    var token = ""
    var secretKey = ""
    var socksUsername = ""
    var socksPassword = ""
    var tcpMux = true
    var useEncryption = false
    var useCompression = false

    func validate() throws {
        guard !serverHost.isEmpty, !serverHost.contains(where: { $0.isWhitespace }),
              !serverHost.contains("://"), !serverHost.contains("/"), (1...65535).contains(serverPort),
              !proxyName.isEmpty, !token.isEmpty, !secretKey.isEmpty else {
            throw FRPFailure("请填写 frps 主机、有效端口、完整 STCP 名称、Token 和 secretKey。")
        }
        guard !useEncryption, !useCompression else {
            throw FRPFailure("首版仅支持 TCP（可选 TLS）、STCP useEncryption=false、useCompression=false。")
        }
        guard serverHost.utf8.count <= 253,
              token.utf8.count <= 4096, secretKey.utf8.count <= 4096,
              proxyName.utf8.count <= 256, user.utf8.count <= 128, trustedCAPEM.utf8.count <= 65_536 else {
            throw FRPFailure("FRP 配置过长。")
        }
        guard !useTLS || (tlsServerName.utf8.count <= 253 && !tlsServerName.contains(where: { $0.isWhitespace })) else {
            throw FRPFailure("TLS 主机名过长或包含空白。")
        }
        guard socksUsername.isEmpty == socksPassword.isEmpty,
              socksUsername.utf8.count <= 255, socksPassword.utf8.count <= 255 else {
            throw FRPFailure("SOCKS5 用户名与密码须同时填写，每项最多 255 字节。")
        }
    }

    func validateTarget(_ url: URL) throws {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw FRPFailure("测试地址须为不含账号密码的 HTTP 或 HTTPS URL。")
        }
    }
}

enum FRPWire {
    static let version = "0.72.0"
    static let maxPayload = 10_240
    struct Frame: Sendable {
        let type: UInt8
        let payload: Data
        func object() throws -> [String: Any] {
            guard let value = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                throw FRPFailure("FRP 消息不是 JSON 对象。")
            }
            return value
        }
    }
    static func encode(_ type: UInt8, _ object: [String: Any]) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        guard body.count <= maxPayload else { throw FRPFailure("FRP 消息超过长度上限。") }
        var result = Data([type])
        let length = UInt64(body.count)
        for shift in stride(from: 56, through: 0, by: -8) { result.append(UInt8(truncatingIfNeeded: length >> shift)) }
        result.append(body)
        return result
    }
    static func payloadLength(_ header: Data) throws -> Int {
        guard header.count == 9 else { throw FRPFailure("FRP 帧头长度错误。") }
        let length = header.dropFirst().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= UInt64(maxPayload) else { throw FRPFailure("FRP 帧长度无效或超过上限。") }
        return Int(length)
    }
    // Never surface arbitrary server error text: it can contain credentials or configuration.
    static func requireSuccess(_ frame: Frame, type: UInt8, context: String) throws -> [String: Any] {
        guard frame.type == type else { throw FRPFailure("\(context)：意外的 FRP 消息类型，请核对版本及两端 tcpMux 配置。") }
        let object = try frame.object()
        guard object["error"] == nil || object["error"] as? String == "" else {
            let serverError = (object["error"] as? String ?? "").lowercased()
            let reason: String
            if serverError.contains("token") && (serverError.contains("match") || serverError.contains("auth")) {
                reason = "Token 鉴权失败，请核对客户端与 frps 的 Token。"
            } else if serverError.contains("visitor connection of [") && serverError.contains("auth failed") {
                reason = "STCP secretKey 校验失败，请核对两端 secretKey。"
            } else if serverError.contains("visitor connection of [") && serverError.contains("not allowed") {
                reason = "Visitor user 不在被访问端 allowUsers 允许范围内。"
            } else if serverError.contains("custom listener for [") && serverError.contains("doesn't exist") {
                reason = "完整 STCP 名称未注册，请核对 user 前缀、名称及被访问端是否在线。"
            } else { reason = "服务器拒绝请求，请查 frps 对应时间日志（原始服务器文本已隐藏）。" }
            throw FRPFailure("\(context)：\(reason)")
        }
        return object
    }
}

// One reader and one writer per stream. cancel must unblock all pending operations.
protocol FRPStream: AnyObject, Sendable {
    func start() async throws
    func read(maximum: Int) async throws -> Data
    func write(_ data: Data) async throws
    func finishWriting() async throws
    func cancel()
}

extension FRPStream {
    func readExactly(_ count: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            var result = Data()
            while result.count < count {
                try Task.checkCancellation()
                let chunk = try await read(maximum: count - result.count)
                guard !chunk.isEmpty else { throw FRPFailure("连接在完整消息到达前关闭。") }
                guard chunk.count <= count - result.count else { throw FRPFailure("传输返回超长数据。") }
                result.append(chunk)
            }
            return result
        } onCancel: { self.cancel() }
    }
    func readFrame() async throws -> FRPWire.Frame {
        let header = try await readExactly(9)
        let length = try FRPWire.payloadLength(header)
        return try await FRPWire.Frame(type: header[header.startIndex], payload: readExactly(length))
    }
}

func frpDeadline<T: Sendable>(_ seconds: Double, context: String = "FRP 操作", operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw FRPFailure("\(context)超时（\(seconds.formatted()) 秒）。")
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
