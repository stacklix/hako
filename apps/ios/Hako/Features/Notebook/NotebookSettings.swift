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
    @State private var sharedMemory = false
    @State private var scripts = false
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
                        if let store, item.id == store.scope.id, !changed {
                            Button("共享记忆", systemImage: "brain") { sharedMemory = true }
                                .hakoFormRow()
                            Button("外部 JS 管理", systemImage: "chevron.left.forwardslash.chevron.right") { scripts = true }
                                .hakoFormRow()
                        }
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
                        Text("所有笔记本共用本子应用的模型和搜索选择。模型默认沿用主应用，也可单独选择同一接口下的其他模型，服务商和 Token 仅在主应用设置。模型会收到当前消息及附图、近期对话文字、相关笔记片段、待办和必要的修改记录。长笔记可按需分段读取，富文本片段包含 HTML 源码。")
                        Text("助手按需将公开关键词发给所选搜索服务，可能另行计费。查看图片时会在线加载。可在消息里写「不要联网」跳过本次搜索。")
                        Text("提取网页时，模型会收到部分网页或接口内容，并生成临时脚本在本机执行。脚本只能请求同源内容。独立浏览器可加载第三方资源，不共享已有登录状态。请仅发送可信的公开链接。")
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
            .sheet(isPresented: $models, onDismiss: loadModel) { LanguageModelSelectionSheet(scope: .notebook, allowsImages: true) }
            .sheet(isPresented: $sharedMemory) {
                if let store { NotebookMemoryEditor(store: store) }
            }
            .sheet(isPresented: $scripts) {
                if let store { NotebookScriptSettings(store: store) }
            }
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
                Text("用 / 表示仓库根目录。/daily 和 daily 指向同一目录，同一仓库和分支下不能重复使用。会递归同步子文件夹，跳过单独绑定的其他笔记本。")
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
    private func loadModel() { model = (try? LanguageModelProfiles.load().profile(for: .notebook)?.name) ?? "" }

    private func save() {
        do {
            try library.save(item, repository: selection, catalog: catalog)
            if let store, item.id == store.scope.id, item.automatic, store.scope.current { store.synchronize() }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct NotebookScriptRequest: Identifiable {
    let id: UUID
    let urls: [URL]
}

private struct NotebookScriptAddress: View {
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: url.host ?? "").font(.subheadline.weight(.semibold))
            Text(verbatim: url.absoluteString).font(.footnote.monospaced()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NotebookScriptPrompt: View {
    let request: NotebookScriptRequest
    let allow: (Set<URL>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<URL>

    init(request: NotebookScriptRequest, allow: @escaping (Set<URL>) -> Void) {
        self.request = request
        self.allow = allow
        _selected = State(initialValue: request.urls.count == 1 ? Set(request.urls) : [])
    }

    var body: some View {
        SettingsSheet(title: "允许加载外部 JS？") {
            Form {
                Section {
                    ForEach(request.urls, id: \.self) { url in
                        if request.urls.count == 1 { NotebookScriptAddress(url: url).hakoFormRow() }
                        else {
                            Toggle(isOn: Binding(get: { selected.contains(url) }, set: { enabled in
                                if enabled { selected.insert(url) } else { selected.remove(url) }
                            })) { NotebookScriptAddress(url: url) }.hakoFormRow()
                        }
                    }
                } header: {
                    Text(request.urls.count == 1 ? "此笔记请求加载脚本" : "选择信任的脚本")
                } footer: {
                    Text("脚本可以读取本篇内容并发送给第三方。允许后，本机当前笔记本将自动加载相同地址的脚本。可在「外部 JS 管理」撤销。")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button("允许并加入白名单") { allow(selected); dismiss() }
                        .buttonStyle(HakoActionButtonStyle()).disabled(selected.isEmpty)
                    Button("暂不允许") { dismiss() }.buttonStyle(HakoActionButtonStyle(primary: false))
                }.padding().background(.bar)
            }
        }
    }
}

private struct NotebookScriptSettings: View {
    @ObservedObject var store: NotebookStore
    @State private var address = ""

    var body: some View {
        let candidate = NotebookScripts.address(address)
        SettingsSheet(title: "外部 JS 管理") {
            Form {
                Section {
                    HakoFormTextInput(title: "脚本地址", placeholder: "输入完整 HTTPS 地址", text: $address, keyboard: .URL)
                    Button("加入白名单") {
                        guard let candidate else { return }
                        store.setScripts([candidate], allowed: true)
                        address = ""
                    }.buttonStyle(HakoActionButtonStyle()).hakoFormRow()
                        .disabled(candidate.map { store.allowedScripts.contains($0) } ?? true)
                } footer: {
                    if !address.isEmpty && candidate == nil {
                        Text("请使用不含登录凭据的公开 HTTPS 地址。")
                    } else if let candidate, store.allowedScripts.contains(candidate) { Text("该地址已授权。") }
                    Text("仅在本机当前笔记本生效。按完整地址授权，路径或查询参数改变时会重新询问。同一地址的脚本内容可能更新，请只信任可靠来源。")
                }
                Section("已授权 · \(store.allowedScripts.count)") {
                    if store.allowedScripts.isEmpty {
                        Text("暂无已授权的外部 JS").foregroundStyle(.secondary).hakoFormRow()
                    }
                    ForEach(store.allowedScripts.sorted { $0.absoluteString < $1.absoluteString }, id: \.self) { url in
                        HStack {
                            NotebookScriptAddress(url: url).textSelection(.enabled)
                            Button("撤销", role: .destructive) { store.setScripts([url], allowed: false) }
                                .buttonStyle(.borderless).fixedSize()
                        }.hakoFormRow()
                    }
                }
            }
        }
    }
}

struct NotebookMemoryEditor: View {
    @ObservedObject var store: NotebookStore
    @Environment(\.dismiss) private var dismiss
    @State private var original: String?
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        let changed = original != nil && original != text
        SettingsSheet(title: "共享记忆", hasChanges: changed,
                      saveEnabled: changed && store.working == nil && !store.syncing, onSave: save,
                      saveAccessibilityLabel: "保存共享记忆") {
            Form {
                Section {
                    HakoFormTextInput(title: "MEMORY.md", placeholder: "写下希望跨会话记住的内容",
                                      text: $text, lineLimit: 8...24)
                        .disabled(original == nil)
                } footer: {
                    Text("在可写对话中告诉 AI 你希望它记住、修改或忘记什么。明确指定一条记忆后，AI 会直接处理。你也可以在这里编辑。每次对话都会将本文件发给所选模型，仅在当前笔记本内共享。")
                    if store.scope.repository != nil {
                        Text("同步时会保存到笔记目录下的 MEMORY.md。删除内容后，Git 历史仍会保留原文。")
                    }
                }
                if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
            }
            .task {
                guard original == nil else { return }
                do {
                    text = try store.memoryFile.load()
                    original = text
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func save() {
        guard let original else { return }
        do {
            try store.saveMemory(text.notebookTrimmed.isEmpty ? NotebookMemoryFile.empty : text, replacing: original)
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
                            .buttonStyle(.automatic).tint(.red)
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
