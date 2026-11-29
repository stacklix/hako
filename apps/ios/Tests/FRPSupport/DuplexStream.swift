import Foundation

final class FRPDuplexStream: FRPStream, @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var eof = false
    private var cancelled = false
    private var pending: (Int, CheckedContinuation<Data, Error>)?
    weak var peer: FRPDuplexStream?
    static func pair() -> (FRPDuplexStream, FRPDuplexStream) {
        let a = FRPDuplexStream(), b = FRPDuplexStream(); a.peer = b; b.peer = a; return (a, b)
    }
    func start() async throws { try Task.checkCancellation() }
    func read(maximum: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if cancelled { continuation.resume(throwing: CancellationError()) }
                    else if !data.isEmpty {
                        let value = Data(data.prefix(min(maximum, 317)))
                        data.removeFirst(value.count); continuation.resume(returning: value)
                    } else if eof { continuation.resume(returning: Data()) }
                    else { precondition(pending == nil); pending = (maximum, continuation) }
                }
            }
        } onCancel: { self.cancel() }
    }
    private func feed(_ value: Data, eof: Bool = false) {
        lock.withLock {
            guard !cancelled else { return }
            data.append(value); self.eof = self.eof || eof
            if let (maximum, continuation) = pending, !data.isEmpty || self.eof {
                pending = nil
                let part = Data(data.prefix(min(maximum, 317))); data.removeFirst(part.count)
                continuation.resume(returning: part)
            }
        }
    }
    func write(_ data: Data) async throws {
        try Task.checkCancellation()
        guard !lock.withLock({ cancelled }), let peer else { throw CancellationError() }
        peer.feed(data)
    }
    func finishWriting() async throws { peer?.feed(Data(), eof: true) }
    func cancel() {
        lock.withLock { cancelled = true; pending?.1.resume(throwing: CancellationError()); pending = nil }
        peer?.feed(Data(), eof: true)
    }
}
