import Foundation

// Called from the owning app's serial context. Preserve snapshot ordering across
// ActivityKit suspension points, including ending immediately after an update.
final class ProxyActivityPublisher {
    private let update: (String, ProxyActivityState) async -> Void
    private let remove: (String) async -> Void
    private var pending: Task<Void, Never>?
    private var lastID: String?
    private var lastState: ProxyActivityState?
    private var ended = false

    init(update: @escaping (String, ProxyActivityState) async -> Void,
         remove: @escaping (String) async -> Void) {
        self.update = update; self.remove = remove
    }

    func publish(_ id: String?, state: ProxyActivityState, force: Bool = false) {
        guard let id, !ended else { return }
        guard force || id != lastID || state != lastState else { return }
        lastID = id; lastState = state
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
