import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The host owns configuration, listener and dedicated SOCKS5 sessions.
// A connection identity binds a child's authenticated operations to one FRP session.
protocol FRPHTTPAccess: Sendable {
    // May establish a foreground connection before a new router operation starts.
    func prepareConnection() async throws -> UUID
    // Pure identity check: never reconnect or replay a request already in progress.
    func connectionID() async throws -> UUID
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) async throws -> (Data, URLResponse)
}

/// Pin one child operation to the host's current authenticated SOCKS5 connection.
/// Never reconnect or replay midway through authentication, prerequisite reads or writes.
struct FRPHTTPRoute: Sendable {
    let access: any FRPHTTPAccess
    let id: UUID

    func data(for request: URLRequest, secrets: [String]) async throws -> (Data, URLResponse) {
        guard try await access.connectionID() == id else {
            throw FRPHTTPUnavailable(message: "FRP 连接已变更，请刷新后重试。")
        }
        let response = try await access.data(for: HakoHTTPUserAgent.applying(to: request), connectionID: id, secrets: secrets)
        // After dispatch, a lost identity is no longer a proven pre-send failure.
        // A child write must retain its uncertain-outcome handling.
        do {
            guard try await access.connectionID() == id else { throw CancellationError() }
        } catch { throw CancellationError() }
        return response
    }
}

// Shared connection completion with individually cancellable waiters. A completed
// result is retained so a fast connection cannot race ahead of its first waiter.
@MainActor final class FRPConnectionReadiness {
    private var generation: UUID?
    private var result: Result<UUID, Error>?
    private var waiters: [UUID: CheckedContinuation<UUID, Error>] = [:]
    func begin(_ id: UUID) {
        stop(CancellationError())
        generation = id; result = nil
    }
    func complete(_ id: UUID, _ value: Result<UUID, Error>) {
        guard generation == id, result == nil else { return }
        result = value
        let pending = waiters; waiters.removeAll()
        for continuation in pending.values { continuation.resume(with: value) }
    }
    func stop(_ error: Error) {
        if case .failure? = result { return }
        result = .failure(error)
        let pending = waiters; waiters.removeAll()
        for continuation in pending.values { continuation.resume(throwing: error) }
    }
    func wait(for id: UUID) async throws -> UUID {
        let ticket = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { waiters[ticket] = $0 }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: ticket)?.resume(throwing: CancellationError()) }
        }
    }
}

// Only for failures proven to occur before an HTTP request was dispatched.
struct FRPHTTPUnavailable: Error, LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}
