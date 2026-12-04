import SwiftUI

struct SettingsSheet<Content: View>: View {
    let content: Content
    init(title: String, @ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { content }
}
