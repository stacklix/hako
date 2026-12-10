import Foundation

// Host-side handoff: saving preferences and starting the system VPN are
// asynchronous. Intermediate disconnected observations are not a failed start.
struct ProxyConnectionHandoff {
    static let confirmationTimeout: TimeInterval = 10
    private(set) var id: UUID?
    private var submittedAt: Date?
    var pending: Bool { id != nil }

    // The system can acknowledge startup before the provider's current-session
    // statistics reach the app. Keep preparation copy during that handoff gap.
    func isPreparing(systemActive: Bool, confirmedConnected: Bool) -> Bool {
        !confirmedConnected && (pending || systemActive)
    }

    mutating func begin(_ id: UUID) { self.id = id; submittedAt = nil }
    mutating func submitted(_ id: UUID, at date: Date = .now) {
        guard self.id == id else { return }
        submittedAt = date
    }
    mutating func observe(connected: Bool, disconnecting: Bool) {
        guard submittedAt != nil else { return }
        if connected || disconnecting { id = nil; submittedAt = nil }
    }
    mutating func finish(_ id: UUID) {
        guard self.id == id else { return }
        self.id = nil; submittedAt = nil
    }
    mutating func expire(_ id: UUID, systemActive: Bool = false, at date: Date = .now) -> Bool {
        guard !systemActive, self.id == id, let submittedAt, date.timeIntervalSince(submittedAt) >= Self.confirmationTimeout else { return false }
        finish(id)
        return true
    }
}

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
