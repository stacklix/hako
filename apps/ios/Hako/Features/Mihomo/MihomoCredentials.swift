import Foundation

struct MihomoConfiguration: Codable, Equatable {
    var connections: [MihomoConnection] = []
    var selectedID: String?
    var favorites: [String: Set<String>] = [:]
    var appearance = "system"
}

enum MihomoCredentials {
    private static let storage = SecureStorage.namespace("me.stackli.hako.mihomo")
    static func loadDevicePreferences(storage: any SecretStorage = Self.storage) throws -> MihomoDevicePreferences {
        guard let data = try storage.read(account: "device-aliases") else { return .init() }
        return try JSONDecoder().decode(MihomoDevicePreferences.self, from: data)
    }
    static func saveDevicePreferences(_ preferences: MihomoDevicePreferences, storage: any SecretStorage = Self.storage) throws {
        try storage.save(JSONEncoder().encode(preferences), account: "device-aliases", accessibility: .whenUnlocked)
    }
    static func loadGroupDraft(connectionID: String, profileID: String, storage: any SecretStorage = Self.storage) throws -> MihomoGroupDraft? {
        guard let data = try storage.read(account: "group-draft-" + connectionID + "-" + profileID) else { return nil }
        return try JSONDecoder().decode(MihomoGroupDraft.self, from: data)
    }
    static func saveGroupDraft(_ draft: MihomoGroupDraft, connectionID: String, storage: any SecretStorage = Self.storage) throws {
        try storage.save(JSONEncoder().encode(draft), account: "group-draft-" + connectionID + "-" + draft.profileID, accessibility: .whenUnlocked)
    }
    static func clearGroupDraft(connectionID: String, profileID: String, storage: any SecretStorage = Self.storage) throws {
        try storage.delete(account: "group-draft-" + connectionID + "-" + profileID)
    }
    static func loadListenerFileDraft(connectionID: String, profileID: String, storage: any SecretStorage = Self.storage) throws -> MihomoGroupDraft? {
        guard let data = try storage.read(account: "listener-file-draft-" + connectionID + "-" + profileID) else { return nil }
        return try JSONDecoder().decode(MihomoGroupDraft.self, from: data)
    }
    static func saveListenerFileDraft(_ draft: MihomoGroupDraft, connectionID: String, storage: any SecretStorage = Self.storage) throws {
        try storage.save(JSONEncoder().encode(draft), account: "listener-file-draft-" + connectionID + "-" + draft.profileID, accessibility: .whenUnlocked)
    }
    static func clearListenerFileDraft(connectionID: String, profileID: String, storage: any SecretStorage = Self.storage) throws {
        try storage.delete(account: "listener-file-draft-" + connectionID + "-" + profileID)
    }
    static func load(storage: any SecretStorage = Self.storage) throws -> MihomoConfiguration {
        guard let data = try storage.read(account: "configuration") else { return MihomoConfiguration() }
        return try JSONDecoder().decode(MihomoConfiguration.self, from: data)
    }
    static func save(_ configuration: MihomoConfiguration, storage: any SecretStorage = Self.storage) throws {
        try storage.save(JSONEncoder().encode(configuration), account: "configuration", accessibility: .whenUnlocked)
    }
    static func loadResetPreferences(storage: any SecretStorage = Self.storage) throws -> MihomoResetPreferences {
        guard let data = try storage.read(account: "subscription-reset-schedules") else { return MihomoResetPreferences() }
        return try JSONDecoder().decode(MihomoResetPreferences.self, from: data).validated()
    }
    static func saveResetPreferences(_ preferences: MihomoResetPreferences, storage: any SecretStorage = Self.storage) throws {
        let preferences = try preferences.validated()
        try storage.save(JSONEncoder().encode(preferences), account: "subscription-reset-schedules", accessibility: .whenUnlocked)
    }
}
