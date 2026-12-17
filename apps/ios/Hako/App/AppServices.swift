import Foundation

enum AppServices {
    @MainActor static func frpHTTP() -> any FRPHTTPAccess { FRPService.shared }
    @MainActor static func dataBackup() -> any HakoDataBackupAccess { HakoBackupService.shared }
    // Resolve configuration in the host. Token access remains private to the service,
    // and is deferred so child apps can still save local data while unconfigured.
    @MainActor static func gitHub(for target: GitHubTarget, slot: UUID? = nil) -> any GitHubRemoteRepository {
        let profile = GitHubCatalog.selected(target, slot: slot)
        return GitHubService(settings: profile?.settings ?? GitHubSettings(), tokenProvider: { try TokenStore.read() },
                             configuredOption: profile?.option)
    }
}
