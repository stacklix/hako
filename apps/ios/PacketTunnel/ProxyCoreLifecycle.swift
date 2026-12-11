import Foundation

enum ProxyCoreStopError: Error, LocalizedError {
    case timedOut
    var errorDescription: String? { "代理转发内核停止超时，本次 VPN 已终止，请重新连接。" }
}

// All operations and callbacks run on the provider queue. Retiring is distinct
// from absent: another path update must join the same stop, not start a core.
final class ProxyCoreLifecycle<Core: AnyObject> {
    private(set) var current: Core?
    private var retiring: Core?
    private var failure: Error?
    private var waiters: [(Result<Void, Error>) -> Void] = []
    private let stop: (Core, @escaping (Result<Void, Error>) -> Void) -> Void

    init(stop: @escaping (Core, @escaping (Result<Void, Error>) -> Void) -> Void) { self.stop = stop }

    func install(_ core: Core) -> Bool {
        guard current == nil, retiring == nil, failure == nil else { return false }
        current = core
        return true
    }

    func retire(completion: @escaping (Result<Void, Error>) -> Void) {
        if let failure { completion(.failure(failure)); return }
        waiters.append(completion)
        guard retiring == nil else { return }
        guard let core = current else { finish(.success(())); return }
        retiring = core; current = nil
        stop(core) { [weak self, weak core] result in
            guard let self, let core, self.retiring === core else { return }
            switch result {
            case .success: self.retiring = nil
            case .failure(let error): self.failure = error
            }
            self.finish(result)
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let replies = waiters; waiters.removeAll()
        for reply in replies { reply(result) }
    }
}

// Stop is bounded and every caller receives exactly one result. A timeout is
// terminal even if the worker exits later; it never authorizes a successor.
final class ProxyCoreStop {
    static let timeout: TimeInterval = 3
    private let schedule: (DispatchWorkItem) -> Void
    private let onTimeout: () -> Void
    private var deadline: DispatchWorkItem?
    private var result: Result<Void, Error>?
    private var waiters: [(Result<Void, Error>) -> Void] = []
    private var stopping = false
    private var exited = false
    var shouldRequestStop: Bool { stopping && !exited && result == nil }

    init(schedule: @escaping (DispatchWorkItem) -> Void, onTimeout: @escaping () -> Void) {
        self.schedule = schedule; self.onTimeout = onTimeout
    }

    func stop(completion: @escaping (Result<Void, Error>) -> Void) {
        if let result { completion(result); return }
        waiters.append(completion)
        guard !stopping else { return }
        stopping = true
        if exited { finish(.success(())); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldRequestStop else { return }
            self.onTimeout()
            self.finish(.failure(ProxyCoreStopError.timedOut))
        }
        deadline = work; schedule(work)
    }

    func workerExited() {
        exited = true
        if result == nil { finish(.success(())) }
    }

    private func finish(_ value: Result<Void, Error>) {
        result = value; deadline?.cancel(); deadline = nil
        let replies = waiters; waiters.removeAll()
        for reply in replies { reply(value) }
    }

    deinit { deadline?.cancel() }
}

// A timed-out worker still owns HEV's process-global state. Keep its lease
// until run() returns, including across provider instances in this process.
final class ProxyCoreLease {
    private let lock = NSLock()
    private var owner: UUID?
    func acquire(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard owner == nil else { return false }
        owner = id; return true
    }
    func release(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if owner == id { owner = nil }
    }
}
