import Foundation

enum VLogsAnalysisVault {
    private static let storage = SecureStorage.namespace("me.stackli.hako.victoria-logs.analysis")
    static func load(storage: any SecretStorage = Self.storage) throws -> [VLogsAnalysisFavorite] {
        guard let data = try storage.read(account: "favorites") else { return [] }
        return try JSONDecoder().decode([VLogsAnalysisFavorite].self, from: data)
    }
    static func save(_ favorites: [VLogsAnalysisFavorite], storage: any SecretStorage = Self.storage) throws {
        try storage.save(JSONEncoder().encode(favorites), account: "favorites", accessibility: .whenUnlocked)
    }
}
