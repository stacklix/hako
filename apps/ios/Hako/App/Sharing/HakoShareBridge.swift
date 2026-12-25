import Foundation

/// Explicitly publishes the configuration needed by the new share extension.
/// Existing credential locations and active conversation files remain owned by the app.
@MainActor
enum HakoShareBridge {
    static func publish() {
        do {
            let console = ConsoleClient.shared
            let scope = console.authenticated && !console.logoutPending ? (console.serverURL + "\n" + console.username).consoleDigest : ""
            try HakoShareKeychain.save(HakoShareSettings(routes: HakoApplications.sharingRoutes(), assistantScope: scope), account: "settings")
            try publishModel(LanguageModelProfiles.load())
        } catch {
            HakoLog.record(.hako, .warning, "分享扩展配置尚未同步", detail: "请解锁手机并重新打开 Hako。")
        }
    }

    static func publishModel(_ profiles: LanguageModelProfiles) throws {
        if let profile = profiles.profile(for: .investment) { try HakoShareKeychain.save(profile, account: "model") }
        else { try HakoShareKeychain.remove(account: "model") }
    }

    static func importWorkshopImages() async {
        await HakoApplications.processShareReceipts()
    }
}
