import SwiftUI

private struct MihomoEditingGroup: Identifiable {
    let id = UUID()
    var form: MihomoGroupForm
}
private struct MihomoDeletingGroup: Identifiable { let id: String }

struct MihomoGroupManagementView: View {
    @ObservedObject var store: MihomoStore
    @StateObject private var workspace: MihomoGroupWorkspace
    @State private var editing: MihomoEditingGroup?
    @State private var deleting: MihomoDeletingGroup?
    @State private var review = false
    @State private var discard = false
    init(store: MihomoStore, workspace: MihomoGroupWorkspace? = nil) {
        self.store = store; _workspace = StateObject(wrappedValue: workspace ?? MihomoGroupWorkspace())
    }
    var body: some View {
        SettingsSheet(title: "分组管理", isBusy: workspace.working) {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("当前配置").font(.caption).foregroundStyle(.secondary)
                            Text(workspace.draft?.profileName ?? "尚未读取")
                        }
                        Spacer()
                        Text(workspace.changes.isEmpty ? "已应用" : "待应用 \(workspace.changes.count) 项")
                            .font(.caption).foregroundStyle(.secondary)
                    }.mihomoSeparator()
                    LabeledContent("保存方式", value: "托管配置修改").mihomoSeparator()
                } footer: { Text("规则与分组共用配置草稿。远程订阅的修改保存为托管差异补丁，应用前检查冲突并校验完整配置。") }
                if let error = workspace.error { Section { MihomoNotice(text: error, error: true) } }
                if workspace.canRecheck {
                    Section {
                        Button("重新核对应用结果") { Task { await workspace.recheck(store) } }
                            .buttonStyle(HakoActionButtonStyle(primary: false)).hakoFormRow()
                    }
                }
                if let message = workspace.message { Section { MihomoNotice(text: message) } }
                Section("策略组 · \(workspace.document.groups.count)") {
                    ForEach(workspace.document.groups, id: \.groupName) { group in
                        Button {
                            do { editing = .init(form: try MihomoGroupForm(group)) }
                            catch { workspace.error = error.localizedDescription }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(group.groupName).foregroundStyle(.primary)
                                    Text(summary(group)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 5)
                                Text(group["type"].text).font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.mihomoSeparator().disabled(!workspace.editable || workspace.working)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button { deleting = .init(id: group.groupName) } label: { Label("删除", systemImage: "trash") }
                                    .buttonStyle(.automatic).tint(.red)
                                    .disabled(!workspace.editable || workspace.working)
                            }
                    }
                }
                Section {
                    Button("重新读取远端配置") { Task { await workspace.load(store) } }.disabled(workspace.working)
                    if workspace.canDiscard { Button("丢弃草稿", role: .destructive) { discard = true }.disabled(workspace.working) }
                } footer: { Text("编辑已有分组会保留未修改字段。删除或重命名时，同时检查规则、其他分组和出站引用。") }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = .init(form: .init()) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增分组").disabled(!workspace.editable || workspace.working)
                }
            }
            .overlay { if workspace.working { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .safeAreaInset(edge: .bottom) {
                if !workspace.changes.isEmpty {
                    Button("查看变更并应用") {
                        Task { await workspace.preview(store); if workspace.previewReady { review = true } }
                    }.buttonStyle(HakoActionButtonStyle()).disabled(!workspace.canApply)
                        .padding(20).background(MihomoStyle.background)
                }
            }
        }
        .task { await workspace.load(store) }
        .sheet(item: $editing) { item in MihomoGroupEditor(workspace: workspace, initial: item.form) }
        .sheet(item: $deleting) { item in MihomoGroupDeletion(workspace: workspace, name: item.id) }
        .sheet(isPresented: $review) { MihomoGroupReview(store: store, workspace: workspace) }
        .confirmationDialog("丢弃已保存草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("丢弃草稿", role: .destructive) { do { try workspace.discard() } catch { workspace.error = error.localizedDescription } }
        } message: { Text("恢复到本次读取的远端配置；不会修改服务端。") }
    }
    private func summary(_ group: MihomoJSON) -> String {
        let type = MihomoGroupType(rawValue: group["type"].text)?.title ?? "其他类型"
        if workspace.document.hasProviders(group) { return type + " · 含代理集合成员" }
        return type + " · \((try? workspace.document.preview(group).count).map(String.init) ?? "—") 个成员"
    }
}

private extension MihomoJSON { var groupName: String { self["name"].text } }

private struct MihomoGroupEditor: View {
    @ObservedObject var workspace: MihomoGroupWorkspace
    let initial: MihomoGroupForm
    @State private var form: MihomoGroupForm
    @State private var error: String?
    @State private var cancelEditing = false
    @Environment(\.dismiss) private var dismiss
    init(workspace: MihomoGroupWorkspace, initial: MihomoGroupForm) {
        self.workspace = workspace; self.initial = initial; _form = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: initial.originalName == nil ? "创建分组" : "编辑分组", hasChanges: form != initial,
                      saveEnabled: !form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      onSave: save, saveAccessibilityLabel: "保存分组草稿") {
            Form {
                Section("基本信息") {
                    HakoFormTextInput(title: "分组名称", placeholder: "例如：香港优选", text: $form.name)
                    Picker("分组类型", selection: $form.type) {
                        ForEach(MihomoGroupType.allCases) { Text($0.title + " · " + $0.rawValue).tag($0) }
                    }.mihomoSeparator()
                }
                Section { Text(form.type.detail).font(.footnote).foregroundStyle(.secondary) }
                Section {
                    Picker("动态节点", selection: $form.source) {
                        if form.originalName != nil { Text("保留现有来源").tag("existing") }
                        Text("全部配置节点").tag("all")
                        Text("不使用动态节点").tag("manual")
                    }.mihomoSeparator()
                    NavigationLink { MihomoGroupMembers(form: $form, document: workspace.document) } label: {
                        HStack { Text("固定成员"); Spacer(); Text("\(form.members.count) 个").foregroundStyle(.secondary) }
                    }.mihomoSeparator()
                } header: { Text("节点来源") } footer: {
                    Text(form.source == "all" ? "配置中新增的节点会自动参与筛选。固定成员排在动态节点之前。" : form.source == "existing" ? "保留 use、include-all 等现有来源。代理集合成员以服务端合成结果为准。" : "仅使用固定成员；订阅新增节点不会自动加入。")
                }
                Section("节点筛选") {
                    NavigationLink { MihomoGroupFilters(form: $form, document: workspace.document) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("筛选规则")
                            Text(form.include.isEmpty ? "全部名称" : "包含 " + form.include).font(.caption).foregroundStyle(.secondary)
                        }
                    }.mihomoSeparator()
                    NavigationLink { MihomoGroupMemberPreview(form: form, document: workspace.document) } label: {
                        HStack { Text("预览成员"); Spacer(); Text(memberCount).foregroundStyle(.secondary) }
                    }.mihomoSeparator()
                }
                if form.type != .select { health }
                if let error { Section { MihomoNotice(text: error, error: true) } }
            }
        }
        .confirmationDialog("放弃未保存修改？", isPresented: $cancelEditing, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
        }
    }
    private var memberCount: String {
        guard let value = try? form.value(), let members = try? workspace.document.preview(value) else { return "规则待检查" }
        return "\(members.count) 个" + (workspace.document.hasProviders(value) ? " + 代理集合" : "")
    }
    private var health: some View {
        Section {
            HakoFormTextInput(title: "测试 URL", placeholder: "https://…", text: $form.url, keyboard: .URL)
            HakoFormTextInput(title: "检测间隔（秒）", placeholder: "300", text: $form.interval, keyboard: .numberPad)
            HakoFormTextInput(title: "超时（毫秒）", placeholder: "5000", text: $form.timeout, keyboard: .numberPad)
            if form.type == .urlTest { HakoFormTextInput(title: "切换容差（毫秒）", placeholder: "50", text: $form.tolerance, keyboard: .numberPad) }
            if form.type == .loadBalance {
                Picker("负载均衡策略", selection: $form.strategy) {
                    Text("一致性哈希").tag("consistent-hashing"); Text("轮询").tag("round-robin"); Text("粘性会话").tag("sticky-sessions")
                }.mihomoSeparator()
            }
            Toggle("仅在被使用时检测", isOn: $form.lazy).mihomoSeparator()
        } header: { Text("健康检查") } footer: {
            Text("分组健康检查针对固定节点；通过 use 引用的代理集合使用其自身健康检查。动态节点按名称排序，需明确回退顺序时请使用固定成员。")
        }
    }
    private func save() {
        do { try workspace.save(form); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct MihomoGroupFilters: View {
    @Binding var form: MihomoGroupForm
    let document: MihomoGroupDocument
    @State private var error: String?
    var body: some View {
        Form {
            Section {
                Toggle("使用关键词", isOn: Binding(get: { form.keywordMode }, set: { enabled in
                    do { try form.setKeywordMode(enabled); error = nil }
                    catch { self.error = error.localizedDescription }
                })).mihomoSeparator()
            } footer: { Text(form.keywordMode ? "关键词用逗号分隔，匹配任一项；包含留空表示全部，排除优先。" : "使用 Mihomo 正则表达式。预览为本机匹配，服务端配置校验为最终依据。") }
            Section("名称规则") {
                HakoFormTextInput(title: form.keywordMode ? "包含任一关键词" : "包含正则表达式", placeholder: form.keywordMode ? "香港,新加坡" : "(?i)香港|HK|新加坡|SG", text: $form.include)
                HakoFormTextInput(title: form.keywordMode ? "排除任一关键词" : "排除正则表达式", placeholder: form.keywordMode ? "剩余流量,到期" : "剩余流量|到期", text: $form.exclude)
            }
            if !form.members.isEmpty {
                Section {
                    Toggle("包含规则也筛选固定成员", isOn: $form.filtersFixedMembers).mihomoSeparator()
                } footer: {
                    Text(form.filtersFixedMembers
                         ? "开启后，固定成员也按包含规则筛选；保存时仅保留匹配成员。保存前关闭可恢复当前选择；已保存移出的成员需重新选择。"
                         : "此分组有 \(form.members.count) 个固定成员，包含规则不会移除它们；排除规则仍然生效。")
                }
            }
            if let error { Section { MihomoNotice(text: error, error: true) } }
            Section("排除节点类型") {
                ForEach(["Shadowsocks", "Trojan", "Vmess", "Vless"], id: \.self) { type in
                    Toggle(type, isOn: Binding(get: {
                        form.excludeTypes.split(separator: "|").contains { $0.lowercased() == type.lowercased() }
                    }, set: { selected in
                        var values = form.excludeTypes.split(separator: "|").map(String.init).filter { $0.lowercased() != type.lowercased() }
                        if selected { values.append(type) }
                        form.excludeTypes = values.joined(separator: "|")
                    })).mihomoSeparator()
                }
                HakoFormTextInput(title: "全部排除类型（可手填）", placeholder: "Shadowsocks|Trojan", text: $form.excludeTypes)
            }
            MihomoGroupMemberSections(form: form, document: document, title: "匹配成员")
        }
        .scrollDismissesKeyboard(.interactively)
        .background { HakoFormKeyboardDismissal() }
        .navigationTitle("节点筛选").navigationBarTitleDisplayMode(.inline)
    }
}

private struct MihomoGroupMembers: View {
    @Binding var form: MihomoGroupForm
    let document: MihomoGroupDocument
    @State private var search = ""
    var body: some View {
        List {
            Section("已选择 · 拖动排序") {
                ForEach(form.members, id: \.self) { Text($0).mihomoSeparator() }
                    .onMove { form.members.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { form.members.remove(atOffsets: $0) }
            }
            Section("可用成员") {
                HakoFormTextInput(title: "搜索成员", placeholder: "节点或分组名称", text: $search)
                ForEach(document.memberNames.filter { $0 != form.originalName && (search.isEmpty || $0.localizedCaseInsensitiveContains(search)) }, id: \.self) { name in
                    Button {
                        if form.members.contains(name) { form.members.removeAll { $0 == name } } else { form.members.append(name) }
                    } label: {
                        HStack { Text(name).foregroundStyle(.primary); Spacer(); if form.members.contains(name) { Image(systemName: "checkmark").foregroundStyle(.blue) } }
                    }.mihomoSeparator()
                }
            }
        }.navigationTitle("固定成员").navigationBarTitleDisplayMode(.inline)
            .toolbar { EditButton() }
    }
}

private struct MihomoGroupMemberPreview: View {
    let form: MihomoGroupForm
    let document: MihomoGroupDocument
    var body: some View {
        List {
            MihomoGroupMemberSections(form: form, document: document, title: "最终配置成员")
        }.navigationTitle("成员预览").navigationBarTitleDisplayMode(.inline)
    }
}

private struct MihomoGroupMemberSections: View {
    let form: MihomoGroupForm
    let document: MihomoGroupDocument
    let title: String
    var body: some View {
        Group {
            if let value = try? form.value(), let members = try? document.preview(value) {
                Section("\(title) · \(members.count)") {
                    ForEach(Array(members.enumerated()), id: \.element) { index, name in
                        HStack {
                            Text("\(index + 1)").font(.caption).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) { Text(name); Text(form.members.contains(name) ? "固定成员" : "动态筛选").font(.caption).foregroundStyle(.secondary) }
                        }.mihomoSeparator()
                    }
                    if members.isEmpty { Text("没有匹配节点").foregroundStyle(.secondary) }
                }
                if document.hasProviders(value) { Section { Text("此分组还包含代理集合成员，本页仅预览配置内的节点；应用前由服务端检查完整合成结果。").font(.footnote).foregroundStyle(.secondary) } }
            } else { Section { MihomoNotice(text: "分组字段或筛选表达式无效，请返回检查。", error: true) } }
        }
    }
}

private struct MihomoGroupDeletion: View {
    @ObservedObject var workspace: MihomoGroupWorkspace
    let name: String
    @State private var replacement = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    private var references: [MihomoGroupReference] { workspace.document.references(to: name) }
    var body: some View {
        SettingsSheet(title: "删除分组") {
            List {
                Section { Text("删除「\(name)」？").font(.headline) } footer: { Text("保存删除草稿，应用后生效。远程订阅原文保持不变。") }
                if !references.isEmpty {
                    Section("检测到 \(references.count) 处引用") {
                        ForEach(references) { Text($0.location).font(.footnote).mihomoSeparator() }
                    }
                    Section {
                        Picker("将引用替换为", selection: $replacement) {
                            Text("请选择").tag("")
                            ForEach(workspace.document.memberNames.filter { $0 != name }, id: \.self) { Text($0).tag($0) }
                        }.mihomoSeparator()
                    } footer: { Text("未选择替代项时不能删除。替换后会再次检查循环引用。") }
                }
                if let error { Section { MihomoNotice(text: error, error: true) } }
            }.safeAreaInset(edge: .bottom) {
                Button("删除并保存草稿", role: .destructive) {
                    do { try workspace.remove(name, replacement: replacement.isEmpty ? nil : replacement); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(HakoActionButtonStyle(destructive: true))
                    .disabled(!references.isEmpty && replacement.isEmpty).padding(20).background(MihomoStyle.background)
            }
        }
    }
}

struct MihomoGroupReview: View {
    @ObservedObject var store: MihomoStore
    @ObservedObject var workspace: MihomoGroupWorkspace
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SettingsSheet(title: "查看配置变更", isBusy: workspace.working) {
            List {
                Section(workspace.draft?.profileName ?? "当前配置") {
                    ForEach(Array(workspace.changes.enumerated()), id: \.offset) { _, text in Text(text).mihomoSeparator() }
                }
                if let after = workspace.previewSource, let draft = workspace.draft {
                    MihomoFileComparisonView(name: "规则与分组 · 编辑配置", before: draft.source, after: after)
                }
                Section {
                    Text("服务端配置预览已通过。确认后校验完整配置，保存托管修改并重启内核，再回查分组和规则顺序。现有连接可能短暂中断。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error = workspace.error { Section { MihomoNotice(text: error, error: true) } }
            }.safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("继续编辑") { dismiss() }.buttonStyle(HakoActionButtonStyle(primary: false))
                    if workspace.canRecheck {
                        Button("重新核对") { Task { await workspace.recheck(store); if workspace.changes.isEmpty { dismiss() } } }
                            .buttonStyle(HakoActionButtonStyle())
                    } else {
                        Button("确认应用") { Task { await workspace.apply(store); if workspace.changes.isEmpty { dismiss() } } }
                            .buttonStyle(HakoActionButtonStyle()).disabled(!workspace.previewReady || !workspace.canApply)
                    }
                }.disabled(workspace.working).padding(20).background(MihomoStyle.background)
            }
        }
    }
}
