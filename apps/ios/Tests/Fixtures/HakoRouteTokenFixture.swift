import Foundation

#if !canImport(Security)
enum SecretAccessibility { case whenUnlocked, afterFirstUnlock }
protocol SecretStorage {
    func read(account: String) throws -> Data?
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws
    func delete(account: String) throws
    func accounts() throws -> [String]
}
enum SecureStorage {
    static func namespace(_ name: String) -> any SecretStorage { RouteTokenMemoryStorage() }
}
#endif

final class RouteTokenMemoryStorage: SecretStorage {
    var items: [String: Data] = [:]
    var failRead = false
    var failSave = false
    var writes = 0
    func read(account: String) throws -> Data? {
        if failRead { throw URLError(.cannotOpenFile) }
        return items[account]
    }
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws {
        if failSave { throw URLError(.cannotWriteToFile) }
        items[account] = data; writes += 1
    }
    func delete(account: String) throws { items[account] = nil }
    func accounts() throws -> [String] { Array(items.keys) }
}

enum RouteTokenFixture {
    static let applications: [HakoRouteApplication] = ["qinglong", "router", "victoria-logs", "mihomo-core", "mihomo-control"].map { .init(id: $0, title: $0) }
    @discardableResult static func install() throws -> RouteTokenMemoryStorage {
        let storage = RouteTokenMemoryStorage()
        let entries = Dictionary(uniqueKeysWithValues: applications.map { ($0.id, HakoRouteTokenVault.Entry(token: "host-" + $0.id, updatedAt: .distantPast)) })
        storage.items["routes"] = try JSONEncoder().encode(HakoRouteTokenVault.State(entries: entries))
        HakoRouteTokens.configure(applications, storage: storage)
        return storage
    }
    static func rotate(_ tokens: [String: String]) throws {
        let vault = HakoRouteTokens.shared
        let pending = try vault.prepare(scope: "test", baseline: "old", proposed: "new", tokens: tokens)
        try vault.mark(pending.id, phase: .dispatched)
        try vault.mark(pending.id, phase: .reloaded)
        try vault.commit(pending.id)
    }
}
