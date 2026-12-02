import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HakoRouteTokens {
    static let service = "me.stackli.hako.route-tokens"
    private static let lock = NSLock()
    private static var declarations: Result<[HakoRouteApplication], Error> = .failure(HakoRouteTokenError.declaration)
    private static let storage = SecureStorage.namespace(service)
    private static var configuredVault: HakoRouteTokenVault?
    static var shared: HakoRouteTokenVault {
        lock.lock(); defer { lock.unlock() }
        return configuredVault ?? defaultVault
    }
    private static let defaultVault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
        save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) }, declarations: {
            lock.lock(); defer { lock.unlock() }
            return try declarations.get()
        })

    static func configure(_ applications: [HakoRouteApplication], storage: (any SecretStorage)? = nil) {
        let result = Result { try HakoRouteTokenVault.validate(applications) }
        lock.lock(); defer { lock.unlock() }
        declarations = result
        if let storage {
            configuredVault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
                save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) }, declarations: { try result.get() })
        } else { configuredVault = nil }
    }
    static func read(_ appID: String) throws -> String { try shared.token(appID) }
    static let headerNames: Set<String> = ["x-app-id", "x-app-token"]
    static func isRoutingHeader(_ name: String) -> Bool {
        headerNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
    /// Always strip child-owned values, even when routing is disabled or on LAN.
    static func apply(to request: inout URLRequest, appID: String, enabled: Bool) throws {
        for name in Array((request.allHTTPHeaderFields ?? [:]).keys) where isRoutingHeader(name) {
            request.setValue(nil, forHTTPHeaderField: name)
        }
        guard enabled else { return }
        request.setValue(try read(appID), forHTTPHeaderField: "X-App-Token")
        request.setValue(appID, forHTTPHeaderField: "X-App-Id")
    }
}
