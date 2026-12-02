import Foundation

@MainActor final class HakoPushDeviceRegistration {
    private struct Receipt: Codable {
        let key: String
        let registeredAt: Date
    }
    private struct Pending {
        let id: UUID
        let key: String
        let task: Task<Void, Error>
    }
    private static let storageKey = "hako.pushDevice.registrationReceipt.v1"
    private static let refreshInterval: TimeInterval = 24 * 60 * 60
    private let defaults: UserDefaults
    private let now: () -> Date
    private var receipt: Receipt?
    private var pending: Pending?

    init(defaults: UserDefaults, now: @escaping () -> Date = { .now }) {
        self.defaults = defaults
        self.now = now
        receipt = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Receipt.self, from: $0) }
    }

    // The key is a digest of the login context, APNs environment and device token.
    func register(key: String, force: Bool = false, isCurrent: @escaping @MainActor () -> Bool,
                  send: @escaping @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        if let pending {
            if pending.key == key {
                try await pending.task.value
                return
            }
            // A changed token waits for the previous write, then registers itself.
            _ = try? await pending.task.value
            return try await register(key: key, force: force, isCurrent: isCurrent, send: send)
        }
        if !force, let receipt, receipt.key == key {
            let age = now().timeIntervalSince(receipt.registeredAt)
            if age >= 0 && age < Self.refreshInterval { return }
        }
        let id = UUID()
        let task = Task { @MainActor in
            defer { if self.pending?.id == id { self.pending = nil } }
            guard isCurrent() else { throw CancellationError() }
            try await send()
            guard isCurrent() else { throw CancellationError() }
            let receipt = Receipt(key: key, registeredAt: self.now())
            self.defaults.set(try JSONEncoder().encode(receipt), forKey: Self.storageKey)
            self.receipt = receipt
        }
        pending = Pending(id: id, key: key, task: task)
        try await task.value
    }
}
