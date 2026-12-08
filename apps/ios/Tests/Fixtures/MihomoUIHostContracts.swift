// Host boundaries for native configuration UI type checks. The production
// configuration models, workspace, YAML engine and views are compiled unchanged.
import SwiftUI
import Combine

@MainActor final class MihomoStore: ObservableObject {
    var connection: MihomoConnection?
    var data: [String: MihomoJSON] = [:]
    var configuration = Configuration()
    var busy = false
    var operationError: String?
    var message: String?
    var rules: [MihomoJSON] = []
    var groups: [String] = []
    var proxies: [String: MihomoJSON] = [:]
    var connections: [MihomoJSON] = []
    var errors: [String: String] = [:]
    var updated: [String: Date] = [:]
    var revision = UUID()
    var devicePreferences = MihomoDevicePreferences()
    var devicePreferenceError: String?
    func deviceName(_ ip: String) -> String { ip }
    func loadDevicePreferences() { }
    func saveDeviceAlias(_ name: String, ip: String, connectionID: String) throws { }
    struct Configuration { var appearance = "system" }
    func appearance(_ value: String) { }
    func refresh(_ tab: MihomoTab) async { }
    func perform(_ action: MihomoAction, tab: MihomoTab) async -> Bool { false }
    func withGroupAccess<T>(_ action: (MihomoOperation) async throws -> T) async throws -> T { fatalError("Type check only") }
}
struct MihomoOperation {
    func groupSnapshot() async throws -> MihomoGroupDraft { fatalError("Type check only") }
    func previewGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON) async throws -> MihomoJSON { fatalError("Type check only") }
    func applyGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON) async throws { }
    func prepareGroupApply(_ draft: MihomoGroupDraft, patch: MihomoJSON) async throws -> MihomoGroupApplyVerification { fatalError("Type check only") }
    func submitGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON, verification: MihomoGroupApplyVerification) async throws -> MihomoGroupDraft { fatalError("Type check only") }
    func verifyAppliedGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON, verification: MihomoGroupApplyVerification) async throws -> MihomoGroupDraft { fatalError("Type check only") }
    func listenerFileSnapshot() async throws -> MihomoListenerFileSnapshot { fatalError("Type check only") }
    func previewListenerFile(_ snapshot: MihomoListenerFileSnapshot, draft: MihomoGroupDraft) async throws -> String { fatalError("Type check only") }
    func applyListenerFile(_ snapshot: MihomoListenerFileSnapshot, draft: MihomoGroupDraft, content: String) async throws -> MihomoListenerFileSnapshot { fatalError("Type check only") }
}
enum MihomoCredentials {
    static func loadGroupDraft(connectionID: String, profileID: String) throws -> MihomoGroupDraft? { nil }
    static func saveGroupDraft(_ draft: MihomoGroupDraft, connectionID: String) throws { }
    static func clearGroupDraft(connectionID: String, profileID: String) throws { }
    static func loadListenerFileDraft(connectionID: String, profileID: String) throws -> MihomoGroupDraft? { nil }
    static func saveListenerFileDraft(_ draft: MihomoGroupDraft, connectionID: String) throws { }
    static func clearListenerFileDraft(connectionID: String, profileID: String) throws { }
}
enum MihomoAction: Identifiable {
    case mode(String), kernel(String), disconnect(String?)
    var id: String { title }
    var title: String { "确认操作" }
    var warning: String { "确认操作" }
}
enum MihomoTab { case routing, connections, more }
enum MihomoPage { case logs, dns, cache, kernel }
enum MihomoConfigurationSection: String, CaseIterable, Identifiable {
    case subscriptions = "订阅", routing = "分流", settings = "设置"
    var id: Self { self }
}
struct MihomoProfilesView: View { let store: MihomoStore; var body: some View { EmptyView() } }
struct HakoConnectionSecretInput: View {
    @Binding var text: String
    let label: String
    var body: some View { EmptyView() }
}
final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ message: String, detail: String = "") { }
}

// Adjacent traffic screens are host boundaries; the statistics screen itself
// and its inline domain details are compiled from production sources.
struct MihomoTrendView: View {
    let history: MihomoTrendHistory
    @Binding var paused: Bool
    let unavailable: Bool
    var body: some View { EmptyView() }
}
struct MihomoErrorBanner: View {
    let store: MihomoStore
    let tab: MihomoTab
    var body: some View { EmptyView() }
}
