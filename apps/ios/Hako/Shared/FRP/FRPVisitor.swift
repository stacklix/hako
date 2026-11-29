import Foundation

actor FRPControlChannel {
    private let stream: any FRPStream
    private let key: Data
    private var writer: FRPCFB?
    private var reader: FRPCFB?
    init(stream: any FRPStream, token: String) throws { self.stream = stream; key = try FRPCrypto.key(token) }

    func heartbeat(token: String) async throws {
        let timestamp = Int64(Date().timeIntervalSince1970)
        // Extra heartbeat auth fields are accepted by the pinned 0.72.0 release.
        let ping = try FRPWire.encode(0x68, ["timestamp": timestamp, "privilege_key": FRPCrypto.authKey(token, timestamp: timestamp)])
        var output = Data()
        if writer == nil {
            let iv = try FRPCrypto.randomIV()
            writer = try FRPCFB(key: key, iv: iv, encrypt: true)
            output.append(iv)
        }
        output.append(try writer!.update(ping))
        try await stream.write(output)
        if reader == nil {
            let iv = try await stream.readExactly(16)
            reader = try FRPCFB(key: key, iv: iv, encrypt: false)
        }
        let header = try reader!.update(await stream.readExactly(9))
        let length = try FRPWire.payloadLength(header)
        let payload = try reader!.update(await stream.readExactly(length))
        _ = try FRPWire.requireSuccess(.init(type: header[header.startIndex], payload: payload), type: 0x34, context: "FRP 心跳")
    }
}

struct FRPStatus: Equatable, Sendable {
    var revision: UInt64 = 0
    var loggedIn = false
    var stcpAccepted = false
    var socksReachable = false
    var failure: String?
}

actor FRPVisitor {
    typealias Factory = @Sendable (FRPConfiguration) throws -> any FRPStream
    typealias Observer = @Sendable (FRPStatus) -> Void
    struct Tunnel: Sendable { let id: UUID; let stream: any FRPStream; var preauthenticated = false }
    private let factory: Factory
    private let observer: Observer
    private let timingObserver: FRPConnectionTimings.Observer
    private let diagnostics: FRPDiagnostics
    private let handshakeTimeout: Double
    private let heartbeatInterval: Double
    private var generation = UUID()
    private var configuration: FRPConfiguration?
    private var control: (any FRPStream)?
    private var multiplexer: FRPYamuxSession?
    private var warmTunnels: [UUID: Tunnel] = [:]
    private var warmExpiry: [UUID: Task<Void, Never>] = [:]
    private var warming: [UUID: Task<Void, Never>] = [:]
    private var warmWaiters: [UUID: (local: any FRPStream, continuation: CheckedContinuation<Tunnel, Error>, timeout: Task<Void, Never>)] = [:]
    private var warmWaitOrder: [UUID] = []
    private let warmIdleTimeout: Double
    private var prewarmingEnabled = false
    private var runID = ""
    private var heartbeat: Task<Void, Never>?
    private var tunnels: [UUID: [any FRPStream]] = [:]
    private(set) var status = FRPStatus()
    private var statusRevision: UInt64 = 0

    init(factory: @escaping Factory, handshakeTimeout: Double = 10, heartbeatInterval: Double = 15,
         diagnostics: FRPDiagnostics = FRPDiagnostics(), warmIdleTimeout: Double = 30, timingObserver: @escaping FRPConnectionTimings.Observer = { _ in }, observer: @escaping Observer = { _ in }) {
        self.factory = factory; self.observer = observer; self.timingObserver = timingObserver
        self.diagnostics = diagnostics
        self.handshakeTimeout = handshakeTimeout; self.heartbeatInterval = heartbeatInterval; self.warmIdleTimeout = warmIdleTimeout
    }
    deinit {
        for task in warming.values { task.cancel() }; for task in warmExpiry.values { task.cancel() }
        heartbeat?.cancel(); control?.cancel(); multiplexer?.cancel()
        for connections in tunnels.values { for stream in connections { stream.cancel() } }
    }
    private func publish() { statusRevision &+= 1; status.revision = statusRevision; observer(status) }

    func connect(_ configuration: FRPConfiguration) async throws {
        disconnect()
        let epoch = generation
        self.configuration = configuration
        do {
            diagnostics.set(.configuration, .running)
            try configuration.validate()
            let physical = try factory(configuration)
            diagnostics.set(.configuration, .passed)
            if !configuration.useTLS { diagnostics.set(.tls, .skipped, "已明确选择不启用 TLS。") }
            else { diagnostics.set(.tls, .running, "与 TCP 一起建立；系统尚未报告握手完成。") }
            control = physical
            try await diagnostics.run(.transport, timeout: handshakeTimeout,
                detail: configuration.useTLS ? "等待 Network.framework ready；在证书回调前无法单独确认 TCP 与 TLS。" : "解析主机并连接 frps TCP 端口。") {
                try await physical.start()
            }
            if configuration.useTLS {
                diagnostics.set(.tls, .passed, configuration.verifyTLSCertificate
                    ? "TLS 握手完成，frps 证书已验证。"
                    : "TLS 握手完成；证书校验已关闭（仅加密，不验证 frps 身份）。")
            }
            let stream: any FRPStream
            if configuration.tcpMux {
                let mux = FRPYamuxSession(physical: physical, onFailure: { [weak self] error in
                    guard !(error is CancellationError) else { return }
                    Task { await self?.controlFailed(FRPStageFailure(stage: .multiplexing, detail: Self.safeMessage(error)), epoch: epoch) }
                })
                multiplexer = mux
                stream = try await diagnostics.run(.multiplexing, timeout: handshakeTimeout, detail: "发送 yamux SYN，等待 frps ACK。") {
                    try await mux.start(physicalStarted: true)
                    // The initial diagnostic proves mux negotiation. Subsequent
                    // visitor streams pipeline their STCP request behind SYN.
                    return try await mux.openStream(waitForACK: true)
                }
                guard epoch == generation else { stream.cancel(); throw CancellationError() }
            } else { diagnostics.set(.multiplexing, .skipped, "tcpMux = false"); stream = physical }
            control = stream
            let login = try await diagnostics.run(.login, timeout: handshakeTimeout, detail: "发送 Login，等待 LoginResp。") {
                let timestamp = Int64(Date().timeIntervalSince1970)
                try await stream.write(FRPWire.encode(0x6f, ["version": FRPWire.version, "os": "ios", "arch": "arm64",
                    "user": configuration.user, "timestamp": timestamp, "pool_count": 0,
                    "privilege_key": FRPCrypto.authKey(configuration.token, timestamp: timestamp)]))
                let reply = try FRPWire.requireSuccess(await stream.readFrame(), type: 0x31, context: "frps 登录")
                guard let id = reply["run_id"] as? String, !id.isEmpty else { throw FRPFailure("frps 登录未返回 run_id。") }
                return (id, reply["version"] as? String ?? "")
            }
            diagnostics.set(.version, .running)
            // Display only a bounded numeric version, never arbitrary server text.
            let version = login.1
            let displayVersion = !version.isEmpty && version.count <= 32 && version.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) ? version : "未返回有效版本"
            guard version == FRPWire.version else {
                let failure = FRPStageFailure(stage: .version, detail: "服务端 \(displayVersion)；当前适配和验收基线为 \(FRPWire.version)，其他版本暂不承诺兼容。")
                diagnostics.set(.version, .failed, failure.detail)
                throw failure
            }
            diagnostics.set(.version, .passed, displayVersion)
            try Task.checkCancellation()
            guard epoch == generation else { throw CancellationError() }
            runID = login.0
            let channel = try FRPControlChannel(stream: stream, token: configuration.token)
            // Prove the post-login cipher and heartbeat before exposing the listener.
            try await diagnostics.run(.heartbeat, timeout: handshakeTimeout, detail: "验证控制通道加密并等待首个 Pong。") { try await channel.heartbeat(token: configuration.token) }
            guard epoch == generation else { throw CancellationError() }
            status.loggedIn = true; publish()
            heartbeat = Task { [weak self, heartbeatInterval, handshakeTimeout] in
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(heartbeatInterval))
                        try await self?.diagnostics.run(.heartbeat, timeout: handshakeTimeout, detail: "等待周期性 Pong。") { try await channel.heartbeat(token: configuration.token) }
                    }
                } catch {
                    await self?.controlFailed(error, epoch: epoch)
                }
            }
        } catch {
            if epoch == generation {
                if diagnostics.snapshot[.configuration].state == .running { diagnostics.set(.configuration, .failed, Self.safeMessage(error)) }
                diagnostics.close(error is CancellationError ? "连接已取消" : "连接失败，资源已释放")
                disconnect(); status.failure = Self.safeMessage(error); publish()
            }
            throw error
        }
    }

    func disconnect() {
        generation = UUID()
        prewarmingEnabled = false; for task in warming.values { task.cancel() }; warming.removeAll()
        for waiter in warmWaiters.values { waiter.timeout.cancel(); waiter.local.cancel(); waiter.continuation.resume(throwing: CancellationError()) }; warmWaiters.removeAll(); warmWaitOrder.removeAll()
        for task in warmExpiry.values { task.cancel() }; warmExpiry.removeAll(); warmTunnels.removeAll()
        heartbeat?.cancel(); heartbeat = nil
        control?.cancel(); control = nil
        multiplexer?.cancel(); multiplexer = nil
        for connections in tunnels.values { for stream in connections { stream.cancel() } }
        tunnels.removeAll(); runID = ""; configuration = nil
        status = FRPStatus(); publish()
    }
    private func controlFailed(_ error: Error, epoch: UUID) {
        guard epoch == generation else { return }
        if let failure = error as? FRPStageFailure { diagnostics.set(failure.stage, .failed, failure.detail) }
        else { diagnostics.set(.heartbeat, .failed, Self.safeMessage(error)) }
        diagnostics.close("控制连接已断开，资源已释放")
        disconnect(); status.failure = Self.safeMessage(error); publish()
    }
    static func safeMessage(_ error: Error) -> String {
        FRPDiagnostics.message(error)
    }

    func openTunnel(local: (any FRPStream)? = nil, diagnose: Bool = false, timing: FRPConnectionTimings? = nil, quiet: Bool = false) async throws -> Tunnel {
        guard status.loggedIn, let configuration, !runID.isEmpty else { local?.cancel(); throw FRPFailure("frps 尚未登录。") }
        guard tunnels.count < 32 else { local?.cancel(); throw FRPFailure("STCP 并发连接已达上限。") }
        let epoch = generation
        let id = UUID()
        tunnels[id] = local.map { [$0] } ?? []
        let stream: any FRPStream
        if diagnose {
            diagnostics.set(.socks, .pending, "等待 STCP 握手通过。")
            diagnostics.set(.stcp, .running, "创建 visitor 通道并等待 NewVisitorConnResp。")
        }
        timing?.begin("channel")
        do {
            if let multiplexer { stream = try await multiplexer.openStream() }
            else { stream = try factory(configuration) }
            guard epoch == generation else { stream.cancel(); throw CancellationError() }
        } catch {
            release(id)
            if !quiet, epoch == generation, !(error is CancellationError) { diagnostics.set(.stcp, .failed, Self.safeMessage(error)) }
            throw error
        }
        tunnels[id, default: []].insert(stream, at: 0)
        let currentRunID = runID
        do {
            try await frpDeadline(handshakeTimeout, context: "STCP visitor 建连 / 握手") {
                try await stream.start()
                timing?.end("channel")
                timing?.begin("stcp")
                let timestamp = Int64(Date().timeIntervalSince1970)
                try await stream.write(FRPWire.encode(0x76, ["run_id": currentRunID, "proxy_name": configuration.proxyName,
                    "timestamp": timestamp, "sign_key": FRPCrypto.authKey(configuration.secretKey, timestamp: timestamp),
                    "use_encryption": false, "use_compression": false]))
                let reply = try FRPWire.requireSuccess(await stream.readFrame(), type: 0x33, context: "STCP 握手")
                guard reply["proxy_name"] as? String == configuration.proxyName else { throw FRPFailure("STCP 响应名称不匹配。") }
            }
            try Task.checkCancellation()
            guard epoch == generation else { throw CancellationError() }
            timing?.end("stcp")
            status.stcpAccepted = true; publish()
            if diagnose { diagnostics.set(.stcp, .passed, "frps 已接受 visitor；尚不代表 SOCKS5 可达。") }
            return Tunnel(id: id, stream: stream)
        } catch {
            release(id)
            if !quiet, epoch == generation, !(error is CancellationError) { diagnostics.set(.stcp, .failed, Self.safeMessage(error)) }
            if !quiet, epoch == generation { status.stcpAccepted = false; status.socksReachable = false; status.failure = Self.safeMessage(error); publish() }
            throw error
        }
    }
    // At most four authenticated STCP channels. They are not connected to any
    // target and carry no application data. Idle slots expire without a refill
    // loop; disconnect/background cancels preparation, queued callers and slots.
    func startPrewarming() {
        guard status.socksReachable else { return }
        prewarmingEnabled = true; refillWarmTunnels()
    }
    private func refillWarmTunnels() {
        guard prewarmingEnabled, status.loggedIn, multiplexer != nil else { return }
        let epoch = generation
        while warmTunnels.count + warming.count < 4, tunnels.count < 32 {
            let ticket = UUID()
            warming[ticket] = Task { [weak self] in
                await self?.fillWarmTunnel(epoch: epoch, ticket: ticket)
            }
        }
    }
    private func fillWarmTunnel(epoch: UUID, ticket: UUID) async {
        var failure: Error = FRPFailure("FRP 预建立未能完成，请刷新重试。")
        var completed = false
        defer {
            if epoch == generation {
                warming.removeValue(forKey: ticket)
                if completed, !warmWaiters.isEmpty { refillWarmTunnels() }
                if warming.isEmpty, warmTunnels.isEmpty, !warmWaiters.isEmpty {
                    let waiting = warmWaiters; warmWaiters.removeAll(); warmWaitOrder.removeAll()
                    for waiter in waiting.values { waiter.timeout.cancel(); waiter.continuation.resume(throwing: failure) }
                }
            }
        }
        guard epoch == generation, !Task.isCancelled, prewarmingEnabled, let configuration else { return }
        let timing = FRPConnectionTimings(multiplexed: true, purpose: "STCP / SOCKS5 预建立", observer: timingObserver)
        do {
            var tunnel = try await openTunnel(timing: timing, quiet: true)
            let stream = tunnel.stream
            do {
                try await frpDeadline(handshakeTimeout, context: "预建立 SOCKS5 鉴权") {
                    try await FRPSOCKS.authenticate(stream, configuration: configuration, timing: timing)
                }
                tunnel.preauthenticated = true
            } catch { release(tunnel.id); throw error }
            guard epoch == generation, !Task.isCancelled else { release(tunnel.id); return }
            timing.finish(failed: false, status: "STCP / SOCKS5 鉴权预建立完成；尚未发送目标 CONNECT")
            completed = true
            if let ticket = warmWaitOrder.first, let waiter = warmWaiters.removeValue(forKey: ticket) {
                warmWaitOrder.removeFirst(); waiter.timeout.cancel()
                tunnels[tunnel.id, default: []].append(waiter.local)
                waiter.continuation.resume(returning: tunnel)
            } else {
                warmTunnels[tunnel.id] = tunnel
                let id = tunnel.id
                warmExpiry[id] = Task { [weak self, warmIdleTimeout] in
                    do { try await Task.sleep(for: .seconds(warmIdleTimeout)) } catch { return }
                    await self?.expireWarmTunnel(id, epoch: epoch)
                }
            }
        } catch { failure = error; timing.finish(failed: true) }
    }
    private func expireWarmTunnel(_ id: UUID, epoch: UUID) {
        guard epoch == generation, warmTunnels[id] != nil else { return }
        release(id) // Expiry alone does not create more idle traffic.
    }
    private func cancelWarmWaiter(_ ticket: UUID, error: Error = CancellationError()) {
        guard let waiter = warmWaiters.removeValue(forKey: ticket) else { return }
        warmWaitOrder.removeAll { $0 == ticket }; waiter.timeout.cancel()
        waiter.continuation.resume(throwing: error)
    }
    private func waitForWarmTunnel(local: any FRPStream) async throws -> Tunnel {
        let ticket = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard status.loggedIn, !warming.isEmpty, warmWaiters.count < 32 else { throw FRPFailure("FRP 预建立通道不可用。") }
            return try await withCheckedThrowingContinuation { continuation in
                // Actor-owned timeout races atomically with handoff. A task-group
                // deadline could otherwise discard an already-returned resource.
                let timeout = Task { [weak self, handshakeTimeout] in
                    do { try await Task.sleep(for: .seconds(handshakeTimeout)) } catch { return }
                    await self?.cancelWarmWaiter(ticket, error: FRPFailure("等待预建立通道超时。"))
                }
                warmWaitOrder.append(ticket); warmWaiters[ticket] = (local, continuation, timeout)
            }
        } onCancel: { Task { await self.cancelWarmWaiter(ticket) } }
    }
    private func takeTunnel(local: any FRPStream, timing: FRPConnectionTimings) async throws -> Tunnel {
        if let id = warmTunnels.keys.first, let tunnel = warmTunnels.removeValue(forKey: id) {
            warmExpiry.removeValue(forKey: id)?.cancel()
            tunnels[id, default: []].append(local)
            timing.usedPrewarmedTunnel(); refillWarmTunnels()
            return tunnel
        }
        refillWarmTunnels()
        if !warming.isEmpty {
            timing.begin("poolWait")
            let tunnel = try await waitForWarmTunnel(local: local)
            do { try Task.checkCancellation() } catch { release(tunnel.id); throw error }
            timing.end("poolWait"); timing.usedPrewarmedTunnel(waited: true); refillWarmTunnels()
            return tunnel
        }
        return try await openTunnel(local: local, timing: timing)
    }
    func release(_ id: UUID) {
        warmTunnels.removeValue(forKey: id); warmExpiry.removeValue(forKey: id)?.cancel()
        for stream in tunnels.removeValue(forKey: id) ?? [] { stream.cancel() }
    }

    func probeSOCKS() async throws {
        guard let configuration else { throw FRPFailure("请先连接 frps。") }
        let epoch = generation
        let tunnel = try await openTunnel(diagnose: true)
        defer { release(tunnel.id) }
        do {
            try await diagnostics.run(.socks, timeout: handshakeTimeout, detail: "等待 SOCKS5 方法选择及用户名 / 密码鉴权。") { try await FRPSOCKS.authenticate(tunnel.stream, configuration: configuration) }
            guard epoch == generation else { throw CancellationError() }
            status.socksReachable = true; status.failure = nil; publish()
        } catch {
            if epoch == generation { status.socksReachable = false; status.failure = Self.safeMessage(error); publish() }
            throw error
        }
    }

    // Backpressure: one bounded read followed by one acknowledged write per direction.
    // EOF half-closes the other writer; its reverse direction drains before both close.
    func forward(_ local: any FRPStream, localPort: UInt16? = nil) async {
        let timing = FRPConnectionTimings(multiplexed: multiplexer != nil, localPort: localPort, observer: timingObserver)
        var failed = true
        defer { timing.finish(failed: failed) }
        do {
            try await local.start()
            let tunnel = try await takeTunnel(local: local, timing: timing)
            defer { release(tunnel.id) }
            if tunnel.preauthenticated {
                guard let configuration else { throw CancellationError() }
                try await frpDeadline(handshakeTimeout, context: "本机 SOCKS5 鉴权") {
                    try await FRPSOCKS.acceptLocal(local, configuration: configuration, timing: timing)
                }
            }
            try await relay(local, tunnel: tunnel, timing: timing)
            failed = false
        } catch { local.cancel() }
    }
    private func relay(_ local: any FRPStream, tunnel: Tunnel, timing: FRPConnectionTimings) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await Self.copy(local, to: tunnel.stream, timing: timing, upstream: true) }
            group.addTask { try await Self.copy(tunnel.stream, to: local, timing: timing, upstream: false) }
            do { while try await group.next() != nil {} }
            catch { local.cancel(); tunnel.stream.cancel(); group.cancelAll(); throw error }
        }
    }
    private static func copy(_ from: any FRPStream, to: any FRPStream,
                             timing: FRPConnectionTimings, upstream: Bool) async throws {
        while true {
            let data = try await frpDeadline(90) { try await from.read(maximum: 64 * 1024) }
            if data.isEmpty { try await to.finishWriting(); return }
            timing.observe(data, upstream: upstream)
            try await frpDeadline(30) { try await to.write(data) }
        }
    }
    func activeTunnelCount() -> Int { tunnels.count }
    func warmPoolCounts() -> (idle: Int, preparing: Int, waiting: Int) { (warmTunnels.count, warming.count, warmWaiters.count) }
}

enum FRPSOCKS {
    static func authenticate(_ stream: any FRPStream, configuration: FRPConfiguration, timing: FRPConnectionTimings? = nil) async throws {
        let password = !configuration.socksUsername.isEmpty
        let greeting = Data([5, 1, password ? 2 : 0])
        timing?.observe(greeting, upstream: true)
        try await stream.write(greeting)
        let reply = try await stream.readExactly(2)
        timing?.observe(reply, upstream: false)
        guard reply == Data([5, password ? 2 : 0]) else { throw FRPFailure("被访问端 SOCKS5 未接受指定鉴权方式。") }
        if password {
            let username = Data(configuration.socksUsername.utf8), secret = Data(configuration.socksPassword.utf8)
            let authentication = Data([1, UInt8(username.count)]) + username + Data([UInt8(secret.count)]) + secret
            timing?.observe(authentication, upstream: true)
            try await stream.write(authentication)
            let response = try await stream.readExactly(2)
            timing?.observe(response, upstream: false)
            guard response == Data([1, 0]) else { throw FRPFailure("被访问端 SOCKS5 用户名或密码错误。") }
        }
    }
    // Only a preauthenticated remote socket uses this local SOCKS5 front end.
    // It checks the same host-owned credentials, then relays CONNECT and all target
    // bytes unchanged. A cold tunnel continues to relay SOCKS5 transparently.
    static func acceptLocal(_ stream: any FRPStream, configuration: FRPConfiguration, timing: FRPConnectionTimings) async throws {
        let header = try await stream.readExactly(2)
        guard header[0] == 5, header[1] > 0 else { throw FRPFailure("本机 SOCKS5 方法请求无效。") }
        let methods = try await stream.readExactly(Int(header[1]))
        timing.observe(header + methods, upstream: true)
        let method: UInt8 = configuration.socksUsername.isEmpty ? 0 : 2
        guard methods.contains(method) else {
            try await stream.write(Data([5,255])); throw FRPFailure("本机 SOCKS5 未提供所需鉴权方式。")
        }
        let selection = Data([5,method])
        timing.observe(selection, upstream: false); try await stream.write(selection)
        if method == 2 {
            let prefix = try await stream.readExactly(2)
            guard prefix[0] == 1 else { throw FRPFailure("本机 SOCKS5 密码鉴权格式无效。") }
            let username = try await stream.readExactly(Int(prefix[1]))
            let length = try await stream.readExactly(1)
            let password = try await stream.readExactly(Int(length[0]))
            timing.observe(prefix + username + length + password, upstream: true)
            let accepted = matches(username, Data(configuration.socksUsername.utf8))
                && matches(password, Data(configuration.socksPassword.utf8))
            let result = Data([1,accepted ? 0 : 1])
            timing.observe(result, upstream: false); try await stream.write(result)
            guard accepted else { throw FRPFailure("本机 SOCKS5 凭据不匹配。") }
        }
    }
    private static func matches(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(a, b) { difference |= left ^ right }
        return difference == 0
    }

}
