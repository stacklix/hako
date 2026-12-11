import Foundation

private actor ActivityRecorder {
    private var events: [String] = []
    private var states: [ProxyActivityState] = []
    func update(_ id: String, state: ProxyActivityState) async {
        await Task.yield()
        events.append("\(id):\(state.phase.rawValue)")
        states.append(state)
    }
    func remove(_ id: String) { events.append("end:\(id)") }
    func snapshot() -> [String] { events }
    func contents() -> [ProxyActivityState] { states }
}

@main struct ProxyActivityTests {
    static func main() async {
        let recorder = ActivityRecorder()
        let publisher = ProxyActivityPublisher(update: { await recorder.update($0, state: $1) }, remove: { await recorder.remove($0) })
        var state = ProxyActivityState(phase: .connecting, client: "test", address: "", scope: "内网", protocolName: "SOCKS5")
        publisher.publish(nil, state: state)
        publisher.publish("first", state: state)
        publisher.publish("first", state: state)
        state.phase = .connected
        publisher.publish("first", state: state)
        for _ in 0..<100 { publisher.publish("first", state: state) }
        // A foreground confirmation must replace an external intent's status
        // even when the connection itself has not changed since its last snapshot.
        publisher.publish("first", state: state, force: true)
        // Reattaching a new card must refresh immediately, even for identical state.
        publisher.publish("second", state: state)
        await withCheckedContinuation { continuation in
            publisher.end("second") { continuation.resume() }
            publisher.publish("second", state: state)
        }
        await withCheckedContinuation { continuation in
            publisher.end("second") { continuation.resume() }
        }
        let events = await recorder.snapshot()
        precondition(events == ["first:connecting", "first:connected", "first:connected", "second:connected", "end:second"], "Snapshots must deduplicate, allow explicit reconciliation, retain ordering and stop permanently: \(events)")
        let actual = ActivityRecorder()
        let sync = ProxyActivityPublisher(update: { await actual.update($0, state: $1) }, remove: { await actual.remove($0) })
        var snapshot = ProxyActivityState(phase: .connecting, client: "local candidate", address: "192.0.2.1:7890", scope: "内网", protocolName: "SOCKS5")
        sync.publish("card", state: snapshot)
        snapshot = .init(phase: .connected, client: "connected remote", address: "[2001:db8::1]:9443", scope: "公网", protocolName: "Trojan")
        sync.publish("card", state: snapshot)
        snapshot.protocolName = "Shadowsocks"
        sync.publish("card", state: snapshot)
        await withCheckedContinuation { continuation in sync.end("card") { continuation.resume() } }
        let contents = await actual.contents()
        precondition(contents.count == 3 && contents[1].phase == .connected && contents[1].protocolName == "Trojan")
        precondition(contents[1].client == "connected remote" && contents[1].scope == "公网" && contents[2].protocolName == "Shadowsocks",
                     "An actual endpoint/protocol change must publish immediately")
        print("Proxy local snapshots: ordering, deduplication, reattachment and terminal cleanup passed")
    }
}
