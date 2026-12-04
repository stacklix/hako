import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HakoRouteTokens {
    static let service = "me.stackli.hako.route-tokens"
    private static let lock = NSLock()
    private static let storage = SecureStorage.namespace(service)
    private static var configuredVault: HakoRouteTokenVault?
    private static var configuredPublicConnections: HakoPublicConnectionVault?
    private static let defaultPublicConnections = HakoPublicConnectionVault(
        read: { try storage.read(account: "public-connections") },
        save: { try storage.save($0, account: "public-connections", accessibility: .afterFirstUnlock) })
    static var publicConnections: HakoPublicConnectionVault {
        lock.lock(); defer { lock.unlock() }
        return configuredPublicConnections ?? defaultPublicConnections
    }
    static func publicURL() throws -> URL { try publicConnections.currentURL() }
    static func publicConnection() throws -> HakoPublicConnection { try publicConnections.current() }
    static var shared: HakoRouteTokenVault {
        lock.lock(); defer { lock.unlock() }
        return configuredVault ?? defaultVault
    }
    private static let defaultVault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
        save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) })

    static func configure(storage: (any SecretStorage)? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let storage {
            configuredPublicConnections = HakoPublicConnectionVault(
                read: { try storage.read(account: "public-connections") },
                save: { try storage.save($0, account: "public-connections", accessibility: .afterFirstUnlock) })
            configuredVault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
                save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) })
        } else { configuredVault = nil; configuredPublicConnections = nil }
    }
    static func read(_ appID: String) throws -> String { try shared.token(appID) }
    static func apply(to request: inout URLRequest, identity: HakoRouteIdentity, enabled: Bool) throws {
        if enabled { _ = try identity.validated() }
        try apply(to: &request, appID: identity.appID, enabled: enabled)
    }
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
