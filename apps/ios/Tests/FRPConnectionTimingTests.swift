import Foundation

private final class Clock: @unchecked Sendable {
    let lock = NSLock()
    var value: Double = 0
    func now() -> Double { lock.withLock { value } }
    func advance() { lock.withLock { value += 0.025 } }
}
private final class Samples: @unchecked Sendable {
    let lock = NSLock()
    var values: [FRPConnectionTimingSample] = []
    func append(_ value: FRPConnectionTimingSample) { lock.withLock { values.append(value) } }
    var snapshot: [FRPConnectionTimingSample] { lock.withLock { values } }
}
@main struct FRPConnectionTimingTests {
    static func main() async throws {
        for password in [false, true] {
            for address in [Data([1,127,0,0,1,0,80]), Data([3,3,97,98,99,0,80]), Data([4] + [UInt8](repeating: 0, count: 18))] {
                let clock = Clock(), samples = Samples()
                let trace = FRPConnectionTimings(multiplexed: true, clock: { clock.now() }, observer: { samples.append($0) })
                trace.begin("channel"); clock.advance(); trace.end("channel")
                trace.begin("stcp"); clock.advance(); trace.end("stcp")
                func feed(_ bytes: Data, _ upstream: Bool) {
                    for byte in bytes { trace.observe(Data([byte]), upstream: upstream) }
                    clock.advance()
                }
                feed(Data([5,1,password ? 2 : 0]), true)
                feed(Data([5,password ? 2 : 0]), false)
                if password {
                    feed(Data([1,3]) + Data("usr".utf8) + Data([6]) + Data("secret".utf8), true)
                    feed(Data([1,0]), false)
                }
                feed(Data([5,1,0]) + address, true)
                feed(Data([5,0,0]) + address, false)
                feed(Data("GET /private-token".utf8), true)
                feed(Data("HTTP/1.1 200".utf8), false)
                trace.finish(failed: false); trace.finish(failed: true)
                let result = samples.snapshot
                precondition(result.count == 1 && result[0].milliseconds["connect"] != nil && result[0].milliseconds["firstByte"] != nil)
                precondition((result[0].milliseconds["auth"] != nil) == password)
                let output = String(data: try JSONEncoder().encode(result[0]), encoding: .utf8)!
                precondition(!output.contains("secret") && !output.contains("private-token") && !output.contains("127.0.0.1"))
            }
        }
        // Coalesced packets and buffered application data must not get mistaken for
        // an address, credential or second negotiation; huge input remains bounded.
        let samples = Samples(), trace = FRPConnectionTimings(multiplexed: false, observer: { samples.append($0) })
        trace.observe(Data([5,1,0,5,1,0,1,127,0,0,1,0,80]) + Data(repeating: 65, count: 1_000_000), upstream: true)
        trace.observe(Data([5,0,5,0,0,1,0,0,0,0,0,0]) + Data(repeating: 66, count: 1_000_000), upstream: false)
        trace.finish(failed: false)
        precondition(samples.snapshot.count == 1 && samples.snapshot[0].milliseconds["firstByte"] != nil)
        for rejection in [Data([5,255]), Data([4,0])] {
            let failed = Samples(), timing = FRPConnectionTimings(multiplexed: true, observer: { failed.append($0) })
            timing.usedPrewarmedTunnel()
            timing.observe(Data([5,1,0]), upstream: true); timing.observe(rejection, upstream: false)
            timing.finish(failed: true)
            precondition(failed.snapshot.count == 1 && failed.snapshot[0].prewarmed && failed.snapshot[0].milliseconds["connect"] == nil)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("timings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FRPConnectionTimingStore(fileURL: file)
        for _ in 0..<205 {
            store.record(.init(id: UUID(), time: .now, multiplexed: true, purpose: "目标连接", localPort: 12345,
                waitedForPrewarm: false, prewarmed: true, milliseconds: ["connect": 12], pendingMilliseconds: [:], outcome: "已收到目标数据"))
        }
        let capped = await store.snapshot(); precondition(capped.count == 200)
        await store.clear()
        let cleared = await store.snapshot(); precondition(cleared.isEmpty)
        // A previously queued debounced save must not resurrect cleared entries.
        try await Task.sleep(for: .milliseconds(350))
        let reopened = FRPConnectionTimingStore(fileURL: file)
        let disk = await reopened.snapshot(); precondition(disk.isEmpty)
        let encoded = try JSONEncoder().encode(capped[0])
        let decoded = try JSONDecoder().decode(FRPConnectionTimingSample.self, from: encoded)
        precondition(decoded == capped[0])
        print("PASS: bounded phase cache, timestamp/Codable preservation, clear and no delayed resurrection")
        print("PASS: fragmented/coalesced SOCKS5 timing, no-auth/password/IPv4/domain/IPv6, bounded observation, redaction, failure and exactly-once reporting")
    }
}
