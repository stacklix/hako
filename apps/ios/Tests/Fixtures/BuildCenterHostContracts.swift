import SwiftUI

// The shared address display is typechecked with its production dependencies in hako-route-tokens.
struct HakoPublicConnectionFields: View { var body: some View { EmptyView() } }

enum SecretAccessibility { case afterFirstUnlock }
enum SecureStorage {
    struct Storage {
        func read(account: String) throws -> Data? { nil }
        func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws {}
        func delete(account: String) throws {}
    }
    static func namespace(_ name: String) -> Storage { Storage() }
}

@MainActor enum TokenStore { static func read() throws -> String { "" } }
@MainActor final class AppNetworkService: ObservableObject {
    static let shared = AppNetworkService()
    var isLocal = false
    var currentSSID: String?
    func refresh() async {}
}
@MainActor final class BuildPushSubscription {
    static let shared = BuildPushSubscription()
    func syncBuildService() async {}
    func consumeBuildNotice(_ id: String) {}
}
@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ title: String, detail: String = "") {}
}
