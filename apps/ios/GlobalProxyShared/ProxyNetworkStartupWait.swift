import Foundation

// Owned by the provider's serial queue. Repeated unavailable-path updates share
// one deadline; cancelled or superseded deadlines cannot fail a later attempt.
final class ProxyNetworkStartupWait {
    static let timeout: TimeInterval = 5
    private let schedule: (DispatchWorkItem) -> Void
    private var pending: (id: UUID, work: DispatchWorkItem)?

    init(schedule: @escaping (DispatchWorkItem) -> Void) { self.schedule = schedule }

    func begin(onTimeout: @escaping () -> Void) {
        guard pending == nil else { return }
        let id = UUID()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pending?.id == id else { return }
            self.pending = nil
            onTimeout()
        }
        pending = (id, work)
        schedule(work)
    }

    func cancel() {
        let work = pending?.work
        pending = nil
        work?.cancel()
    }

    deinit { pending?.work.cancel() }
}
