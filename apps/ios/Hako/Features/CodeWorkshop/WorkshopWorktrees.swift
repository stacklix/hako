import SwiftUI
import Combine

@MainActor final class WorkshopWorktrees: ObservableObject {
    @Published private(set) var values: [WorkshopWorktree] = []
    @Published private(set) var branches: [String] = []
    @Published private(set) var loading = false
    @Published private(set) var mutating = false
    var busy: Bool { loading || mutating }
    @Published var selectedID: String?
    @Published var error: String?
    private(set) var context = ""
    private var loadRequest = UUID()
    private var pendingCreate: (id: String, branch: String, base: String)?

    static func key(store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication) -> String {
        store.scope + "|" + agent.id + "|" + application.id
    }
    func matches(store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication) -> Bool {
        context == Self.key(store: store, agent: agent, application: application)
    }
    // The catalog already contains the worktrees needed to filter sessions.
    // Branches and dirty counts are only requested by the worktree editor.
    func useCatalog(store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication) {
        let key = Self.key(store: store, agent: agent, application: application)
        if context != key {
            loadRequest = UUID()
            context = key; selectedID = nil; branches = []
            error = nil; pendingCreate = nil; loading = false; mutating = false
            values = application.worktrees ?? store.cachedSessionApplications(for: agent).first { $0.id == application.id }?.worktrees ?? []
        } else if !busy, let trees = application.worktrees, trees != values {
            updateValues(trees)
        }
    }

    private func updateValues(_ trees: [WorkshopWorktree]) {
        values = trees
        if let selectedID, !trees.contains(where: { $0.id == selectedID && !$0.missing }) { self.selectedID = nil }
    }

    func load(store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication, preferCache: Bool = false) async {
        if !matches(store: store, agent: agent, application: application) {
            useCatalog(store: store, agent: agent, application: application)
        }
        let key = context
        guard !busy else { return }
        if preferCache, error == nil, WorkshopWorktree.defaultWorkspace(selectedID: selectedID, in: values) != nil { return }
        let request = UUID()
        loadRequest = request
        loading = true
        defer { if context == key, loadRequest == request { loading = false } }
        do {
            struct Listing: Decodable { let worktrees: [WorkshopWorktree]; let branches: [String] }
            let reply: Listing = try await store.call(agent, "worktrees.list", ["applicationId": application.id])
            try Task.checkCancellation()
            guard context == key, loadRequest == request else { return }
            updateValues(reply.worktrees); branches = reply.branches; error = nil
            store.cacheSessionWorktrees(values, agent: agent, application: application)
        } catch {
            guard !Task.isCancelled, context == key, loadRequest == request else { return }
            self.error = WorkshopReadIssue.worktreeMessage(for: error)
        }
    }
    func create(branch: String, base: String, store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication) async -> WorkshopWorktree? {
        guard !busy, matches(store: store, agent: agent, application: application) else { return nil }
        let key = context
        mutating = true; error = nil
        if pendingCreate?.branch != branch || pendingCreate?.base != base {
            pendingCreate = (UUID().uuidString.lowercased(), branch, base)
        }
        let request = pendingCreate!
        do {
            let created: WorkshopWorktree = try await store.call(agent, "worktrees.create", ["applicationId": application.id,
                "requestId": request.id, "branch": request.branch, "baseBranch": request.base])
            guard key == context else { return nil }
            values.removeAll { $0.id == created.id }
            values.append(created)
            store.cacheSessionWorktrees(values, agent: agent, application: application)
            pendingCreate = nil; mutating = false
            await load(store: store, agent: agent, application: application)
            await store.refresh()
            return key == context ? created : nil
        } catch {
            if key == context { self.error = error.localizedDescription; mutating = false }
            return nil
        }
    }
    func delete(_ tree: WorkshopWorktree, store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication) async {
        guard !busy, matches(store: store, agent: agent, application: application) else { return }
        let key = context
        mutating = true; error = nil
        do {
            struct Deleted: Decodable { let deleted: Bool }
            let _: Deleted = try await store.call(agent, "worktrees.delete", ["applicationId": application.id, "worktreeId": tree.id])
            guard key == context else { return }
            mutating = false
            await load(store: store, agent: agent, application: application)
            await store.refresh()
        } catch { if key == context { self.error = error.localizedDescription; mutating = false } }
    }
}

struct WorkshopWorktreesSheet: View {
    @ObservedObject var model: WorkshopWorktrees
    @ObservedObject var store: WorkshopStore
    let agent: WorkshopAgent
    let application: WorkshopApplication
    let open: (WorkshopSession) -> Void
    let create: (WorkshopWorktree) -> Void
    @State private var creating = false
    @State private var pendingDelete: WorkshopWorktree?

    private func sessions(_ tree: WorkshopWorktree) -> [WorkshopSession] {
        store.sessions.filter { $0.applicationId == application.id && tree.contains($0.cwd) }
    }
    var body: some View {
        SettingsSheet(title: "Worktree 管理", isBusy: model.busy) {
            Form {
                Section(application.name) {
                    ForEach(model.values) { tree in
                        let linked = sessions(tree)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Label(tree.name, systemImage: "arrow.triangle.branch").lineLimit(2)
                                Spacer(minLength: 8)
                                if tree.isMain { Text("主工作区").font(.caption).foregroundStyle(.secondary) }
                                if tree.locked { Image(systemName: "lock").accessibilityLabel("已锁定") }
                            }
                            if tree.missing { Text("工作区不可用").foregroundStyle(.red).font(.caption) }
                            else {
                                HStack {
                                    Text("已加载 \(linked.count) 个会话").foregroundStyle(.secondary)
                                    Spacer()
                                    if linked.contains(where: \.inProgress) { Text("执行中").foregroundStyle(.green) }
                                    else if let changes = tree.changes {
                                        Text(changes == 0 ? "干净" : "\(changes) 个文件变更")
                                            .foregroundStyle(changes == 0 ? Color.secondary : Color.orange)
                                    } else { Text("状态未知").foregroundStyle(.secondary) }
                                }.font(.caption)
                            }
                            Text(tree.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            HStack {
                                if let session = linked.first {
                                    Button("打开会话") { open(session) }
                                } else {
                                    Button("开始会话") { create(tree) }.disabled(tree.missing)
                                }
                                Spacer()
                                if !tree.isMain {
                                    Button("删除", role: .destructive) { pendingDelete = tree }.disabled(tree.locked || tree.missing)
                                }
                            }.font(.subheadline).buttonStyle(.borderless)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                }.disabled(model.busy)
                Section {
                    Button("创建 Worktree", systemImage: "plus") { creating = true }
                        .buttonStyle(HakoActionButtonStyle()).disabled(model.busy || model.branches.isEmpty)
                } footer: {
                    Text("删除工作目录时保留 Git 分支与会话历史。执行中或有未提交文件时，需先处理后再删除。")
                }
                if let error = model.error {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        Button("刷新工作区") { Task { await model.load(store: store, agent: agent, application: application) } }
                            .disabled(model.busy)
                    }
                }
            }
            .refreshable { await model.load(store: store, agent: agent, application: application) }
            .task { await model.load(store: store, agent: agent, application: application) }
            .sheet(isPresented: $creating) {
                WorkshopCreateWorktreeSheet(model: model, store: store, agent: agent, application: application)
            }
            .alert("删除 Worktree", isPresented: Binding(get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { tree in
                Button("取消", role: .cancel) { pendingDelete = nil }
                Button("删除", role: .destructive) {
                    pendingDelete = nil
                    Task { await model.delete(tree, store: store, agent: agent, application: application) }
                }
            } message: { tree in
                Text("删除「\(tree.name)」的工作目录，保留 Git 分支和会话历史。绑定此工作区的会话将无法继续执行。")
            }
        }
    }
}

// Session creation owns this binding; opening or cancelling the editor leaves it unchanged.
struct WorkshopSessionWorktreePicker: View {
    @ObservedObject var model: WorkshopWorktrees
    let store: WorkshopStore
    let agent: WorkshopAgent
    let application: WorkshopApplication
    @Binding var selection: String
    @State private var creating = false

    private var worktrees: [WorkshopWorktree] {
        model.matches(store: store, agent: agent, application: application) ? model.values.filter { !$0.missing } : []
    }
    private var tree: WorkshopWorktree? { worktrees.first { $0.id == selection } }

    var body: some View {
        Menu {
            Picker("工作区", selection: $selection) {
                if tree == nil { Text("请选择工作区").tag("") }
                ForEach(worktrees) { tree in
                    Text(tree.name + (tree.isMain ? " · 主工作区" : "")).tag(tree.id)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("新建工作区", systemImage: "plus") { creating = true }
        } label: {
            HStack {
                Text("工作区").foregroundStyle(.primary)
                Spacer(minLength: 12)
                Text(tree.map { $0.name + ($0.isMain ? " · 主工作区" : "") } ?? "请选择工作区")
                    .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(model.busy || !model.matches(store: store, agent: agent, application: application) || !agent.online)
        .hakoFormRow()
        .accessibilityLabel("工作区")
        .accessibilityValue(tree?.name ?? "请选择工作区")
        .sheet(isPresented: $creating) {
            WorkshopCreateWorktreeSheet(model: model, store: store, agent: agent, application: application) { created in
                selection = created.id
            }
        }
    }
}

private struct WorkshopCreateWorktreeSheet: View {
    @ObservedObject var model: WorkshopWorktrees
    let store: WorkshopStore
    let agent: WorkshopAgent
    let application: WorkshopApplication
    var onCreated: (WorkshopWorktree) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var branch = ""
    @State private var base = ""
    private var valid: Bool {
        !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && branch.utf16.count <= 200 && model.branches.contains(base) && !model.busy
    }
    private func save() {
        Task {
            if let created = await model.create(branch: branch.trimmingCharacters(in: .whitespacesAndNewlines), base: base,
                store: store, agent: agent, application: application) {
                onCreated(created)
                dismiss()
            }
        }
    }
    var body: some View {
        SettingsSheet(title: "新建工作区", hasChanges: !branch.isEmpty, isBusy: model.busy,
            saveEnabled: valid, onSave: save, saveInProgress: model.busy, saveAccessibilityLabel: "新建工作区") {
            Form {
                Section(application.name) {
                    HakoFormTextInput(title: "新分支名称", placeholder: "例如 feat/session-search", text: $branch, lineLimit: 1...1)
                        .disabled(model.busy)
                    Picker("起始分支", selection: $base) {
                        ForEach(model.branches, id: \.self) { Text($0).tag($0) }
                    }.disabled(model.busy)
                }
                Section {
                    Button("新建工作区", action: save).buttonStyle(HakoActionButtonStyle()).disabled(!valid)
                } footer: { Text("从选定分支创建新分支和独立工作区，之后可为它创建会话。") }
                if let error = model.error { Section { Text(error).font(.footnote).foregroundStyle(.red).lineLimit(nil).fixedSize(horizontal: false, vertical: true) } }
            }
            .task {
                await model.load(store: store, agent: agent, application: application)
                let main = model.values.first(where: \.isMain)?.branch ?? ""
                base = model.branches.contains(main) ? main : model.branches.first ?? ""
            }
        }
    }
}
