import Foundation

enum VLogsCredentials {
    private static let storage = SecureStorage.namespace("me.stackli.hako.victoria-logs")
    static func load(storage: any SecretStorage = Self.storage) throws -> VLogsConfiguration {
        guard let data = try storage.read(account: "configuration") else { return VLogsConfiguration() }
        return try JSONDecoder().decode(VLogsConfiguration.self, from: data)
    }
    static func save(_ value: VLogsConfiguration, storage: any SecretStorage = Self.storage) throws {
        try storage.save(JSONEncoder().encode(value), account: "configuration", accessibility: .whenUnlocked)
    }
}
