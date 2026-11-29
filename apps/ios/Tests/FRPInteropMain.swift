import Foundation
#if os(Linux)
import Glibc
#else
import Network
#endif

private struct FRPLabConfiguration: Decodable, Sendable {
    var connection: FRPConfiguration
    let caFile: String
    let localPort: UInt16
    let mode: String
}

#if !os(Linux)
private final class FRPLabListener: @unchecked Sendable {
    private let listener: NWListener
    init(port: UInt16, engine: FRPVisitor) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            let stream = FRPNetworkStream(connection: connection)
            Task { await engine.forward(stream) }
        }
        listener.start(queue: DispatchQueue(label: "frp.lab.listener"))
    }
    func cancel() { listener.cancel() }
}
#endif

@main struct FRPInteropMain {
    static func main() async throws {
#if os(Linux)
        _ = Glibc.signal(SIGPIPE, SIG_IGN)
#endif
        let fixture = try JSONDecoder().decode(FRPLabConfiguration.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let diagnostics = FRPDiagnostics()
        let engine = FRPVisitor(factory: { configuration in
#if os(Linux)
            if configuration.useTLS { return FRPOpenSSLStream(configuration: configuration, caFile: fixture.caFile) }
            return try FRPPOSIXStream(host: configuration.serverHost, port: configuration.serverPort)
#else
            return try FRPNetworkStream(configuration: configuration)
#endif
        }, handshakeTimeout: 3, heartbeatInterval: 0.25, diagnostics: diagnostics, warmIdleTimeout: fixture.mode == "pool-lifecycle" ? 0.2 : 30, timingObserver: { sample in
            if let data = try? JSONEncoder().encode(sample) {
                FileHandle.standardError.write(Data("PHASE ".utf8) + data + Data([10]))
            }
        })
        do {
            try await engine.connect(fixture.connection)
        } catch {
            await engine.disconnect()
            guard fixture.mode == "login-denied" else { throw error }
            precondition(diagnostics.snapshot.steps.values.contains { $0.state == .failed }, "login failure lost its diagnostic stage")
            print("PASS: expected login-denied")
            return
        }
        guard fixture.mode != "login-denied" else { await engine.disconnect(); throw FRPFailure("unexpected login success") }
        do {
            try await engine.probeSOCKS()
        } catch {
            await engine.disconnect()
            guard fixture.mode == "probe-denied" else { throw error }
            precondition(diagnostics.snapshot[.stcp].state == .failed || diagnostics.snapshot[.socks].state == .failed, "probe failure lost its diagnostic stage")
            print("PASS: expected probe-denied")
            return
        }
        if fixture.mode == "pool-lifecycle" {
            await engine.startPrewarming()
            if fixture.connection.tcpMux {
                for _ in 0..<200 {
                    let pool = await engine.warmPoolCounts()
                    precondition(pool.idle + pool.preparing <= 4, "warm pool exceeded its bound")
                    if pool.idle == 4 { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let ready = await engine.warmPoolCounts()
                precondition(ready.idle == 4 && ready.preparing == 0, "remote SOCKS preauthentication did not finish")
                try await Task.sleep(for: .seconds(0.25))
                let expired = await engine.activeTunnelCount()
                precondition(expired == 0, "idle warm connections did not expire")
                await engine.startPrewarming()
            }
            // A disconnect while prewarming is still in flight releases every stream.
            await engine.disconnect()
            try await Task.sleep(for: .milliseconds(20))
            let active = await engine.activeTunnelCount(), pool = await engine.warmPoolCounts()
            precondition(active == 0 && pool.idle == 0 && pool.preparing == 0)
            print("PASS: expected pool-lifecycle, bounded idle channels expire and disconnect cancels preparation")
            return
        }
        guard fixture.mode == "serve" else { await engine.disconnect(); throw FRPFailure("unexpected probe success") }
        for stage in [FRPStage.configuration, .transport, .login, .version, .stcp, .socks] {
            precondition(diagnostics.snapshot[stage].state == .passed, "official peer success wasn't recorded: \(stage)")
        }
        precondition([FRPStepState.passed, .running].contains(diagnostics.snapshot[.heartbeat].state))
        precondition(diagnostics.snapshot[.multiplexing].state == (fixture.connection.tcpMux ? .passed : .skipped))
        precondition(diagnostics.snapshot[.tls].state == (fixture.connection.useTLS ? .passed : .skipped))
        if fixture.connection.useTLS && !fixture.connection.verifyTLSCertificate {
            precondition(diagnostics.snapshot[.tls].detail.contains("证书校验已关闭"))
        }
        await engine.startPrewarming()
        let listener = try FRPLabListener(port: fixture.localPort, engine: engine)
        print("READY"); fflush(stdout)
        // The orchestrator writes one byte after completing its requests.
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            DispatchQueue.global().async { continuation.resume(returning: FileHandle.standardInput.readData(ofLength: 1)) }
        }
        listener.cancel()
        await engine.disconnect()
        let count = await engine.activeTunnelCount()
        precondition(count == 0)
        print("PASS: visitor disconnected, all tunnels released")
    }
}
