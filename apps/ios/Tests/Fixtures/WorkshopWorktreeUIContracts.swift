// Typecheck the real worktree menu and editor without a live computer or Git mutation.
import SwiftUI

struct SettingsSheet<Content: View>: View {
    let content: Content
    init(title: String, hasChanges: Bool = false, isBusy: Bool = false,
         saveEnabled: Bool = true, onSave: (() -> Void)? = nil,
         saveInProgress: Bool = false, saveAccessibilityLabel: String = "保存",
         @ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { content }
}

@MainActor final class WorkshopStore: ObservableObject {
    var scope = "test"
    var sessions: [WorkshopSession] = []
    func cachedSessionApplications(for agent: WorkshopAgent) -> [WorkshopApplication] { [] }
    func cacheSessionWorktrees(_ values: [WorkshopWorktree], agent: WorkshopAgent, application: WorkshopApplication) { }
    func refresh() async { }
    func call<T: Decodable>(_ agent: WorkshopAgent, _ command: String, _ params: [String: String]) async throws -> T {
        throw CancellationError()
    }
}
