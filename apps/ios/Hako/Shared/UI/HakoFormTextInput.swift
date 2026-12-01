import SwiftUI
import UIKit

/// A single editable text row: labels/empty space extend focus without
/// replacing the text field's native cursor, selection or editing gestures.
struct HakoFormTextInput: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...5).focused($focused).keyboardType(keyboard)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
        .listRowInsets(EdgeInsets())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onChange(of: enabled) { _, value in if !value { focused = false } }
    }
}
