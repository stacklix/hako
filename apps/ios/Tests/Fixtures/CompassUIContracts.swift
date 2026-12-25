// Isolate the compass UI from host navigation and sheet diagnostics.
import SwiftUI

enum CompassApplicationModule { static let page = "compass" }
struct HakoPinButton: View {
    let page: String
    var body: some View { EmptyView() }
}
private struct CompassPinPreviewKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var hakoPinPreview: Bool {
        get { self[CompassPinPreviewKey.self] }
        set { self[CompassPinPreviewKey.self] = newValue }
    }
}
struct SettingsSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}
