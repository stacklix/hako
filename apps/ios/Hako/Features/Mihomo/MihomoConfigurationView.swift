import SwiftUI

struct MihomoConfigurationView: View {
    @ObservedObject var store: MihomoStore
    @Binding var section: MihomoConfigurationSection
    let openPage: (MihomoPage) -> Void
    let perform: (MihomoAction) -> Void
    @State private var managingGroups = false
    @State private var managingListeners = false
    @StateObject private var workspace = MihomoGroupWorkspace()
    @State private var managingRules = false
    @State private var editingRuleIndex: Int?
    @State private var editingRuleRaw: String?
    @State private var selectedRule: MihomoRulePreview?
    @State private var discardingDraft = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("配置内容", selection: $section) {
                ForEach(MihomoConfigurationSection.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            switch section {
            case .subscriptions: MihomoProfilesView(store: store)
            case .routing: routing
            case .settings: settings
            }
        }
        .sheet(isPresented: $managingGroups) { MihomoGroupManagementView(store: store, workspace: workspace) }
        .sheet(isPresented: $managingListeners) { MihomoListenerManagementView(store: store, workspace: workspace) }
        .sheet(isPresented: $managingRules) { MihomoRuleManagementView(store: store, workspace: workspace, initialIndex: editingRuleIndex, initialRule: editingRuleRaw) }
        .confirmationDialog("丢弃分组和规则草稿？", isPresented: $discardingDraft, titleVisibility: .visible) {
            Button("丢弃草稿", role: .destructive) {
                do { try workspace.discard() } catch { workspace.error = error.localizedDescription }
            }
        } message: { Text("清理当前配置的本机待应用修改，恢复到本次读取的远端配置，不会修改服务端文件或运行配置。") }
        .task(id: (store.connection?.id ?? "") + section.rawValue) {
            if section == .routing { await workspace.load(store); await store.refresh(.routing) }
        }
        .sheet(item: $selectedRule) { preview in
            SettingsSheet(title: "规则详情") {
                VStack(alignment: .leading, spacing: 18) {
                    LabeledContent("规则位置", value: "第 \(preview.index + 1) 条")
                    ruleField("类型", preview.rule["type"].text)
                    ruleField("匹配内容", preview.rule["payload"].text.isEmpty ? "所有流量" : preview.rule["payload"].text)
                    ruleField("目标策略", preview.rule["proxy"].text)
                }.padding(24)
            }
        }
    }
    private var routing: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("运行模式").font(.headline)
            let mode = store.data["configs"]?["mode"].text ?? ""
            MihomoMenuField(title: "当前模式", value: ["rule": "规则", "global": "全局代理", "direct": "全部直连"][mode] ?? "未读取",
                selection: Binding(get: { mode }, set: { perform(.mode($0)) })) {
                if mode.isEmpty { Text("未读取").tag("") }
                Text("规则").tag("rule"); Text("全局代理").tag("global"); Text("全部直连").tag("direct")
            }.disabled(store.busy || store.data["configs"] == nil).mihomoCard()
            HStack {
                Text("分流规则").font(.headline); Spacer()
                Button("管理规则 ›") { editingRuleIndex = nil; managingRules = true }.font(.caption).disabled(store.busy)
            }
            let source = displayedRules
            let indices = MihomoRouting.summaryIndices(source)
            VStack(spacing: 10) {
                ForEach(indices, id: \.self) { index in
                    let rule = source[index]
                    MihomoMenuRow(title: rule["payload"].text.isEmpty ? (rule["type"].text.lowercased() == "match" ? "未匹配流量" : "所有流量") : rule["payload"].text,
                        detail: rule["type"].text + " → " + rule["proxy"].text) {
                        if hasDraft { editingRuleIndex = index; editingRuleRaw = workspace.document.ruleValues[index]; managingRules = true }
                        else { selectedRule = .init(index: index, rule: rule) }
                    }
                    if index != indices.last { Divider() }
                }
                if indices.isEmpty { MihomoNotice(text: store.data["rules"] == nil ? "规则尚未成功读取。" : "服务端未返回规则。") }
            }.mihomoCard()
            Text("共 \(source.count) 条规则 · \(hasDraft && !workspace.changes.isEmpty ? "本机草稿" : "当前配置")，完整列表见「管理规则」。")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Text("分组与策略").font(.headline); Spacer()
                Button("管理分组 ›") { managingGroups = true }.font(.caption).disabled(store.busy)
            }
            let groups = displayedGroups
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(groups.prefix(3).enumerated()), id: \.offset) { index, group in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(group.name).font(.subheadline.weight(.medium))
                        Text(group.detail).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if index < min(3, groups.count) - 1 { Divider() }
                }
                if groups.isEmpty { MihomoNotice(text: workspace.working ? "正在读取分组…" : "分组尚未成功读取。") }
            }.mihomoCard()
            Text("共 \(groups.count) 个分组 · 在管理分组中新增、修改或删除。")
                .font(.footnote).foregroundStyle(.secondary)
            MihomoMenuRow(title: "监听器", detail: "listeners 合并配置 · 管理入站协议与分流") {
                managingListeners = true
            }.disabled(store.busy).mihomoCard()
            if let error = workspace.error { MihomoNotice(text: error, error: true) }
            if hasDraft, !workspace.changes.isEmpty {
                Button { editingRuleIndex = nil; managingRules = true } label: {
                    HStack { Text("\(workspace.changes.count) 项待应用变更"); Spacer(); Text("查看 ›") }
                        .font(.footnote).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.blue)
            }
            if workspace.instanceID == store.connection?.id, workspace.canDiscard {
                Button("丢弃分组和规则草稿", role: .destructive) { discardingDraft = true }
                    .font(.footnote).frame(minHeight: 44)
            }
        }
    }
    private var hasDraft: Bool { workspace.instanceID == store.connection?.id && workspace.draft != nil }
    private var displayedRules: [MihomoJSON] {
        guard hasDraft else { return store.rules }
        return workspace.document.ruleValues.map { raw in
            let parts = MihomoGroupDocument.ruleFields(raw), index = MihomoGroupDocument.policyIndex(parts)
            return .fields(["type": parts.first ?? "", "payload": MihomoRuleEntry.isMatch(raw) ? "" : parts.count > 1 ? parts[1] : "", "proxy": index.map { parts[$0] } ?? "子规则"])
        }
    }
    private var displayedGroups: [(name: String, detail: String)] {
        if hasDraft {
            return workspace.document.groups.map { group in
                let count = (try? workspace.document.preview(group).count).map { "\($0) 个成员" } ?? "成员待校验"
                return (group["name"].text, group["type"].text + " · " + (workspace.document.hasProviders(group) ? "含代理集合成员" : count))
            }
        }
        return store.groups.map { name in
            let group = store.proxies[name]
            return (name, (group?["type"].text ?? "") + " · \(group?["all"].array?.count ?? 0) 个成员")
        }
    }
    private func ruleField(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.isEmpty ? "未提供" : value).font(.subheadline).textSelection(.enabled)
        }
    }
    private var settings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("诊断").font(.headline)
            VStack(spacing: 12) {
                MihomoMenuRow(title: "实时日志", detail: "前台接收，关闭页面即停止") { openPage(.logs) }; Divider()
                MihomoMenuRow(title: "DNS 查询", detail: "查询远端内核") { openPage(.dns) }; Divider()
                MihomoMenuRow(title: "缓存管理", detail: "DNS / Fake-IP") { openPage(.cache) }
            }.mihomoCard()
            Text("内核与外观").font(.headline)
            VStack(spacing: 12) {
                MihomoMenuRow(title: "内核管理", detail: store.data["kernel"]?["status"].text ?? "尚未读取") { openPage(.kernel) }; Divider()
                MihomoMenuField(title: "显示模式", value: ["system": "跟随系统", "light": "浅色", "dark": "深色"][store.configuration.appearance] ?? "跟随系统",
                    selection: Binding(get: { store.configuration.appearance }, set: store.appearance)) {
                    Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                }
            }.mihomoCard()
        }
    }
}

private struct MihomoRulePreview: Identifiable {
    let id = UUID()
    let index: Int
    let rule: MihomoJSON
}
