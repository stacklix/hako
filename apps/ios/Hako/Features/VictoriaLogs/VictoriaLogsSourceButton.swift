import SwiftUI

struct VLogsSourceButton: View {
    let sources: [VLogsFacet]
    let selected: [String]?
    let title: String
    let apply: (String?) -> Void

    private var choices: [VLogsFacet] {
        var values = sources
        for value in selected ?? [] where !values.contains(where: { $0.value == value }) {
            values.append(.init(value: value, count: 0))
        }
        return values
    }

    var body: some View {
        Menu {
            Button { apply(nil) } label: {
                HStack { Text("全部来源"); if selected == nil { Image(systemName: "checkmark") } }
            }
            if !choices.isEmpty { Divider() }
            ForEach(choices) { source in
                Button { apply(source.value) } label: {
                    HStack {
                        Text(source.label)
                        if selected == [source.value] { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }.font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(minHeight: 36).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .tint(.primary)
        .accessibilityLabel("日志来源，" + title)
        .accessibilityHint("选择一个来源后立即生效，选择全部来源取消限制")
    }
}
