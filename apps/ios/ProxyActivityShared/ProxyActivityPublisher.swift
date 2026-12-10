import Foundation

// Called only on the tunnel's serial queue. Preserve ordering across ActivityKit
// suspension points, including stop immediately after a connection update.
final class ProxyActivityPublisher {
    private let update: (String, ProxyActivityState) async -> Void
    private let remove: (String) async -> Void
    private var pending: Task<Void, Never>?
    private var lastID: String?
    private var lastState: ProxyActivityState?
    private var lastPublish = Date.distantPast
    private var ended = false

    init(update: @escaping (String, ProxyActivityState) async -> Void,
         remove: @escaping (String) async -> Void) {
        self.update = update; self.remove = remove
    }

    func publish(_ id: String?, state: ProxyActivityState, at date: Date = .now) {
        guard let id, !ended else { return }
        guard id != lastID || state != lastState || date.timeIntervalSince(lastPublish) >= 30 else { return }
        lastID = id; lastState = state; lastPublish = date
        let previous = pending, update = update
        pending = Task {
            await previous?.value
            await update(id, state)
        }
    }

    func end(_ id: String?, completion: @escaping () -> Void = {}) {
        let shouldRemove = !ended
        ended = true
        let previous = pending, remove = remove
        pending = Task {
            await previous?.value
            if shouldRemove, let id { await remove(id) }
            completion()
        }
    }
}
