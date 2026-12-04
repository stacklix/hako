// Typecheck-only contracts for the host store and shared sheet shell.
// IPv6 models, configuration editors, resource screen and input rows stay real.
import SwiftUI

@MainActor final class RouterStore: ObservableObject {
    var snapshot: RouterSnapshot?
    var busy = false, writable = true, fresh = true
    var resources: [RouterResource: RouterJSON] = [:]
    var freshResources = Set<RouterResource>()
    var resourceDates: [RouterResource: Date] = [:]
    var errors: [RouterResource: String] = [:]
    var message: String?
    func value(_ resource: RouterResource) -> RouterJSON { resources[resource] ?? .null }
    func canEdit(_ resource: RouterResource) -> Bool { true }
    func refresh(_ resources: [RouterResource]) async { }
    func apply(_ change: RouterConfigurationChange) async throws { }
    func reboot() async throws { }
    func wake(mac: String) async throws { }
}
struct SettingsSheet<Content: View>: View {
    let content: Content
    init(title: String, hasChanges: Bool = false, isBusy: Bool = false, saveEnabled: Bool = true,
         onSave: (() -> Void)? = nil, saveInProgress: Bool = false, @ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { content }
}
struct RouterField<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}
struct HakoActionButtonStyle: ButtonStyle {
    var primary = true
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
enum HakoClipboard { static func copy(_ value: String) { } }
