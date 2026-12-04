import Foundation

@MainActor final class HakoPushDeviceRegistration {
    enum Destination: String { case hako, buildService }
    private struct Receipt: Codable {
        let key: String
        let registeredAt: Date
    }
    private struct Pending {
        let id: UUID
        let key: String
        let task: Task<Void, Error>
    }
    private static let storageKey = "hako.pushDevice.registrationReceipts.v1"
    private static let refreshInterval: TimeInterval = 24 * 60 * 60
    private let defaults: UserDefaults
    private let now: () -> Date
    private var receipts: [String: Receipt]
    private var pending: [Destination: Pending] = [:]

    init(defaults: UserDefaults, now: @escaping () -> Date = { .now }) {
        self.defaults = defaults
        self.now = now
        receipts = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([String: Receipt].self, from: $0) } ?? [:]
    }

    // Share storage and policy while tracking each service's successful registration.
    func register(destination: Destination, key: String, force: Bool = false, isCurrent: @escaping @MainActor () -> Bool,
                  send: @escaping @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        if let pending = pending[destination] {
            if pending.key == key {
                try await pending.task.value
                return
            }
            // A changed token waits for the previous write, then registers itself.
            _ = try? await pending.task.value
            return try await register(destination: destination, key: key, force: force, isCurrent: isCurrent, send: send)
        }
        if !force, let receipt = receipts[destination.rawValue], receipt.key == key {
            let age = now().timeIntervalSince(receipt.registeredAt)
            if age >= 0 && age < Self.refreshInterval { return }
        }
        let id = UUID()
        let task = Task { @MainActor in
            defer { if self.pending[destination]?.id == id { self.pending[destination] = nil } }
            guard isCurrent() else { throw CancellationError() }
            try await send()
            guard isCurrent() else { throw CancellationError() }
            let receipt = Receipt(key: key, registeredAt: self.now())
            self.receipts[destination.rawValue] = receipt
            self.defaults.set(try JSONEncoder().encode(self.receipts), forKey: Self.storageKey)
        }
        pending[destination] = Pending(id: id, key: key, task: task)
        try await task.value
    }
}
