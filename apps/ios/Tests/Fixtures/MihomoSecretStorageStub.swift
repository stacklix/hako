#if !canImport(Security)
import Foundation
enum SecretAccessibility { case whenUnlocked, afterFirstUnlock }
protocol SecretStorage {
    func read(account: String) throws -> Data?
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws
    func delete(account: String) throws
    func accounts() throws -> [String]
}
enum SecureStorage {
    static func namespace(_ value: String) -> any SecretStorage { UnavailableStorage() }
    private struct UnavailableStorage: SecretStorage {
        func read(account: String) throws -> Data? { throw URLError(.notConnectedToInternet) }
        func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws { throw URLError(.notConnectedToInternet) }
        func delete(account: String) throws { throw URLError(.notConnectedToInternet) }
        func accounts() throws -> [String] { throw URLError(.notConnectedToInternet) }
    }
}
#endif
