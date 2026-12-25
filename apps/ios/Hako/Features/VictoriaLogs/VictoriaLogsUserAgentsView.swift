import SwiftUI

struct VLogsUserAgentsView: View {
    let inventory: VLogsUserAgentInventory
    @Binding var grouping: VLogsUserAgentGrouping
    let open: (VLogsFacet) -> Void
    @State private var selectedGroup: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var groups: [VLogsUserAgentGroup] { inventory.groups(for: grouping) }
    private var selected: VLogsUserAgentGroup? { groups.first { $0.id == selectedGroup } }
    private var agents: [VLogsFacet] { selected?.agents ?? inventory.agents }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if selected != nil {
                Button { selectedGroup = nil } label: {
                    Label("全部分组", systemImage: "chevron.left").font(.caption)
                        .frame(minHeight: 36, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(HakoStyle.link)
            }
            heading
            Text(summary).font(.caption2).foregroundStyle(.secondary)
            if inventory.agents.isEmpty {
                Text("当前范围暂无访问记录").font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVStack(spacing: 0) {
                    if grouping == .raw || selected != nil {
                        ForEach(agents) { agent in
                            Button { open(agent) } label: { agentRow(agent) }.buttonStyle(.plain)
                            if agent.id != agents.last?.id { Divider().padding(.horizontal, 15) }
                        }
                    } else {
                        ForEach(groups) { group in
                            Button { selectedGroup = group.id } label: { groupRow(group) }.buttonStyle(.plain)
                            if group.id != groups.last?.id { Divider().padding(.horizontal, 15) }
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            }
            Text(selected == nil ? grouping.note : "点击 UA 查看对应日志。")
                .font(.caption2).foregroundStyle(.secondary)
            if grouping != .raw && selected == nil {
                Text("分类依据 UA 自报信息，不代表已验证的系统或浏览器身份。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .onChange(of: grouping) { _, _ in selectedGroup = nil }
        .onChange(of: inventory) { _, _ in selectedGroup = nil }
    }

    private var summary: String {
        if let selected { return "\(selected.agents.count) 种原始 UA · \(selected.count.formatted()) 次访问" }
        if grouping == .raw { return "\(inventory.agents.count) 种原始 UA · \(inventory.total.formatted()) 次访问" }
        return "\(inventory.total.formatted()) 次访问 · \(groups.count) 个" + (grouping == .system ? "系统分组" : "浏览器分组")
    }

    private var heading: some View {
        ViewThatFits(in: .horizontal) {
            HStack { title; Spacer(minLength: 12); if selected == nil { groupMenu } }
            VStack(alignment: .leading, spacing: 8) { title; if selected == nil { groupMenu } }
        }
    }

    private var title: some View { Text(selected?.name ?? "User-Agent").font(.headline).fixedSize(horizontal: false, vertical: true) }

    private var groupMenu: some View {
        HStack(spacing: 7) {
            Text("分组").font(.caption2).foregroundStyle(.secondary)
            VLogsDropdown(title: "UA 分组方式", valueText: grouping.rawValue,
                          options: VLogsUserAgentGrouping.allCases.map { .init(value: $0, title: $0.rawValue) }, selection: $grouping)
        }
    }

    private func groupRow(_ group: VLogsUserAgentGroup) -> some View {
        HStack(spacing: 12) {
            Image(systemName: grouping == .browser && group.name != "未上报" && group.name != "其他客户端" ? "globe" : group.systemImage)
                .font(.body).foregroundStyle(.secondary).frame(width: 35, height: 35)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name).font(.subheadline.weight(.medium))
                Text("\(group.agents.count) 种原始 UA").font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(group.count.formatted()).font(.subheadline.weight(.medium)).monospacedDigit()
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            chevron
        }
        .padding(15).frame(maxWidth: .infinity, minHeight: 75, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityHint("查看此分组中的原始 UA")
    }

    private func agentRow(_ agent: VLogsFacet) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(agent.value.isEmpty ? "未上报 User-Agent" : agent.value)
                .font(.subheadline).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            Text(agent.count.formatted()).font(.subheadline).monospacedDigit()
            chevron
        }
        .padding(15).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityHint("查看此 UA 的日志")
    }

    private var chevron: some View { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
}
