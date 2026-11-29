import Foundation

@main struct FRPYamuxTests {
    static func expectFailure(_ action: () async throws -> Void) async {
        do { try await action(); preconditionFailure("expected failure") } catch {}
    }
    static func main() async throws {
        let original = FRPYamuxWire.Header(type: 1, flags: 1, stream: 3, length: 17)
        let decoded = try FRPYamuxWire.Header(original.data)
        precondition(decoded.stream == 3 && decoded.length == 17 && decoded.flags == 1)
        await expectFailure { _ = try FRPYamuxWire.Header(Data(repeating: 255, count: 12)) }
        await expectFailure { _ = try FRPYamuxWire.Header(FRPYamuxWire.Header(type: 0, stream: 1, length: 262_145).data) }
        let (physical, peer) = FRPDuplexStream.pair()
        let session = FRPYamuxSession(physical: physical)
        let server = Task {
            var consumed = [UInt32: Int]()
            var receives = [UInt32: Int]()
            while !Task.isCancelled {
                let h = try FRPYamuxWire.Header(await peer.readExactly(12))
                if h.type == 0 {
                    let data = try await peer.readExactly(Int(h.length))
                    receives[h.stream, default: 0] += data.count
                    consumed[h.stream, default: 0] += data.count
                    if consumed[h.stream, default: 0] >= 131_072 {
                        try await peer.write(FRPYamuxWire.Header(type: 1, stream: h.stream, length: UInt32(consumed[h.stream]!)).data)
                        consumed[h.stream] = 0
                    }
                    try await peer.write(FRPYamuxWire.Header(type: 0, stream: h.stream, length: h.length).data + data)
                } else if h.type == 1 {
                    if h.flags & 1 != 0 {
                        try await peer.write(FRPYamuxWire.Header(type: 1, flags: 2, stream: h.stream).data)
                    }
                    if h.flags & 4 != 0 { try await peer.write(FRPYamuxWire.Header(type: 1, flags: 4, stream: h.stream).data) }
                } else if h.type == 2, h.flags == 1 {
                    try await peer.write(FRPYamuxWire.Header(type: 2, flags: 2, length: h.length).data)
                }
            }
        }
        try await session.start()
        async let first = session.openStream()
        async let second = session.openStream()
        let (a, b) = try await (first, second)
        // Exceed the 256 KiB window in both directions while another stream stays responsive.
        let body = Data((0..<800_000).map { UInt8(truncatingIfNeeded: $0 * 17) })
        async let sent: Void = a.write(body)
        async let received = a.readExactly(body.count)
        try await b.write(Data("independent stream".utf8))
        let response = try await b.readExactly(18)
        precondition(response == Data("independent stream".utf8))
        let echo = try await received; try await sent
        precondition(echo == body, "window replenishment or stream isolation failed")
        try await a.finishWriting()
        let eof = try await a.read(maximum: 1)
        precondition(eof.isEmpty, "FIN must preserve buffered data then EOF")
        a.cancel()
        let blocked = Task { try await b.readExactly(1) }
        blocked.cancel(); _ = await blocked.result
        try await Task.sleep(for: .milliseconds(30))
        let count = await session.activeStreamCount()
        precondition(count == 0, "reset/cancellation leaked streams")
        session.cancel(); peer.cancel(); server.cancel(); _ = await server.result

        // A stream waiting for ACK must unblock when the physical session fails.
        let (raw2, peer2) = FRPDuplexStream.pair(), mux2: FRPYamuxSession
        mux2 = FRPYamuxSession(physical: raw2)
        try await mux2.start()
        let waiting = Task { try await mux2.openStream(waitForACK: true) }
        _ = try await peer2.readExactly(12)
        mux2.cancel()
        await expectFailure { _ = try await waiting.value }
        peer2.cancel()

        // A malicious window delta must fail the session, not overflow or allocate memory.
        let (raw3, peer3) = FRPDuplexStream.pair()
        let mux3 = FRPYamuxSession(physical: raw3)
        try await mux3.start()
        let opening = Task { try await mux3.openStream() }
        _ = try await peer3.readExactly(12)
        try await peer3.write(FRPYamuxWire.Header(type: 1, flags: 2, stream: 1).data)
        let stream3 = try await opening.value
        let pendingRead = Task { try await stream3.readExactly(1) }
        try await peer3.write(FRPYamuxWire.Header(type: 1, stream: 1, length: UInt32.max).data)
        await expectFailure { _ = try await pendingRead.value }
        peer3.cancel(); mux3.cancel()
        let (raw4, peer4) = FRPDuplexStream.pair()
        let mux4 = FRPYamuxSession(physical: raw4)
        try await mux4.start()
        let opening4 = Task { try await mux4.openStream() }
        _ = try await peer4.readExactly(12)
        try await peer4.write(FRPYamuxWire.Header(type: 1, flags: 2, stream: 1).data)
        let stream4 = try await opening4.value
        try await peer4.write(FRPYamuxWire.Header(type: 2, flags: 1, length: 42).data)
        let pong = try FRPYamuxWire.Header(await peer4.readExactly(12))
        precondition(pong.type == 2 && pong.flags == 2 && pong.length == 42)
        try await peer4.write(FRPYamuxWire.Header(type: 1, flags: 1, stream: 2).data)
        let refused = try FRPYamuxWire.Header(await peer4.readExactly(12))
        precondition(refused.stream == 2 && refused.flags == 8)
        try await peer4.write(FRPYamuxWire.Header(type: 0, stream: 2, length: 4).data + Data("late".utf8))
        try await peer4.write(FRPYamuxWire.Header(type: 3).data)
        try await peer4.write(FRPYamuxWire.Header(type: 0, stream: 1, length: 2).data + Data("ok".utf8))
        let preserved = try await stream4.readExactly(2)
        precondition(preserved == Data("ok".utf8), "GoAway must preserve existing streams")
        await expectFailure { _ = try await mux4.openStream() }
        stream4.cancel(); mux4.cancel(); peer4.cancel()
        try await optimisticStream()
        print("PASS: native yamux framing, concurrent streams, >256 KiB flow control, fragmentation, FIN/RST, cancellation, ACK shutdown and window overflow (scripted peer)")
    }

    static func optimisticStream() async throws {
        let (raw, peer) = FRPDuplexStream.pair()
        let mux = FRPYamuxSession(physical: raw)
        try await mux.start()
        // Withhold ACK until the application bytes arrive: an extra RTT here
        // would deadlock. A later RST must still reach the application.
        let stream = try await mux.openStream()
        let syn = try FRPYamuxWire.Header(await peer.readExactly(12))
        precondition(syn.flags == 1)
        try await stream.write(Data("STCP".utf8))
        let request = try FRPYamuxWire.Header(await peer.readExactly(12))
        let data = try await peer.readExactly(Int(request.length))
        precondition(request.stream == syn.stream && data == Data("STCP".utf8))
        let reading = Task { try await stream.readExactly(1) }
        try await peer.write(FRPYamuxWire.Header(type: 1, flags: 8, stream: syn.stream).data)
        await expectFailure { _ = try await reading.value }
        stream.cancel(); mux.cancel(); peer.cancel()

        let (raw2, peer2) = FRPDuplexStream.pair()
        let mux2 = FRPYamuxSession(physical: raw2, streamOpenTimeout: 0.05)
        try await mux2.start()
        let stream2 = try await mux2.openStream()
        _ = try await peer2.readExactly(12)
        await expectFailure { _ = try await stream2.readExactly(1) }
        let count = await mux2.activeStreamCount()
        precondition(count == 0, "unacknowledged stream timeout leaked state")
        mux2.cancel(); peer2.cancel()

        let (raw3, peer3) = FRPDuplexStream.pair()
        let mux3 = FRPYamuxSession(physical: raw3, streamOpenTimeout: 0.05)
        try await mux3.start()
        let stream3 = try await mux3.openStream()
        _ = try await peer3.readExactly(12)
        // ACK and data may share a frame; a successful ACK must cancel its timer.
        try await peer3.write(FRPYamuxWire.Header(type: 0, flags: 2, stream: 1, length: 2).data + Data("ok".utf8))
        let accepted = try await stream3.readExactly(2)
        precondition(accepted == Data("ok".utf8))
        try await Task.sleep(for: .milliseconds(100))
        try await peer3.write(FRPYamuxWire.Header(type: 0, stream: 1, length: 2).data + Data("ok".utf8))
        let stillOpen = try await stream3.readExactly(2)
        precondition(stillOpen == accepted, "ACK deadline closed an established stream")
        stream3.cancel(); mux3.cancel(); peer3.cancel()
        print("PASS: application data precedes yamux ACK; late rejection and independent ACK timeout release streams")
    }
}
