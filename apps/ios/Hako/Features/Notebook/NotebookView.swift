import PhotosUI
import SwiftUI
import UIKit

struct NotebookCircleIcon: View {
    let symbol: String
    var compact = false

    var body: some View {
        let diameter: CGFloat = compact ? 38 : 44
        Image(systemName: symbol)
            .font(compact ? .system(size: 17) : .title3)
            .foregroundStyle(.primary)
            .frame(width: diameter, height: diameter)
            .background(HakoStyle.card, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

struct NotebookBackNavigation: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden()
            .gesture(NotebookBackSwipe(direction: direction) { dismiss() })
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { NotebookCircleIcon(symbol: "chevron.backward") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("返回")
                }
                .sharedBackgroundVisibility(.hidden)
            }
    }
}

struct NotebookToolbarActions<Actions: View>: ToolbarContent {
    @ViewBuilder let actions: Actions

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 0) { actions }
                .buttonStyle(.plain)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

// Keep edge navigation local to this screen when replacing the system back item.
private struct NotebookBackSwipe: UIGestureRecognizerRepresentable {
    let direction: LayoutDirection
    let back: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let gesture = UIScreenEdgePanGestureRecognizer()
        gesture.edges = direction == .leftToRight ? .left : .right
        gesture.maximumNumberOfTouches = 1
        return gesture
    }

    func handleUIGestureRecognizerAction(_ gesture: UIScreenEdgePanGestureRecognizer, context: Context) {
        guard gesture.state == .ended, let view = gesture.view else { return }
        let sign: CGFloat = direction == .leftToRight ? 1 : -1
        let movement = gesture.translation(in: view)
        let distance = movement.x * sign
        guard distance > abs(movement.y) * 1.2 else { return }
        if distance >= view.bounds.width * 0.22 || distance >= 24 && gesture.velocity(in: view).x * sign >= 600 {
            back()
        }
    }
}

// Unsent attachments stay in memory, keyed by the same account and location as the book.
private final class NotebookDrafts {
    struct Session {
        let thread: UUID
        let mode: NotebookMode
        let drafts: [UUID: AssistantComposerDraft]
        let formats: [UUID: NotebookContentFormat?]
    }
    var sessions: [URL: Session] = [:]
}

// Only the picker observes selection changes. Sending reads the same value synchronously.
private final class NotebookDraftFormats: ObservableObject {
    @Published var values: [UUID: NotebookContentFormat?]

    init(_ values: [UUID: NotebookContentFormat?]) {
        self.values = values
    }

    subscript(thread: UUID) -> NotebookContentFormat? {
        get { values[thread] ?? nil }
        // Keep an explicit automatic choice distinct from an unopened thread.
        set { values.updateValue(newValue, forKey: thread) }
    }
}

private struct NotebookFormatPicker: View {
    @ObservedObject var formats: NotebookDraftFormats
    let thread: UUID
    @State private var presented = false

    var body: some View {
        let label = formats[thread]?.rawValue ?? "自动"
        Button { presented = true } label: {
            HStack(spacing: 4) {
                Text("格式 · " + label).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            .padding(.vertical, 7).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新建笔记格式").accessibilityValue(label)
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                option("自动（默认 Markdown）", nil)
                Divider()
                option("Markdown", .markdown)
                Divider()
                option("富文本（HTML，仅 AI 编辑）", .html)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .frame(idealWidth: 268)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func option(_ title: String, _ format: NotebookContentFormat?) -> some View {
        let selected = formats[thread] == format
        return Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if !selected { formats[thread] = format }
                presented = false
            }
        } label: {
            HStack(spacing: 8) {
                Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .font(.subheadline).padding(.vertical, 6)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct NotebookView: View {
    @AppStorage(GitHubCatalog.storageKey) private var catalog: Data?
    @AppStorage(NotebookLibrary.key) private var libraryData: Data?
    @State private var creating = false
    @State private var drafts = NotebookDrafts()
    @State private var account = AuthenticatedServerService.shared.username
    @State private var server = AuthenticatedServerService.shared.serverURL

    var body: some View {
        Group {
            if let item = try? NotebookLibrary.load().active, let bindings = try? GitHubCatalog.load() {
                let scope = NotebookScope(server: server, account: account, id: item.id,
                                          repository: bindings.profile(for: .notebook, slot: item.id)?.option,
                                          directory: item.directory)
                NotebookWorkspace(scope: scope, name: item.name, savedDrafts: drafts)
                    .id(scope.file.path + String(describing: scope.repository?.isPrivate))
            } else if libraryData == nil {
                ContentUnavailableView {
                    Label("创建第一本笔记本", systemImage: "books.vertical")
                } description: {
                    Text("每本笔记本都有独立的对话、笔记和回顾。")
                } actions: {
                    Button("新建笔记本") { creating = true }
                        .buttonStyle(HakoActionButtonStyle()).padding(.horizontal)
                }
                .navigationTitle("AI 笔记本").navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $creating) { NotebookSettings(store: nil) }
            } else {
                ContentUnavailableView("无法读取笔记本配置", systemImage: "exclamationmark.triangle")
            }
        }
        .modifier(NotebookBackNavigation())
        .onReceive(AuthenticatedServerService.shared.changes) { _ in
            Task { @MainActor in
                account = AuthenticatedServerService.shared.username
                server = AuthenticatedServerService.shared.serverURL
            }
        }
    }
}

private struct NotebookWorkspace: View {
    let name: String
    let savedDrafts: NotebookDrafts
    @StateObject private var store: NotebookStore

    init(scope: NotebookScope, name: String, savedDrafts: NotebookDrafts) {
        self.name = name
        self.savedDrafts = savedDrafts
        _store = StateObject(wrappedValue: NotebookStore.open(scope))
    }

    var body: some View {
        NotebookWorkspaceContent(store: store, name: name, savedDrafts: savedDrafts)
    }
}

private struct NotebookWorkspaceContent: View {
    let name: String
    let savedDrafts: NotebookDrafts
    @ObservedObject var store: NotebookStore
    enum Tab: String, CaseIterable { case chat = "对话", notes = "笔记", review = "回顾" }
    @State private var tab = Tab.chat
    @State private var thread: UUID
    @State private var mode: NotebookMode
    @State private var draft: AssistantComposerDraft
    @State private var formats: NotebookDraftFormats
    @State private var drafts: [UUID: AssistantComposerDraft]
    @State private var photoImporter = AssistantPhotoImporter()
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showsPhotos = false
    @State private var loadingPhoto = false
    @State private var imagePreview: AssistantImageSelection?
    @State private var drawing: NotebookMessage?
    @State private var inserting: NotebookMessage?
    @State private var search = ""
    @State private var settings = false
    @State private var history = false
    @State private var creating = false
    @State private var detail: UUID?
    @State private var reviewing: NotebookMessage?
    @State private var picker: NotebookPickTarget?
    @FocusState private var focused: Bool

    init(store: NotebookStore, name: String, savedDrafts: NotebookDrafts) {
        self.name = name
        self.savedDrafts = savedDrafts
        self.store = store
        // Resolve the whole composer before its first layout, including a restored draft's format.
        let session = savedDrafts.sessions[store.scope.file]
        let id = store.resumeThread(draft: session?.thread) ?? UUID()
        var pending = session?.drafts ?? [:]
        _thread = State(initialValue: id)
        let savedMode = session?.thread == id ? session?.mode : nil
        _mode = State(initialValue: savedMode ?? store.book.conversationMode(id))
        _draft = State(initialValue: pending.removeValue(forKey: id) ?? .init())
        _drafts = State(initialValue: pending)
        _formats = State(initialValue: NotebookDraftFormats(session?.formats ?? [id: store.book.conversationFormat(id)]))
    }

    private var messages: [NotebookMessage] { store.book.messages.filter { $0.thread == thread } }
    private var activePage: NotebookPage? {
        if mode == .chat || mode == .create { return nil }
        guard let id = mode.targetID ?? store.book.messages.last(where: { $0.thread == thread && $0.pageID != nil })?.pageID,
              let page = store.book.pages[id], page.content != nil else { return nil }
        return page
    }

    private var selectedPageExists: Bool { mode.targetID == nil || activePage != nil }

    var body: some View {
        VStack(spacing: 0) {
            HakoUnderlineTabs(title: "笔记本", options: Tab.allCases, selection: $tab) { $0.rawValue }
            Divider()
            switch tab {
            case .chat: conversation
            case .notes: notes
            case .review: NotebookReviewView(store: store) { detail = $0 }
            }
        }
        .background(HakoStyle.background)
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        // Keep the notes search toolbar from occupying space after "继续聊" pops the detail.
        .toolbar(tab == .notes ? .automatic : .hidden, for: .bottomBar)
        .toolbar {
            NotebookToolbarActions {
                if tab == .chat {
                    Button { history = true } label: { NotebookCircleIcon(symbol: "clock.arrow.circlepath", compact: true) }
                        .accessibilityLabel("历史对话").disabled(store.working != nil || loadingPhoto)
                    Button { select(UUID()) } label: { NotebookCircleIcon(symbol: "square.and.pencil", compact: true) }
                        .accessibilityLabel("新对话").disabled(store.working != nil || loadingPhoto)
                } else {
                    Button { creating = true } label: { NotebookCircleIcon(symbol: "plus", compact: true) }
                        .accessibilityLabel("新建笔记")
                }
                if tab == .notes {
                    Button { settings = true } label: { NotebookCircleIcon(symbol: "slider.horizontal.3", compact: true) }
                        .accessibilityLabel("笔记本设置").disabled(store.working != nil || store.syncing || loadingPhoto)
                }
            }
        }
        .task {
            if store.working == nil && !store.syncing && store.autoSync { store.synchronize() }
        }
        .onDisappear {
            var pending = drafts
            if !draft.isEmpty { pending[thread] = draft }
            savedDrafts.sessions[store.scope.file] = pending.isEmpty ? nil : .init(thread: thread, mode: mode, drafts: pending, formats: formats.values)
        }
        .photosPicker(isPresented: $showsPhotos, selection: $selectedPhotos,
                      maxSelectionCount: max(1, NotebookPhotos.limit - draft.attachments.count),
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: selectedPhotos) { _, items in
            photoImporter.load(items, maximumCount: NotebookPhotos.limit, draft: $draft,
                               onLoading: { loadingPhoto = $0 }, onCompletion: { issue in
                selectedPhotos = []
                if let issue { store.error = issue }
            })
        }
        .sheet(item: $imagePreview) { preview in
            AssistantPhotoPreview(images: preview.images, selection: preview.index)
        }
        .sheet(item: $drawing) { message in
            NotebookDrawingSheet(store: store, message: message) {
                drawing = nil
            }
        }
        .sheet(isPresented: $settings) { NotebookSettings(store: store) }
        .sheet(item: $inserting) { message in
            NotebookImageDestination(store: store, message: message,
                                     suggested: message.drawing?.destination?.id ?? message.mode.targetID ?? activePage?.id)
        }
        .sheet(isPresented: $history) { NotebookHistory(store: store) { select($0) } }
        .sheet(item: $reviewing) { NotebookPreview(store: store, message: $0) }
        .sheet(item: $picker) { target in
            NotebookPagePicker(store: store, target: target) { choice in
                switch target {
                case .reference:
                    mode = choice
                case .suggestion(let id):
                    if let target = mode.targetID, store.book.messages.last?.id == id,
                       store.book.messages.last?.mode.targetID == target { mode = .automatic }
                    store.retry(id, choice: choice)
                }
            }
        }
        .fullScreenCover(isPresented: $creating) {
            NotebookEditor(store: store, page: nil) { detail = $0 }
        }
        .onChange(of: selectedPageExists) {
            if !selectedPageExists { mode = mode.readOnly ? .chat : .automatic }
        }
        .navigationDestination(item: $detail) { id in
            NotebookDetail(store: store, id: id) {
                select(UUID(), mode: .page(id))
                detail = nil
            }
        }
        .alert("笔记本", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(store.error ?? "") }
    }

    private func select(_ id: UUID, mode: NotebookMode = .automatic) {
        photoImporter.cancel()
        loadingPhoto = false
        selectedPhotos = []
        if !draft.isEmpty { drafts[thread] = draft }
        thread = id
        if formats.values[id] == nil {
            formats[id] = store.book.conversationFormat(id)
        }
        self.mode = mode == .automatic ? store.book.conversationMode(id) : mode
        tab = .chat
        draft = drafts.removeValue(forKey: id) ?? .init()
    }

    private func preview(_ images: [Data], _ index: Int) {
        imagePreview = AssistantImageSelection(images: images, index: index)
    }

    private var conversation: some View {
        let turns = messages
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if turns.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary)
                            Text(activePage?.content.map { "继续聊《" + $0.title + "》" } ?? "今天想记点什么？").font(.title3.bold())
                            Text(mode.readOnly ? "只回答问题，不会修改笔记。" : "说说计划、进展或灵感，保存笔记前会请你确认。")
                                .font(.subheadline).foregroundStyle(.secondary)
                            ForEach(activePage == nil && !mode.readOnly ? ["记一下，杭州周末游，周六出发，还要订酒店。", "帮我整理一份本周待办。"] : [], id: \.self) { example in
                                Button { draft.text = example; focused = true } label: {
                                    HStack {
                                        Text(example).multilineTextAlignment(.leading)
                                        Spacer()
                                        Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                                    }.font(.subheadline).padding().background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 16))
                                }.buttonStyle(.plain)
                            }
                        }.frame(maxWidth: .infinity).padding(.top, 42)
                    }
                    if let first = turns.first {
                        Text(first.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                    ForEach(turns) { message in
                        VStack(alignment: .leading, spacing: 14) {
                            NotebookUserMessage(message: message, photos: store.photos, preview: preview)
                            if store.working == message.id {
                                NotebookLiveReply(stream: store.stream) { reader.scrollTo("end", anchor: .bottom) }
                            } else {
                                if let thinking = message.thinking {
                                    NotebookThinking(text: thinking, live: false)
                                }
                                response(message)
                                if let sources = message.searchSources, !sources.isEmpty {
                                    NotebookSearchResults(sources: sources, preview: preview)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: turns.last?.id) { reader.scrollTo("end") }
            .onChange(of: store.working) { reader.scrollTo("end") }
            .onChange(of: thread) { reader.scrollTo("end") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !draft.attachments.isEmpty {
                AssistantAttachmentsView(attachments: $draft.attachments, loadingPhoto: loadingPhoto, preview: preview)
                Text("图片会发给当前模型，保留在本机对话中，不同步到 GitHub。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !store.book.messages.contains(where: { $0.thread == thread }) {
                Text("模型会收到消息、近期对话、相关笔记和待办，按需联网搜索。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if loadingPhoto { ProgressView("正在读取图片…").font(.footnote) }
            if draft.attachments.isEmpty, !loadingPhoto, let page = activePage, let content = page.content {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                    ForEach(content.html == nil ? NotebookMarkdown(content.body).questions : ["总结这篇笔记"], id: \.self) { question in
                            AssistantShortcutButton(title: question) {
                                let range: NotebookMode = mode.readOnly ? .reading(page.id) : .page(page.id)
                                _ = store.send(question, thread: thread, mode: range)
                            }
                        }
                    }
                }.scrollIndicators(.hidden).disabled(store.working != nil)
            }
            HStack(spacing: 12) {
                if let id = mode.targetID, let title = store.book.pages[id]?.content?.title {
                    Button { mode = mode.readOnly ? .chat : .automatic } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.readOnly ? "bubble.left" : "book.closed")
                            Text((mode.readOnly ? "只读 · " : "") + title).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.font(.subheadline).frame(minHeight: 36)
                    }.accessibilityLabel("取消引用《\(title)》")
                } else {
                    Button { mode = mode.readOnly ? .automatic : .chat } label: {
                        Label("只聊不记", systemImage: mode.readOnly ? "checkmark.circle.fill" : "bubble.left")
                            .font(.subheadline).frame(minHeight: 36)
                    }.foregroundStyle(mode.readOnly ? HakoStyle.link : Color.secondary)
                        .accessibilityValue(mode.readOnly ? "已开启" : "已关闭")
                }
                Spacer(minLength: 0)
                if mode == .automatic || mode == .create {
                    NotebookFormatPicker(formats: formats, thread: thread).layoutPriority(1)
                } else if let id = mode.targetID, let format = store.book.pages[id]?.format {
                    Text(format.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                let allowsPhotos = store.working == nil && !loadingPhoto && draft.attachments.count < NotebookPhotos.limit
                Menu {
                    Button("添加图片", systemImage: "photo", action: openPhotos).disabled(!allowsPhotos)
                    Button("引用笔记", systemImage: "doc.text.magnifyingglass") {
                        focused = false
                        picker = .reference(readOnly: mode.readOnly)
                    }
                } label: {
                    NotebookCircleIcon(symbol: "plus")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("添加图片或引用笔记")
                .accessibilityValue("已添加 \(draft.attachments.count) 张，最多 \(NotebookPhotos.limit) 张")
                .disabled(store.working != nil || loadingPhoto)
                AssistantInputBar(text: $draft.text, prompt: mode.readOnly ? "只聊天，不写入笔记" : "记点什么，或问问笔记…",
                                  imageCount: draft.attachments.count, maximumImages: NotebookPhotos.limit,
                                  allowsPhotos: allowsPhotos,
                                  canSend: !loadingPhoto && !store.loadFailed && (!draft.text.notebookTrimmed.isEmpty || !draft.attachments.isEmpty),
                                  working: store.working != nil, focus: $focused, onPhotos: openPhotos,
                                  onSend: send, onStop: store.stop, showsPhotos: false)
            }
        }.padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
    }

    private func openPhotos() {
        focused = false
        showsPhotos = true
    }

    private func send() {
        guard !loadingPhoto else { return }
        if store.send(draft.text, thread: thread, mode: mode,
                      newNoteFormat: mode == .automatic || mode == .create ? formats[thread] : nil,
                      images: draft.attachments.map(\.data)) {
            draft = .init()
        }
    }

    @ViewBuilder private func response(_ message: NotebookMessage) -> some View {
        if let image = message.drawing {
            NotebookDrawingCard(message: message, drawing: image, photos: store.photos, preview: preview,
                                linked: message.pageID.flatMap { store.book.pages[$0]?.content },
                                insert: { focused = false; inserting = message }, viewNote: { detail = message.pageID },
                                generate: { profile in
                focused = false
                _ = store.generateImage(message, prompt: image.prompt, profile: profile, insert: image.destination != nil)
            },
                                open: { drawing = message }, cancel: {
                store.save { state in
                    guard let i = state.messages.firstIndex(where: { $0.id == message.id }),
                          state.messages[i].drawing == image, image.status == .proposed else { throw NotebookBook.stale }
                    state.messages[i].drawing = nil
                    state.messages[i].reply = "已取消生图。"
                }
            }).disabled(store.working != nil && image.status != .complete)
        } else if !message.choices.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("找到多篇相关笔记，你指的是哪一篇？").font(.subheadline)
                ForEach(message.choices.prefix(3), id: \.self) { id in
                    if let page = store.book.pages[id], let text = page.content {
                        Divider()
                        Button { store.retry(message.id, choice: .page(id)) } label: {
                            NotebookPickRow(text: text)
                        }.buttonStyle(.plain)
                    }
                }
                Divider()
                Button("搜索其他笔记或新建", systemImage: "magnifyingglass") { picker = .suggestion(message.id) }
                Button("这次不保存") { store.save { try $0.discardSuggestion(message.id) } }
                    .foregroundStyle(.secondary)
            }.modifier(NotebookResultCard()).disabled(store.working != nil)
        } else if message.skippedNote == true {
            HStack {
                Text("本次未保存").foregroundStyle(.secondary)
                Spacer()
                Button("重新选择") { picker = .suggestion(message.id) }.disabled(store.working != nil)
            }.font(.subheadline)
        } else if message.pending {
            Button(message.mode.readOnly ? "未回复 · 重试" : "未整理 · 重试", systemImage: "arrow.clockwise") { store.retry(message.id) }
                .disabled(store.working != nil)
        } else if let todo = message.todoProposal ?? message.todoReceipt {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: message.todoProposal == nil ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(message.todoProposal == nil ? Color.green : Color.secondary)
                    Text((message.todoProposal == nil ? "已" : "确认") + (todo.before == nil ? "新增待办" : "完成待办"))
                        .fontWeight(.medium)
                    Spacer(minLength: 4)
                    Text(todo.after.day).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(verbatim: todo.after.title).font(.body.weight(.medium)).textSelection(.enabled)
                Divider()
                if let change = message.todoProposal {
                    HStack {
                        Button("确认", systemImage: "checkmark") { store.save(sync: true) { try $0.applyTodo(change, message: message.id, confirm: false) } }
                        Spacer()
                        Button("放弃", role: .destructive) {
                            store.save { state in
                                guard let i = state.messages.firstIndex(where: { $0.id == message.id }),
                                      state.messages[i].todoProposal == change else { throw NotebookTodos.stale }
                                state.messages[i].todoProposal = nil
                                state.messages[i].reply = "已放弃建议，待办未变更。"
                            }
                        }
                    }
                } else if let change = message.todoReceipt {
                    HStack {
                        Button("查看待办", systemImage: "checklist") { tab = .review }
                        Spacer()
                        if store.book.todos.items.contains(change.after) {
                            NotebookUndoButton(todo: change) {
                                store.save(sync: true) { try $0.undoTodo(message.id) }
                            }.foregroundStyle(.secondary)
                        }
                    }
                }
            }.modifier(NotebookResultCard())
        } else if let proposal = message.proposal {
            NotebookSuggestionCard(store: store, message: message, proposal: proposal,
                                   review: { reviewing = message }, change: { picker = .suggestion(message.id) })
        } else if let id = message.pageID, let page = store.book.pages[id], page.content != nil {
            VStack(alignment: .leading, spacing: 10) {
                if let revision = message.changeID, let change = page.changes.last(where: { $0.id == revision }),
                   let note = change.after {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(change.before == nil ? "已新建笔记" : "已更新笔记").fontWeight(.medium)
                        Spacer()
                        Text(note.format.rawValue)
                    }.font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: note.title).font(.headline).lineLimit(2).textSelection(.enabled)
                    NotebookExcerpt(content: note, limit: 3).equatable()
                } else {
                    NotebookReply(message).equatable()
                }
                Divider()
                HStack {
                    Button(message.changeID == nil ? (page.content?.title ?? "查看笔记") : "查看笔记",
                           systemImage: "doc.text") { detail = page.id }.lineLimit(1)
                    Spacer()
                    if let change = page.changes.last, change.id == message.changeID {
                        NotebookUndoButton(note: change) {
                            store.save(sync: true) { try $0.undo(message.id) }
                        }.foregroundStyle(.secondary)
                    }
                }
            }.modifier(NotebookResultCard())
        } else {
            NotebookReply(message).equatable()
        }
    }

    private var notes: some View {
        let results = store.book.search(search)
        let pending = store.book.messages.filter { !$0.mode.readOnly && ($0.pending || $0.proposal != nil || $0.todoProposal != nil || !$0.choices.isEmpty) && $0.id != store.working }
        return List {
            if !pending.isEmpty && search.isEmpty {
                Section("待整理") {
                    ForEach(pending) { item in
                        Button { select(item.thread) } label: { Text(item.summary).lineLimit(2) }
                            .disabled(store.working != nil).hakoFormRow()
                    }
                }
            }
            Section {
                ForEach(results) { page in
                    Button { detail = page.id } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                if page.pinned { Image(systemName: "pin.fill").font(.caption) }
                                if page.format == .html {
                                    Image(systemName: "doc.richtext").foregroundStyle(.secondary).accessibilityLabel("富文本")
                                }
                                Text(page.content?.title ?? "").font(.headline).lineLimit(2)
                                Spacer()
                                Text(page.updated, style: .date).font(.caption).foregroundStyle(.secondary)
                            }
                            if let content = page.content {
                                NotebookExcerpt(content: content).equatable()
                            }
                            if page.localCopy { Text("仅本机 · 编辑后恢复同步").font(.caption).foregroundStyle(.orange) }
                        }.padding(.vertical, 3).contentShape(Rectangle())
                    }.buttonStyle(.plain).hakoFormRow()
                        .swipeActions(edge: .leading) {
                            Button(page.pinned ? "取消置顶" : "置顶", systemImage: "pin") {
                                store.save { $0.pages[page.id]?.pinned.toggle() }
                            }.tint(.orange)
                        }
                }
                if results.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "还没有笔记" : "没有匹配的笔记", systemImage: "book.closed",
                                           description: Text(search.isEmpty ? "在对话里记录，或点右上角的加号新建。" : "试试其他关键词。"))
                        .hakoFormRow()
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(search.isEmpty ? "全部笔记 · \(results.count) 篇" : "搜索结果 · \(results.count) 篇")
                        if let repository = store.scope.repository {
                            Spacer(minLength: 8)
                            syncButton(isPrivate: repository.isPrivate)
                        }
                    }
                    if case .notice(let message) = store.syncResult {
                        Text(verbatim: message).font(.footnote).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "搜索标题和正文")
        .scrollContentBackground(.hidden)
    }

    private func syncButton(isPrivate: Bool) -> some View {
        let count = store.book.pendingFiles
        let status: String
        if store.syncing { status = "同步中" }
        else if !isPrivate { status = "已暂停" }
        else if count > 0 { status = "\(count) 个待同步" }
        else if case .completed = store.syncResult { status = "已同步" }
        else { status = "立即同步" }
        return Button { store.synchronize() } label: {
            HStack(spacing: 4) {
                if store.syncing { ProgressView().controlSize(.mini) }
                else { Image(systemName: "arrow.triangle.2.circlepath") }
                Text(status)
            }
            .font(.caption).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("笔记本同步")
        .accessibilityValue(status)
        .disabled(store.syncing || !isPrivate || store.loadFailed)
    }
}

private enum NotebookPickTarget: Identifiable, Hashable {
    case reference(readOnly: Bool)
    case suggestion(UUID)
    var id: Self { self }
    var title: String {
        switch self {
        case .reference: "引用笔记"
        case .suggestion: "选择笔记"
        }
    }
}

private struct NotebookPickRow: View {
    let text: NotebookText
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: text.title).font(.subheadline.weight(.medium))
                Text(verbatim: text.excerpt).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.frame(minHeight: 44).contentShape(Rectangle())
    }
}

private struct NotebookPagePicker: View {
    @ObservedObject var store: NotebookStore
    let target: NotebookPickTarget
    let select: (NotebookMode) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let results = store.book.search(query)
        SettingsSheet(title: target.title) {
            List {
                if case .suggestion = target {
                    Section {
                        Button("新建一篇笔记", systemImage: "doc.badge.plus") { choose(.create) }.hakoFormRow()
                    } footer: {
                        Text("选定后会用原消息重新生成建议，确认前不会写入。")
                    }
                }
                Section("\(query.isEmpty ? "全部笔记" : "搜索结果") · \(results.count) 篇") {
                    if results.isEmpty { Text("没有找到相关笔记").foregroundStyle(.secondary).hakoFormRow() }
                    ForEach(results) { page in
                        if let text = page.content {
                            Button {
                                if case .reference(readOnly: true) = target { choose(.reading(page.id)) }
                                else { choose(.page(page.id)) }
                            } label: { NotebookPickRow(text: text) }.buttonStyle(.plain).hakoFormRow()
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索标题和正文")
        }
    }

    private func choose(_ mode: NotebookMode) {
        dismiss()
        select(mode)
    }
}

private struct NotebookSuggestionCard: View {
    @ObservedObject var store: NotebookStore
    let message: NotebookMessage
    let proposal: NotebookProposal
    let review: () -> Void
    let change: () -> Void

    var body: some View {
        let original = store.book.pages[proposal.id]
        let fresh = proposal.revision == nil
        let valid = original?.revision == proposal.revision
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(HakoStyle.link)
                Text(fresh ? "建议新建" : "建议更新").foregroundStyle(.secondary)
                Spacer()
                Button(fresh ? "选已有笔记" : "换一篇", action: change).frame(minHeight: 32)
            }.font(.footnote)
            Button(action: review) {
                HStack {
                    Text(verbatim: proposal.text.title).font(.headline).multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Image(systemName: fresh && proposal.text.html == nil ? "pencil" : "chevron.right")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("查看完整建议")
            Divider()
            if !valid {
                Text("笔记已有变化，请重新选择并生成建议。").foregroundStyle(.orange)
            } else if let before = original?.content {
                NotebookChangeSummary(before: before, after: proposal.text).equatable()
            } else {
                Text("正文预览 · " + proposal.text.format.rawValue).font(.caption).foregroundStyle(.secondary)
                NotebookExcerpt(content: proposal.text, limit: 3).equatable()
            }
            HStack(spacing: 10) {
                Button("不保存") { store.save { try $0.discardSuggestion(message.id) } }
                    .buttonStyle(HakoActionButtonStyle(primary: false))
                Button(fresh ? "确认新建" : "确认更新") {
                    store.save(sync: true) { try $0.confirm(proposal, message: message.id) }
                }.buttonStyle(HakoActionButtonStyle()).disabled(!valid)
            }
        }.modifier(NotebookResultCard()).disabled(store.working != nil)
    }
}

private struct NotebookChangeSummary: View, Equatable {
    let before: NotebookText
    let after: NotebookText

    var body: some View {
        let rows = NotebookDifference.rows(before, after)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows.prefix(2).indices, id: \.self) { index in
                let row = rows[index].snippet
                if !row.old.isEmpty {
                    Text(verbatim: row.old).lineLimit(2).strikethrough().foregroundStyle(.secondary)
                }
                Label {
                    Text(verbatim: row.new.isEmpty ? "已移除" : row.new).lineLimit(2)
                } icon: {
                    Image(systemName: row.new.isEmpty ? "minus" : row.old.isEmpty ? "plus" : "arrow.right")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if rows.count > 2 { Text("另有 \(rows.count - 2) 处变更").font(.caption).foregroundStyle(.secondary) }
        }.font(.subheadline)
    }
}

// A short native preview keeps the scrolling list free of per-row web views.
private struct NotebookExcerpt: View, Equatable {
    let content: NotebookText
    var limit = 2
    private static let emphasis = try! NSRegularExpression(pattern: #"(?s)<(h[234]|strong|em|code|th)>(.*?)</\1>"#)

    var body: some View {
        Text(preview).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3).lineLimit(limit)
    }

    private var preview: AttributedString {
        let snippet = content.excerpt
        var result = AttributedString(snippet.isEmpty ? (content.html == nil ? "" : "交互式富文本") : snippet)
        let source = content.html ?? String(content.body.prefix(800))
        guard !snippet.isEmpty, let html = AssistantHTML(source)?.fragment else { return result }
        let start = String(html.prefix(1200))
        var cursor = result.startIndex
        for match in Self.emphasis.matches(in: start, range: NSRange(start.startIndex..., in: start)) {
            guard let tag = Range(match.range(at: 1), in: start),
                  let span = Range(match.range, in: start) else { continue }
            let text = AssistantHTML.streamingText(String(start[span]))
            guard !text.isEmpty, let range = result[cursor...].range(of: text) else { continue }
            switch start[tag] {
            case "em": result[range].inlinePresentationIntent = .emphasized
            case "code": result[range].inlinePresentationIntent = .code
            default: result[range].inlinePresentationIntent = .stronglyEmphasized
            }
            cursor = range.upperBound
        }
        return result
    }
}

struct NotebookUndoButton: View {
    private let message: String
    private let confirm: () -> Void
    @State private var confirming = false

    init(note: NotebookChange, confirm: @escaping () -> Void) {
        let title = note.after?.title ?? ""
        if note.before == nil {
            message = "撤销后将移除新建的笔记《\(title)》。"
        } else {
            let time = note.date.formatted(date: .abbreviated, time: .shortened)
            message = "将撤销 \(time) 对《\(title)》的这次修改。"
        }
        self.confirm = confirm
    }

    init(todo: NotebookTodoChange, confirm: @escaping () -> Void) {
        let item = "\(todo.after.day) 的待办「\(todo.after.title)」"
        message = todo.before == nil ? "撤销后将移除 \(item)。" : "撤销后将把 \(item) 恢复为未完成。"
        self.confirm = confirm
    }

    var body: some View {
        Button("撤销", systemImage: "arrow.uturn.backward") { confirming = true }
            .alert("确认撤销？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("确认撤销", role: .destructive, action: confirm)
            } message: {
                Text(verbatim: message)
            }
    }
}

private struct NotebookResultCard: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.subheadline).tint(HakoStyle.link)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct NotebookThinking: View {
    let text: String
    let live: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text(live ? "正在思考" : "思考过程")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }.font(.footnote.weight(.medium)).padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "已展开" : "已收起")
            if expanded || live {
                Text(verbatim: expanded ? text : String(text.suffix(160)))
                    .font(.footnote).lineSpacing(3).lineLimit(expanded ? nil : 3).truncationMode(.head)
                    .textSelection(.enabled).padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(HakoStyle.line).frame(width: 2) }
            }
        }
        .foregroundStyle(.secondary)
    }
}

private struct NotebookLiveReply: View {
    @ObservedObject var stream: NotebookLiveStream
    let follow: () -> Void

    var body: some View {
        let content = stream.content
        let text = content.text
        VStack(alignment: .leading, spacing: 10) {
            if !content.thinking.isEmpty {
                NotebookThinking(text: content.thinking, live: text.isEmpty)
            }
            if !text.isEmpty {
                NotebookReplyBody(source: text, streaming: true)
            } else if content.thinking.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在整理…").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: content.text) { follow() }
        .onChange(of: content.thinking.isEmpty) { follow() }
    }
}

private struct NotebookDrawingSheet: View {
    @ObservedObject var store: NotebookStore
    let message: NotebookMessage
    let submitted: () -> Void
    @State private var prompt: String
    @State private var insert: Bool
    @State private var profile: LanguageModelProfile?
    @State private var settings = false

    init(store: NotebookStore, message: NotebookMessage, submitted: @escaping () -> Void) {
        self.store = store
        self.message = message
        self.submitted = submitted
        _prompt = State(initialValue: message.drawing?.prompt ?? "")
        _insert = State(initialValue: message.drawing?.destination != nil)
    }

    var body: some View {
        SettingsSheet(title: "生成图片", hasChanges: prompt != message.drawing?.prompt) {
            Form {
                Section {
                    HakoFormTextInput(title: "图片描述", placeholder: "描述画面、风格和构图", text: $prompt, lineLimit: 5...16)
                } footer: {
                    Text("生图模型仅收到上方描述，不会附带原图或整篇笔记。")
                }
                if let destination = message.drawing?.destination {
                    Section {
                        Toggle("生成后插入笔记", isOn: $insert).hakoFormRow()
                    } footer: {
                        Text(insert ? destination.label : "只保留在本机对话中。")
                    }
                }
                Section {
                    Button { settings = true } label: {
                        HStack {
                            Text("生图模型")
                            Spacer()
                            Text(profile?.configuration.generationModel ?? "去配置")
                                .foregroundStyle(HakoStyle.link).multilineTextAlignment(.trailing)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).hakoFormRow()
                    if let profile, profile.configuration.generationModel != nil {
                        LabeledContent("当前配置", value: profile.name).hakoFormRow()
                    }
                } footer: {
                    if profile?.configuration.generationModel == nil {
                        Text("请在当前大模型配置中选择生图模型，支持 OpenAI 图片生成接口。")
                    } else {
                        Text("将生成一张 1024 × 1024 图片，服务商可能收费。提交后停止等待也可能产生费用。")
                    }
                }
                Section {
                    Button(insert ? "生成并插入笔记" : "确认生成") {
                        guard let profile else { return }
                        if store.generateImage(message, prompt: prompt, profile: profile, insert: insert) { submitted() }
                        else { reload() }
                    }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled(profile?.configuration.generationModel == nil || store.working != nil ||
                              !(1...32_000).contains(prompt.notebookTrimmed.count))
                    .hakoFormRow()
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }.listSectionMargins(.horizontal, 0)
                if let error = store.error { Text(error).foregroundStyle(.red).hakoFormRow() }
            }.scrollDismissesKeyboard(.interactively)
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $settings, onDismiss: reload) { LanguageModelSettingsSheet() }
    }

    private func reload() { profile = try? LanguageModelProfiles.load().active }
}

private struct NotebookImageDestination: View {
    @ObservedObject var store: NotebookStore
    let message: NotebookMessage
    @Environment(\.dismiss) private var dismiss
    @State private var create: Bool
    @State private var selected: NotebookPage?
    @State private var title = ""
    @State private var format = NotebookContentFormat.markdown
    @State private var query = ""
    @State private var failure: String?

    init(store: NotebookStore, message: NotebookMessage, suggested: UUID?) {
        self.store = store
        self.message = message
        let page = suggested.flatMap { store.book.pages[$0] }
        _selected = State(initialValue: page?.content == nil ? nil : page)
        _create = State(initialValue: store.book.visible.isEmpty)
    }

    private var valid: Bool {
        if store.working != nil || store.loadFailed { return false }
        if create { return !title.notebookTrimmed.isEmpty && !title.contains(where: \.isNewline) }
        guard let selected, let content = selected.content, selected.revision == store.book.pages[selected.id]?.revision
        else { return false }
        return !content.images.contains { $0.id == message.id }
    }

    var body: some View {
        SettingsSheet(title: "插入笔记", hasChanges: create && !title.isEmpty, saveEnabled: valid,
                      onSave: insert, saveAccessibilityLabel: "确认插入图片") {
            Form {
                Section {
                    Picker("插入位置", selection: $create) {
                        Text("已有笔记").tag(false)
                        Text("新建笔记").tag(true)
                    }.pickerStyle(.segmented).hakoFormRow()
                } footer: {
                    Text(store.scope.repository == nil ? "图片保存在当前笔记本，删除对话不影响笔记。" :
                        "图片和笔记会一起同步到当前私有仓库，删除对话不影响笔记。")
                }
                if create {
                    Section {
                        HakoFormTextInput(title: "笔记标题", placeholder: "输入标题", text: $title, lineLimit: 1...1)
                        Picker("格式", selection: $format) {
                            ForEach(NotebookContentFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.hakoFormRow()
                    }
                } else {
                    Section {
                        HakoFormTextInput(title: "搜索笔记", placeholder: "标题或正文", text: $query, lineLimit: 1...1)
                        if let selected, let content = selected.content {
                            if selected.revision != store.book.pages[selected.id]?.revision {
                                Text("笔记已变更，请重新选择。").foregroundStyle(.secondary).hakoFormRow()
                            } else if content.images.contains(where: { $0.id == message.id }) {
                                Text("《\(content.title)》中已有这张图片。").foregroundStyle(.secondary).hakoFormRow()
                            } else {
                                Text("追加到《\(content.title)》末尾").foregroundStyle(.secondary).hakoFormRow()
                            }
                        }
                    }
                    let results = store.book.search(query)
                    Section("选择笔记 · \(results.count) 篇") {
                        if results.isEmpty { Text("没有找到相关笔记").foregroundStyle(.secondary).hakoFormRow() }
                        ForEach(results) { page in
                            if let content = page.content {
                                Button { selected = page } label: {
                                    HStack {
                                        Text(verbatim: content.title).multilineTextAlignment(.leading)
                                        Spacer()
                                        Text(content.format.rawValue).font(.caption).foregroundStyle(.secondary)
                                        if selected?.id == page.id {
                                            Image(systemName: "checkmark").foregroundStyle(HakoStyle.link)
                                        }
                                    }.frame(minHeight: 36).contentShape(Rectangle())
                                }.buttonStyle(.plain).hakoFormRow()
                            }
                        }
                    }
                }
            }.scrollDismissesKeyboard(.interactively)
        }
        .alert("无法插入图片", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func insert() {
        guard valid else { return }
        let target = create ? nil : selected
        if store.insertImage(message, into: target?.id ?? UUID(), revision: target?.revision, newTitle: title, format: format) {
            dismiss()
        } else {
            failure = store.error
            store.error = nil
        }
    }
}

private struct NotebookDrawingCard: View {
    let message: NotebookMessage
    let drawing: NotebookDrawing
    let photos: NotebookPhotos
    let preview: ([Data], Int) -> Void
    let linked: NotebookText?
    let insert: () -> Void
    let viewNote: () -> Void
    let generate: (LanguageModelProfile) -> Void
    let open: () -> Void
    let cancel: () -> Void
    @State private var data: Data?
    @State private var loaded = false
    @State private var profile: LanguageModelProfile?
    @State private var settings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let data, let image = UIImage(data: data) {
                Button { preview([data], 0) } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityLabel("预览生成的图片并保存到相册")
                HStack {
                    Text("AI 生成 · " + (drawing.model ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("查看原图") { preview([data], 0) }.font(.subheadline)
                }
                Divider()
                if drawing.status == .complete, drawing.destination != nil, message.pageID == nil {
                    Text(message.reply ?? "图片已生成，未插入笔记。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    if let linked, linked.images.contains(where: { $0.id == message.id }) {
                        Button("插入其他笔记", systemImage: "doc.badge.plus", action: insert)
                        Spacer()
                        Button("查看笔记", systemImage: "doc.text", action: viewNote)
                    } else {
                        Button("插入笔记", systemImage: "doc.badge.plus", action: insert)
                    }
                }.font(.subheadline.weight(.medium))
            } else if drawing.status == .proposed {
                HStack {
                    Label(drawing.destination == nil ? "生成图片" : "笔记配图", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("修改描述", action: open)
                }
                if let target = drawing.destination {
                    Label(target.label, systemImage: "doc.text").font(.footnote).foregroundStyle(.secondary)
                }
                Text(verbatim: drawing.prompt).font(.subheadline)
                if let profile, let model = profile.configuration.generationModel {
                    Text("\(profile.name) · \(model) 将收到以上描述，生成 1 张图片，可能收费。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("先选择生图模型，配置后可直接使用这份描述。").font(.footnote).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Button("取消", action: cancel).buttonStyle(HakoActionButtonStyle(primary: false))
                    if let profile, profile.configuration.generationModel != nil {
                        Button(drawing.destination == nil ? "确认生成" : "生成并插入") { generate(profile) }
                            .buttonStyle(HakoActionButtonStyle())
                    } else {
                        Button("配置生图模型") { settings = true }.buttonStyle(HakoActionButtonStyle())
                    }
                }
                .onAppear(perform: reloadProfile)
                .sheet(isPresented: $settings, onDismiss: reloadProfile) { LanguageModelSettingsSheet() }
            } else if !loaded {
                ProgressView("读取图片…")
            } else if drawing.status == .complete {
                Text("无法读取本机生成图。").foregroundStyle(.secondary)
            } else {
                Text("未收到图片，服务商可能已计费。再次生成会发起新请求。").font(.footnote).foregroundStyle(.secondary)
                Button("查看描述并重新生成", action: open)
            }
        }.modifier(NotebookResultCard())
        .task(id: drawing.status) {
            guard drawing.status != .proposed else { return }
            data = await Task.detached { [photos, id = message.id] in try? photos.readGenerated(id) }.value
            loaded = true
        }
    }

    private func reloadProfile() { profile = try? LanguageModelProfiles.load().active }
}

private struct NotebookUserMessage: View {
    let message: NotebookMessage
    let photos: NotebookPhotos
    let preview: ([Data], Int) -> Void
    @State private var images: [Data] = []
    @State private var failed = false

    var body: some View {
        let text = failed ? message.summary + "（图片不可用）" : message.input
        Group {
            if message.photoCount == nil {
                Text(verbatim: text).lineSpacing(3).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(HakoStyle.link.opacity(0.11), in: UnevenRoundedRectangle(
                        topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18))
                    .padding(.leading, 32).frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                AssistantUserMessage(text: images.isEmpty && !failed ? message.summary : text,
                                     images: images, preview: preview)
            }
        }
            .task(id: message.id) {
                guard message.photoCount != nil, images.isEmpty else { return }
                do {
                    images = try await Task.detached { [photos, message] in try photos.read(message) }.value
                    failed = false
                } catch { failed = true }
            }
    }
}

private struct NotebookSearchResults: View {
    let sources: [WebSearchSource]
    let preview: ([Data], Int) -> Void
    @State private var images: [URL: Data] = [:]
    @State private var failed = Set<URL>()
    @State private var attempt = 0

    var body: some View {
        let photos = sources.filter { $0.photo != nil }
        let pages = sources.filter { $0.photo == nil && WebSearchSource.valid($0.url) }
        VStack(alignment: .leading, spacing: 10) {
            if !photos.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(photos) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    HakoStyle.card
                                    if let data = images[item.id], let image = UIImage(data: data) {
                                        Button {
                                            let loaded = photos.filter { images[$0.id] != nil }
                                            preview(loaded.compactMap { images[$0.id] }, loaded.firstIndex(of: item) ?? 0)
                                        } label: {
                                            Image(uiImage: image).resizable().scaledToFit()
                                                .accessibilityLabel("放大查看 " + item.title)
                                        }.buttonStyle(.plain)
                                    } else if failed.contains(item.id) {
                                        Button("重新加载", systemImage: "arrow.clockwise") {
                                            failed.remove(item.id)
                                            attempt += 1
                                        }
                                    } else { ProgressView() }
                                }
                                .frame(height: 166).clipShape(RoundedRectangle(cornerRadius: 12))
                                .task(id: attempt) {
                                    guard images[item.id] == nil, !failed.contains(item.id), let url = item.photo else { return }
                                    do {
                                        let data = try await NotebookAgent.thumbnail(url)
                                        try Task.checkCancellation()
                                        guard UIImage(data: data) != nil else { throw URLError(.cannotDecodeContentData) }
                                        images[item.id] = data
                                    } catch {
                                        if !Task.isCancelled { failed.insert(item.id) }
                                    }
                                }
                                Text(verbatim: item.title).font(.subheadline).lineLimit(2)
                                if let credit = item.credit, !credit.isEmpty {
                                    Text(verbatim: credit).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                if WebSearchSource.valid(item.url) {
                                    Link(destination: item.url) {
                                        Label(item.url == item.photo ? "图片原址" : (item.url.host ?? "查看来源"),
                                              systemImage: "arrow.up.right.square").font(.caption).lineLimit(1)
                                    }
                                }
                            }
                            .frame(width: 246, alignment: .leading)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            if !pages.isEmpty {
                DisclosureGroup("网页来源 · \(pages.count)") {
                    ForEach(pages.indices, id: \.self) { index in
                        let page = pages[index]
                        Link(destination: page.url) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: "[\(index + 1)] " + page.title).lineLimit(2)
                                Text(verbatim: page.url.host ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                        }
                    }
                }.font(.subheadline)
            }
        }.tint(HakoStyle.link)
    }
}

private struct NotebookReplyBody: View {
    let source: String
    var streaming = false

    var body: some View {
        if AssistantHTML.containsHTML(source.notebookTrimmed) {
            if streaming {
                Text(verbatim: AssistantHTML.streamingText(source))
                    .font(.subheadline).lineSpacing(3)
            } else if let html = AssistantHTML(source) {
                AssistantReplyView(html: html)
            }
        } else {
            NotebookMarkdownView(blocks: NotebookMarkdown.replyBlocks(source), allowsLinks: false)
        }
    }
}

private struct NotebookReply: View, Equatable {
    let source: String
    let isReceipt: Bool
    let local: Bool

    init(_ message: NotebookMessage) {
        source = message.reply ?? ""
        isReceipt = message.changeID != nil
        local = message.answeredLocally == true
    }

    var body: some View {
        if local {
            VStack(alignment: .leading, spacing: 8) {
                Label("本机待办", systemImage: "checklist").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                let lines = source.split(separator: "\n")
                ForEach(lines.indices, id: \.self) { index in
                    let line = String(lines[index])
                    if line.hasPrefix("- ") || line.hasPrefix("• ") {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Image(systemName: "circle").font(.footnote).foregroundStyle(.secondary)
                            Text(verbatim: String(line.dropFirst(2)))
                        }
                    } else if line.hasPrefix("**"), line.hasSuffix("**") {
                        Text(verbatim: String(line.dropFirst(2).dropLast(2))).font(.subheadline.weight(.semibold))
                            .padding(.top, index == 0 ? 0 : 5)
                    } else {
                        Text(verbatim: line)
                    }
                }
            }
            .font(.subheadline).monospacedDigit().lineSpacing(3).textSelection(.enabled)
        } else if isReceipt {
            Text(verbatim: source).fontWeight(.semibold).textSelection(.enabled)
        } else {
            NotebookReplyBody(source: source)
        }
    }
}

private struct NotebookReviewView: View {
    @ObservedObject var store: NotebookStore
    let open: (UUID) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var today = Date.now
    @State private var addingTask = false
    @State private var showCompleted = false

    var body: some View {
        let review = NotebookReview(book: store.book, today: today)
        List {
            Section {
                if review.updates.isEmpty {
                    Text("暂无更新").foregroundStyle(.secondary).hakoFormRow()
                }
                ForEach(review.updates) { update in
                    Button { open(update.pageID) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(update.change.after?.title ?? "").font(.headline).lineLimit(2)
                                HStack(spacing: 6) {
                                    Text(update.change.date, format: .dateTime.month().day().hour().minute())
                                    Text(update.change.source == .undo ? "已撤销" : update.change.source.rawValue)
                                }.font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: update.change.reviewSummary)
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).hakoFormRow()
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("今日回顾").font(.title2.bold()).foregroundStyle(.primary)
                    Text("今天修改了 \(review.modifiedToday) 篇笔记，还有 \(review.remaining) 项待办。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text("最近更新").padding(.top, 18)
                }
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                if review.remaining == 0 {
                    Text("暂无未完成待办").foregroundStyle(.secondary).hakoFormRow()
                } else {
                    taskRows(review, completed: false)
                }
            } header: {
                HStack {
                    Text("待办清单")
                    Spacer()
                    Button { addingTask = true } label: {
                        Image(systemName: "plus").font(.body.weight(.medium))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("新增待办")
                }
            }
            let completed = review.simple.count + review.checklists.reduce(0) { $0 + $1.items.count } - review.remaining
            if completed > 0 {
                Section {
                    DisclosureGroup("已完成（\(completed)）", isExpanded: $showCompleted) {
                        taskRows(review, completed: true)
                    }
                }
            }
        }
        .sheet(isPresented: $addingTask) { NotebookTaskEditor(store: store) }
        .scrollContentBackground(.hidden)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: phase) { if phase == .active { today = .now } }
    }

    @ViewBuilder private func taskRows(_ review: NotebookReview, completed: Bool) -> some View {
        let groups = Dictionary(grouping: review.simple.filter { $0.done == completed }, by: \.day)
        let now = NotebookDay.key(today)
        let days = groups.keys.sorted { a, b in
            if (a < now) != (b < now) { return a >= now }
            return a < now ? a > b : a < b
        }
        ForEach(days, id: \.self) { day in
            Text(day == now ? "今天" : day).font(.headline).hakoFormRow()
            ForEach(groups[day] ?? []) { item in
                NotebookTaskRow(store: store, target: .simple(item)).hakoFormRow()
            }
        }
        ForEach(review.checklists) { group in
            let items = group.items.filter { $0.done == completed }
            if !items.isEmpty {
                Button { open(group.id) } label: {
                    HStack {
                        Text(group.page.content?.title ?? "").font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).hakoFormRow()
                ForEach(items) { item in
                    NotebookTaskRow(store: store, target: .note(group.page, item)).hakoFormRow()
                }
            }
        }
    }
}
