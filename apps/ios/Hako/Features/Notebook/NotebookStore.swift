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
}

@MainActor final class NotebookStore: ObservableObject {
    private static let sessions = NotebookSessions<NotebookScope, NotebookStore>()

    static func open(_ scope: NotebookScope) -> NotebookStore {
        sessions.open(scope) { NotebookStore(scope: scope) }
    }

    func resumeThread(draft: UUID?) -> UUID? {
        Self.sessions.thread(in: scope, messages: book.messages, working: working, draft: draft)
    }

    @Published private(set) var book = NotebookBook()
    @Published private(set) var working: UUID?
    let stream = NotebookLiveStream()
    @Published private(set) var syncing = false
    enum SyncResult {
        case completed
        case notice(String)
    }
    @Published private(set) var syncResult: SyncResult?
    var syncMessage: String? {
        switch syncResult {
        case .completed: return book.pendingFiles > 0 ? "仍有内容待同步" : "已同步到私有仓库"
        case .notice(let message): return message
        case nil: return nil
        }
    }
    @Published var error: String?
    private(set) var loadFailed = false
    let scope: NotebookScope
    var photos: NotebookPhotos { NotebookPhotos(notebook: scope.file) }
    private var generation: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var syncAgain = false
    private var stored: Data?
    var autoSync: Bool { (try? NotebookLibrary.load().active?.automatic) == true }
    private var confirmTodos: Bool { (try? NotebookLibrary.load().active?.confirm) != false }

    private init(scope: NotebookScope) {
        self.scope = scope
        do {
            if FileManager.default.fileExists(atPath: scope.file.path) {
                let data = try Data(contentsOf: scope.file)
                book = try JSONDecoder().decode(NotebookBook.self, from: data)
                stored = data
            }
        } catch {
            loadFailed = true
            self.error = "无法读取本机笔记。已停止写入，请重新打开笔记本。"
        }
        if scope.repository?.isPrivate == false { syncResult = .notice("同步已暂停，请重新选择私有仓库。") }
    }

    @discardableResult
    func save(sync: Bool = false, _ edit: (inout NotebookBook) throws -> Void) -> Bool {
        do {
            guard !loadFailed, scope.current else { throw NotebookBook.stale }
            var next = book
            try edit(&next)
            let file = scope.file
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let disk = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
            guard disk == stored else { throw NotebookBook.stale }
            let data = try JSONEncoder().encode(next)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            stored = data
            book = next
            if sync { scheduleSync() }
            return true
        } catch {
            self.error = (error as? HakoError)?.message ?? "本机保存失败，请检查可用空间后重试。"
            return false
        }
    }

    func send(_ input: String, thread: UUID, mode: NotebookMode, newNoteFormat: NotebookContentFormat? = nil, images: [Data] = []) -> Bool {
        guard working == nil, !input.notebookTrimmed.isEmpty || !images.isEmpty else { return false }
        let message = NotebookMessage(thread: thread, input: input.notebookTrimmed, mode: mode,
                                      newNoteFormat: newNoteFormat, photoCount: images.isEmpty ? nil : images.count)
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

    func deleteConversation(_ thread: UUID) {
        guard working == nil else { return }
        let messages = book.messages.filter { $0.thread == thread && ($0.photoCount != nil || $0.drawing != nil) }
        guard save({ $0.messages.removeAll { $0.thread == thread } }) else { return }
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
              (try? LanguageModelProfiles.load().active) == profile else {
            error = "当前模型或笔记本已变更，请重新确认。"
            return false
        }
        let id = message.id
        guard save({ try $0.startDrawing(message, prompt: prompt, model: model, insert: insert) }) else { return false }
        Self.sessions.remember(message.thread, in: scope)
        working = id
        stream.content = .init(text: insert ? "正在生成图片，完成后将自动插入笔记…" : "正在生成图片…")
        generation = Task { [self] in
            defer { working = nil; stream.content = .init(); generation = nil }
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

    func retry(_ id: UUID, choice: NotebookMode? = nil, images: [Data]? = nil) {
        guard working == nil, let original = book.messages.first(where: { $0.id == id }),
              choice == nil ? original.pending : original.canRetarget else { return }
        Self.sessions.remember(original.thread, in: scope)
        working = id
        // Retain the store from scheduling through the final write, even if the view is popped immediately.
        generation = Task { [self] in
            defer { working = nil; stream.content = .init(); generation = nil }
            do {
                try Task.checkCancellation()
                guard scope.current else { throw NotebookBook.stale }
                // Keep the previous suggestion intact if the user stops or a new request fails.
                let message = try choice.map { try original.retargeted(to: $0) } ?? original
                var request = try await NotebookRequest.prepare(book: book, message: message)
                try Task.checkCancellation()
                guard scope.current else { throw NotebookBook.stale }
                @MainActor func finish(sources: [WebSearchSource] = [], sync: Bool = false,
                                       _ edit: (inout NotebookBook, Int) throws -> Void) {
                    let thinking = stream.content.thinking.notebookTrimmed
                    save(sync: sync) { state in
                        guard let i = state.messages.firstIndex(where: { $0.id == id }) else { throw NotebookBook.stale }
                        if choice != nil {
                            state.messages[i] = message
                            // A correction on one card must not pin the whole thread to that note.
                            state.messages[i].mode = .automatic
                        }
                        state.messages[i].thinking = thinking.isEmpty ? nil : thinking
                        state.messages[i].searchSources = sources.isEmpty ? nil : sources
                        try edit(&state, i)
                    }
                }
                if let answer = request.localAnswer {
                    finish { state, i in
                        state.messages[i].reply = answer
                        state.messages[i].answeredLocally = true
                    }
                    return
                }
                try Task.checkCancellation()
                if request.message.photoCount == nil, request.readOnly, let page = request.target, page.content?.html == nil, let body = page.content?.body,
                   let answer = NotebookMarkdown(body).answer(request.message.input) {
                    finish { state, i in
                        state.messages[i].reply = answer
                        state.messages[i].answeredLocally = true
                        state.messages[i].pageID = page.id
                    }
                    return
                }
                let attachments: [Data]
                do { attachments = try images ?? photos.read(request.message) }
                catch { throw HakoError(message: "无法读取本机图片，请重新选图发送。") }
                let receive: @MainActor @Sendable (LanguageModelStreamContent) -> Void = { [weak self] in
                    self?.stream.content = $0
                }
                var (response, sources) = try await NotebookAgent.respond(to: request, images: attachments, stream: receive)
                try Task.checkCancellation()
                if response.calls.count == 1, let match = response.calls.first, match.name == "match_notes" {
                    try request.resolveMatch(match.arguments ?? [:])
                    guard let target = request.target else {
                        finish(sources: sources) { state, i in state.messages[i].choices = request.candidates.map(\.id) }
                        return
                    }
                    guard scope.current, book.pages[target.id]?.revision == target.revision else { throw NotebookBook.stale }
                    stream.content = .init(text: "正在阅读《\(target.content?.title ?? "")》…")
                    (response, sources) = try await NotebookAgent.respond(to: request, images: attachments, stream: receive)
                    try Task.checkCancellation()
                }
                if response.calls.isEmpty {
                    guard !response.text.notebookTrimmed.isEmpty else { throw LanguageModelError.unreadable }
                    finish(sources: sources) { state, i in
                        state.messages[i].reply = response.text
                        state.messages[i].pageID = request.target?.id
                    }
                } else {
                    guard response.calls.count == 1, let call = response.calls.first,
                          let args = call.arguments else { throw LanguageModelError.unreadable }
                    if call.name == "generate_image" {
                        let drawing = try request.drawing(args)
                        finish(sources: sources) { state, i in state.messages[i].drawing = drawing }
                        return
                    }
                    if call.name == "add_todo" || call.name == "complete_todo" {
                        let change = try request.todoChange(name: call.name, arguments: args)
                        let confirm = !sources.isEmpty || confirmTodos || request.target != nil || (change.before != nil && request.simpleTasks.count > 1)
                        finish(sources: sources, sync: !confirm) { state, _ in try state.applyTodo(change, message: id, confirm: confirm) }
                        return
                    }
                    let proposal = try request.proposal(name: call.name, arguments: args)
                    finish(sources: sources) { state, _ in try state.stage(proposal, message: id) }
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
                    syncAgain = false
                    let initial = book
                    let sync = NotebookSync(repository: AppServices.gitHub(for: .notebook, slot: scope.id), directory: scope.directory,
                                            photos: photos, isCurrent: { [scope] in scope.current })
                    let (result, conflicts) = try await sync.run(initial)
                    try Task.checkCancellation()
                    guard scope.current else { return }
                    // Keep messages, pins and edits made while awaiting GitHub.
                    guard save({ state in
                        try state.todos.finishSync(from: initial.todos, result: result.todos)
                        for (id, var page) in result.pages {
                            if state.pages[id]?.revision != initial.pages[id]?.revision {
                                if page.revision != initial.pages[id]?.revision {
                                    // Pull again against the original baseline to resolve simultaneous edits.
                                    self.syncAgain = true
                                    continue
                                }
                                state.pages[id]?.remoteText = page.remoteText
                            } else {
                                page.pinned = state.pages[id]?.pinned ?? false
                                state.pages[id] = page
                            }
                        }
                        state.head = self.syncAgain ? nil : result.head
                    }) else { return }
                    if conflicts > 0 { syncResult = .notice("已保留本机副本，请在笔记列表核对。编辑后会恢复同步。") }
                } while syncAgain
                if syncResult == nil { syncResult = .completed }
            } catch {
                if !Task.isCancelled { syncResult = .notice("同步失败 · " + error.localizedDescription) }
            }
        }
    }
}
