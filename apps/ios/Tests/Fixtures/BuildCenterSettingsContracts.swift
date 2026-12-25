import SwiftUI

// Destination internals are checked by their own groups. Keep the real settings
// view in this check so removing its update dependencies cannot break other rows.
struct BuildCenterSettingsDestination: View {
    var body: some View { EmptyView() }
}
typealias HakoApplicationOrderView = BuildCenterSettingsDestination
typealias HakoFavoritesSheet = BuildCenterSettingsDestination
typealias TrustedWiFiSettingsView = BuildCenterSettingsDestination
typealias FRPSettingsView = BuildCenterSettingsDestination
typealias HakoShortcutsView = BuildCenterSettingsDestination
typealias HakoShortcutHistoryView = BuildCenterSettingsDestination
typealias HakoHangDiagnosticsView = BuildCenterSettingsDestination
typealias HakoLogsView = BuildCenterSettingsDestination
typealias ServerSettingsView = BuildCenterSettingsDestination
typealias ConsoleWebLoginView = BuildCenterSettingsDestination
typealias ConsoleApplicationsView = BuildCenterSettingsDestination
typealias GitHubSettingsSheet = BuildCenterSettingsDestination
typealias LanguageModelSettingsSheet = BuildCenterSettingsDestination
typealias WebSearchSettingsSheet = BuildCenterSettingsDestination
typealias HakoTokensView = BuildCenterSettingsDestination
typealias HakoRouteTokensView = BuildCenterSettingsDestination
typealias HakoStorageView = BuildCenterSettingsDestination
typealias HakoCloudSettingsView = BuildCenterSettingsDestination
typealias HakoDataBackupSettings = BuildCenterSettingsDestination
enum HakoApplications {
    static func webhookSettings() -> some View { EmptyView() }
}
struct ServerVersionSection: View {
    let currentVersion: String
    let active: Bool
    var body: some View { EmptyView() }
}
