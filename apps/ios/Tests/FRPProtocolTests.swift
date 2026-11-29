import Foundation

// Scripted peers exercise framing/lifecycle failures; these aren't NAS interoperability tests.
final class FRPScriptStream: FRPStream, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data
    private var closed = false
    private var pending: CheckedContinuation<Data, Error>?
    private(set) var writes = [Data]()
    let fragment: Int
    let eofWhenDrained: Bool
    init(_ bytes: Data = Data(), fragment: Int = 3, eofWhenDrained: Bool = false) {
        self.bytes = bytes; self.fragment = fragment; self.eofWhenDrained = eofWhenDrained
    }
    func start() async throws { try Task.checkCancellation() }
    func read(maximum: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if closed { continuation.resume(throwing: CancellationError()) }
                    else if bytes.isEmpty {
                        if eofWhenDrained { continuation.resume(returning: Data()) } else { pending = continuation }
                    }
                    else {
                        let value = Data(bytes.prefix(min(maximum, fragment)))
                        bytes.removeFirst(value.count); continuation.resume(returning: value)
                    }
                }
            }
        } onCancel: { self.cancel() }
    }
    func write(_ data: Data) async throws { try Task.checkCancellation(); lock.withLock { writes.append(data) } }
    func finishWriting() async throws {}
    func cancel() {
        lock.withLock { closed = true; let value = pending; pending = nil; value?.resume(throwing: CancellationError()) }
    }
    var isClosed: Bool { lock.withLock { closed } }
}

final class FRPStreamQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [any FRPStream]
    init(_ values: [any FRPStream]) { self.values = values }
    func next() throws -> any FRPStream {
        try lock.withLock {
            guard !values.isEmpty else { throw FRPFailure("test stream queue empty") }
            return values.removeFirst()
        }
    }
}

private final class FRPStartFailureStream: FRPStream, @unchecked Sendable {
    let error: Error
    init(_ error: Error) { self.error = error }
    func start() async throws { throw error }
    func read(maximum: Int) async throws -> Data { throw error }
    func write(_ data: Data) async throws { throw error }
    func finishWriting() async throws {}
    func cancel() {}
}

@main struct FRPProtocolTests {
    static func hex(_ text: String) -> Data {
        var value = Data(); var index = text.startIndex
        while index < text.endIndex { let end = text.index(index, offsetBy: 2); value.append(UInt8(text[index..<end], radix: 16)!); index = end }
        return value
    }
    static func expectFailure(_ action: () async throws -> Void) async {
        do { try await action(); preconditionFailure("expected failure") } catch {}
    }
    static func control(token: String = "test-token", error: String = "") throws -> FRPScriptStream {
        let iv = hex("000102030405060708090a0b0c0d0e0f")
        let cipher = try FRPCFB(key: FRPCrypto.key(token), iv: iv, encrypt: true)
        return try FRPScriptStream(FRPWire.encode(0x31, ["version": FRPWire.version, "run_id": "test-run", "error": error])
            + iv + cipher.update(FRPWire.encode(0x34, [:])))
    }
    static func diagnosticScenarios(_ config: FRPConfiguration) async throws {
        func attempt(_ streams: [any FRPStream], _ stage: FRPStage, probe: Bool = false,
                     configuration: FRPConfiguration? = nil) async throws -> FRPDiagnosticSnapshot {
            let trace = FRPDiagnostics(), queue = FRPStreamQueue(streams)
            let engine = FRPVisitor(factory: { _ in try queue.next() }, handshakeTimeout: 0.04, heartbeatInterval: 60, diagnostics: trace)
            do {
                try await engine.connect(configuration ?? config)
                if probe { try await engine.probeSOCKS() }
                preconditionFailure("expected staged failure: \(stage)")
            } catch {}
            let result = trace.snapshot
            precondition(result[stage].state == .failed, "wrong failure stage: \(stage), \(result)")
            precondition(result[stage].elapsed != nil || stage == .tls)
            await engine.disconnect()
            return result
        }
        let tcp = try await attempt([FRPStartFailureStream(FRPFailure("网络不可达（POSIX 51）。"))], .transport)
        precondition(tcp[.login].state == .pending && tcp[.transport].detail.contains("51"))
        let waiting = FRPDiagnostics()
        do {
            try await waiting.run(.transport) {
                let started = waiting.snapshot[.transport].startedAt
                waiting.set(.transport, .running, "等待网络恢复：DNS 解析失败（DNS -65554）。")
                precondition(waiting.snapshot[.transport].startedAt == started, "waiting update restarted the stage timer")
                throw FRPFailure("TCP 建连超时。")
            }
            preconditionFailure()
        } catch {}
        precondition(waiting.snapshot[.transport].detail.contains("DNS -65554"), "timeout erased the last network waiting error")
        let tls = try await attempt([FRPStartFailureStream(FRPStageFailure(stage: .tls, detail: "证书名称不匹配（Security -9843）。"))], .tls)
        precondition(tls[.transport].state == .cancelled && tls[.login].state == .pending)
        let trust = FRPDiagnostics()
        do {
            try await trust.run(.transport) {
                trust.set(.transport, .passed, "已收到证书")
                trust.set(.tls, .failed, "证书不受信任（Security -9813）。")
                throw FRPFailure("连接中断")
            }
            preconditionFailure()
        } catch {}
        trust.close("连接失败")
        precondition(trust.snapshot[.transport].state == .passed && trust.snapshot[.tls].detail.contains("-9813"), "transport teardown erased the earlier trust failure")
        var muxConfig = config; muxConfig.tcpMux = true
        let mux = try await attempt([FRPScriptStream()], .multiplexing, configuration: muxConfig)
        precondition(mux[.transport].state == .passed && mux[.login].state == .pending)
        let login = try await attempt([FRPScriptStream()], .login)
        precondition(login[.multiplexing].state == .skipped && login[.login].detail.contains("超时"))
        let denied = try await attempt([try control(error: "token in login doesn't match token from configuration secret-injected")], .login)
        precondition(denied[.login].detail.contains("Token") && !denied[.login].detail.contains("secret-injected"))
        let newer = try FRPScriptStream(FRPWire.encode(0x31, ["version": "0.70.0", "run_id": "run"]))
        let version = try await attempt([newer], .version)
        precondition(version[.login].state == .passed && version[.version].detail.contains("0.70.0") && version[.heartbeat].state == .pending)
        let noPong = try FRPScriptStream(FRPWire.encode(0x31, ["version": FRPWire.version, "run_id": "run"]))
        let heartbeat = try await attempt([noPong], .heartbeat)
        precondition(heartbeat[.login].state == .passed && heartbeat[.version].state == .passed)
        let stcp = try await attempt([try control(), FRPScriptStream()], .stcp, probe: true)
        precondition(stcp[.heartbeat].state == .passed && stcp[.socks].state == .pending)
        let noSocks = try FRPScriptStream(FRPWire.encode(0x33, ["proxy_name": config.proxyName]))
        let socks = try await attempt([try control(), noSocks], .socks, probe: true)
        precondition(socks[.stcp].state == .passed && socks[.target].state == .pending)
        for (serverError, hint) in [("visitor connection of [secret-injected] auth failed", "secretKey"),
                                    ("visitor connection of [secret-injected] user [private] not allowed", "allowUsers"),
                                    ("custom listener for [secret-injected] doesn't exist", "未注册")] {
            let peer = try FRPScriptStream(FRPWire.encode(0x33, ["proxy_name": config.proxyName, "error": serverError]))
            let rejected = try await attempt([try control(), peer], .stcp, probe: true)
            precondition(rejected[.stcp].detail.contains(hint) && !rejected[.stcp].detail.contains("secret-injected"))
        }
        let trace = FRPDiagnostics(), stream = FRPScriptStream()
        let cancelled = FRPVisitor(factory: { _ in stream }, handshakeTimeout: 2, diagnostics: trace)
        let task = Task { try await cancelled.connect(config) }
        while trace.snapshot[.login].state != .running { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel(); _ = await task.result
        precondition(trace.snapshot[.login].state == .cancelled && trace.snapshot[.transport].state == .passed)
        let saved = trace.snapshot
        trace.set(.login, .passed, "late callback")
        precondition(trace.snapshot == saved, "closed attempt was overwritten by a late callback")
        let fresh = FRPDiagnostics()
        precondition(fresh.snapshot[.login].state == .pending, "reconnect retained an old failure")
        let privateError = NSError(domain: NSURLErrorDomain, code: -1202,
            userInfo: [NSLocalizedDescriptionKey: "https://user:secret-injected@private/"])
        do { let _: Data = try await fresh.run(.target) { throw privateError }; preconditionFailure() } catch {}
        precondition(fresh.snapshot[.target].state == .failed && fresh.snapshot[.target].detail.contains("-1202") && !fresh.snapshot[.target].detail.contains("secret-injected"))
        fresh.close("已断开")
        precondition(fresh.snapshot[.target].state == .failed, "disconnect erased the root failure")
        print("PASS: diagnostic fault stages, retained history, version mismatch, safe error codes, cancellation, late callbacks and fresh reconnect")
    }
    @MainActor static func readinessScenarios() async throws {
        let readiness = FRPConnectionReadiness(), first = UUID()
        readiness.begin(first)
        let cancelled = Task { try await readiness.wait(for: first) }
        let joined = Task { try await readiness.wait(for: first) }
        await Task.yield()
        cancelled.cancel()
        await expectFailure { _ = try await cancelled.value }
        readiness.complete(first, .success(first))
        let joinedID = try await joined.value
        let lateID = try await readiness.wait(for: first)
        precondition(joinedID == first && lateID == first, "joining or late attachment lost connection completion")
        let next = UUID()
        readiness.begin(next)
        readiness.complete(first, .success(first))
        readiness.stop(FRPHTTPUnavailable(message: "应用进入后台，FRP 已断开。"))
        readiness.complete(next, .success(next))
        do { _ = try await readiness.wait(for: next); preconditionFailure("background stop accepted a late success") }
        catch let error as FRPHTTPUnavailable { precondition(error.message.contains("后台")) }
        let retry = UUID()
        readiness.begin(retry)
        readiness.complete(retry, .success(retry))
        let retriedID = try await readiness.wait(for: retry)
        precondition(retriedID == retry)
        print("PASS: shared foreground connection readiness, individual cancellation, late waiters, stale completion and background stop")
    }
    static func warmPoolScenarios(_ config: FRPConfiguration) async throws {
        // Multiplexed warm channels are covered against real official peers below;
        // explicit non-mux mode must remain demand-only and allocate no idle socket.
        let queue = FRPStreamQueue([try control(), try FRPScriptStream(FRPWire.encode(0x33, ["proxy_name": config.proxyName]) + Data([5,0]))])
        let engine = FRPVisitor(factory: { _ in try queue.next() }, heartbeatInterval: 60)
        try await engine.connect(config); try await engine.probeSOCKS()
        await engine.startPrewarming(); try await Task.sleep(for: .milliseconds(5))
        let active = await engine.activeTunnelCount()
        precondition(active == 0, "plain no-mux mode unexpectedly allocated idle channels")
        await engine.disconnect()
        print("PASS: prewarming remains disabled without mux; no idle physical TCP/TLS connections")
    }
    static func main() async throws {
        try await readinessScenarios()
        precondition(FRPCrypto.authKey("secret", timestamp: 1_700_000_000) == "e37729af62f40f134311cffbc230178e")
        let derived = try FRPCrypto.key("test-token")
        precondition(derived == hex("12b29f7a953763b35653f7c8d693ccca"))
        let key = hex("2b7e151628aed2a6abf7158809cf4f3c"), iv = hex("000102030405060708090a0b0c0d0e0f")
        let plain = hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
        let expected = hex("3b3fd92eb72dad20333449f8e83cfb4ac8a64537a0b3a93fcde3cdad9f1ce58b")
        let enc = try FRPCFB(key: key, iv: iv, encrypt: true)
        var actual = Data()
        for byte in plain { actual.append(try enc.update(Data([byte]))) }
        precondition(actual == expected, "NIST CFB128 vector / fragment continuity")
        let dec = try FRPCFB(key: key, iv: iv, encrypt: false)
        let decrypted = try dec.update(actual)
        precondition(decrypted == plain)

        let encoded = try FRPWire.encode(0x76, ["proxy_name": "nas.socks", "timestamp": 123])
        let frame = try await FRPScriptStream(encoded, fragment: 1).readFrame()
        let object = try frame.object()
        precondition(frame.type == 0x76 && (object["timestamp"] as? Int) == 123)
        for bad in [Data([0x31] + [UInt8](repeating: 255, count: 8)), Data([0x31] + [UInt8](repeating: 0, count: 8))] {
            await expectFailure { _ = try FRPWire.payloadLength(bad) }
        }
        await expectFailure { _ = try FRPWire.requireSuccess(.init(type: 0x33, payload: Data("[]".utf8)), type: 0x33, context: "test") }
        await expectFailure { _ = try await FRPScriptStream(Data(encoded.prefix(12)), eofWhenDrained: true).readFrame() }
        let blocked = FRPScriptStream()
        await expectFailure { _ = try await frpDeadline(0.05) { try await blocked.readExactly(9) } }
        precondition(blocked.isClosed, "timeout must cancel blocked I/O")
        let cancelStream = FRPScriptStream()
        let read = Task { try await cancelStream.readExactly(9) }
        read.cancel(); _ = await read.result
        precondition(cancelStream.isClosed, "cancellation must close stream")

        var config = FRPConfiguration()
        config.serverHost = "frps.example"; config.proxyName = "nas.socks"; config.token = "test-token"; config.secretKey = "visitor-key"
        precondition(config.useTLS, "TLS must default on")
        precondition(config.verifyTLSCertificate, "frps identity verification must default on")
        let defaultJSON = try JSONEncoder().encode(config)
        let defaultRead = try JSONDecoder().decode(FRPConfiguration.self, from: defaultJSON)
        precondition(defaultRead.useTLS && defaultRead.verifyTLSCertificate && defaultRead.token == config.token)
        var encryptionOnly = config
        encryptionOnly.verifyTLSCertificate = false
        encryptionOnly.trustedCAPEM = "unused invalid PEM"
        let encryptionOnlyRead = try JSONDecoder().decode(FRPConfiguration.self, from: JSONEncoder().encode(encryptionOnly))
        precondition(encryptionOnlyRead.useTLS && !encryptionOnlyRead.verifyTLSCertificate && encryptionOnlyRead.trustedCAPEM == encryptionOnly.trustedCAPEM)
        let noVerifyTrace = FRPDiagnostics(), noVerifyQueue = FRPStreamQueue([try control()])
        let noVerifyEngine = FRPVisitor(factory: { _ in try noVerifyQueue.next() }, heartbeatInterval: 60, diagnostics: noVerifyTrace)
        encryptionOnly.tcpMux = false
        try await noVerifyEngine.connect(encryptionOnly)
        precondition(noVerifyTrace.snapshot[.tls].detail.contains("证书校验已关闭") && !noVerifyTrace.snapshot[.tls].detail.contains("证书已验证"))
        await noVerifyEngine.disconnect()
        var tcpConfig = config
        tcpConfig.useTLS = false
        tcpConfig.tlsServerName = "unused invalid name"; tcpConfig.trustedCAPEM = "unused invalid PEM"
        try tcpConfig.validate()
        let savedPlain = try JSONDecoder().decode(FRPConfiguration.self, from: JSONEncoder().encode(tcpConfig))
        precondition(!savedPlain.useTLS && savedPlain.token == config.token && savedPlain.secretKey == config.secretKey)
        let enabledAgain = { () -> FRPConfiguration in var value = tcpConfig; value.useTLS = true; return value }()
        await expectFailure { try enabledAgain.validate() }
        precondition(config.tcpMux, "multiplexing must default on")
        config.tcpMux = false
        try config.validate()
        try await diagnosticScenarios(config)
        try await warmPoolScenarios(config)
        var unsupported = config; unsupported.useCompression = true
        let rejected = unsupported
        await expectFailure { try rejected.validate() }
        unsupported = config; unsupported.socksPassword = "missing-user"
        let invalid = unsupported
        await expectFailure { try invalid.validate() }
        await expectFailure { try config.validateTarget(URL(string: "https://user:password@host/")!) }

        let ctl = try control()
        let visitorStream = try FRPScriptStream(FRPWire.encode(0x33, ["proxy_name": "nas.socks"]) + Data([5, 0]), fragment: 1)
        let queue = FRPStreamQueue([ctl, visitorStream])
        let engine = FRPVisitor(factory: { _ in try queue.next() }, handshakeTimeout: 0.1, heartbeatInterval: 0.1)
        try await engine.connect(config)
        try await engine.probeSOCKS()
        let status = await engine.status
        precondition(status.loggedIn && status.stcpAccepted && status.socksReachable)
        let count = await engine.activeTunnelCount()
        precondition(count == 0 && visitorStream.isClosed, "probe leak")
        // The scripted peer withholds the next pong; control loss tears down the whole session.
        // Wait for the failure condition rather than assuming CI schedules the
        // heartbeat and its timeout within a fixed 300 ms sleep.
        let heartbeatDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await engine.status.loggedIn, ContinuousClock.now < heartbeatDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let failed = await engine.status
        precondition(!failed.loggedIn && failed.failure != nil && ctl.isClosed, "heartbeat timeout wasn't fatal")

        let deniedControl = try control(error: "secret text must never be surfaced")
        let deniedQueue = FRPStreamQueue([deniedControl])
        let denied = FRPVisitor(factory: { _ in try deniedQueue.next() })
        await expectFailure { try await denied.connect(config) }
        let deniedStatus = await denied.status
        precondition(deniedControl.isClosed && !deniedStatus.failure!.contains("secret text"))
        let ctl2 = try control()
        let badVisitor = try FRPScriptStream(FRPWire.encode(0x33, ["proxy_name": "nas.socks", "error": "auth failed"]))
        let queue2 = FRPStreamQueue([ctl2, badVisitor])
        let rejectedEngine = FRPVisitor(factory: { _ in try queue2.next() })
        try await rejectedEngine.connect(config)
        await expectFailure { try await rejectedEngine.probeSOCKS() }
        let rejectedCount = await rejectedEngine.activeTunnelCount()
        precondition(badVisitor.isClosed && rejectedCount == 0)
        await rejectedEngine.disconnect()
        // A real pair of in-memory byte streams exercises relay backpressure and half-close.
        let (app, local) = FRPDuplexStream.pair(), (remote, nas) = FRPDuplexStream.pair()
        let queue3 = FRPStreamQueue([try control(), remote])
        let relay = FRPVisitor(factory: { _ in try queue3.next() })
        try await relay.connect(config)
        let upload = Data((0..<512_000).map { UInt8(truncatingIfNeeded: $0) })
        let download = Data(upload.reversed())
        let nasTask = Task {
            let visitor = try await nas.readFrame()
            precondition(visitor.type == 0x76)
            try await nas.write(FRPWire.encode(0x33, ["proxy_name": "nas.socks"]))
            let received = try await nas.readExactly(upload.count)
            precondition(received == upload)
            let eof = try await nas.read(maximum: 1)
            precondition(eof.isEmpty)
            try await nas.write(download)
            try await nas.finishWriting()
        }
        let forward = Task { await relay.forward(local) }
        try await app.write(upload); try await app.finishWriting()
        let relayed = try await app.readExactly(download.count)
        let eof = try await app.read(maximum: 1)
        precondition(relayed == download && eof.isEmpty)
        try await nasTask.value; await forward.value
        let relayCount = await relay.activeTunnelCount()
        precondition(relayCount == 0)
        await relay.disconnect(); app.cancel(); nas.cancel()
        print("PASS: FRP framing, MD5/PBKDF2/NIST AES-CFB, fragmentation, malformed frames, timeout/cancel, encrypted heartbeat, STCP rejection, SOCKS probe and cleanup (scripted peers)")
    }
}
