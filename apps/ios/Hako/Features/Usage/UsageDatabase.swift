import Foundation
import SwiftData
import CryptoKit

@MainActor enum UsageDatabase {
    private static var cached: (scope: String, container: ModelContainer)?
    static func shared(for repository: any GitHubRepositoryAccess) -> Result<ModelContainer, Error> {
        Result {
            let scope = repository.storageScope
            if let cached, cached.scope == scope { return cached.container }
            let container: ModelContainer
            let defaultScope = UserDefaults.standard.string(forKey: "usage.defaultStoreScope")
            if scope == defaultScope || (defaultScope == nil && !repository.isConfigured) {
                container = try ModelContainer(for: DailyUsage.self)
            } else {
                let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
                let configuration = ModelConfiguration("usage-" + digest)
                container = try ModelContainer(for: DailyUsage.self, configurations: configuration)
            }
            cached = (scope, container)
            return container
        }
    }
}
