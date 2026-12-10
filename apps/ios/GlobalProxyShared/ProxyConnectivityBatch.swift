import Foundation

enum ProxyConnectivityBatch {
    static let concurrencyLimit = 4

    @MainActor static func run(_ addresses: [ProxyConnectivityAddress],
                              operation: @escaping @MainActor @Sendable (ProxyConnectivityAddress) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            var pending = addresses.makeIterator()
            for _ in 0..<concurrencyLimit {
                guard !Task.isCancelled, let address = pending.next() else { break }
                group.addTask { @MainActor in
                    guard !Task.isCancelled else { return }
                    await operation(address)
                }
            }
            for await _ in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if let address = pending.next() {
                    group.addTask { @MainActor in
                        guard !Task.isCancelled else { return }
                        await operation(address)
                    }
                }
            }
        }
    }
}
