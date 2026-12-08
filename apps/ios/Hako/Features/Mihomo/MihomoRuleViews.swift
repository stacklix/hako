import SwiftUI

private struct MihomoEditingRule: Identifiable { let id = UUID(); let form: MihomoRuleForm }
private struct MihomoDeletingRule { let index: Int; let raw: String }
private struct MihomoReadOnlyRule: Identifiable { let id = UUID(); let raw: String; let reason: String }

struct MihomoRuleManagementView: View {
    @ObservedObject var store: MihomoStore
    @ObservedObject var workspace: MihomoGroupWorkspace
    var initialIndex: Int? = nil
    var initialRule: String? = nil
    @State private var editing: MihomoEditingRule?
    @State private var deleting: MihomoDeletingRule?
    @State private var readOnly: MihomoReadOnlyRule?
    @State private var review = false
    @State private var discard = false
    @State private var search = ""
    @State private var sorting = false
    @State private var ruleIndex = MihomoRuleSearchIndex(values: [])
    @State private var rows: [MihomoRuleListEntry] = []
    @State private var indexedRules = MihomoJSON.null
    @State private var indexRevision = UUID()
    @State private var filteredRevision = UUID()
    @State private var filtering = false
    private var ruleSource: MihomoJSON { workspace.document.data["rules"] }
    private struct SearchRequest: Equatable { let query: String; let revision: UUID }
    var body: some View {
        SettingsSheet(title: "管理规则", isBusy: workspace.working) {
            List {
                let sourceCurrent = indexedRules == ruleSource && filteredRevision == indexRevision
                let editable = workspace.editable && !workspace.working && sourceCurrent
                let canSort = sorting && search.isEmpty && rows.count == ruleIndex.entries.count && editable
                let lastRow = rows.last?.id
                Section {
                    HStack {
                        Text(workspace.draft?.profileName ?? "尚未读取"); Spacer()
                        Text(workspace.changes.isEmpty ? "当前配置" : "有未应用草稿").font(.caption).foregroundStyle(.secondary)
                    }.mihomoSeparator()
                    LabeledContent("保存方式", value: "托管配置修改").mihomoSeparator()
                    HakoFormTextInput(title: "搜索规则", placeholder: "匹配内容、类型或目标策略", text: $search).disabled(sorting)
                }
                if let error = workspace.error { Section { MihomoNotice(text: error, error: true) } }
                if workspace.canRecheck {
                    Section {
                        Button("重新核对应用结果") { Task { await workspace.recheck(store) } }
                            .buttonStyle(HakoActionButtonStyle(primary: false)).hakoFormRow()
                    }
                }
                if let message = workspace.message { Section { MihomoNotice(text: message) } }
                Section {
                    ForEach(rows) { row in
                        ruleRow(row, enabled: editable, showsSeparator: row.id != lastRow)
                            .moveDisabled(!canSort || row.isMatch)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !row.isMatch {
                                    Button { deleting = .init(index: row.id, raw: row.raw) } label: { Label("删除", systemImage: "trash") }
                                        .buttonStyle(.automatic).tint(.red).disabled(!editable)
                                }
                            }
                    }.onMove { offsets, target in
                        guard canSort else { return }
                        do { try workspace.moveRules(from: offsets, to: target) } catch { workspace.error = error.localizedDescription }
                    }
                    if rows.isEmpty {
                        Text(!sourceCurrent || filtering ? "正在筛选规则…" : ruleIndex.entries.isEmpty ? "暂无规则，通过右上角加号新增。" : "没有匹配的规则")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    HStack {
                        Text("\(rows.count) / \(ruleIndex.entries.count) 条 · 从上到下匹配")
                        if filtering || !sourceCurrent { ProgressView().controlSize(.mini) }
                        Spacer()
                        Button(sorting ? "完成排序" : "排序") { search = ""; sorting.toggle() }.textCase(nil)
                            .disabled(!editable)
                    }
                } footer: {
                    Text(sorting ? "拖动调整匹配顺序，兜底规则固定末尾。" : "点按编辑，左滑删除。规则集这里只编辑引用，不展开规则集内部条目。")
                }
                Section {
                    Button("重新读取远端配置") { Task { await workspace.load(store) } }.disabled(workspace.working)
                    if workspace.canDiscard { Button("丢弃草稿", role: .destructive) { discard = true }.disabled(workspace.working) }
                } footer: { Text("规则与分组共用当前配置草稿。保存草稿不影响运行配置；应用时统一检查完整配置、引用及覆盖层冲突。") }
            }
            .transaction { $0.animation = nil }
            .environment(\.editMode, .constant(sorting ? .active : .inactive))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = .init(form: .init(document: workspace.document)) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增规则").disabled(!workspace.editable || workspace.working)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !workspace.changes.isEmpty {
                    Button("查看变更并应用") {
                        Task { await workspace.preview(store); if workspace.previewReady { review = true } }
                    }.buttonStyle(HakoActionButtonStyle()).disabled(!workspace.canApply)
                        .padding(20).background(MihomoStyle.background)
                }
            }
        }
        .task {
            await workspace.load(store)
            if workspace.editable, let index = initialIndex {
                edit(index, expected: initialRule)
            }
        }
        .task(id: ruleSource) {
            let source = ruleSource
            let values = source.array?.map(\.text) ?? []
            let result = await Task.detached(priority: .userInitiated) { MihomoRuleSearchIndex(values: values) }.value
            guard !Task.isCancelled else { return }
            ruleIndex = result; indexedRules = source; indexRevision = UUID()
        }
        .task(id: SearchRequest(query: search, revision: indexRevision)) {
            filtering = true
            let index = ruleIndex, query = search, revision = indexRevision
            do {
                if !query.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
                let result = await Task.detached(priority: .userInitiated) { index.matching(query) }.value
                try Task.checkCancellation()
                rows = result; filteredRevision = revision; filtering = false
            } catch is CancellationError { }
            catch { filtering = false }
        }
        .sheet(item: $editing) { item in MihomoRuleEditor(workspace: workspace, initial: item.form) }
        .sheet(item: $readOnly) { item in
            SettingsSheet(title: "规则详情") {
                ScrollView { VStack(alignment: .leading, spacing: 18) {
                    Text(item.raw).font(.footnote.monospaced()).textSelection(.enabled)
                    MihomoNotice(text: item.reason)
                }.padding(24) }
            }
        }
        .sheet(isPresented: $review) { MihomoGroupReview(store: store, workspace: workspace) }
        .alert("删除这条规则？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let deleting { do { try workspace.removeRule(at: deleting.index, expected: deleting.raw) } catch { workspace.error = error.localizedDescription } }
                deleting = nil
            }
        } message: { Text("从草稿中移除「\(deleting.map { MihomoRuleEntry.title($0.raw) } ?? "")」，应用后才影响运行规则。") }
        .confirmationDialog("放弃当前配置草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃草稿", role: .destructive) { do { try workspace.discard() } catch { workspace.error = error.localizedDescription } }
        } message: { Text("撤销规则和分组的全部未应用变更，当前运行配置不受影响。") }
    }
    private func ruleRow(_ row: MihomoRuleListEntry, enabled: Bool, showsSeparator: Bool) -> some View {
        Button { edit(row.id, expected: row.raw) } label: {
            HStack(alignment: .top, spacing: 12) {
                Text("\(row.id + 1)").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 18)
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.title).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.detail).font(.caption).foregroundStyle(.secondary)
                }
                if row.isMatch { Text("兜底").font(.caption2).foregroundStyle(.secondary) }
                else if !sorting { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled)
            .hakoReorderRow(showsSeparator: showsSeparator)
    }
    private func edit(_ index: Int, expected: String?) {
        let values = workspace.document.ruleValues
        guard values.indices.contains(index), expected == nil || values[index] == expected else {
            workspace.error = "规则在打开前已变化，请从当前列表重新选择。"; return
        }
        do { editing = .init(form: try MihomoRuleForm(rule: values[index], index: index)) }
        catch { readOnly = .init(raw: values[index], reason: error.localizedDescription) }
    }
}

private struct MihomoRuleEditor: View {
    @ObservedObject var workspace: MihomoGroupWorkspace
    let initial: MihomoRuleForm
    @State private var form: MihomoRuleForm
    @State private var error: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    init(workspace: MihomoGroupWorkspace, initial: MihomoRuleForm) {
        self.workspace = workspace; self.initial = initial; _form = State(initialValue: initial)
    }
    private var remaining: [String] { workspace.document.ruleValues.enumerated().filter { $0.offset != form.originalIndex }.map(\.element) }
    private var limit: Int { remaining.firstIndex(where: MihomoRuleEntry.isMatch) ?? remaining.count }
    var body: some View {
        SettingsSheet(title: initial.originalIndex == nil ? "新增规则" : "编辑规则", hasChanges: form != initial,
                      isBusy: workspace.working, saveEnabled: workspace.editable, onSave: save, saveAccessibilityLabel: "保存规则草稿") {
            Form {
                Section {
                    MihomoMenuField(title: "规则类型", value: form.type.title + " · " + form.type.rawValue, selection: $form.type) {
                        ForEach(MihomoRuleType.allCases) { Text($0.title + " · " + $0.rawValue).tag($0) }
                    }
                    if form.type == .match {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("匹配内容").font(.subheadline).foregroundStyle(.secondary)
                            Text("全部未匹配的流量，无需填写条件")
                        }.mihomoSeparator()
                    } else if form.type == .network {
                        MihomoMenuField(title: "匹配内容", value: form.payload.uppercased(), selection: $form.payload) {
                            Text("TCP").tag("TCP"); Text("UDP").tag("UDP")
                        }
                    } else { HakoFormTextInput(title: "匹配内容", placeholder: form.type.placeholder, text: $form.payload) }
                    MihomoMenuField(title: "目标策略", value: form.target, selection: $form.target) {
                        if !workspace.document.ruleTargets.contains(form.target) { Text(form.target + "（已不存在）").tag(form.target) }
                        ForEach(workspace.document.ruleTargets, id: \.self) { Text($0).tag($0) }
                    }
                } header: { Text(workspace.draft?.profileName ?? "当前配置") } footer: {
                    if form.type == .ruleSet { Text("填写当前配置中已有的规则集名称，不填写订阅 URL；此处只编辑引用。") }
                }
                Section("匹配顺序") {
                    if form.type == .match { LabeledContent("插入位置", value: "末尾 · 最后匹配").mihomoSeparator() }
                    else {
                        MihomoMenuField(title: "插入位置", value: positionTitle(form.position), selection: $form.position) {
                            ForEach(0...limit, id: \.self) { Text(positionTitle($0)).tag($0) }
                        }
                    }
                    if form.type.allowsNoResolve { Toggle("不触发额外域名解析 · no-resolve", isOn: $form.noResolve).mihomoSeparator() }
                }
                Section("规则预览") { Text(form.preview).font(.footnote.monospaced()).textSelection(.enabled).mihomoSeparator() }
                if let error { Section { MihomoNotice(text: error, error: true) } }
                Section { Text("右上角勾号只保存草稿，暂不改变运行规则。返回管理规则后查看变更并统一应用。").font(.footnote).foregroundStyle(.secondary) }
                if initial.originalIndex != nil, initial.type != .match {
                    Section { Button("删除此规则", role: .destructive) { deleting = true }.mihomoSeparator() }
                }
            }
        }
        .onChange(of: form.type) { _, value in
            if value == .network { form.payload = "TCP" }
            if !value.allowsNoResolve { form.noResolve = false }
            form.position = min(form.position, limit)
        }
        .alert("删除这条规则？", isPresented: $deleting) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) {
                do {
                    guard let index = initial.originalIndex, let raw = initial.originalRule else { return }
                    try workspace.removeRule(at: index, expected: raw); dismiss()
                }
                catch { self.error = error.localizedDescription }
            }
        } message: { Text("删除先保存到草稿，应用后才生效。") }
    }
    private func positionTitle(_ index: Int) -> String {
        guard remaining.indices.contains(index) else { return "列表末尾 · 第 \(index + 1) 位" }
        return MihomoRuleEntry.isMatch(remaining[index]) ? "兜底规则之前 · 第 \(index + 1) 位" : "第 \(index + 1) 位 · \(MihomoRuleEntry.title(remaining[index]))之前"
    }
    private func save() { do { try workspace.saveRule(form); dismiss() } catch { self.error = error.localizedDescription } }
}
