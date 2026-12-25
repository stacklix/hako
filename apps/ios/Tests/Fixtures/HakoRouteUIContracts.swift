// Typecheck-only contracts for unrelated host screens and stores.
// The route vault, clients, connection editors and Caddy implementation stay real.
import SwiftUI

struct ConsoleAgent { let id: String; let online: Bool }
enum DeviceSecretCommand {
    static let list = "query.secrets.list", get = "query.secrets.get"
    static let add = "action.secrets.add", update = "action.secrets.update", delete = "action.secrets.delete"
}
@MainActor final class DeviceManagementClient: ObservableObject {
    static let shared = DeviceManagementClient()
    var agents: [ConsoleAgent] = []
    var requestContext = ""
    func invokeAgent<T: Decodable>(_ agent: ConsoleAgent, method: String, version: Int,
                                   params: [String: Any] = [:], as: T.Type) async throws -> T { fatalError() }
}
extension View { func devicePagePanel() -> some View { self } }

struct WorkshopAgent { let id: String; let name: String; let online: Bool }
enum WorkshopLegacyMigration {
    struct Source: Identifiable { let id: String; let title: String }
}
actor WorkshopSocketDecoder {
    static let shared = WorkshopSocketDecoder()
    func httpResult(_ data: Data, id: String) throws -> Data { fatalError() }
}
@MainActor enum WorkshopLocalSocket {
    static func paired(_ id: String) -> Bool { false }
    static func pair(_ profile: WorkshopConnectionProfile, local: Bool, code: String) async throws -> String { fatalError() }
    @MainActor final class Calls {
        func post(_ data: Data, profile: WorkshopConnectionProfile, local: Bool) async throws -> Data { fatalError() }
    }
}
@MainActor final class WorkshopStore: ObservableObject {
    var connectionProfiles: [WorkshopConnectionProfile] = []
    var selectedAgentID = ""
    var loading = false
    var connectionConfigurationError: String?
    var migrationSources: [WorkshopLegacyMigration.Source] = []
    func profile(for agentID: String) -> WorkshopConnectionProfile? { fatalError() }
    func call<Result: Decodable>(_ agent: WorkshopAgent, _ method: String, _ params: [String: Any]) async throws -> Result { fatalError() }
    func selectAgent(_ id: String) async {}
    func removeConnection(_ id: String) async throws {}
    func importLegacyData(_ source: WorkshopLegacyMigration.Source) async throws {}
    func saveConnection(_ profile: WorkshopConnectionProfile) async throws {}
    func localEndpoint(for id: String) -> LocalNetworkEndpoint? { nil }
}

struct SettingsSheet<Content: View>: View {
    let content: Content
    init(title: String, hasChanges: Bool = false, isBusy: Bool = false, saveEnabled: Bool = true,
         onSave: (() -> Void)? = nil, saveInProgress: Bool = false, saveAccessibilityLabel: String = "保存配置",
         @ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { content }
}
extension View {
    func arcaneRowSeparators() -> some View { self }
    func hakoReorderRow(showsSeparator: Bool) -> some View { self }
    func hakoDeleteConfirmation(_ title: Text, isPresented: Binding<Bool>, message: Text, action: @escaping () -> Void) -> some View { self }
    func qinglongCard(padding: CGFloat = 15, cornerRadius: CGFloat = 12) -> some View { self }
}

@MainActor final class ArcaneStore: ObservableObject {
    var fileSaveBlockReason: String?
    var environments: [ArcaneEnvironment] = []
    func client() throws -> ArcaneClient { fatalError() }
    func beginTerminalSession() throws -> UUID { UUID() }
    func endTerminalSession(_ lease: UUID) { }
}
struct QinglongConfiguration { var connections: [QinglongConnection] = [] }
@MainActor final class QinglongStore: ObservableObject {
    var configuration = QinglongConfiguration()
    var connection: QinglongConnection?
    var busy = false; var configurationError: String?; var revision = UUID()
    func select(_ id: String) throws { }
    func save(_ value: QinglongConnection) throws { }
    func load() { }
    func client() throws -> QinglongClient { fatalError() }
    static func makeClient(_ value: QinglongConnection) throws -> QinglongClient { fatalError() }
}
enum QinglongStyle {
    static let background = Color.clear, surface = Color.clear, text = Color.primary, muted = Color.secondary
    static let success = Color.green, warning = Color.orange, failure = Color.red, line = Color.gray
}
struct QinglongSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
struct QinglongNotice: View { let text: String; var error = false; var body: some View { Text(text) } }
struct QinglongMenuRow: View {
    let title: String; let symbol: String; var last = false; let action: () -> Void
    var body: some View { Button(title, action: action) }
}
@MainActor final class RouterStore: ObservableObject {
    var connection: RouterConnection?; var configurationError: String?
    var snapshot: RouterSnapshot?
    var busy = false, pending = false, bindingsWritable = true, fresh = true
    func load() { }
    func configure(_ value: RouterConnection) throws { }
    func refresh() async { }
    func save(_ value: RouterBindingDraft, replacing: RouterBinding?) async throws { }
    static func testConnection(_ value: RouterConnection) async throws -> String? { nil }
}
struct MihomoConfiguration { var connections: [MihomoConnection] = [] }
@MainActor final class MihomoStore: ObservableObject {
    var configuration = MihomoConfiguration()
    var connection: MihomoConnection?; var configurationError: String?; var busy = false
    func select(_ id: String) throws { }
    func remove(_ id: String) throws { }
    func load() { }
    func save(_ value: MihomoConnection) throws { }
    static func client(_ value: MihomoConnection) throws -> MihomoClient { fatalError() }
}
@MainActor final class VLogsStore: ObservableObject {
    var configuration = VLogsConfiguration()
    var connection: VLogsConnection?; var configurationError: String?
    var grouping: VLogsGrouping { configuration.grouping ?? VLogsGrouping() }
    var sources: [VLogsFacet] = []
    func preferences(range: VLogsRange, pageSize: Int, grouping: VLogsGrouping) throws { }
    func load() { }
    func save(_ value: VLogsConnection) throws { }
    static func client(_ value: VLogsConnection) throws -> VLogsClient { fatalError() }
}

@MainActor final class StockTradeStore: ObservableObject {
    var networkIsLocal = false
    var authenticating = false
    var loading = false
    func inspectConnection(_ value: StockTradeConnection, local: Bool? = nil) async throws -> (StockTradeRoute, StockTradeMeta) { fatalError() }
}

struct StockTradeMessage: View { let text: String; var body: some View { Text(text) } }
