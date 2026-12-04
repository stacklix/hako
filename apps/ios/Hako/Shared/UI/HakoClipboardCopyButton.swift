import SwiftUI

struct HakoClipboardCopyButton: View {
    let text: String
    let source: String
    var sensitive = false
    @State private var copied = false
    var body: some View {
        Button {
            HakoClipboard.copy(text, localOnly: sensitive,
                               expirationDate: sensitive ? Date.now.addingTimeInterval(120) : nil)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(text.isEmpty)
        .accessibilityLabel(copied ? "已复制" : "复制 " + source)
        .onChange(of: text) { _, _ in copied = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}
