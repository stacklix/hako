import SwiftUI

struct HakoClipboardCopyButton: View {
    let text: String
    let source: String
    var sensitive = false
    var showsTitle = false
    @State private var copied = false
    var body: some View {
        Button {
            HakoClipboard.copy(text, localOnly: sensitive,
                               expirationDate: sensitive ? Date.now.addingTimeInterval(120) : nil)
            copied = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if showsTitle { Text(copied ? "已复制" : "复制") }
            }
            .foregroundStyle(showsTitle ? Color.primary : Color.secondary)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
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
