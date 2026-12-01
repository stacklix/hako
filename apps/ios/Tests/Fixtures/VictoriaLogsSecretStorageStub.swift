#if !canImport(Security)
import Foundation
enum SecretAccessibility { case whenUnlocked, afterFirstUnlock }
protocol SecretStorage {
    func read(account: String) throws -> Data?
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws
}
enum SecureStorage {
    static func namespace(_ value: String) -> any SecretStorage { Missing() }
    private struct Missing: SecretStorage {
        func read(account: String) throws -> Data? { throw URLError(.cannotOpenFile) }
        func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws { throw URLError(.cannotWriteToFile) }
    }
}
#endif
