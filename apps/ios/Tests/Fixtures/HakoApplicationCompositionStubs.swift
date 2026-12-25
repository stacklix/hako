// Isolated composition test doubles; production module entry files remain real.
import SwiftUI

@MainActor final class GlobalProxyStore {
    static let shared = GlobalProxyStore()
    private(set) var foregroundRefreshes = 0
    func synchronizeLiveActivity() async { foregroundRefreshes += 1 }
}
import Foundation

struct GlobalProxyView: View { var body: some View { EmptyView() } }
struct HeadplaneView: View { var body: some View { EmptyView() } }
struct RouterView: View { var body: some View { EmptyView() } }
struct QinglongView: View { var body: some View { EmptyView() } }
struct MihomoView: View { var body: some View { EmptyView() } }
struct VictoriaLogsView: View { var body: some View { EmptyView() } }
struct CloudServersView: View { var body: some View { EmptyView() } }
struct ContainersView: View { var body: some View { EmptyView() } }
struct DeviceManagementView: View { var body: some View { EmptyView() } }
struct CodeWorkshopView: View { var body: some View { EmptyView() } }
struct HandyToolsView: View { var body: some View { EmptyView() } }
struct HandyToolsRandomStringView: View { var body: some View { EmptyView() } }
struct HandyToolsQRScannerView: View { var body: some View { EmptyView() } }
struct HandyToolsQRCodeView: View { var body: some View { EmptyView() } }
struct HandyToolsRSAView: View { var body: some View { EmptyView() } }
struct HandyToolView: View {
    let tool: HandyTool
    var body: some View { tool.content() }
}
struct SportsView: View { var body: some View { EmptyView() } }
struct CompassView: View { var body: some View { EmptyView() } }
struct NotebookView: View { var body: some View { EmptyView() } }
struct UsageEntry: View { var body: some View { EmptyView() } }
struct InvestmentView: View { var body: some View { EmptyView() } }
struct InvestmentReferenceView: View { var body: some View { EmptyView() } }
struct CryptoView: View { var body: some View { EmptyView() } }
struct StockTradeView: View { var body: some View { EmptyView() } }
struct NotificationManagementView: View { var body: some View { EmptyView() } }

@MainActor final class HakoShortcutRegistry { var calls: [String] = [] }
@MainActor final class HakoPinRegistry {
    var calls: [String] = []
    private(set) var routes: [String: [String]] = [:]
    func register(applicationID: String, route: String, icon: ((HakoPinnedPage) -> AnyView)? = nil,
                  content: @escaping (HakoPinnedPage) -> AnyView) {
        routes[applicationID, default: []].append(route)
    }
    private(set) var collectionIDs: [String] = []
    func registerCollection(id: String, title: String,
                            content: @escaping (@escaping (HakoPinnedPage) -> Void) -> AnyView) {
        precondition(!collectionIDs.contains(id))
        collectionIDs.append(id)
    }
}
@MainActor final class HakoCloudSettings {
    var scopes: [String] = []
    func registerBackupScopes(_ values: [String]) { scopes += values }
}
@MainActor enum WorkshopNotificationContributor {
    static func registerNotifications(in registry: ApplicationNotificationRegistry<WorkshopPushNotice, AnyView>) {
        registry.register(for: .codeWorkshop, isViewing: { _ in true }, preview: { _, _ in AnyView(EmptyView()) })
    }
}
@MainActor final class FinanceMonitorStore {
    static let shared = FinanceMonitorStore()
    var requestedEventID: String?
    var openNotifications = false
    private(set) var refreshes = 0
    func refresh(force: Bool) async { precondition(force); refreshes += 1 }
}
@MainActor final class InvestmentShareRequests {
    static let shared = InvestmentShareRequests()
    private(set) var refreshes = 0
    func refresh() async { refreshes += 1 }
}
@MainActor enum WorkshopShareContributor {
    static func routes() -> [HakoShareRoute] { [] }
    static func importImages() async { }
}
@MainActor enum WorkshopPinContributor { static func register(in registry: HakoPinRegistry) { registry.calls.append("workshop") } }
@MainActor enum ArcanePinContributor { static func register(in registry: HakoPinRegistry) { registry.calls.append("arcane") } }
@MainActor enum InvestmentShortcutContributor { static func registerShortcuts(in registry: HakoShortcutRegistry) { registry.calls.append("investment") } }
@MainActor enum CryptoShortcutContributor { static func registerShortcuts(in registry: HakoShortcutRegistry) { registry.calls.append("crypto") } }
@MainActor enum UsageShortcutContributor { static func registerShortcuts(in registry: HakoShortcutRegistry) { registry.calls.append("usage") } }
enum InvestmentBackup { static let scopes = ["investment"] }
enum WorkshopBackup { static let scopes = ["workshop"] }
enum FinanceDataBackup { static let scopes = ["finance-data"] }

enum HakoLogSource { case investment, crypto }
enum MarketAPIRequestContext {
    @TaskLocal static var reason: String?
}
enum HTTPTransport {
    static func data(for request: URLRequest, source: HakoLogSource, secrets: [String],
                     logBody: Bool, logErrorBody: Bool = false) async throws -> (Data, URLResponse) {
        preconditionFailure("Composition tests must not call the network")
    }
}

enum LongbridgeEndpoint { static let mainland = URL(string: "https://quotes.invalid") }

@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ message: String, detail: String = "") {}
}
