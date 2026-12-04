import SwiftUI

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
