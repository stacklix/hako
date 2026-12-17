import SwiftUI

struct NotebookSettings: View {
    let store: NotebookStore?
    var lockLocation = false
    @Environment(\.dismiss) private var dismiss
    @State private var library = NotebookLibrary()
    @State private var catalog = GitHubCatalog()
    @State private var item = NotebookConfiguration()
    @State private var selection: String?
    @State private var error: String?
    @State private var models = false
    @State private var searchSettings = false
    @State private var searchName = ""
    @State private var model = ""
    @State private var loaded = false

    private var original: NotebookConfiguration? { library.items.first { $0.id == item.id } }
    private var bound: String? { catalog.profile(for: .notebook, slot: item.id)?.id }
    private var editing: Bool { item != (original ?? NotebookConfiguration(id: item.id)) || selection != bound }
    private var changed: Bool { loaded && (editing || item.id != library.activeID) }
    private var issue: String? {
        do {
            _ = try library.validated(item, repository: selection, catalog: catalog)
            return nil
        } catch { return error.localizedDescription }
    }

    var body: some View {
        SettingsSheet(title: original == nil ? "新建笔记本" : "笔记本设置",
                      hasChanges: loaded && (editing || (original != nil && changed)),
                      saveEnabled: changed && issue == nil, onSave: save) {
            Form {
                if loaded {
                    if !library.items.isEmpty {
                        Section {
                            Menu {
                                ForEach(library.items) { book in
                                    Button { choose(book) } label: {
                                        if item.id == book.id { Label(book.name, systemImage: "checkmark") }
                                        else { Text(book.name) }
                                        Text(book.location(catalog.profile(for: .notebook, slot: book.id)?.option))
                                    }
                                }
                            } label: {
                                HStack {
                                    Text("当前笔记本")
                                    Spacer()
                                    Text(original?.name ?? "新建笔记本").foregroundStyle(.secondary)
                                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(lockLocation || editing).hakoFormRow()
                            if original != nil {
                                Button("新建笔记本", systemImage: "plus") { choose(.init()) }
                                    .disabled(lockLocation || editing).hakoFormRow()
                            }
                        } footer: {
                            if lockLocation { Text("请先结束当前编辑，再切换笔记本或保存位置。") }
                            else if editing { Text("请先保存当前修改，再切换笔记本。") }
                            else if changed { Text("点右上角确认后切换到此笔记本。") }
                        }
                    }
                    Section {
                        HakoFormTextInput(title: "笔记本名称", placeholder: "例如 旅行计划", text: $item.name, lineLimit: 1...1)
                        Toggle("AI 修改简单待办前确认", isOn: $item.confirm).hakoFormRow()
                    } footer: {
                        Text("AI 新建或更新笔记时，始终会先请你确认。")
                    }
                    repositorySection
                    Section {
                        Button { models = true } label: {
                            LabeledContent("大模型", value: model.isEmpty ? "去配置" : model)
                        }.buttonStyle(.plain).hakoFormRow()
                        Button { searchSettings = true } label: {
                            LabeledContent("网络搜索", value: searchName)
                        }.buttonStyle(.plain).hakoFormRow()
                    } footer: {
                        Text("所有笔记本共用模型和搜索设置。模型会收到当前消息及附图、近期对话文字、相关笔记片段、待办和必要的修改记录。更新富文本时会发送该篇完整 HTML 正文。")
                        Text("助手按需将公开关键词发给所选搜索服务，可能另行计费。查看图片时会在线加载。可在消息里写「不要联网」跳过本次搜索。")
                    }
                }
                if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
            }
            .task {
                guard !loaded else { return }
                do {
                    library = try NotebookLibrary.load()
                    catalog = try GitHubCatalog.load()
                    choose(library.active ?? .init())
                    loadModel()
                    loadSearch()
                    loaded = true
                } catch { self.error = "读取笔记本或仓库配置失败，请重新打开设置。" }
            }
            .sheet(isPresented: $searchSettings, onDismiss: loadSearch) { WebSearchSettingsSheet() }
            .sheet(isPresented: $models, onDismiss: loadModel) { LanguageModelSettingsSheet() }
        }
    }

    private var repositorySection: some View {
        Section {
            let policy = GitHubSelection.notebook
            GitHubRepositoryPicker(emptyMessage: policy.emptyMessage,
                                   profiles: policy.selectableRepositories(catalog.profiles.map(\.option)), selection: $selection)
                .disabled(lockLocation)
            if selection != nil {
                HakoFormTextInput(title: "笔记目录", placeholder: "例如 /daily", text: $item.directory)
                    .disabled(lockLocation)
                Toggle("保存后自动同步", isOn: $item.automatic).hakoFormRow()
                if let store, item.id == store.scope.id, !changed, store.scope.repository?.isPrivate == true {
                    NotebookSyncStatus(store: store)
                }
            }
            if let issue, !item.name.isEmpty {
                Text(issue).foregroundStyle(.red).hakoFormRow()
            }
        } header: { Text("GitHub") } footer: {
            if selection != nil {
                Text("用 / 表示仓库根目录。/daily 和 daily 指向同一目录，同一仓库和分支下不能重复使用。")
                Text("笔记同步为 .md 或 .html 文件，插入的生成图保存到 images/，简单待办按年保存到 todos/。对话、未插入的图片和修改历史保存在本机。更换仓库或目录后，原内容保留在原位置。")
            }
        }
    }

    private func choose(_ book: NotebookConfiguration) {
        item = book
        selection = catalog.profile(for: .notebook, slot: book.id)?.id
        error = nil
    }

    private func loadSearch() { searchName = (try? WebSearchSettings.load().provider.title) ?? "读取失败" }
    private func loadModel() { model = (try? LanguageModelProfiles.load().active?.name) ?? "" }

    private func save() {
        do {
            try library.save(item, repository: selection, catalog: catalog)
            if let store, item.id == store.scope.id, item.automatic, store.scope.current { store.synchronize() }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct NotebookSyncStatus: View {
    @ObservedObject var store: NotebookStore
    var body: some View {
        Button(store.syncing ? "正在同步…" : "立即同步", systemImage: "arrow.triangle.2.circlepath") {
            store.synchronize()
        }.disabled(store.syncing).hakoFormRow()
        if let info = store.syncMessage { Text(info).font(.footnote).hakoFormRow() }
    }
}

struct NotebookHistory: View {
    @ObservedObject var store: NotebookStore
    let open: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deletion: UUID?
    @State private var deleting = false
    private var threads: [NotebookMessage] {
        var seen = Set<UUID>()
        return store.book.messages.reversed().filter { seen.insert($0.thread).inserted }
    }

    var body: some View {
        SettingsSheet(title: "历史对话") {
            List(threads) { item in
                Button { open(item.thread); dismiss() } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.summary).lineLimit(2)
                        Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).hakoFormRow()
                    .swipeActions {
                        Button("删除", systemImage: "trash", role: .destructive) { deletion = item.thread; deleting = true }
                    }
            }
            .overlay { if threads.isEmpty { ContentUnavailableView("暂无对话", systemImage: "bubble.left") } }
            .hakoDeleteConfirmation(Text("删除这段对话？"),
                isPresented: $deleting,
                message: Text("对话和本机附图会一并删除。已保存的笔记会保留，修改历史将无法再查看这些原话。")) {
                    if let deletion { store.deleteConversation(deletion) }
                }
        }
    }
}
