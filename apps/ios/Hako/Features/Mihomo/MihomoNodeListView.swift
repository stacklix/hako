import SwiftUI

enum MihomoLineSection: String, CaseIterable, Identifiable {
    case groups = "策略组", nodes = "全部节点", favorites = "收藏"
    var id: Self { self }
}

private enum MihomoNodeListChoice: Hashable {
    case group(String), all, favorites
}

struct MihomoNodesView: View {
    @ObservedObject var store: MihomoStore
    @Binding var group: String
    @Binding var section: MihomoLineSection
    @State private var sorted = false
    @State private var managingGroups = false
    @State private var selectingNode: String?
    @Environment(\.colorScheme) private var colorScheme
    private var selectedGroup: String { store.groups.contains(group) ? group : store.fallbackGroup ?? "" }
    private var groupType: String { store.proxies[selectedGroup]?["type"].text ?? "" }
    private var currentNode: String { store.proxies[selectedGroup]?["now"].text ?? "" }
    private var members: [String] { store.proxies[selectedGroup]?["all"].array?.map(\.text) ?? [] }
    private var candidates: [String] {
        let names: [String]
        switch section {
        case .groups: names = members
        case .nodes: names = store.proxies.keys.filter { store.proxies[$0]?["all"].array == nil && !MihomoGroupDocument.builtins.contains($0) }.sorted()
        case .favorites: names = store.favorites.filter { store.proxies[$0] != nil }.sorted()
        }
        return MihomoNodePresentation.ordered(names, selected: currentNode, byDelay: sorted, proxies: store.proxies)
    }
    private var choice: Binding<MihomoNodeListChoice> {
        Binding(get: {
            switch section { case .groups: return .group(selectedGroup); case .nodes: return .all; case .favorites: return .favorites }
        }, set: { value in
            switch value {
            case .group(let name): group = name; section = .groups
            case .all: section = .nodes
            case .favorites: section = .favorites
            }
        })
    }
    private var menuTitle: String {
        switch section {
        case .groups: return selectedGroup.isEmpty ? "请选择策略组" : selectedGroup + (selectedGroup == store.fallbackGroup ? " · 兜底" : "")
        case .nodes: return "全部节点"
        case .favorites: return "收藏节点"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            groupPicker
            tools
            let nodes = candidates
            LazyVStack(spacing: 0) {
                ForEach(nodes, id: \.self) { node in
                    nodeRow(node).padding(.vertical, 12)
                    if node != nodes.last { Divider() }
                }
                if nodes.isEmpty { Text("暂无节点，可切换其他策略组或列表。").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 18) }
            }.mihomoCard()
            if !groupType.isEmpty && groupType != "Selector" {
                Text("此组由内核自动选择出口。").font(.footnote).foregroundStyle(.secondary)
            } else if section != .groups {
                Text("仅可选用属于上方操作目标组的节点。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $managingGroups, onDismiss: { Task { await store.refresh(.nodes) } }) { MihomoGroupManagementView(store: store) }
    }
    private var groupPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(section == .groups ? "策略组 · " + MihomoNodePresentation.typeTitle(groupType) : "节点列表")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("管理分组") { managingGroups = true }.font(.caption).frame(minHeight: 36).disabled(store.busy)
            }
            Menu {
                Picker("切换策略组或节点列表", selection: choice) {
                    Section("策略组") {
                        if selectedGroup.isEmpty { Text("请选择策略组").tag(MihomoNodeListChoice.group("")) }
                        ForEach(store.groups, id: \.self) { name in
                            Text(name + (name == store.fallbackGroup ? " · 兜底" : "")).tag(MihomoNodeListChoice.group(name))
                        }
                    }
                    Section("其他列表") {
                        Text("全部节点").tag(MihomoNodeListChoice.all)
                        Text("收藏节点").tag(MihomoNodeListChoice.favorites)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Text(menuTitle).font(.headline).multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(store.busy || selectingNode != nil)
                .accessibilityLabel("切换策略组或节点列表：" + menuTitle)
            if section != .groups {
                Text("操作目标组 · " + (selectedGroup.isEmpty ? "未选择" : selectedGroup)).font(.caption).foregroundStyle(.secondary)
            } else if selectedGroup.isEmpty {
                Text(store.fallbackTarget.map { "兜底目标为 \($0)，未指向策略组。" } ?? "兜底规则尚未读取或未配置，请手动选择。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.mihomoCard()
    }
    private var tools: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { count; Spacer(minLength: 6); sorting; testing }
            VStack(alignment: .leading, spacing: 4) { count; HStack(spacing: 16) { sorting; Spacer(); testing } }
        }
    }
    private var count: some View { Text("\(candidates.count) 个节点").font(.caption).foregroundStyle(.secondary) }
    private var sorting: some View {
        Button { sorted.toggle() } label: {
            HStack(spacing: 4) {
                if sorted { Image(systemName: "checkmark") }
                Text("延迟排序")
            }.font(.caption).foregroundStyle(sorted ? Color.blue : Color.secondary).frame(minHeight: 44)
        }.buttonStyle(.plain).accessibilityValue(sorted ? "已开启" : "未开启")
    }
    private var testing: some View {
        Button("测试延迟") { Task { _ = await store.perform(.delay(selectedGroup), tab: .nodes) } }
            .font(.caption).frame(minHeight: 44).disabled(store.busy || selectedGroup.isEmpty)
    }
    private func nodeRow(_ node: String) -> some View {
        let selected = node == currentNode
        let latency = MihomoNodeLatency(proxy: store.proxies[node])
        let selectable = groupType == "Selector" && members.contains(node)
        return Button { select(node) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(node).font(.subheadline.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.blue : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text(store.proxies[node]?["type"].text ?? "节点").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if selectingNode == node {
                        ProgressView().controlSize(.mini).accessibilityLabel("正在切换节点")
                    } else if selected { Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.blue) }
                    Text(latency.text).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(delayColor(latency.band))
                }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(store.busy || selectingNode != nil || !selectable || selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(selected ? "当前节点" : selectable ? "点按切换并核验此策略组的选择" : "此节点仅供查看")
    }
    private func select(_ node: String) {
        guard !store.busy, selectingNode == nil, node != currentNode,
              groupType == "Selector", members.contains(node) else { return }
        let targetGroup = selectedGroup
        selectingNode = node
        Task {
            _ = await store.perform(.select(group: targetGroup, node: node), tab: .nodes)
            selectingNode = nil
        }
    }
    private func delayColor(_ band: MihomoNodeLatency.Band) -> Color {
        let dark = colorScheme == .dark
        switch band {
        case .untested: return .secondary
        case .fast: return dark ? Color(red: 0.33, green: 0.80, blue: 0.50) : Color(red: 0.14, green: 0.51, blue: 0.30)
        case .medium: return dark ? Color(red: 0.94, green: 0.70, blue: 0.31) : Color(red: 0.60, green: 0.38, blue: 0)
        case .slow, .timeout: return dark ? Color(red: 1, green: 0.52, blue: 0.57) : Color(red: 0.78, green: 0.19, blue: 0.24)
        }
    }
}
