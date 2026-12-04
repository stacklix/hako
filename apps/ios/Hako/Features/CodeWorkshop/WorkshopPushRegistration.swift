import Foundation

@MainActor enum WorkshopPushRegistration {
    private static let storage = SecureStorage.namespace("me.stackli.hako.workshop.push")
    private static let enabledKey = "workshop.push.enabledComputers"
    private static var syncing: Task<Void, Never>?
    static func installationID() throws -> String {
        if let bytes = try storage.read(account: "installation"), let value = String(data: bytes, encoding: .utf8) {
            guard UUID(uuidString: value) != nil else { throw CocoaError(.coderReadCorrupt) }
            return value
        }
        let value = UUID().uuidString.lowercased()
        try storage.save(Data(value.utf8), account: "installation", accessibility: .afterFirstUnlock)
        return value
    }
    static func status(store: WorkshopStore, agent: WorkshopAgent) async throws -> WorkshopPushStatus {
        try await store.call(agent, "notifications.status", ["installationId": try installationID()])
    }
    static func update(store: WorkshopStore, agent: WorkshopAgent, enabled: Bool) async throws -> WorkshopPushStatus {
        var parameters: [String: Any] = ["installationId": try installationID()]
        if enabled {
            let bytes = try await RemoteNotificationRegistration.acquireDeviceToken()
            parameters["deviceToken"] = bytes.map { String(format: "%02x", $0) }.joined()
        }
        let status: WorkshopPushStatus = try await store.call(agent, enabled ? "notifications.register" : "notifications.disable", parameters)
        var values = Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
        if enabled { values.insert(agent.id) } else { values.remove(agent.id) }
        UserDefaults.standard.set(values.sorted(), forKey: enabledKey)
        return status
    }
    static func sync(_ token: Data, store: WorkshopStore) {
        guard syncing == nil else { return }
        let enabled = Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
        guard !enabled.isEmpty else { return }
        syncing = Task {
            defer { syncing = nil }
            guard let id = try? installationID() else { return }
            for agent in store.agents where enabled.contains(agent.id) {
                do {
                    let _: WorkshopPushStatus = try await store.call(agent, "notifications.register", [
                        "installationId": id, "deviceToken": token.map { String(format: "%02x", $0) }.joined()
                    ])
                } catch { /* Retry when the next foreground connection is established. */ }
            }
        }
    }
}
