// Compile the real takeover rows and shared button style without starting a Codex session.
import SwiftUI

struct SettingsSheet<Content: View>: View {
    let content: Content
    init(title: String, isBusy: Bool, @ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { content }
}

@MainActor final class WorkshopConversation: ObservableObject {
    var canTakeover = true
    func previewTakeover() async throws -> WorkshopTakeoverPreview { throw CancellationError() }
    func confirmTakeover(_ preview: WorkshopTakeoverPreview) async throws -> WorkshopTakeoverResult { throw CancellationError() }
}
