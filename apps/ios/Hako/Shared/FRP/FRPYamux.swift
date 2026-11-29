import Foundation

// Reviewed against FRP 0.72.0's actual dependency, fatedier/yamux v0.3.0.
// Version 0, 12-byte big-endian headers; client IDs are odd, windows start at 256 KiB.
enum FRPYamuxWire {
    static let initialWindow = 256 * 1024
    struct Header: Sendable {
        let type: UInt8
        let flags: UInt16
        let stream: UInt32
        let length: UInt32
        init(type: UInt8, flags: UInt16 = 0, stream: UInt32 = 0, length: UInt32 = 0) {
            self.type = type; self.flags = flags; self.stream = stream; self.length = length
        }
        init(_ data: Data) throws {
            let bytes = Array(data)
            guard bytes.count == 12, bytes[0] == 0, bytes[1] <= 3 else { throw FRPFailure("yamux 帧头或版本无效。") }
            type = bytes[1]; flags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
            stream = bytes[4..<8].reduce(0) { $0 << 8 | UInt32($1) }
            length = bytes[8..<12].reduce(0) { $0 << 8 | UInt32($1) }
            guard flags & ~UInt16(15) == 0 else { throw FRPFailure("yamux 标志无效。") }
            if type >= 2 {
                guard stream == 0, type == 2 ? (flags == 1 || flags == 2) : flags == 0 else { throw FRPFailure("yamux 会话帧无效。") }
            } else {
                guard stream != 0, flags & 3 != 3, flags & 9 != 9 else { throw FRPFailure("yamux 流标志无效。") }
                if type == 0, length > FRPYamuxWire.initialWindow { throw FRPFailure("yamux 数据帧超过接收窗口。") }
            }
        }
        var data: Data {
            var bytes: [UInt8] = [0, type, UInt8(truncatingIfNeeded: flags >> 8), UInt8(truncatingIfNeeded: flags)]
            for value in [stream, length] {
                for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: value >> shift)) }
            }
            return Data(bytes)
        }
    }
}

// A single bounded writer preserves frame boundaries and ordering across actor reentrancy.
private actor FRPYamuxWriter {
    private struct Write { let data: Data; let continuation: CheckedContinuation<Void, Error> }
    private let physical: any FRPStream
    private var pending: [Write] = []
    private var queuedBytes = 0
    private var running = false
    private var stopped = false
    init(_ physical: any FRPStream) { self.physical = physical }
    func write(_ data: Data) async throws {
        guard !stopped, queuedBytes + data.count <= 2 * 1024 * 1024 else { throw FRPFailure("yamux 发送队列已关闭或超过上限。") }
        try await withCheckedThrowingContinuation { continuation in
            queuedBytes += data.count; pending.append(.init(data: data, continuation: continuation))
            if !running { running = true; Task { await drain() } }
        }
    }
    private func drain() async {
        while !pending.isEmpty, !stopped {
            let next = pending.removeFirst(); queuedBytes -= next.data.count
            do {
                try await frpDeadline(10, context: "yamux 帧写入") { try await self.physical.write(next.data) }
                next.continuation.resume()
            } catch {
                next.continuation.resume(throwing: error); stop(); physical.cancel()
            }
        }
        running = false
    }
    func stop() {
        stopped = true
        for next in pending { next.continuation.resume(throwing: CancellationError()) }
        pending.removeAll(); queuedBytes = 0
    }
}

actor FRPYamuxSession {
    private final class State {
        var sendWindow: UInt64 = UInt64(FRPYamuxWire.initialWindow)
        var receiveWindow = FRPYamuxWire.initialWindow
        var buffer = Data()
        var acknowledged = false
        var remoteFIN = false
        var localFIN = false
        var reader: (Int, CheckedContinuation<Data, Error>)?
        var writer: CheckedContinuation<Void, Error>?
        var opener: CheckedContinuation<Void, Error>?
        var acknowledgementTimeout: Task<Void, Never>?
    }
    nonisolated private let physical: any FRPStream
    private let output: FRPYamuxWriter
    private let onFailure: @Sendable (Error) -> Void
    private let streamOpenTimeout: Double
    private var states: [UInt32: State] = [:]
    private var nextID: UInt32 = 1
    private var lastRemoteID: UInt32 = 0
    private var readerTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var closed = false
    private var remoteGoAway = false
    private var pingID: UInt32 = 0
    private var pendingPing: UInt32?

    init(physical: any FRPStream, streamOpenTimeout: Double = 10, onFailure: @escaping @Sendable (Error) -> Void = { _ in }) {
        self.physical = physical; output = FRPYamuxWriter(physical); self.onFailure = onFailure
        self.streamOpenTimeout = streamOpenTimeout
    }
    deinit { physical.cancel(); readerTask?.cancel(); keepaliveTask?.cancel() }
    func start(physicalStarted: Bool = false) async throws {
        if !physicalStarted { try await frpDeadline(10, context: "TCP / TLS 建连") { try await self.physical.start() } }
        guard !closed else { throw CancellationError() }
        readerTask = Task { [weak self, physical] in
            do {
                while !Task.isCancelled {
                    let header = try FRPYamuxWire.Header(await physical.readExactly(12))
                    let body = header.type == 0 ? try await physical.readExactly(Int(header.length)) : Data()
                    try await self?.receive(header, body: body)
                }
            } catch { await self?.fail(error) }
        }
        keepaliveTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(30))
                    try await self?.sendPing()
                    try await Task.sleep(for: .seconds(10))
                    guard await self?.pingAnswered() == true else { await self?.fail(FRPFailure("yamux 保活 Ping 超时，10 秒内未收到 ACK。")); return }
                }
            } catch { if !Task.isCancelled { await self?.fail(error) } }
        }
    }
    nonisolated func cancel() { physical.cancel(); Task { await self.fail(CancellationError()) } }
    private func fail(_ error: Error) {
        guard !closed else { return }
        closed = true; physical.cancel()
        readerTask?.cancel(); readerTask = nil; keepaliveTask?.cancel(); keepaliveTask = nil
        for id in Array(states.keys) { remove(id, error: error) }
        Task { await output.stop() }
        onFailure(error)
    }
    private func send(_ header: FRPYamuxWire.Header, body: Data = Data()) async throws {
        guard !closed else { throw FRPFailure("yamux 会话已关闭。") }
        do { try await output.write(header.data + body) }
        catch { fail(error); throw error }
    }
    func openStream(waitForACK: Bool = false) async throws -> any FRPStream {
        try Task.checkCancellation()
        guard !closed, !remoteGoAway, states.count < 33, nextID < UInt32.max - 2 else { throw FRPFailure("yamux 无法再创建流。") }
        let id = nextID; nextID += 2
        let state = State(); states[id] = state
        do {
            try await withTaskCancellationHandler {
                try await frpDeadline(10, context: "yamux SYN / ACK") {
                    try await self.send(.init(type: 1, flags: 1, stream: id))
                    try await self.trackAcknowledgement(id)
                    if waitForACK { try await self.waitForACK(id) }
                }
            } onCancel: { Task { await self.reset(id) } }
            return FRPYamuxStream(session: self, id: id)
        } catch { await reset(id); throw error }
    }
    private func trackAcknowledgement(_ id: UInt32) throws {
        guard let state = states[id], !closed else { throw CancellationError() }
        guard !state.acknowledged else { return }
        // Like official yamux, data may follow SYN immediately. Keep an independent
        // establishment deadline even if the caller never waits or reads the stream.
        state.acknowledgementTimeout = Task { [weak self, streamOpenTimeout] in
            do { try await Task.sleep(for: .seconds(streamOpenTimeout)) }
            catch { return }
            await self?.acknowledgementExpired(id)
        }
    }
    private func acknowledgementExpired(_ id: UInt32) {
        guard let state = states[id], !state.acknowledged else { return }
        fail(FRPFailure("yamux SYN / ACK 超时，frps 未确认流。"))
    }
    private func waitForACK(_ id: UInt32) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let state = states[id], !closed else { throw CancellationError() }
            if state.acknowledged { return }
            try await withCheckedThrowingContinuation { state.opener = $0 }
        } onCancel: { Task { await self.reset(id) } }
    }
    private func remove(_ id: UInt32, error: Error = CancellationError()) {
        guard let state = states.removeValue(forKey: id) else { return }
        state.acknowledgementTimeout?.cancel(); state.acknowledgementTimeout = nil
        state.reader?.1.resume(throwing: error); state.reader = nil
        state.writer?.resume(throwing: error); state.writer = nil
        state.opener?.resume(throwing: error); state.opener = nil
    }
    func reset(_ id: UInt32) async {
        guard let state = states[id] else { return }
        let graceful = state.localFIN && state.remoteFIN
        remove(id)
        if !closed, !graceful { try? await send(.init(type: 1, flags: 8, stream: id)) }
    }
    func read(_ id: UInt32, maximum: Int) async throws -> Data {
        try Task.checkCancellation()
        guard let state = states[id], !closed else { throw CancellationError() }
        if !state.buffer.isEmpty { return try await consume(id, maximum: maximum) }
        if state.remoteFIN { return Data() }
        guard state.reader == nil else { throw FRPFailure("yamux 不支持同一流的并发读取。") }
        return try await withCheckedThrowingContinuation { state.reader = (maximum, $0) }
    }
    private func consume(_ id: UInt32, maximum: Int) async throws -> Data {
        guard let state = states[id] else { throw CancellationError() }
        let result = Data(state.buffer.prefix(maximum)); state.buffer.removeFirst(result.count)
        // Replenish only consumed bytes. Every stream remains bounded to 256 KiB.
        let delta = FRPYamuxWire.initialWindow - state.receiveWindow - state.buffer.count
        if delta >= FRPYamuxWire.initialWindow / 2 {
            state.receiveWindow += delta
            try await send(.init(type: 1, stream: id, length: UInt32(delta)))
        }
        return result
    }
    func write(_ id: UInt32, data: Data) async throws {
        var offset = 0
        while offset < data.count {
            try Task.checkCancellation()
            guard let state = states[id], !closed, !state.localFIN else { throw CancellationError() }
            if state.sendWindow == 0 {
                guard state.writer == nil else { throw FRPFailure("yamux 不支持同一流的并发写入。") }
                try await withCheckedThrowingContinuation { state.writer = $0 }
                continue
            }
            let count = min(data.count - offset, 16 * 1024, Int(state.sendWindow))
            state.sendWindow -= UInt64(count)
            try await send(.init(type: 0, stream: id, length: UInt32(count)), body: data.subdata(in: offset..<(offset + count)))
            offset += count
        }
    }
    func finish(_ id: UInt32) async throws {
        guard let state = states[id], !closed else { throw CancellationError() }
        if state.localFIN { return }
        state.localFIN = true
        try await send(.init(type: 1, flags: 4, stream: id))
    }
    private func sendPing() async throws {
        pingID &+= 1; pendingPing = pingID
        try await send(.init(type: 2, flags: 1, length: pingID))
    }
    private func pingAnswered() -> Bool { pendingPing == nil && !closed }

    private func receive(_ header: FRPYamuxWire.Header, body: Data) async throws {
        guard !closed else { return }
        if header.type == 2 {
            if header.flags == 1 { try await send(.init(type: 2, flags: 2, length: header.length)) }
            else if pendingPing == header.length { pendingPing = nil }
            return
        }
        if header.type == 3 {
            guard header.length == 0 else { throw FRPFailure("yamux 对端因协议错误关闭会话。") }
            remoteGoAway = true; return
        }
        if header.flags & 1 != 0 {
            // A visitor never serves inbound streams. Reject valid server-initiated streams.
            guard header.stream % 2 == 0, header.stream > lastRemoteID else { throw FRPFailure("yamux 重复或无效的 SYN。") }
            lastRemoteID = header.stream
            try await send(.init(type: 1, flags: 8, stream: header.stream)); return
        }
        guard let state = states[header.stream] else {
            // Late frames after a local RST are already fully consumed by the reader.
            let retiredLocal = header.stream % 2 == 1 && header.stream < nextID
            let rejectedRemote = header.stream % 2 == 0 && header.stream <= lastRemoteID
            guard retiredLocal || rejectedRemote else { throw FRPFailure("yamux 未知流。") }
            return
        }
        if header.flags & 8 != 0 { remove(header.stream, error: FRPFailure("yamux 流被 frps RST 拒绝或重置。")); return }
        if header.flags & 2 != 0 {
            guard !state.acknowledged else { throw FRPFailure("yamux 重复 ACK。") }
            state.acknowledged = true; state.opener?.resume(); state.opener = nil
            state.acknowledgementTimeout?.cancel(); state.acknowledgementTimeout = nil
        }
        guard state.acknowledged else { throw FRPFailure("yamux 在 ACK 前收到数据。") }
        if header.type == 1 {
            let window = state.sendWindow + UInt64(header.length)
            guard window <= UInt64(UInt32.max) else { throw FRPFailure("yamux 发送窗口溢出。") }
            state.sendWindow = window
            if window > 0 { state.writer?.resume(); state.writer = nil }
        } else {
            guard !state.remoteFIN, body.count <= state.receiveWindow else { throw FRPFailure("yamux 接收窗口超限或 FIN 后收到数据。") }
            state.receiveWindow -= body.count; state.buffer.append(body)
        }
        if header.flags & 4 != 0 {
            guard !state.remoteFIN else { throw FRPFailure("yamux 重复 FIN。") }
            state.remoteFIN = true
        }
        if let (maximum, continuation) = state.reader, !state.buffer.isEmpty || state.remoteFIN {
            state.reader = nil
            do { continuation.resume(returning: try await consume(header.stream, maximum: maximum)) }
            catch { continuation.resume(throwing: error); throw error }
        }
    }
    func activeStreamCount() -> Int { states.count }
}

private final class FRPYamuxStream: FRPStream, @unchecked Sendable {
    private let session: FRPYamuxSession
    private let id: UInt32
    private let lock = NSLock()
    private var cancelled = false
    init(session: FRPYamuxSession, id: UInt32) { self.session = session; self.id = id }
    func start() async throws { try check() }
    private func check() throws {
        try Task.checkCancellation()
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
    func read(maximum: Int) async throws -> Data {
        try await withTaskCancellationHandler { try check(); return try await session.read(id, maximum: maximum) }
            onCancel: { self.cancel() }
    }
    func write(_ data: Data) async throws {
        try await withTaskCancellationHandler { try check(); try await session.write(id, data: data) }
            onCancel: { self.cancel() }
    }
    func finishWriting() async throws {
        try await withTaskCancellationHandler { try check(); try await session.finish(id) } onCancel: { self.cancel() }
    }
    func cancel() {
        let first = lock.withLock { let first = !cancelled; cancelled = true; return first }
        if first { Task { await session.reset(id) } }
    }
    deinit { let session = session, id = id; Task { await session.reset(id) } }
}
