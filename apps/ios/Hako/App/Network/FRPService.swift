import Foundation
import Combine
import Network
import UIKit

@MainActor final class FRPService: ObservableObject, FRPHTTPLineAccess {
    static let shared = FRPService()
    @Published private(set) var status = FRPStatus()
    @Published private(set) var localPort: UInt16?
    @Published private(set) var busy = false
    @Published private(set) var targetResult: String?
    @Published private(set) var error: String?
    @Published private(set) var diagnostic = FRPDiagnosticSnapshot()
    private var diagnostics: FRPDiagnostics?
    private let readiness = FRPConnectionReadiness()
    private var connecting = false
    private var foreground = true
    private var visitor: FRPVisitor?
    private var listener: NWListener?
    private var session: URLSession?
    private var operation: Task<Void, Never>?
    private var epoch = UUID()
    private var bridges: [UUID: Task<Void, Never>] = [:]
    private let queue = DispatchQueue(label: "me.stackli.hako.frp.listener")
    private static let storage = SecureStorage.namespace("me.stackli.hako.frp")

    func load() throws -> FRPConfiguration {
        guard let data = try Self.storage.read(account: "configuration") else { return FRPConfiguration() }
        return try JSONDecoder().decode(FRPConfiguration.self, from: data)
    }
    func save(_ configuration: FRPConfiguration) throws {
        try configuration.validate()
        try Self.storage.save(JSONEncoder().encode(configuration), account: "configuration", accessibility: .whenUnlocked)
        disconnect()
    }
    func connect() {
        if UIApplication.shared.applicationState == .active { foreground = true }
        guard foreground, UIApplication.shared.applicationState != .background else { error = "FRP 仅在应用前台连接。"; return }
        disconnect()
        let current = epoch
        readiness.begin(current); connecting = true
        let trace = FRPDiagnostics { [weak self] value in
            Task { @MainActor in
                guard let self, self.epoch == current, value.revision > self.diagnostic.revision else { return }
                self.diagnostic = value
            }
        }
        diagnostics = trace; diagnostic = trace.snapshot
        busy = true; error = nil
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let configuration: FRPConfiguration
                do { configuration = try load() }
                catch { throw FRPStageFailure(stage: .configuration, detail: "无法读取 Keychain 配置，请解锁设备后重试。") }
                let engine = FRPVisitor(factory: { try FRPNetworkStream(configuration: $0, diagnostics: trace) }, diagnostics: trace, timingObserver: { sample in
                    FRPConnectionTimingStore.shared.record(sample)
                    HakoLog.record(.hako, .info, "FRP 分阶段耗时", detail: sample.detail)
                }, observer: { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.epoch == current, value.revision > self.status.revision else { return }
                        self.status = value
                        if let failure = value.failure, !value.loggedIn {
                            self.readiness.complete(current, .failure(FRPHTTPUnavailable(message: failure)))
                            self.disconnect(preservingDiagnostics: true); self.error = failure
                        }
                    }
                })
                visitor = engine
                try await engine.connect(configuration)
                try Task.checkCancellation()
                guard epoch == current else { throw CancellationError() }
                trace.set(.listener, .running, "绑定本机 IPv4 回环随机端口，等待监听就绪。")
                do {
                    try await startListener(engine: engine, epoch: current)
                    trace.set(.listener, .passed, localPort.map { "127.0.0.1:\($0)" } ?? "监听就绪")
                } catch {
                    let failure = FRPStageFailure(stage: .listener, detail: Self.localError(error))
                    trace.set(.listener, .failed, failure.detail); throw failure
                }
                try Task.checkCancellation()
                guard epoch == current, let port = localPort else { throw CancellationError() }
                session = try FRPHTTPSession.make(port: port, configuration: configuration)
                // SOCKS negotiation traverses the remote SOCKS5 plugin. A visitor response alone is insufficient.
                do {
                    try await engine.probeSOCKS()
                    await engine.startPrewarming()
                    let verified = await engine.status
                    if epoch == current { status = verified; readiness.complete(current, .success(current)) }
                } catch {
                    if epoch == current {
                        let detail = FRPVisitor.safeMessage(error)
                        self.error = detail
                        readiness.complete(current, .failure(FRPHTTPUnavailable(message: "FRP 已配置，但 STCP / SOCKS5 验证失败：\(detail)")))
                    }
                }
                if epoch == current { busy = false; connecting = false; operation = nil }
            } catch {
                if epoch == current {
                    if let failure = error as? FRPStageFailure { trace.set(failure.stage, .failed, failure.detail) }
                    trace.close(error is CancellationError ? "连接已取消" : "连接失败，资源已释放")
                    readiness.complete(current, .failure(FRPHTTPUnavailable(message: "FRP 已配置，但连接失败：\(FRPVisitor.safeMessage(error))")))
                    disconnect(preservingDiagnostics: true); self.error = FRPVisitor.safeMessage(error)
                }
            }
        }
    }
    func disconnect(preservingDiagnostics: Bool = false, reason: String? = nil) {
        readiness.stop(FRPHTTPUnavailable(message: reason ?? "FRP 连接已断开，请重试。"))
        diagnostics?.close(reason ?? (preservingDiagnostics ? "连接已关闭，保留本次诊断" : "已断开 / 取消，保留本次诊断"))
        if let diagnostics { diagnostic = diagnostics.snapshot }
        diagnostics = nil
        epoch = UUID()
        operation?.cancel(); operation = nil
        session?.invalidateAndCancel(); session = nil
        listener?.cancel(); listener = nil; localPort = nil
        for task in bridges.values { task.cancel() }; bridges.removeAll()
        if let visitor { Task { await visitor.disconnect() } }; visitor = nil
        status = FRPStatus(); busy = false; connecting = false; targetResult = nil
    }
    // No background mode or background reconnection. Foreground demand is explicit.
    func enteredBackground() {
        foreground = false
        disconnect(reason: "应用进入后台，FRP 已断开；回到前台使用时按需连接")
    }
    func enteredForeground() { foreground = true }

    func prepareConnection() async throws -> UUID {
        try Task.checkCancellation()
        // Scene callbacks and child .task callbacks may be scheduled in either order.
        if UIApplication.shared.applicationState == .active { foreground = true }
        guard foreground, UIApplication.shared.applicationState != .background else { throw FRPHTTPUnavailable(message: "应用已进入后台，FRP 连接已停止。") }
        if status.socksReachable, let id = try? await connectionID() {
            await visitor?.startPrewarming()
            return id
        }
        if !connecting {
            let configuration: FRPConfiguration
            do { configuration = try load() }
            catch { throw FRPHTTPUnavailable(message: "无法读取已保存的 FRP 配置，请解锁设备后重试。") }
            do { try configuration.validate() }
            catch { throw FRPHTTPUnavailable(message: "FRP 配置未完成，请在“设置 → 网络配置 → FRP 配置”保存配置。\(FRPVisitor.safeMessage(error))") }
            connect()
        }
        let current = epoch
        let id = try await readiness.wait(for: current)
        try Task.checkCancellation()
        guard try await connectionID() == id else { throw FRPHTTPUnavailable(message: "FRP 连接已变更，请刷新重试。") }
        return id
    }

    func connectionID() async throws -> UUID {
        try Task.checkCancellation()
        guard foreground, UIApplication.shared.applicationState != .background,
              session != nil, localPort != nil, status.loggedIn else {
            throw FRPHTTPUnavailable(message: "FRP 当前未连接；请刷新以按已保存的配置重新连接。")
        }
        return epoch
    }

    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) async throws -> (Data, URLResponse) {
        guard try await self.connectionID() == connectionID, let session else {
            throw FRPHTTPUnavailable(message: "FRP 连接已变更，请刷新当前页面后重新操作。")
        }
        let result = try await HTTPTransport.routedData(for: request, secrets: secrets) { request in
            try await FRPHTTPSession.data(for: request, using: session, responseLimit: 4 * 1024 * 1024)
        }
        try Task.checkCancellation()
        guard epoch == connectionID else { throw CancellationError() }
        return result
    }

    func lines(for request: URLRequest, connectionID: UUID,
               receive: @escaping @Sendable (String) async throws -> Void) async throws {
        guard try await self.connectionID() == connectionID, let session else {
            throw FRPHTTPUnavailable(message: "FRP 连接已变更，请重新连接实时数据。")
        }
        guard let url = request.url else { throw FRPFailure("请求地址无效。") }
        try FRPConfiguration().validateTarget(url)
        guard request.value(forHTTPHeaderField: "X-Proxy") == nil else { throw FRPFailure("FRP 不能混用其他 HTTP 代理。") }
        let configuration = session.configuration
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        let streamSession = URLSession(configuration: configuration, delegate: FRPHTTPDelegate(), delegateQueue: nil)
        defer { streamSession.invalidateAndCancel() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                guard let service = self else { throw CancellationError() }
                try await HakoHTTPLineStream.read(request, session: streamSession) { line in
                    guard try await service.connectionID() == connectionID else { throw CancellationError() }
                    try await receive(line)
                }
            }
            group.addTask { [weak self] in
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    guard let self, try await self.connectionID() == connectionID else { throw CancellationError() }
                }
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func startListener(engine: FRPVisitor, epoch current: UUID) async throws {
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.epoch == current, self.bridges.count < 32 else { connection.cancel(); return }
                let id = UUID(), stream = FRPNetworkStream(connection: connection)
                let clientPort: UInt16?
                if case .hostPort(_, let port) = connection.endpoint { clientPort = port.rawValue } else { clientPort = nil }
                self.bridges[id] = Task { [weak self] in
                    await engine.forward(stream, localPort: clientPort)
                    self?.bridges.removeValue(forKey: id)
                }
            }
        }
        try await frpDeadline(10, context: "本地回环监听") {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    let once = FRPListenerReady(continuation)
                    listener.stateUpdateHandler = { state in
                        switch state {
                        case .ready: once.resume(.success(()))
                        case .failed(let error): once.resume(.failure(error))
                        case .cancelled: once.resume(.failure(CancellationError()))
                        default: break
                        }
                    }
                    listener.start(queue: self.queue)
                }
            } onCancel: { listener.cancel() }
        }
        guard epoch == current, let port = listener.port else { listener.cancel(); throw CancellationError() }
        localPort = port.rawValue
        // Keep failures after .ready observable without retaining the readiness continuation.
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { @MainActor in
                    guard let self, self.epoch == current else { return }
                    let detail = Self.localError(error)
                    self.diagnostics?.set(.listener, .failed, detail)
                    self.disconnect(preservingDiagnostics: true); self.error = "本地回环监听：\(detail)"
                }
            }
        }
    }
    func test(_ text: String) {
        guard !busy else { return }
        guard let session, let url = URL(string: text) else { error = "请先连接，再填写有效的内网测试 URL。"; return }
        do { try FRPConfiguration().validateTarget(url) } catch {
            self.error = FRPVisitor.safeMessage(error)
            diagnostics?.set(.target, .failed, self.error ?? "测试地址无效。")
            return
        }
        busy = true; error = nil; targetResult = nil
        let current = epoch
        let trace = diagnostics
        trace?.set(.target, .pending, "等待 STCP 和 SOCKS5 检查通过。")
        operation = Task {
            do {
                if let visitor {
                    try await visitor.probeSOCKS()
                }
                try Task.checkCancellation()
                guard epoch == current else { return }
                let (body, response) = try await (trace ?? FRPDiagnostics()).run(.target, timeout: 30, detail: "通过 SOCKS5 访问原始 URL，保留目标 Host 和 TLS 验证。") {
                    try await FRPHTTPSession.data(for: URLRequest(url: url), using: session)
                }
                guard epoch == current, let http = response as? HTTPURLResponse else { return }
                targetResult = "收到内网目标 HTTP \(http.statusCode) · \(body.count) 字节"
                trace?.set(.target, .passed, targetResult!)
            } catch {
                if epoch == current { self.error = FRPVisitor.safeMessage(error) }
            }
            if epoch == current { busy = false; operation = nil }
        }
    }
    private static func localError(_ error: Error) -> String {
        if let error = error as? NWError { return FRPNetworkStream.networkMessage(error) }
        return FRPVisitor.safeMessage(error)
    }
}

private final class FRPListenerReady: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }
    func resume(_ result: Result<Void, Error>) {
        lock.withLock { let value = continuation; continuation = nil; value?.resume(with: result) }
    }
}

// Explicit FRP route, independent of the host's other HTTP routes.
enum FRPHTTPSession {
    static func make(port: UInt16, configuration: FRPConfiguration) throws -> URLSession {
        guard port > 0 else { throw FRPFailure("本地 STCP 入口未监听。") }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = []
        var proxy = Network.ProxyConfiguration(socksv5Proxy: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!))
        proxy.allowFailover = false
        if !configuration.socksUsername.isEmpty { proxy.applyCredential(username: configuration.socksUsername, password: configuration.socksPassword) }
        config.proxyConfigurations = [proxy]
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: FRPHTTPDelegate(), delegateQueue: nil)
    }
    static func data(for request: URLRequest, using session: URLSession, responseLimit: Int = 1024 * 1024) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw FRPFailure("请求地址无效。") }
        try FRPConfiguration().validateTarget(url)
        guard request.value(forHTTPHeaderField: "X-Proxy") == nil else {
            throw FRPFailure("FRP 请求不能同时指定其他 HTTP 代理。")
        }
        // Preserve original URL/Host/SNI and default URLSession target TLS verification.
        let (bytes, response) = try await session.bytes(for: HakoHTTPUserAgent.applying(to: request))
        // Fixed router interface metadata and random request ID; never a URL/body.
        bytes.task.taskDescription = HTTPTransport.logContext.get()
        defer { bytes.task.cancel() }
        var body = Data()
        for try await byte in bytes {
            guard body.count < responseLimit else { throw FRPFailure("FRP 响应超过允许长度，已停止读取。") }
            body.append(byte)
        }
        return (body, response)
    }
}

private final class FRPHTTPDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        func milliseconds(_ start: Date?, _ end: Date?) -> String {
            guard let start, let end, end >= start else { return "未报告" }
            return String(format: "%.0f ms", end.timeIntervalSince(start) * 1000)
        }
        var lines = task.taskDescription.map { [$0] } ?? []
        lines.append("系统任务总耗时：\(String(format: "%.0f ms", metrics.taskInterval.duration * 1000))")
        for (index, transaction) in metrics.transactionMetrics.prefix(8).enumerated() {
            lines.append("事务 \(index + 1)：连接复用=\(transaction.isReusedConnection ? "是" : "否")；代理=\(transaction.isProxyConnection ? "是" : "否")")
            lines.append("本机客户端端口：\(transaction.localPort.map(String.init) ?? "未报告")（用于关联隧道日志）")
            lines.append("系统连接阶段：\(milliseconds(transaction.connectStartDate, transaction.connectEndDate))；发请求至首字节：\(milliseconds(transaction.requestStartDate, transaction.responseStartDate))；接收响应：\(milliseconds(transaction.responseStartDate, transaction.responseEndDate))")
        }
        lines.append("STCP / SOCKS5 分项请看同时间的“FRP 分阶段耗时”日志；每条日志对应一条目标 TCP 连接，不能假定与 HTTP 请求一一对应。")
        // Numeric timings and booleans only: never record URLs, headers or credentials.
        HakoLog.record(.hako, .info, metrics.taskInterval.duration >= 0.5 ? "FRP 慢请求耗时" : "FRP 请求系统耗时", detail: lines.joined(separator: "\n"))
    }
}
