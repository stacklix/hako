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

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden()
            .background(NotebookInteractivePop().allowsHitTesting(false))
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

// Hiding the back item can disable edge navigation. Keep UIKit's recognizer and
// transition driver, and only change eligibility while this destination is visible.
private struct NotebookInteractivePop: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var edge: UIGestureRecognizer?
        private weak var previousDelegate: (any UIGestureRecognizerDelegate)?
        private var wasEnabled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // Let the outgoing destination restore the same recognizer first.
            DispatchQueue.main.async { [weak self] in self?.activate() }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            restore()
        }

        private var activeNavigation: UINavigationController? {
            guard let navigation = navigationController, navigation.viewControllers.count > 1,
                  let top = navigation.topViewController, let view = viewIfLoaded, view.window != nil,
                  view.isDescendant(of: top.view) else { return nil }
            return navigation
        }

        private func activate() {
            guard let gesture = activeNavigation?.interactivePopGestureRecognizer else { return }
            if gesture.delegate !== self {
                edge = gesture
                previousDelegate = gesture.delegate
                wasEnabled = gesture.isEnabled
                gesture.delegate = self
            }
            gesture.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigation = activeNavigation else { return false }
            return navigation.transitionCoordinator == nil && navigation.presentedViewController == nil
        }

        func restore() {
            if let edge, edge.delegate === self {
                edge.delegate = previousDelegate
                edge.isEnabled = wasEnabled
            }
            edge = nil
            previousDelegate = nil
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

// Unsent attachments stay in memory, keyed by the same account and location as the book.
private final class NotebookDrafts {
    struct Session {
        let thread: UUID
        let mode: NotebookMode
        let drafts: [UUID: AssistantComposerDraft]
        let pageThreads: [UUID: UUID]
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
                option("自动（遵循笔记规范）", nil)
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

private struct NotebookFolderPicker: View {
    let folders: Set<String>
    @Binding var flatList: Bool
    @Binding var selectedFolder: String?
    @State private var options: Options?

    // Keep the presented rows and selection independent of workspace refreshes.
    private struct Options: Identifiable {
        let id = UUID()
        let paths: [String]
        let flat: Bool
        let selected: String?
    }

    var body: some View {
        Button {
            options = Options(paths: folders.sorted(), flat: flatList, selected: selectedFolder)
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: flatList ? selectedFolder ?? "全部笔记" : "目录视图")
                    .font(.body).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The filter sits near the top of the page. Anchor the arrow above the
        // choices so the popover uses the space below the filter.
        .popover(item: $options, arrowEdge: .top) { snapshot in
            ViewThatFits(in: .vertical) {
                choices(snapshot).fixedSize(horizontal: false, vertical: true)
                ScrollView { choices(snapshot) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(idealWidth: 260, maxWidth: 260, maxHeight: 380)
            .presentationCompactAdaptation(horizontal: .popover, vertical: .sheet)
        }
        .onChange(of: folders) {
            if let options, !folders.isSuperset(of: options.paths) { self.options = nil }
        }
    }

    private func choices(_ snapshot: Options) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            option("全部笔记", symbol: "list.bullet", selected: snapshot.flat && snapshot.selected == nil)
            option("目录视图", symbol: "folder", selected: !snapshot.flat, flat: false)
            if !snapshot.paths.isEmpty {
                Divider().padding(.vertical, 6)
                Text("文件夹").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 4)
                ForEach(snapshot.paths, id: \.self) { path in
                    option(path, symbol: "folder", selected: snapshot.selected == path, path: path)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func option(_ title: String, symbol: String, selected: Bool,
                        flat: Bool = true, path: String? = nil) -> some View {
        Button {
            options = nil
            flatList = flat
            selectedFolder = path
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
                Text(verbatim: title).lineLimit(2).truncationMode(.middle)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .padding(.vertical, 4).frame(minHeight: 44).contentShape(Rectangle())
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
    enum Tab: String, CaseIterable { case notes = "笔记", chat = "对话", review = "回顾" }
    @State private var tab = Tab.notes
    @State private var didCheckInitialSync = false
    @Environment(\.scenePhase) private var phase
    @State private var today = Date.now
    @State private var taskIndex = NotebookTaskIndex()
    @State private var snippets = NotebookSnippetCache()
    @State private var pendingExpanded = false
    @State private var pendingJump: UUID?
    @ScaledMetric(relativeTo: .subheadline) private var pendingRowHeight: CGFloat = 52
    @State private var thread: UUID
    @State private var mode: NotebookMode
    @State private var draft: AssistantComposerDraft
    @State private var formats: NotebookDraftFormats
    @State private var drafts: [UUID: AssistantComposerDraft]
    @State private var photoImporter = AssistantPhotoImporter()
    @State private var loadingPhoto = false
    @State private var search = ""
    @State private var settings = false
    @State private var history = false
    @AppStorage("notebook.flatList") private var flatList = true
    @AppStorage("notebook.flatOrder") private var flatOrder = NotebookFlatOrder.time
    @State private var expandedFolders = Set<String>()
    @Environment(\.dismiss) private var dismiss
    @State private var creatingPage: NotebookPage?
    @State private var selectedFolder: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detail: UUID?
    @State private var pageChat: NotebookPageChat?
    @State private var pageThreads: [UUID: UUID]
    @State private var afterChat: ChatDestination?
    private enum ChatDestination { case note(UUID), review }
    @State private var deletion = NotebookDeletion()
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
        _pageThreads = State(initialValue: session?.pageThreads ?? [:])
        _formats = State(initialValue: NotebookDraftFormats(session?.formats ?? [id: store.book.conversationFormat(id)]))
    }

    var body: some View {
        VStack(spacing: 0) {
            notebookHeader
            notebookTabs
            Divider()
            switch tab {
            case .chat:
                pendingMessages
                NotebookConversation(store: store, thread: thread, sourcePageID: nil, formats: formats, taskIndex: taskIndex,
                                     photoImporter: photoImporter, viewNote: { detail = $0 }, viewReview: { tab = .review },
                                     mode: $mode, draft: $draft, pendingJump: $pendingJump,
                                     loadingPhoto: $loadingPhoto, focused: $focused)
            case .notes: notes
            case .review:
                if taskIndex.items.isEmpty && !store.markdownRevisions.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NotebookReviewView(store: store, taskIndex: taskIndex, snippets: snippets, today: today,
                                       showNotes: { tab = .notes }) { detail = $0 }
                }
            }
        }
        .background(HakoStyle.background)
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: phase) { if phase == .active { today = .now } }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            // Returning from a detail restarts this task. Edits already schedule their own sync.
            guard !didCheckInitialSync else { return }
            didCheckInitialSync = true
            if store.working == nil && !store.syncing && store.autoSync { store.synchronize() }
        }
        .task(id: store.markdownRevisions) {
            guard let updated = try? await taskIndex.updated(for: store.book.pages), !Task.isCancelled else { return }
            taskIndex = updated
        }
        .onDisappear {
            var pending = drafts
            if !draft.isEmpty { pending[thread] = draft }
            savedDrafts.sessions[store.scope.file] = pending.isEmpty ? nil : .init(thread: thread, mode: mode, drafts: pending, pageThreads: pageThreads, formats: formats.values)
        }
        .sheet(isPresented: $settings) { NotebookSettings(store: store) }
        .fullScreenCover(item: $creatingPage) { NotebookEditor(store: store, page: $0) }
        .sheet(isPresented: $history) { NotebookHistory(store: store) { select($0) } }
        .navigationDestination(item: $detail) { id in
            NotebookDetail(store: store, id: id) {
                let unsent = pageThreads[id].flatMap { composerDraft(for: $0).wrappedValue.isEmpty ? nil : $0 }
                let related = store.book.relatedThread(for: id) ?? unsent ?? UUID()
                pageThreads[id] = related
                if formats.values[related] == nil { formats[related] = store.book.conversationFormat(related) }
                pageChat = NotebookPageChat(id: related, pageID: id)
            }
            .sheet(item: $pageChat, onDismiss: finishPageChat) { chat in
                NotebookPageChatSheet(store: store, chat: chat, formats: formats, taskIndex: taskIndex,
                                      draft: composerDraft(for: chat.id),
                                      viewNote: { afterChat = .note($0); pageChat = nil },
                                      viewReview: { afterChat = .review; pageChat = nil })
            }
        }
        .alert("笔记本", isPresented: Binding(get: { pageChat == nil && store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(store.error ?? "") }
    }

    private func composerDraft(for id: UUID) -> Binding<AssistantComposerDraft> {
        if id == thread { return $draft }
        return Binding(get: { drafts[id] ?? .init() }, set: { drafts[id] = $0.isEmpty ? nil : $0 })
    }

    private func finishPageChat() {
        defer { afterChat = nil }
        switch afterChat {
        case .note(let id): if detail != id { detail = id }
        case .review: detail = nil; tab = .review
        case nil: break
        }
    }

    private func select(_ id: UUID) {
        photoImporter.cancel()
        loadingPhoto = false
        if !draft.isEmpty { drafts[thread] = draft }
        thread = id
        if formats.values[id] == nil {
            formats[id] = store.book.conversationFormat(id)
        }
        mode = store.book.conversationMode(id)
        tab = .chat
        draft = drafts.removeValue(forKey: id) ?? .init()
    }

    @ViewBuilder private var pendingMessages: some View {
        let items = store.book.messages.filter { $0.awaitingOrganization && $0.id != store.working }
        if !items.isEmpty {
            VStack(spacing: 0) {
                Button {
                    pendingExpanded.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "tray")
                        Text("待整理 · \(items.count)")
                        Spacer()
                        Image(systemName: pendingExpanded ? "chevron.up" : "chevron.down").font(.caption)
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).frame(minHeight: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(pendingExpanded ? "收起待整理消息" : "展开待整理消息")
                if pendingExpanded {
                    let rowHeight = max(48, pendingRowHeight.rounded(.up))
                    let visibleRows = min(items.count, max(1, Int(156 / rowHeight)))
                    List(items) { item in
                        Button {
                            focused = false
                            if thread != item.thread { select(item.thread) }
                            pendingJump = item.id
                        } label: {
                            HStack(spacing: 10) {
                                Text(verbatim: item.summary).lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .font(.subheadline).frame(height: rowHeight).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(store.working != nil || loadingPhoto)
                        .hakoFormRow()
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(HakoStyle.card)
                        .listRowSeparator(item.id == items.last?.id ? .hidden : .visible, edges: .bottom)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if store.working == nil {
                                Button("废弃", role: .destructive) {
                                    store.discardPending(item)
                                }
                                .buttonStyle(.automatic).tint(.red)
                            }
                        }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, rowHeight)
                    .listRowSpacing(0)
                    .contentMargins(.vertical, 0, for: .scrollContent)
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: rowHeight * CGFloat(visibleRows))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 16).padding(.bottom, 10)
                }
                Divider()
            }
        }
    }

    private var notebookHeader: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.backward").font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("返回")
            Text(verbatim: name).font(.title2).lineLimit(1).accessibilityAddTraits(.isHeader)
            if tab == .notes, let repository = store.scope.repository { syncButton(isPrivate: repository.isPrivate) }
            Spacer(minLength: 4)
            switch tab {
            case .chat:
                Button { history = true } label: { NotebookCircleIcon(symbol: "clock.arrow.circlepath", compact: true) }
                    .accessibilityLabel("历史对话").disabled(store.working != nil || loadingPhoto)
                Button { select(UUID()) } label: { NotebookCircleIcon(symbol: "square.and.pencil", compact: true) }
                    .accessibilityLabel("新对话").disabled(store.working != nil || loadingPhoto)
            case .notes:
                Button { settings = true } label: { NotebookCircleIcon(symbol: "slider.horizontal.3", compact: true) }
                    .accessibilityLabel("笔记本设置").disabled(store.working != nil || store.syncing || loadingPhoto)
                Menu {
                    Button("手写笔记", systemImage: "square.and.pencil") {
                        var page = NotebookPage(id: UUID())
                        page.pendingFolder = selectedFolder
                        creatingPage = page
                    }
                    Button("通过 AI 新建", systemImage: "sparkles") {
                        select(UUID())
                        mode = .create
                    }
                } label: { NotebookCircleIcon(symbol: "plus", compact: true) }
                .accessibilityLabel("新建笔记")
                .disabled(store.working != nil || loadingPhoto || store.loadFailed)
            case .review:
                EmptyView()
            }
        }
        .buttonStyle(.plain).padding(.leading, 4).padding(.trailing, 14).frame(minHeight: 52)
    }

    private var notebookTabs: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { item in
                let selected = item == tab
                Button { tab = item } label: {
                    Label(item.rawValue, systemImage: item == .chat ? "ellipsis.bubble" : item == .notes ? "book.closed" : "clock.arrow.circlepath")
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : HakoStyle.muted)
                        .padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 46)
                        .overlay(alignment: .bottom) {
                            if selected { Capsule().frame(width: 40, height: 3) }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(.horizontal, 16).accessibilityElement(children: .contain).accessibilityLabel("笔记本")
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(HakoStyle.muted)
                TextField("搜索笔记标题和正文", text: $search)
                    .font(.callout).focused($searchFocused).submitLabel(.search)
                    .accessibilityLabel("搜索笔记标题和正文").autocorrectionDisabled()
            }
            .padding(.leading, 15).frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle()).hakoFormInputFocusRegion(enabled: true)
            .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 46)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .padding(.horizontal, 16).padding(.top, 16)
    }

    private func noteRow(_ page: NotebookPage) -> some View {
        Button { detail = page.id } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if page.pinned { Image(systemName: "pin.fill").font(.caption).accessibilityLabel("已置顶") }
                    Text(verbatim: page.content?.title ?? "").font(.body).lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if page.localCopy { Text("仅本机 · 编辑后恢复同步").font(.caption).foregroundStyle(.orange) }
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityHint(page.format == .html ? "阅读富文本" : "阅读笔记")
        .buttonStyle(.plain).hakoFormRow()
        .swipeActions(edge: .leading) {
            Button(page.pinned ? "取消置顶" : "置顶", systemImage: "pin") {
                store.save { $0.pages[page.id]?.pinned.toggle() }
            }.tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) { deletion.request(page) }
                .buttonStyle(.automatic).tint(.red)
        }
    }

    private var notes: some View {
        let all = store.book.folders
        let searching = !search.notebookTrimmed.isEmpty
        let flat = flatList || searching
        let results = store.book.search(search, flatOrder: flat ? flatOrder : nil).filter { page in
            guard flat, !searching, let selectedFolder else { return true }
            return NotebookFolder.contains(page.folder, in: selectedFolder)
        }
        let rows = store.book.browserRows(results, flat: flat, expanded: expandedFolders)
        return VStack(spacing: 0) {
            searchBar
            browserActions(folders: all, count: results.count, searching: searching)
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 5)
            Group {
                switch store.syncResult {
                case .notice(let message): Text(verbatim: message).foregroundStyle(.orange)
                case .failed(let message): Text(verbatim: message).foregroundStyle(.red)
                default: EmptyView()
                }
            }.font(.footnote).padding(.horizontal, 16)
            List {
                ForEach(rows) { row in
                    Group {
                        switch row {
                        case .folder(let path, let count): folderRow(path, count: count)
                        case .note(let page): noteRow(page)
                        }
                    }
                    .listRowBackground(HakoStyle.card)
                    .listRowInsets(EdgeInsets(top: 0, leading: 15 + CGFloat(flat ? 0 : min(4, row.depth)) * 14,
                                              bottom: 0, trailing: 14))
                    .listRowSeparatorTint(HakoStyle.line)
                }
                if rows.isEmpty {
                    ContentUnavailableView(searching ? "没有匹配的笔记" : "还没有笔记", systemImage: "book.closed",
                                           description: Text(searching ? "试试其他关键词。" : "点右上角加号手写笔记或让 AI 新建。"))
                        .hakoFormRow().listRowBackground(HakoStyle.card)
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: all) {
            expandedFolders.formIntersection(all)
            if let selectedFolder, !all.contains(selectedFolder) { self.selectedFolder = nil }
        }
        .notebookDeleteConfirmation($deletion, store: store)
    }

    private func folderRow(_ path: String, count: Int) -> some View {
        let open = expandedFolders.contains(path)
        return HStack {
            Button {
                if open { expandedFolders.remove(path) } else { expandedFolders.insert(path) }
            } label: {
                HStack {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption).foregroundStyle(.secondary).frame(width: 12)
                    Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                    Text(NotebookFolder.leaf(path)).font(.headline.weight(.medium))
                    Spacer()
                    Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "已展开" : "已收起")
        }.hakoFormRow()
    }

    private func browserActions(folders: Set<String>, count: Int, searching: Bool) -> some View {
        HStack(spacing: 8) {
            if searching {
                Text("搜索结果").font(.body).frame(minHeight: 44)
            } else {
                NotebookFolderPicker(folders: folders, flatList: $flatList, selectedFolder: $selectedFolder)
            }
            Text("\(count) 篇").font(.footnote).foregroundStyle(HakoStyle.muted).fixedSize()
            Spacer(minLength: 0)
            if flatList || searching {
                Menu {
                    Picker("排序", selection: $flatOrder) {
                        Text("时间倒序").tag(NotebookFlatOrder.time)
                        Text("时间正序").tag(NotebookFlatOrder.oldest)
                        Text("标题排序").tag(NotebookFlatOrder.title)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: flatOrder == .oldest ? "arrow.up" : "line.3.horizontal.decrease")
                        Text(flatOrder == .title ? "标题排序" : flatOrder == .time ? "时间倒序" : "时间正序")
                    }.font(.subheadline).frame(minHeight: 44)
                }.accessibilityLabel("排序").fixedSize()
            } else {
                let open = !folders.isEmpty && folders.isSubset(of: expandedFolders)
                Button(open ? "全部收起" : "全部展开") { expandedFolders = open ? [] : folders }
                    .font(.subheadline).frame(minHeight: 44).disabled(folders.isEmpty)
            }
        }.buttonStyle(.plain)
    }

    private func syncButton(isPrivate: Bool) -> some View {
        let count = store.pendingFiles
        let state: (label: String, color: Color)
        if store.loadFailed { state = ("笔记加载失败", .red) }
        else if !isPrivate { state = ("同步已暂停", .secondary) }
        else if store.syncing { state = ("同步中", .blue) }
        else if case .failed = store.syncResult { state = ("同步失败", .red) }
        else if case .notice = store.syncResult { state = ("同步需要核对", .orange) }
        else if count > 0 { state = ("\(count) 个待同步", .orange) }
        else if case .completed = store.syncResult { state = ("已同步", .green) }
        else { state = ("尚未同步", .secondary) }
        return Button { store.synchronize() } label: {
            Image(systemName: store.syncing ? "arrow.triangle.2.circlepath" : count == 0 && store.syncResult == .completed ? "checkmark.icloud" : "icloud")
                .font(.body)
                .foregroundStyle(state.color)
                .symbolEffect(.rotate, options: .repeating, isActive: store.syncing && !reduceMotion)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("笔记本同步")
        .accessibilityValue(state.label)
        .disabled(store.syncing || !isPrivate || store.loadFailed)
    }
}

private struct NotebookPageChat: Identifiable {
    let id: UUID
    let pageID: UUID
}

private struct NotebookPageChatSheet: View {
    @ObservedObject var store: NotebookStore
    let chat: NotebookPageChat
    let formats: NotebookDraftFormats
    let taskIndex: NotebookTaskIndex
    @Binding var draft: AssistantComposerDraft
    let viewNote: (UUID) -> Void
    let viewReview: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: NotebookMode
    @State private var photoImporter = AssistantPhotoImporter()
    @State private var pendingJump: UUID?
    @State private var loadingPhoto = false
    @StateObject private var capture = SheetPageCapture()
    @FocusState private var focused: Bool

    init(store: NotebookStore, chat: NotebookPageChat, formats: NotebookDraftFormats,
         taskIndex: NotebookTaskIndex, draft: Binding<AssistantComposerDraft>,
         viewNote: @escaping (UUID) -> Void, viewReview: @escaping () -> Void) {
        self.store = store
        self.chat = chat
        self.formats = formats
        self.taskIndex = taskIndex
        _draft = draft
        self.viewNote = viewNote
        self.viewReview = viewReview
        let previous = store.book.conversationMode(chat.id)
        _mode = State(initialValue: previous.readOnly ? .reading(chat.pageID) : .page(chat.pageID))
    }

    var body: some View {
        SettingsSheet(title: store.book.pages[chat.pageID]?.content?.title ?? "笔记对话", isBusy: loadingPhoto,
                      detents: [.medium, .large], closePlacement: .topBarTrailing) {
            NotebookConversation(store: store, thread: chat.id, sourcePageID: chat.pageID, formats: formats, taskIndex: taskIndex,
                                 photoImporter: photoImporter, viewNote: viewNote, viewReview: viewReview,
                                 mode: $mode, draft: $draft, pendingJump: $pendingJump,
                                 loadingPhoto: $loadingPhoto, focused: $focused)
                .background(HakoStyle.background)
                .background(SheetPageCaptureHost(capture: capture).frame(width: 0, height: 0))
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { Task { await capturePage() } } label: { Image(systemName: "camera.viewfinder") }
                            .accessibilityLabel("截取笔记页面")
                            .accessibilityHint("将截图加入待发送图片，由你确认后发送")
                            .disabled(!canCapture)
                    }
                }
                .onChange(of: store.book.pages[chat.pageID]?.content == nil) {
                    if store.book.pages[chat.pageID]?.content == nil { dismiss() }
                }
                .alert("笔记本", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                    Button("好", role: .cancel) {}
                } message: { Text(store.error ?? "") }
        }
    }

    private var canCapture: Bool {
        capture.available && !loadingPhoto && store.working == nil && draft.attachments.count < NotebookPhotos.limit
    }

    private func capturePage() async {
        guard canCapture else { return }
        loadingPhoto = true
        defer { loadingPhoto = false }
        do {
            let png = try capture.capture()
            let image = await Task.detached(priority: .userInitiated) { AssistantPhotoImporter.modelImage(png) }.value
            guard let image else { throw HakoError(message: "截图处理失败，请重试。") }
            guard !Task.isCancelled, draft.attachments.count < NotebookPhotos.limit else { return }
            draft.attachments.append(.init(photoIdentifier: nil, data: image))
        } catch { store.error = error.localizedDescription }
    }
}

private struct NotebookConversation: View {
    @ObservedObject var store: NotebookStore
    let thread: UUID
    let sourcePageID: UUID?
    let formats: NotebookDraftFormats
    let taskIndex: NotebookTaskIndex
    let photoImporter: AssistantPhotoImporter
    let viewNote: (UUID) -> Void
    let viewReview: () -> Void
    @Binding var mode: NotebookMode
    @Binding var draft: AssistantComposerDraft
    @Binding var pendingJump: UUID?
    @Binding var loadingPhoto: Bool
    @FocusState.Binding var focused: Bool
    @AppStorage(NotebookStore.webDisabledKey) private var webDisabled = false
    @State private var sharedMemory = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showsPhotos = false
    @State private var imagePreview: AssistantImageSelection?
    @State private var selectedCall: NotebookProgress.Call?
    @State private var drawing: NotebookMessage?
    @State private var clipPreview: NotebookClipPreview.Target?
    @State private var inserting: NotebookMessage?
    @State private var reviewing: NotebookMessage?
    @State private var picker: NotebookPickTarget?

    private var messages: [NotebookMessage] { store.book.messages.filter { $0.thread == thread } }
    private var activePage: NotebookPage? {
        if mode == .chat || mode == .create { return nil }
        guard let id = mode.targetID ?? store.book.messages.last(where: { $0.thread == thread && $0.pageID != nil })?.pageID,
              let page = store.book.pages[id], page.content != nil else { return nil }
        return page
    }

    private var selectedPageExists: Bool { mode.targetID == nil || activePage != nil }

    var body: some View {
        conversation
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
            .sheet(item: $selectedCall) { NotebookCallDetail(call: $0) }
            .sheet(item: $imagePreview) { preview in
                AssistantPhotoPreview(images: preview.images, selection: preview.index)
            }
            .sheet(item: $clipPreview) { target in
                NotebookClipPreview(target: target) { article in
                    clipPreview = nil
                    store.retry(target.id, captured: article)
                }
            }
            .sheet(item: $drawing) { message in
                NotebookDrawingSheet(store: store, message: message) {
                    drawing = nil
                }
            }
            .sheet(isPresented: $sharedMemory) { NotebookMemoryEditor(store: store) }
            .sheet(item: $inserting) { message in
                NotebookImageDestination(store: store, message: message,
                                         suggested: message.drawing?.destination?.id ?? message.mode.targetID ?? activePage?.id)
            }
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
            .onChange(of: selectedPageExists, initial: true) {
                if !selectedPageExists { mode = mode.readOnly ? .chat : .automatic }
            }
    }

    private func preview(_ images: [Data], _ index: Int) {
        imagePreview = AssistantImageSelection(images: images, index: index)
    }

    private var conversation: some View {
        let turns = messages
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if turns.isEmpty, sourcePageID != nil {
                        Label("想问这篇笔记什么？", systemImage: "book.closed")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    } else if turns.isEmpty {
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
                                NotebookLiveReply(stream: store.stream, selection: $selectedCall) { reader.scrollTo("end", anchor: .bottom) }
                            } else {
                                if let receipts = message.toolReceipts {
                                    NotebookToolHistory(calls: NotebookProgress.calls(receipts), selection: $selectedCall)
                                }
                                if let feedback = message.writeFeedback {
                                    Text(verbatim: feedback)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else if message.proposal == nil, message.changeID == nil, let thinking = message.thinking {
                                    NotebookThinking(text: thinking, live: false)
                                }
                                response(message)
                                if !message.pending, !webDisabled, message.webDisabled != true,
                                   let clip = message.failedWebpage, NotebookWebClip.permits(clip.source) {
                                    Button("打开网页提取", systemImage: "globe") {
                                        focused = false
                                        clipPreview = .init(id: message.id, url: clip.source)
                                    }.disabled(store.working != nil)
                                }
                                if let sources = message.searchSources, !sources.isEmpty {
                                    NotebookSearchResults(sources: sources, preview: preview)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: turns.last?.id) { if pendingJump == nil { reader.scrollTo("end") } }
            .onChange(of: store.working) { reader.scrollTo("end") }
            .onChange(of: thread) { if pendingJump == nil { reader.scrollTo("end") } }
            .onChange(of: pendingJump) { _, destination in
                guard let destination else { return }
                reader.scrollTo(destination, anchor: .top)
                pendingJump = nil
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    }

    private func pageReference(_ title: String) -> some View {
        Button {
            if let sourcePageID {
                mode = mode.readOnly ? .reading(sourcePageID) : .page(sourcePageID)
            } else {
                mode = mode.readOnly ? .chat : .automatic
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "book.closed")
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }.font(.footnote).frame(minHeight: 32).contentShape(Rectangle())
        }
        .accessibilityLabel("取消引用《\(title)》")
    }

    private var modeIndicators: some View {
        HStack(spacing: 8) {
            Label(mode.readOnly ? "只聊不记" : "可记笔记", systemImage: mode.readOnly ? "bubble.left" : "square.and.pencil")
                .foregroundStyle(mode.readOnly ? HakoStyle.link : Color.secondary)
            Label(webDisabled ? "网页已关闭" : "可查网页", systemImage: webDisabled ? "network.slash" : "globe")
                .foregroundStyle(.secondary)
        }
    }

    private var composerContext: some View {
        let target = mode.targetID.flatMap { store.book.pages[$0]?.content }
        return HStack(spacing: 10) {
            if let target, mode.targetID != sourcePageID {
                pageReference(target.title)
                Spacer(minLength: 0)
                modeIndicators.labelStyle(.iconOnly).fixedSize()
            } else {
                ViewThatFits(in: .horizontal) {
                    modeIndicators.fixedSize()
                    modeIndicators.labelStyle(.iconOnly)
                }
                Spacer(minLength: 0)
            }
            if let target {
                Text(target.format.rawValue).foregroundStyle(.secondary).lineLimit(1)
            } else if mode == .automatic || mode == .create {
                NotebookFormatPicker(formats: formats, thread: thread).layoutPriority(1)
            }
        }.font(.caption).frame(minHeight: 32)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !draft.attachments.isEmpty {
                AssistantAttachmentsView(attachments: $draft.attachments, loadingPhoto: loadingPhoto, preview: preview)
            }
            if loadingPhoto { ProgressView("正在读取图片…").font(.footnote) }
            composerContext
            HStack(alignment: .bottom, spacing: 6) {
                let allowsPhotos = store.working == nil && !loadingPhoto && draft.attachments.count < NotebookPhotos.limit
                Menu {
                    Button("添加图片", systemImage: "photo", action: openPhotos).disabled(!allowsPhotos)
                    Button("引用笔记", systemImage: "doc.text.magnifyingglass") {
                        focused = false
                        picker = .reference(readOnly: mode.readOnly)
                    }
                    Button("共享记忆", systemImage: "brain") {
                        focused = false
                        sharedMemory = true
                    }
                    Divider()
                    Button("只聊不记", systemImage: mode.readOnly ? "checkmark" : "bubble.left") {
                        mode.readOnly.toggle()
                    }
                    .accessibilityValue(mode.readOnly ? "已开启" : "已关闭")
                    Button("允许搜索和读取网页", systemImage: webDisabled ? "globe" : "checkmark") {
                        webDisabled.toggle()
                    }
                    .accessibilityValue(webDisabled ? "已关闭" : "已开启")
                    if draft.attachments.isEmpty, let page = activePage, let revision = page.revision {
                        ForEach(NotebookMarkdown.questions(for: taskIndex.items[revision] ?? []), id: \.self) { question in
                            Button(question, systemImage: "checklist") {
                                _ = store.send(question, thread: thread, mode: .reading(page.id))
                            }
                        }
                    }
                } label: {
                    NotebookCircleIcon(symbol: "plus")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("添加图片、引用笔记、共享记忆或设置对话模式和网页访问")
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

    @ViewBuilder private func replyWithActions(_ message: NotebookMessage) -> some View {
        NotebookReply(message).equatable()
        if store.book.canAnswer(message, mode: mode) {
            HStack(spacing: 12) {
                Button("否") { answer(message, yes: false) }
                    .buttonStyle(HakoActionButtonStyle(primary: false))
                Button("是") { answer(message, yes: true) }
                    .buttonStyle(HakoActionButtonStyle())
            }
            .disabled(store.working != nil || store.loadFailed || loadingPhoto)
        }
    }

    private func answer(_ message: NotebookMessage, yes: Bool) {
        guard message.thread == thread, store.book.canAnswer(message, mode: mode) else { return }
        // Send only the chosen answer. Leave any unsent text and photos in the composer.
        if store.send(yes ? "是" : "否", thread: thread, mode: mode,
                      newNoteFormat: mode == .automatic || mode == .create ? formats[thread] : nil) {
            focused = false
        }
    }

    @ViewBuilder private func response(_ message: NotebookMessage) -> some View {
        if let image = message.drawing {
            NotebookDrawingCard(message: message, drawing: image, photos: store.photos, preview: preview,
                                linked: message.pageID.flatMap { store.book.pages[$0]?.content },
                                insert: { focused = false; inserting = message }, viewNote: { if let id = message.pageID { viewNote(id) } },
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
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    Button(message.mode.readOnly ? "未回复 · 重试" : "未整理 · 重试", systemImage: "arrow.clockwise") { store.retry(message.id) }
                    if message.awaitingOrganization {
                        Button("废弃", role: .destructive) { store.discardPending(message) }
                    }
                }
                if !webDisabled, message.webDisabled != true, let clip = message.failedWebpage,
                   NotebookWebClip.permits(clip.source) {
                    Button("打开网页提取", systemImage: "globe") {
                        focused = false
                        clipPreview = .init(id: message.id, url: clip.source)
                    }
                }
            }.disabled(store.working != nil)
        } else if let plan = message.organization {
            VStack(alignment: .leading, spacing: 10) {
                Label("确认整理笔记", systemImage: "folder").font(.headline)
                ForEach(plan.summary.indices, id: \.self) { index in
                    Text(verbatim: plan.summary[index]).font(.subheadline)
                }
                Divider()
                HStack {
                    Button("放弃", role: .destructive) { store.discardPending(message) }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                    Button("确认整理") {
                        store.save(sync: true) { try $0.confirmOrganization(plan, message: message.id) }
                    }.buttonStyle(HakoActionButtonStyle())
                }
            }.modifier(NotebookResultCard()).disabled(store.working != nil)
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
                        Button("放弃", role: .destructive) { store.discardPending(message) }
                            .disabled(store.working != nil)
                    }
                } else if let change = message.todoReceipt {
                    HStack {
                        Button("查看待办", systemImage: "checklist") { viewReview() }
                        Spacer()
                        if store.book.todos.items.contains(change.after) {
                            NotebookUndoButton(todo: change) {
                                store.save(sync: true) { try $0.undoTodo(message.id) }
                            }.foregroundStyle(.secondary)
                        }
                    }
                }
            }.modifier(NotebookResultCard())
        } else if message.drafts.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                Label("\(message.drafts.count) 篇笔记待确认", systemImage: "doc.on.doc")
                    .font(.subheadline.weight(.medium))
                if let notice = message.clipNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button("不保存") { store.save { try $0.discardSuggestion(message.id) } }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                    Button("预览并确认") { reviewing = message }.buttonStyle(HakoActionButtonStyle())
                }
            }.modifier(NotebookResultCard()).disabled(store.working != nil)
        } else if let changes = message.batchChanges {
            let pages = changes.keys.sorted { $0.uuidString < $1.uuidString }
            VStack(alignment: .leading, spacing: 10) {
                Label("已保存 \(pages.count) 篇笔记", systemImage: "checkmark.circle.fill").font(.subheadline)
                ForEach(pages.indices, id: \.self) { index in
                    if store.book.pages[pages[index]]?.content != nil {
                        Button("查看笔记 \(index + 1)", systemImage: "doc.text") { viewNote(pages[index]) }
                    }
                }
                if changes.allSatisfy({ store.book.pages[$0.key]?.revision == $0.value }) {
                    Divider()
                    Button("全部撤销", systemImage: "arrow.uturn.backward") {
                        store.save(sync: true) { try $0.undo(message.id) }
                    }.foregroundStyle(.secondary).disabled(store.working != nil)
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
                } else {
                    replyWithActions(message)
                }
                Divider()
                HStack {
                    Button(message.changeID == nil ? (page.content?.title ?? "查看笔记") : "查看笔记",
                           systemImage: "doc.text") { viewNote(page.id) }.lineLimit(1)
                    Spacer()
                    if let change = page.changes.last, change.id == message.changeID {
                        NotebookUndoButton(note: change) {
                            store.save(sync: true) { try $0.undo(message.id) }
                        }.foregroundStyle(.secondary)
                    }
                }
            }.modifier(NotebookResultCard())
        } else {
            replyWithActions(message)
        }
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
            if let folder = proposal.folder {
                Label(folder, systemImage: "folder").font(.subheadline).foregroundStyle(.secondary)
            }
            Button(action: review) {
                HStack {
                    Label(fresh ? "查看草稿" : "查看修改", systemImage: "doc.text")
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 6)
                    Text(proposal.text.format.rawValue).font(.caption).foregroundStyle(.secondary)
                    Image(systemName: fresh && proposal.text.html == nil ? "pencil" : "chevron.right")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("查看完整建议")
            Divider()
            if !valid {
                Text("笔记已有变化，请重新选择并生成建议。").foregroundStyle(.orange)
            }
            if let notice = message.clipNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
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

// Keep review summaries across tab switches, scoped to this workspace.
private final class NotebookSnippetCache {
    final class Entry {
        let key: String
        let text: AttributedString
        init(key: String, text: AttributedString) {
            self.key = key
            self.text = text
        }
    }

    let values = NSCache<NSString, Entry>()
    init() { values.countLimit = 128 }
}

private struct NotebookSnippet: View {
    let change: NotebookChange
    let cache: NotebookSnippetCache
    @State private var rendered: NotebookSnippetCache.Entry?

    var body: some View {
        let key = change.id.uuidString
        let entry = rendered?.key == key ? rendered : cache.values.object(forKey: key as NSString)
        Text(entry?.text ?? AttributedString("…"))
            .task(id: key) {
                if let entry {
                    if rendered !== entry { rendered = entry }
                    return
                }
                let text = await Self.render(change)
                guard !Task.isCancelled else { return }
                let result = NotebookSnippetCache.Entry(key: key, text: text)
                cache.values.setObject(result, forKey: key as NSString)
                rendered = result
            }
    }

    @concurrent private static func render(_ change: NotebookChange) async -> AttributedString {
        AttributedString(change.reviewSummary)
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

private struct NotebookCallDetail: View {
    let call: NotebookProgress.Call
    @State private var showsResult = false

    var body: some View {
        SettingsSheet(title: "工具调用详情") {
            VStack(alignment: .leading, spacing: 12) {
                Text(call.tool.label).font(.headline)
                Text(verbatim: call.tool.rawValue).font(.footnote.monospaced()).foregroundStyle(.secondary)
                Picker("查看内容", selection: $showsResult) {
                    Text("调用参数").tag(false)
                    Text("返回结果").tag(true)
                }
                .pickerStyle(.segmented)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if showsResult {
                            Text(verbatim: call.summary).font(.subheadline).foregroundStyle(.secondary)
                            if let output = call.output {
                                Text(verbatim: output.isEmpty ? "（空结果）" : output)
                            } else {
                                Text("这次调用仅保留了结果摘要。").font(.footnote).foregroundStyle(.secondary)
                            }
                        } else if let arguments = call.arguments {
                            Text(verbatim: arguments)
                        } else {
                            Text("这次调用没有保存参数。").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(showsResult)
            }
            .padding()
        }
    }
}

private struct NotebookToolHistory: View {
    let calls: [NotebookProgress.Call]
    @Binding var selection: NotebookProgress.Call?
    @State private var expanded = false

    var body: some View {
        if let last = calls.last {
            VStack(alignment: .leading, spacing: 6) {
                if calls.count == 1 {
                    detailButton(last)
                } else {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver")
                            Text("工具调用 \(calls.count) 次 · \(last.tool.label)")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    if expanded {
                        ForEach(Array(calls.enumerated()), id: \.element.id) { index, call in
                            detailButton(call, number: index + 1).padding(.leading, 20)
                        }
                    }
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func detailButton(_ call: NotebookProgress.Call, number: Int? = nil) -> some View {
        Button { selection = call } label: {
            HStack(spacing: 6) {
                if let number {
                    Text("\(number). \(call.tool.label)")
                } else {
                    Label("已调用工具 · \(call.tool.label)", systemImage: "wrench.and.screwdriver")
                }
                Image(systemName: "chevron.right").font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看调用参数和返回结果")
    }
}

private struct NotebookLiveReply: View {
    @ObservedObject var stream: NotebookLiveStream
    @Binding var selection: NotebookProgress.Call?
    let follow: () -> Void

    var body: some View {
        let content = stream.content
        let text = content.text
        VStack(alignment: .leading, spacing: 10) {
            NotebookToolHistory(calls: stream.tools, selection: $selection)
            if !stream.activity.isEmpty || (text.isEmpty && content.thinking.isEmpty) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: stream.activity.isEmpty ? "正在处理…" : stream.activity)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if !content.thinking.isEmpty {
                NotebookThinking(text: content.thinking, live: text.isEmpty)
            }
            if !text.isEmpty {
                NotebookReplyBody(source: text, streaming: true)
            }
        }
        .onChange(of: stream.activity) { follow() }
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
        .sheet(isPresented: $settings, onDismiss: reload) { LanguageModelSelectionSheet(scope: .notebook, allowsImages: true) }
    }

    private func reload() { profile = try? LanguageModelProfiles.load().profile(for: .notebook) }
}

private struct NotebookImageDestination: View {
    @ObservedObject var store: NotebookStore
    let message: NotebookMessage
    @Environment(\.dismiss) private var dismiss
    @State private var selected: NotebookPage?
    @State private var query = ""
    @State private var failure: String?

    init(store: NotebookStore, message: NotebookMessage, suggested: UUID?) {
        self.store = store
        self.message = message
        let page = suggested.flatMap { store.book.pages[$0] }
        _selected = State(initialValue: page?.content == nil ? nil : page)
    }

    private var valid: Bool {
        if store.working != nil || store.loadFailed { return false }
        guard let selected, let content = selected.content, selected.revision == store.book.pages[selected.id]?.revision
        else { return false }
        return !content.images.contains { $0.id == message.id }
    }

    var body: some View {
        SettingsSheet(title: "插入笔记", saveEnabled: valid,
                      onSave: insert, saveAccessibilityLabel: "确认插入图片") {
            Form {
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
                    if results.isEmpty { Text(store.book.visible.isEmpty ? "可以先在对话中让 AI 新建笔记。" : "没有找到相关笔记").foregroundStyle(.secondary).hakoFormRow() }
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
            }.scrollDismissesKeyboard(.interactively)
        }
        .alert("无法插入图片", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func insert() {
        guard valid, let selected, let revision = selected.revision, let content = selected.content else { return }
        if store.insertImage(message, into: selected.id, revision: revision, newTitle: content.title, format: content.format) {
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
                .sheet(isPresented: $settings, onDismiss: reloadProfile) { LanguageModelSelectionSheet(scope: .notebook, allowsImages: true) }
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

    private func reloadProfile() { profile = try? LanguageModelProfiles.load().profile(for: .notebook) }
}

private struct NotebookUserMessage: View {
    let message: NotebookMessage
    let photos: NotebookPhotos
    let preview: ([Data], Int) -> Void
    @State private var images: [Data] = []
    @State private var failed = false

    var body: some View {
        let text = failed ? message.summary + "（图片不可用）" : images.isEmpty ? message.summary : message.input
        Group {
            if message.photoCount == nil {
                NotebookWebLinks.text(text).lineSpacing(3).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(HakoStyle.link.opacity(0.11), in: UnevenRoundedRectangle(
                        topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18))
                    .padding(.leading, 32).frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                AssistantUserMessage(text: text, images: images, formattedText: NotebookWebLinks.text(text), preview: preview)
            }
        }
            .tint(HakoStyle.link)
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
    @Environment(\.openURL) private var openURL

    var body: some View {
        if AssistantHTML.containsHTML(source.notebookTrimmed) {
            if streaming {
                NotebookWebLinks.text(AssistantHTML.streamingText(source))
                    .font(.subheadline).lineSpacing(3)
            } else if let html = AssistantHTML(source) {
                AssistantReplyView(html: html, onWebLink: { url in
                    if NotebookWebLinks.permits(url) { openURL(url) }
                })
            }
        } else {
            NotebookMarkdownView(blocks: NotebookMarkdown.replyBlocks(source), conversation: true)
                .tint(HakoStyle.link)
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
                            NotebookWebLinks.text(String(line.dropFirst(2)))
                        }
                    } else if line.hasPrefix("**"), line.hasSuffix("**") {
                        Text(verbatim: String(line.dropFirst(2).dropLast(2))).font(.subheadline.weight(.semibold))
                            .padding(.top, index == 0 ? 0 : 5)
                    } else {
                        NotebookWebLinks.text(line)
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
    let taskIndex: NotebookTaskIndex
    let snippets: NotebookSnippetCache
    let today: Date
    let showNotes: () -> Void
    let open: (UUID) -> Void
    @State private var addingTask = false
    @State private var showCompleted = false

    var body: some View {
        let review = NotebookReview(book: store.book, today: today, index: taskIndex)
        let completed = review.simple.count + review.checklists.reduce(0) { $0 + $1.items.count } - review.remaining
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                reviewHeader(review)
                HStack {
                    Text("待办清单").font(.headline)
                    Spacer(minLength: 8)
                    Button { addingTask = true } label: {
                        Label("添加", systemImage: "plus")
                            .font(.caption).foregroundStyle(HakoStyle.muted)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("新增待办")
                }.padding(.top, 28)
                if review.remaining == 0 {
                    emptyRow(completed > 0 ? "全部完成" : "暂无待办").padding(.top, 10)
                } else {
                    ForEach(review.rows(completed: false, today: today)) { row in
                        taskRow(row)
                    }
                    Text("\(review.remaining) 项未完成").font(.caption2).foregroundStyle(HakoStyle.muted)
                        .padding(.top, 10)
                }
                if completed > 0 {
                    Button { showCompleted.toggle() } label: {
                        HStack {
                            Text("已完成（\(completed)）")
                            Spacer()
                            Image(systemName: showCompleted ? "chevron.down" : "chevron.right").font(.caption)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(HakoStyle.muted)
                    .accessibilityValue(showCompleted ? "已展开" : "已收起")
                    .padding(.top, 16)
                    if showCompleted {
                        ForEach(review.rows(completed: true, today: today)) { row in
                            taskRow(row)
                        }
                    }
                }
                HStack {
                    Text("最近更新").font(.headline)
                    Spacer(minLength: 8)
                    Button(action: showNotes) {
                        HStack(spacing: 3) {
                            Text("全部笔记")
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                        .font(.caption).foregroundStyle(HakoStyle.muted)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.padding(.top, 28)
                if review.updates.isEmpty {
                    emptyRow("暂无更新").padding(.top, 10)
                }
                ForEach(review.updates) { update in
                    updateCard(update).padding(.top, 10)
                }
            }
            .padding(.horizontal, 22).padding(.top, 24).padding(.bottom, 28)
            .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .top)
        }
        .foregroundStyle(HakoStyle.text)
        .sheet(isPresented: $addingTask) { NotebookTaskEditor(store: store) }
    }

    private func reviewHeader(_ review: NotebookReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(today.formatted(.dateTime.month().day()) + " · " + today.formatted(.dateTime.weekday(.wide)))
                .font(.caption).foregroundStyle(HakoStyle.muted)
            Text("今日回顾").font(.title.weight(.semibold)).tracking(-0.6)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text("更新了 \(review.modifiedToday) 篇笔记")
                    Circle().fill(HakoStyle.muted).frame(width: 3, height: 3).accessibilityHidden(true)
                    Text("\(review.remaining) 项待办")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("更新了 \(review.modifiedToday) 篇笔记")
                    Text("\(review.remaining) 项待办")
                }
            }.font(.footnote).foregroundStyle(HakoStyle.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func updateCard(_ update: NotebookReview.Update) -> some View {
        Button { open(update.pageID) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: update.change.after?.title ?? "").font(.subheadline.weight(.semibold))
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                NotebookSnippet(change: update.change, cache: snippets)
                    .font(.footnote).foregroundStyle(HakoStyle.muted).lineSpacing(2).lineLimit(2, reservesSpace: true)
                if update.change.source == .assistant {
                    Label("AI 整理", systemImage: "sparkle").font(.caption2)
                        .foregroundStyle(HakoStyle.adaptive(0x6553b5, 0xc0b1fa))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(HakoStyle.adaptive(0xeeeaf9, 0x302a40), in: RoundedRectangle(cornerRadius: 5))
                } else {
                    Text(update.change.source == .undo ? "已撤销" : update.change.source.rawValue)
                        .font(.caption2).foregroundStyle(HakoStyle.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityHint("查看笔记详情")
    }

    private func taskDay(_ day: String) -> String {
        guard let date = NotebookDay.date(day) else { return day }
        let calendar = Calendar.current
        let label = NotebookDay.display(date, today: today)
        if calendar.isDate(date, inSameDayAs: today) { return label + " · 今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), calendar.isDate(date, inSameDayAs: yesterday) {
            return label + " · 昨天"
        }
        return label
    }

    private func emptyRow(_ title: String) -> some View {
        Text(title).font(.subheadline).foregroundStyle(HakoStyle.muted)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).padding(16)
            .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func taskRow(_ row: NotebookReview.TaskRow) -> some View {
        let top: CGFloat = row.first ? 16 : 0
        let bottom: CGFloat = row.last ? 16 : 0
        return VStack(alignment: .leading, spacing: 0) {
            if !row.first { Rectangle().fill(HakoStyle.line).frame(height: 0.5) }
            switch row.item {
            case .simple(let todo):
                if row.first {
                    Text(taskDay(todo.day)).font(.caption2).foregroundStyle(HakoStyle.muted)
                        .padding(.top, 13).padding(.bottom, 7)
                }
                taskRow(.simple(todo))
            case .note(let page, let task):
                if row.first {
                    Button { open(page.id) } label: {
                        HStack(spacing: 8) {
                            Text(page.content?.title ?? "").font(.caption.weight(.medium))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                        .foregroundStyle(HakoStyle.muted).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint("查看待办所在笔记")
                }
                taskRow(.note(page, task))
            }
        }
        .padding(.horizontal, 16)
        .background(HakoStyle.card, in: UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                                              bottomTrailingRadius: bottom, topTrailingRadius: top))
        .padding(.top, row.first ? 10 : 0)
    }

    private func taskRow(_ target: NotebookTaskTarget) -> some View {
        NotebookTaskRow(store: store, target: target).font(.subheadline)
            .padding(.leading, -10).padding(.vertical, 6)
    }
}
