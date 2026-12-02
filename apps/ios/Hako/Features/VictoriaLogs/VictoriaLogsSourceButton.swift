import SwiftUI

struct VLogsSourceButton: View {
    let sources: [VLogsFacet]
    let selected: [String]?
    let title: String
    let apply: ([String]?) -> Void

    private var choices: [VLogsFacet] {
        var values = sources
        for value in selected ?? [] where !values.contains(where: { $0.value == value }) {
            values.append(.init(value: value, count: 0))
        }
        return values
    }

    var body: some View {
        Menu {
            Toggle("全部来源", isOn: Binding(get: { selected == nil }, set: { if $0 { apply(nil) } }))
            if !choices.isEmpty { Divider() }
            ForEach(choices) { source in
                Toggle(source.value.isEmpty ? "未标注来源" : source.value, isOn: Binding(
                    get: { selected?.contains(source.value) == true },
                    set: { included in
                        var values = selected ?? []
                        if included { if !values.contains(source.value) { values.append(source.value) } }
                        else { values.removeAll { $0 == source.value } }
                        apply(values.isEmpty ? nil : values.sorted())
                    }
                ))
            }
        } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }.font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(minHeight: 36).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .menuActionDismissBehavior(.disabled)
        .accessibilityLabel("日志来源，" + title)
        .accessibilityHint("勾选一个或多个来源，立即生效；取消最后一项恢复全部来源")
    }
}
