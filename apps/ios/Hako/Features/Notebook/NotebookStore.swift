import SwiftUI
import CryptoKit

struct NotebookScope: Equatable {
    let server: String
    let account: String
    let id: UUID
    let repository: GitHubRepositoryOption?
    let directory: String

    var file: URL {
        let parts = [server, account, id.uuidString, repository?.fullName.lowercased() ?? "", repository?.branch ?? "",
                     repository == nil ? "" : directory]
        let name = SHA256.hash(data: Data(parts.joined(separator: "\0").utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Notebook").appending(path: name + ".json")
    }

    @MainActor var current: Bool {
        let auth = AuthenticatedServerService.shared
        guard let item = try? NotebookLibrary.load().active, let catalog = try? GitHubCatalog.load() else { return false }
        return server == auth.serverURL && account == auth.username && id == item.id &&
            repository == catalog.profile(for: .notebook, slot: id)?.option && directory == item.directory
    }
}

// Only the live reply subscribes to token updates. The workspace observes completed turns.
@MainActor final class NotebookLiveStream: ObservableObject {
    @Published var content = LanguageModelStreamContent()
    @Published var activity = ""
    @Published var tools: [NotebookProgress.Call] = []

    func reset() {
        content = .init()
        activity = ""
        tools = []
    }
}

@MainActor final class NotebookStore: ObservableObject {
    static let webDisabledKey = "notebook.webDisabled"
    private static let sessions = NotebookSessions<NotebookScope, NotebookStore>()

    static func open(_ scope: NotebookScope) -> NotebookStore {
        sessions.open(scope) { NotebookStore(scope: scope) }
    }

    func resumeThread(draft: UUID?) -> UUID? {
        Self.sessions.thread(in: scope, messages: book.messages, working: working, draft: draft)
    }

    @Published private(set) var book = NotebookBook() {
        didSet { markdownRevisions = Self.markdownRevisions(in: book) }
    }
    private(set) var markdownRevisions = Set<UUID>()

    private static func markdownRevisions(in book: NotebookBook) -> Set<UUID> {
        Set(book.pages.values.compactMap { $0.content?.format == .markdown ? $0.revision : nil })
    }
    @Published private(set) var working: UUID?
    let stream = NotebookLiveStream()
    @Published private(set) var syncing = false
    enum SyncResult: Equatable {
        case completed
        case notice(String)
        case failed(String)
    }
    @Published private(set) var syncResult: SyncResult?
    var syncMessage: String? {
        switch syncResult {
        case .completed: return pendingFiles > 0 ? "仍有内容待同步" : "已同步到私有仓库"
        case .notice(let message), .failed(let message): return message
        case nil: return nil
        }
    }
    @Published var error: String?
    private(set) var loadFailed = false
    let scope: NotebookScope
    @Published private(set) var allowedScripts: Set<URL>

    func setScripts(_ urls: Set<URL>, allowed: Bool) {
        guard scope.current, urls.allSatisfy({ NotebookScripts.address($0.absoluteString) == $0 }) else { return }
        let updated = allowed ? allowedScripts.union(urls) : allowedScripts.subtracting(urls)
        NotebookScripts.save(updated, scope: scope.file.lastPathComponent)
        allowedScripts = updated
    }
    var memoryFile: NotebookMemoryFile { NotebookMemoryFile(notebook: scope.file) }
    @Published private(set) var memory = ""
    var pendingFiles: Int { book.pendingFiles + (book.syncedMemory == memory ? 0 : 1) }
    var photos: NotebookPhotos { NotebookPhotos(notebook: scope.file) }
    private var generation: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var syncAgain = false
    private var stored: Data?
    var autoSync: Bool { (try? NotebookLibrary.load().active?.automatic) == true }
    private var confirmTodos: Bool { (try? NotebookLibrary.load().active?.confirm) != false }

    private init(scope: NotebookScope) {
        self.scope = scope
        allowedScripts = NotebookScripts.load(scope: scope.file.lastPathComponent)
        do {
            if FileManager.default.fileExists(atPath: scope.file.path) {
                let data = try Data(contentsOf: scope.file)
                book = try JSONDecoder().decode(NotebookBook.self, from: data)
                markdownRevisions = Self.markdownRevisions(in: book)
                stored = data
            }
        } catch {
            loadFailed = true
            self.error = "无法读取本机笔记。已停止写入，请重新打开笔记本。"
        }
        if !loadFailed {
            do { memory = try memoryFile.load() }
            catch { self.error = "无法读取 MEMORY.md，请检查本机文件。" }
        }
        if scope.repository?.isPrivate == false { syncResult = .notice("同步已暂停，请重新选择私有仓库。") }
    }

    @discardableResult
    func save(sync: Bool = false, _ edit: (inout NotebookBook) throws -> Void) -> Bool {
        do {
            try persist(edit)
            if sync { scheduleSync() }
            return true
        } catch {
            self.error = (error as? HakoError)?.message ?? "本机保存失败，请检查可用空间后重试。"
            return false
        }
    }

    private func persist(_ edit: (inout NotebookBook) throws -> Void) throws {
        guard !loadFailed, scope.current else { throw NotebookBook.stale }
        var next = book
        try edit(&next)
        if scope.repository != nil, next.folders != book.folders {
            let library = try NotebookLibrary.load()
            guard let item = library.active, item.id == scope.id else { throw NotebookBook.stale }
            let excluded = library.excludedFolders(for: item, catalog: try GitHubCatalog.load())
            for path in next.folders.subtracting(book.folders) {
                guard !excluded.contains(where: { NotebookFolder.contains(path, in: $0) }) else {
                    throw HakoError(message: "目标目录已绑定其他笔记本，无法在这里创建或移动笔记。")
                }
            }
        }
        let file = scope.file
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let disk = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        guard disk == stored else { throw NotebookBook.stale }
        let data = try JSONEncoder().encode(next)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        stored = data
        // Only temporary clip assets have this ownership marker. Confirmation
        // transfers them to the note, including its undo history.
        let previous = Set(book.messages.flatMap { $0.draftPictures ?? [] })
        if !previous.isEmpty {
            var dropped = previous.subtracting(next.messages.flatMap { $0.draftPictures ?? [] })
            for page in next.pages.values where !dropped.isEmpty {
                guard let change = page.changes.last, change.id != book.pages[page.id]?.revision else { continue }
                if let text = change.after { dropped.subtract(text.images.map(\.path)) }
            }
            for path in dropped {
                if let image = NotebookImage(path: path) { photos.removeDraftAsset(image) }
            }
        }
        book = next
    }

    func saveMemory(_ text: String, replacing previous: String) throws {
        guard working == nil else { throw NotebookBook.stale }
        try writeMemory(text, replacing: previous)
    }

    private func writeMemory(_ text: String, replacing previous: String) throws {
        guard !loadFailed, scope.current else { throw NotebookBook.stale }
        let text = NotebookMemoryFile.normalized(text)
        if text == previous { return }
        try memoryFile.save(text, replacing: previous)
        memory = text
        scheduleSync()
    }

    func send(_ input: String, thread: UUID, mode: NotebookMode, newNoteFormat: NotebookContentFormat? = nil, images: [Data] = []) -> Bool {
        guard working == nil, !input.notebookTrimmed.isEmpty || !images.isEmpty else { return false }
        let message = NotebookMessage(thread: thread, input: input.notebookTrimmed, mode: mode,
                                      newNoteFormat: newNoteFormat, photoCount: images.isEmpty ? nil : images.count,
                                      webDisabled: UserDefaults.standard.bool(forKey: Self.webDisabledKey) ? true : nil)
        if !images.isEmpty {
            do { try photos.write(images, for: message) }
            catch { self.error = "图片保存失败，请检查可用空间后重试。"; return false }
        }
        guard save({ $0.messages.append(message) }) else {
            try? photos.remove(message)
            return false
        }
        retry(message.id, images: images)
        return true
    }

    func discardPending(_ item: NotebookMessage) {
        guard working == nil else { return }
        save { try $0.discardPending(item) }
    }

    func deleteConversation(_ thread: UUID) {
        guard working == nil else { return }
        let messages = book.messages.filter { $0.thread == thread && ($0.photoCount != nil || $0.drawing != nil) }
        guard save({ state in
            state.messages.removeAll { $0.thread == thread }
            state.memories?[thread] = nil
        }) else { return }
        for message in messages {
            do { try photos.remove(message) }
            catch { self.error = "对话已删除，部分本机图片未能清理。" }
        }
    }

    func stop() { generation?.cancel() }

    private func scheduleSync() {
        if autoSync { synchronize() }
        else if scope.repository?.isPrivate == true { syncResult = nil }
    }

    func generateImage(_ message: NotebookMessage, prompt: String, profile: LanguageModelProfile, insert: Bool) -> Bool {
        guard working == nil, scope.current, let model = profile.configuration.generationModel,
              (try? LanguageModelProfiles.load().profile(for: .notebook)) == profile else {
            error = "当前模型或笔记本已变更，请重新确认。"
            return false
        }
        let id = message.id
        guard save({ try $0.startDrawing(message, prompt: prompt, model: model, insert: insert) }) else { return false }
        Self.sessions.remember(message.thread, in: scope)
        working = id
        stream.content = .init(text: insert ? "正在生成图片，完成后将自动插入笔记…" : "正在生成图片…")
        generation = Task { [self] in
            defer { working = nil; stream.reset(); generation = nil }
            do {
                try Task.checkCancellation()
                let image = try await LanguageModelMedia(configuration: profile.configuration).generate(prompt: prompt)
                try Task.checkCancellation()
                try photos.writeGenerated(image, id: id)
                var inserted = false
                let saved = save { inserted = try $0.completeDrawing(id, data: image, photos: photos) }
                if saved && inserted { scheduleSync() }
            } catch {
                if !Task.isCancelled { self.error = "图片生成未完成。\(error.localizedDescription)" }
            }
        }
        return true
    }

    func retry(_ id: UUID, choice: NotebookMode? = nil, images: [Data]? = nil, captured: NotebookWebClip.Capture? = nil) {
        guard working == nil, let original = book.messages.first(where: { $0.id == id }),
              choice == nil ? (original.pending || (captured != nil && original.failedWebpage != nil)) : original.canRetarget else { return }
        Self.sessions.remember(original.thread, in: scope)
        working = id
        stream.activity = "正在准备对话…"
        // Retain the store from scheduling through the final write, even if the view is popped immediately.
        generation = Task { [self] in
            defer { working = nil; stream.reset(); generation = nil }
            do {
                try Task.checkCancellation()
                guard scope.current else { throw NotebookBook.stale }
                // Keep the previous suggestion intact if the user stops or a new request fails.
                var message = try choice.map { try original.retargeted(to: $0) } ?? original
                if captured != nil {
                    message.reply = nil
                    message.asksConfirmation = nil
                    message.pageID = nil
                }
                if UserDefaults.standard.bool(forKey: Self.webDisabledKey) { message.webDisabled = true }
                // Join the opening sync before the first prompt sees an empty local file.
                if !book.messages.contains(where: { $0.thread == message.thread && $0.id != id }) {
                    if syncTask != nil { stream.activity = "正在同步笔记…" }
                    await syncTask?.value
                    stream.activity = "正在准备对话…"
                    try Task.checkCancellation()
                    guard scope.current else { throw NotebookBook.stale }
                }
                memory = try memoryFile.load()
                var request = try await NotebookRequest.prepare(book: book, message: message, sharedMemory: memory)
                try Task.checkCancellation()
                guard scope.current else { throw NotebookBook.stale }
                var receipts = [NotebookToolReceipt]()
                @MainActor func finish(sources: [WebSearchSource] = [], sync: Bool = false,
                                       _ edit: (inout NotebookBook, Int) throws -> Void) {
                    let thinking = stream.content.thinking.notebookTrimmed
                    save(sync: sync) { state in
                        guard let i = state.messages.firstIndex(where: { $0.id == id }) else { throw NotebookBook.stale }
                        if captured != nil { state.messages[i] = message }
                        if choice != nil {
                            state.messages[i] = message
                            // A correction on one card must not pin the whole thread to that note.
                            state.messages[i].mode = .automatic
                        }
                        state.messages[i].failedWebpage = nil
                        state.messages[i].thinking = thinking.isEmpty ? nil : thinking
                        state.messages[i].searchSources = sources.isEmpty ? nil : sources
                        state.messages[i].toolReceipts = receipts.isEmpty ? nil : receipts
                        try edit(&state, i)
                    }
                }
                @MainActor func stageDrafts(_ drafts: [NotebookProposal], feedback: String?,
                                            clips: [NotebookWebClip.Result], sources: [WebSearchSource]) {
                    let assets = clips.flatMap { $0.assets.values }
                    let photos = photos
                    finish(sources: sources) { state, i in
                        try state.stage(drafts, message: id, feedback: feedback)
                        let notices = clips.compactMap(\.notice)
                        state.messages[i].clipNotice = notices.isEmpty ? nil : notices.joined(separator: "\n")
                        if !assets.isEmpty {
                            let inherited = state.messages[i].draftPictures ?? []
                            state.messages[i].draftPictures = inherited + assets.map { $0.0.path }
                        }
                        for (image, data) in assets { try photos.saveAsset(image, data: data) }
                    }
                    if book.messages.first(where: { $0.id == id })?.drafts != drafts {
                        for (image, _) in assets { photos.removeDraftAsset(image) }
                    }
                }
                // Manual capture is an explicit user action. A selection stays on device.
                if let captured {
                    guard let clip = original.failedWebpage, request.webLinks.contains(clip.source),
                          !clip.save || !request.readOnly else { throw NotebookWebClip.invalidLink }
                    if let selected = clip.destination { try request.resumeClip(selected) }
                    if case .selection = captured {
                        stream.activity = "正在提取网页内容…"
                        let session = NotebookWebClip.Session { [weak self] status in self?.stream.content = .init(text: status) }
                        defer { session.close() }
                        guard case .article(let result) = try await session.observe(clip, script: nil, captured: captured)
                        else { throw NotebookWebClip.empty }
                        try Task.checkCancellation()
                        guard scope.current else { throw NotebookBook.stale }
                        receipts = [.init(name: "read_webpage", result: "已手动提取")]
                        if clip.save {
                            let draft = try result.article.proposal(for: request, source: clip.source,
                                images: result.assets.mapValues { $0.0 }, destination: result.destination)
                            stageDrafts([draft], feedback: nil, clips: [result], sources: [result.source])
                        } else {
                            finish(sources: [result.source]) { state, i in state.messages[i].reply = result.article.plain }
                        }
                        return
                    }
                }
                if captured == nil, !request.readOnly, scope.repository?.isPrivate == true {
                    stream.activity = "正在读取笔记写入规范…"
                    let sync = NotebookSync(repository: AppServices.gitHub(for: .notebook, slot: scope.id),
                                            directory: scope.directory, isCurrent: { [scope] in scope.current })
                    try await request.loadWritingGuide(from: sync)
                    try Task.checkCancellation()
                    guard scope.current else { throw NotebookBook.stale }
                    stream.activity = "正在准备对话…"
                }
                let attachments: [Data]
                do { attachments = try images ?? photos.read(request.message) }
                catch { throw HakoError(message: "无法读取本机图片，请重新选图发送。") }
                let receive: @MainActor @Sendable (LanguageModelStreamContent) -> Void = { [weak self] in
                    self?.stream.content = $0
                }
                let result = try await NotebookAgent.respond(to: request, images: attachments, captured: captured, current: { page in
                    guard self.scope.current else { return false }
                    guard let page else { return true }
                    return self.book.pages[page.id]?.revision == page.revision
                }, checkpoint: { memory in
                    guard self.save({ state in
                        if state.memories == nil { state.memories = [:] }
                        state.memories?[memory.thread] = memory
                    }) else { throw NotebookBook.stale }
                }, activity: { [weak self] status in
                    if self?.stream.activity != status { self?.stream.activity = status }
                }, toolHistory: { stream.tools = $0 }, stream: receive)
                try Task.checkCancellation()
                let sources = result.sources
                receipts = result.turn.receipts
                let target = result.turn.request.target
                guard scope.current, target.map({ book.pages[$0.id]?.revision == $0.revision }) ?? true else {
                    throw NotebookBook.stale
                }
                switch result.outcome {
                case .memory(let updated, let receipt):
                    guard working == id, !request.readOnly, choice == nil, captured == nil,
                          book.messages.first(where: { $0.id == id })?.pending == true else { throw NotebookBook.stale }
                    let previous = request.sharedMemory
                    guard try memoryFile.load() == previous else { throw NotebookMemoryFile.conflict }
                    try writeMemory(updated, replacing: previous)
                    receipts.append(receipt)
                    finish { state, i in
                        state.messages[i].reply = receipt.result
                    }
                case .answer(let text, let confirmation):
                    finish(sources: sources) { state, i in
                        state.messages[i].reply = text
                        state.messages[i].failedWebpage = result.turn.failedPage
                        state.messages[i].asksConfirmation = confirmation
                        state.messages[i].pageID = target?.id
                    }
                case .choose(let ids):
                    finish(sources: sources) { state, i in state.messages[i].choices = ids }
                case .drawing(let drawing):
                    finish(sources: sources) { state, i in state.messages[i].drawing = drawing }
                case .organize(let plan):
                    guard !request.readOnly, !result.turn.usedNetwork, captured == nil, message.mode == .automatic else { throw NotebookBook.stale }
                    finish { state, i in
                        guard state.messages[i].pending else { throw NotebookBook.stale }
                        state.messages[i].organization = plan
                    }
                case .todo(let change):
                    let confirm = result.turn.usedNetwork || confirmTodos || target != nil ||
                        (change.before != nil && result.turn.request.simpleTasks.count > 1)
                    finish(sources: sources, sync: !confirm) { state, _ in
                        try state.applyTodo(change, message: id, confirm: confirm)
                    }
                case .write(let drafts, let feedback):
                    stageDrafts(drafts, feedback: feedback, clips: result.turn.clips, sources: sources)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    func insertImage(_ message: NotebookMessage, into id: UUID, revision: UUID?, newTitle: String,
                     format: NotebookContentFormat) -> Bool {
        guard scope.current, !loadFailed, working == nil else { error = "当前笔记本不可用，请稍后再试。"; return false }
        let photos = photos
        return save(sync: true) { state in
            let data = try photos.readGenerated(message.id)
            let image = try NotebookImage(id: message.id, data: data)
            if message.drawing?.status == .submitted { try state.finishDrawing(message.id) }
            try state.insertImage(image, into: id, revision: revision, newTitle: newTitle, format: format)
            try photos.saveAsset(image, data: data)
        }
    }

    func synchronize() {
        guard !loadFailed, scope.current, scope.repository?.isPrivate == true else { return }
        if syncing { syncAgain = true; return }
        syncing = true
        syncResult = nil
        syncTask = Task { [self] in
            defer { syncing = false; syncTask = nil }
            do {
                repeat {
                    try await NotebookSync.withRetries(isCurrent: { scope.current }) {
                        try await syncOnce()
                    }
                } while syncAgain
                if syncResult == nil { syncResult = .completed }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled && scope.current {
                    syncResult = .failed("连续 5 次同步失败 · " + error.localizedDescription)
                }
            }
        }
    }

    private func syncOnce() async throws {
        syncAgain = false
        let initial = book
        let initialMemory = try memoryFile.load()
        let library = try NotebookLibrary.load()
        guard let item = library.active, item.id == scope.id else { throw NotebookBook.stale }
        let excluded = library.excludedFolders(for: item, catalog: try GitHubCatalog.load())
        let sync = NotebookSync(repository: AppServices.gitHub(for: .notebook, slot: scope.id), directory: scope.directory,
                                excludedFolders: excluded, photos: photos, memory: initialMemory, isCurrent: { [scope] in
            guard scope.current, let current = try? NotebookLibrary.load(), let catalog = try? GitHubCatalog.load() else { return false }
            return current.excludedFolders(for: item, catalog: catalog) == excluded
        })
        let (result, conflicts) = try await sync.run(initial)
        try Task.checkCancellation()
        guard scope.current else { throw CancellationError() }
        if let incoming = result.syncedMemory {
            let current = try memoryFile.load()
            let merged = try NotebookMemoryFile.merge(local: current, remote: incoming, baseline: initialMemory)
            if current != merged { try memoryFile.save(merged, replacing: current) }
            memory = merged
            if merged != incoming { syncAgain = true }
        }
        // Keep messages, pins and edits made while awaiting GitHub.
        try persist { state in
            state.syncedMemory = result.syncedMemory
            state.syncedMarkers = result.syncedMarkers
            if state.folderMarkers == initial.folderMarkers {
                state.folderMarkers = result.folderMarkers
            } else {
                let before = initial.folderMarkers ?? []
                let now = state.folderMarkers ?? []
                state.folderMarkers = (result.folderMarkers ?? []).subtracting(before.subtracting(now)).union(now.subtracting(before))
                self.syncAgain = true
            }
            try state.todos.finishSync(from: initial.todos, result: result.todos)
            for (id, var page) in result.pages {
                let moved = state.pages[id]?.pendingFolder != initial.pages[id]?.pendingFolder
                if moved {
                    page.pendingFolder = state.pages[id]?.pendingFolder
                    self.syncAgain = true
                }
                if state.pages[id]?.revision != initial.pages[id]?.revision {
                    if page.revision != initial.pages[id]?.revision {
                        // Pull again against the original baseline to resolve simultaneous edits.
                        self.syncAgain = true
                        continue
                    }
                    state.pages[id]?.pendingFolder = page.pendingFolder
                    state.pages[id]?.remoteText = page.remoteText
                    state.pages[id]?.remoteFilename = page.remoteFilename
                    state.pages[id]?.filenameTitle = page.filenameTitle
                } else {
                    page.pinned = state.pages[id]?.pinned ?? false
                    state.pages[id] = page
                }
            }
            state.head = self.syncAgain ? nil : result.head
        }
        if conflicts > 0 { syncResult = .notice("已保留本机副本，请在笔记列表核对。编辑后会恢复同步。") }
    }
}
