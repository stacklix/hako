import Foundation
import CryptoKit

/// All detail views share one write chain. Reopening waits for the preceding
/// view's save/delete instead of racing a late write that resurrects a draft.
@MainActor final class CaddyProxyDraftPersistence {
    static let shared = CaddyProxyDraftPersistence()
    private let disk = CaddyProxyDraftDisk(directory: URL.applicationSupportDirectory.appendingPathComponent("CaddyDrafts"))
    private var writing: Task<Void, Error>?
    private func key(_ scope: String) -> String {
        SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func read(scope: String) async throws -> CaddyProxySavedDraft? {
        _ = try? await writing?.value
        return try await disk.read(key(scope)).map { try CaddyProxySavedDraft.decoded($0, scope: scope) }
    }
    func write(_ draft: CaddyProxySavedDraft?, scope: String) throws -> Task<Void, Error> {
        let data = try draft?.encoded()
        let previous = writing, key = key(scope), disk = disk
        let task = Task {
            _ = try? await previous?.value
            try await disk.write(data, key: key)
        }
        writing = task
        return task
    }
}
