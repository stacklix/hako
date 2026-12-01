import SwiftUI

struct VLogsSourceButton: View {
    let sources: [VLogsFacet]
    let selected: [String]?
    let title: String
    let apply: ([String]?) -> Void
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 4) { Text(title).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 9)) }
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 8)
        }
        .buttonStyle(.plain).accessibilityLabel("日志来源，" + title).accessibilityHint("选择一个或多个来源")
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            VLogsSourcePopover(sources: sources, selected: selected) { value in apply(value); open = false }
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct VLogsSourcePopover: View {
    let sources: [VLogsFacet]
    let apply: ([String]?) -> Void
    @State private var selected: [String]?
    @State private var keyword = ""
    @FocusState private var searchFocused: Bool
    init(sources: [VLogsFacet], selected: [String]?, apply: @escaping ([String]?) -> Void) {
        var values = sources
        for value in selected ?? [] where !values.contains(where: { $0.value == value }) { values.append(.init(value: value, count: 0)) }
        self.sources = values; self.apply = apply; _selected = State(initialValue: selected)
    }
    private var filtered: [VLogsFacet] { sources.filter { keyword.isEmpty || $0.label.localizedCaseInsensitiveContains(keyword) } }
    var body: some View {
        VStack(spacing: 4) {
            if sources.count > 6 {
                VStack(alignment: .leading, spacing: 5) {
                    Text("搜索来源").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("输入来源名称…", text: $keyword).font(.system(size: 14)).focused($searchFocused).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("搜索日志来源")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
            }
            choice("全部来源", selected: selected == nil, count: nil) { selected = nil }
            Divider()
            if filtered.isEmpty { Text("未找到来源").font(.caption).foregroundStyle(.secondary).padding(12) }
            else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(filtered) { value in
                            choice(value.value.isEmpty ? "未标注来源" : value.value, selected: selected?.contains(value.value) == true, count: value.count) {
                                var values = selected ?? []
                                if values.contains(value.value) { values.removeAll { $0 == value.value } } else { values.append(value.value) }
                                selected = values
                            }
                        }
                    }
                }.frame(height: min(CGFloat(filtered.count) * 44, 264))
            }
            Divider()
            HStack {
                Text(selected.map { "已选 \($0.count) 个" } ?? "包含后续新增来源").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { apply(selected) }.font(.caption).disabled(selected?.isEmpty == true)
            }.padding(.vertical, 6)
        }.padding(12).frame(width: 240)
    }
    private func choice(_ name: String, selected: Bool, count: Int64?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: selected ? "checkmark.square.fill" : "square").foregroundStyle(selected ? Color.blue : Color.secondary)
                Text(name).foregroundStyle(.primary).lineLimit(2)
                Spacer(minLength: 4)
                if let count { Text(count.formatted()).font(.caption2).foregroundStyle(.secondary) }
            }.font(.system(size: 12)).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
