import SwiftUI

struct HakoClipboardHistoryView: View {
    @ObservedObject private var store = HakoClipboardStore.shared
    var body: some View {
        Group {
            if store.entries.isEmpty && store.error == nil {
                ContentUnavailableView("还没有复制记录", systemImage: "doc.on.clipboard",
                    description: Text("在 App 内点击复制按钮后，可在这里再次复制。"))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    if let error = store.error {
                        Section {
                            Text(error).font(.footnote).foregroundStyle(.orange)
                            Button("重试") { store.retry() }
                        }
                    }
                    ForEach(store.entries) { entry in
                        HakoClipboardRow(entry: entry) { store.remove(entry.id) }
                            .listRowBackground(HakoStyle.card)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                    Section {
                        Text("仅记录 App 内已接入的复制操作，不读取其他 App 的剪贴板。再次复制不新增记录、不更新时间或顺序。仅存本机，最多 100 条，左滑直接删除。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.listRowBackground(Color.clear)
                }.listStyle(.insetGrouped).scrollContentBackground(.hidden)
            }
        }
    }
}

private struct HakoClipboardRow: View {
    let entry: HakoClipboardEntry
    let remove: () -> Void
    @State private var revealed = false
    @State private var copied = false
    @GestureState private var swipeOffset: CGFloat = 0
    @Environment(\.scenePhase) private var phase
    private var preview: String {
        let text = entry.text.prefix(401)
        return String(text.prefix(400)) + (text.count > 400 ? "…" : "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 4) {
                Text(entry.sensitive && !revealed ? "••••••••••••" : preview)
                    .font(.subheadline.monospaced()).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .privacySensitive()
                if entry.sensitive {
                    Button { revealed.toggle() } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 36, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel(revealed ? "隐藏内容" : "显示内容")
                }
                Button {
                    HakoClipboard.recopy(entry)
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 36, height: 44)
                }.buttonStyle(.plain).accessibilityLabel(copied ? "已复制" : "再次复制")
            }
            Text(entry.source + " · " + entry.copiedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .offset(x: swipeOffset)
        .animation(.easeOut(duration: 0.18), value: swipeOffset == 0)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .updating($swipeOffset) { value, offset, _ in
                    let delta = value.translation
                    if delta.width < 0 && abs(delta.width) > abs(delta.height) * 1.5 {
                        offset = delta.width
                    }
                }
                .onEnded { value in
                    let delta = value.translation
                    guard delta.width <= -64, abs(delta.width) > abs(delta.height) * 1.5 else { return }
                    remove()
                }
        )
        .accessibilityAction(named: Text("删除"), remove)
        .onChange(of: phase) { _, value in if value != .active { revealed = false } }
        .onDisappear { revealed = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

struct HakoClipboardCopyButton: View {
    let text: String
    let source: String
    var sensitive = false
    @State private var copied = false
    var body: some View {
        Button {
            HakoClipboard.copy(text, source: source, sensitive: sensitive, localOnly: sensitive,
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
