import Foundation

struct NotebookTaskItem: Identifiable {
    let id: Int
    let title: String
    let done: Bool

    init?(index: Int, line: String) {
        let checked = line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ")
        guard checked || line.hasPrefix("- [ ] ") else { return nil }
        id = index
        title = String(line.dropFirst(6))
        done = checked
    }
}

// Only the current revision of each visible note needs a task list.
struct NotebookTaskIndex {
    private(set) var items: [UUID: [NotebookTaskItem]] = [:]

    @concurrent func updated(for pages: [UUID: NotebookPage]) async throws -> Self {
        var next = Self()
        for page in pages.values {
            try Task.checkCancellation()
            guard let revision = page.revision, let content = page.content, content.html == nil else { continue }
            next.items[revision] = items[revision] ?? NotebookMarkdown(content.body).tasks
        }
        return next
    }
}

struct NotebookReview {
    struct Update: Identifiable {
        let pageID: UUID
        let change: NotebookChange
        var id: UUID { change.id }
    }

    struct Checklist: Identifiable {
        let page: NotebookPage
        let items: [NotebookTaskItem]
        var id: UUID { page.id }
    }

    struct TaskRow: Identifiable {
        enum ID: Hashable {
            case simple(UUID)
            case note(UUID, Int)
        }
        enum Item {
            case simple(NotebookTodo)
            case note(NotebookPage, NotebookTaskItem)
        }
        let item: Item
        let first: Bool
        let last: Bool
        var id: ID {
            switch item {
            case .simple(let todo): .simple(todo.id)
            case .note(let page, let task): .note(page.id, task.id)
            }
        }
    }

    // Each lazy stack element represents exactly one task, including any group heading.
    func rows(completed: Bool, today: Date) -> [TaskRow] {
        var rows = [TaskRow]()
        let groups = Dictionary(grouping: simple.filter { $0.done == completed }, by: \.day)
        let now = NotebookDay.key(today)
        let days = groups.keys.sorted { a, b in
            if (a < now) != (b < now) { return a >= now }
            return a < now ? a > b : a < b
        }
        for day in days {
            let items = groups[day] ?? []
            for (index, todo) in items.enumerated() {
                rows.append(TaskRow(item: .simple(todo), first: index == 0, last: index == items.count - 1))
            }
        }
        for group in checklists {
            let items = group.items.filter { $0.done == completed }
            for (index, task) in items.enumerated() {
                rows.append(TaskRow(item: .note(group.page, task), first: index == 0, last: index == items.count - 1))
            }
        }
        return rows
    }

    let simple: [NotebookTodo]
    let modifiedToday: Int
    let remaining: Int
    let updates: [Update]
    let checklists: [Checklist]

    init(book: NotebookBook, today: Date, calendar: Calendar = .current, index: NotebookTaskIndex? = nil) {
        let pages = book.visible
        modifiedToday = pages.filter { calendar.isDate($0.updated, inSameDayAs: today) }.count
        var latest = [Update]()
        for page in pages {
            guard let change = page.changes.last else { continue }
            let index = latest.firstIndex { $0.change.date < change.date } ?? latest.count
            guard index < 3 else { continue }
            latest.insert(Update(pageID: page.id, change: change), at: index)
            if latest.count > 3 { latest.removeLast() }
        }
        updates = latest
        checklists = pages.compactMap { page in
            guard let value = page.content, value.html == nil else { return nil }
            let items = page.revision.flatMap { index?.items[$0] } ?? NotebookMarkdown(value.body).tasks
            return items.isEmpty ? nil : Checklist(page: page, items: items)
        }
        simple = book.todos.items
        remaining = checklists.reduce(simple.filter { !$0.done }.count) { $0 + $1.items.filter { !$0.done }.count }
    }
}

enum NotebookContentFormat: String, Codable, CaseIterable {
    case markdown = "Markdown"
    case html = "富文本"

    var suffix: String { self == .html ? ".html" : ".md" }
    var toolValue: String { self == .html ? "html" : "markdown" }
}

/// Discover declared dependencies for the permission UI. The reader's CSP blocks
/// direct remote scripts even if an HTML construct is not recognized here.
struct NotebookScripts {
    static let scheme = "notebook-script"
    let html: String
    let pending: [URL]
    let routes: [String: URL]

    static func address(_ input: String) -> URL? {
        let raw = input.notebookTrimmed
        guard !raw.contains("\\"), !raw.contains(where: \.isWhitespace),
              var parts = URLComponents(string: raw), let host = parts.host else { return nil }
        parts.fragment = nil
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        guard let url = parts.url, NotebookWebClip.permits(url) else { return nil }
        return url
    }

    init(_ source: String, allowed: Set<URL>) {
        var paths = [URL: String]()
        var pending = [URL]()
        var routes = [String: URL]()
        // Skip comments and script bodies. Only rewrite the actual src attribute,
        // leaving inline code, integrity checks and script ordering intact.
        html = source.replacing(#/(?is)<!--.*?-->|<script(?=[\s>])((?:"[^"]*"|'[^']*'|[^"'>])*)>.*?(?:</script\s*>|\z)/#) { tag in
            guard let attributes = tag.1 else { return String(tag.0) }
            for attribute in attributes.matches(of: #/(?i)\s+([^\s=/>]+)(?:\s*=\s*("[^"]*"|'[^']*'|[^\s>]+))?/#) {
                guard attribute.1.lowercased() == "src", let value = attribute.2 else { continue }
                let raw = value.first == "\"" || value.first == "'" ? value.dropFirst().dropLast() : value
                guard let url = Self.address(String(raw).replacingOccurrences(of: "&amp;", with: "&")) else { break }
                let path = paths[url] ?? "\(Self.scheme):///\(paths.count).js"
                if paths[url] == nil {
                    paths[url] = path
                    if allowed.contains(url) { routes[path] = url }
                    else { pending.append(url) }
                }
                return String(tag.0[..<value.startIndex]) + "\"" + path + "\"" + tag.0[value.endIndex...]
            }
            return String(tag.0)
        }
        self.pending = pending
        self.routes = routes
    }

    static func load(scope: String, defaults: UserDefaults = .standard) -> Set<URL> {
        Set((defaults.stringArray(forKey: "notebook.allowedScripts." + scope) ?? []).compactMap(address))
    }

    static func save(_ urls: Set<URL>, scope: String, defaults: UserDefaults = .standard) {
        defaults.set(urls.map(\.absoluteString).sorted(), forKey: "notebook.allowedScripts." + scope)
    }
}

struct NotebookText: Codable, Equatable {
    var title: String
    var body: String
    // Rich notes keep a plain body for search, previews and history.
    private(set) var html: String?
    var format: NotebookContentFormat { html == nil ? .markdown : .html }
    var editableBody: String { html.map(Self.fragment) ?? body }
    var markdown: String { "# " + title + "\n\n" + body + "\n" }
    var valid: Bool {
        guard !title.notebookTrimmed.isEmpty, !title.contains(where: \.isNewline) else { return false }
        guard let html else { return true }
        return html.utf8.count <= 128_000 && html.range(of: #"<[a-zA-Z][^>]*>"#, options: .regularExpression) != nil
    }

    static func rich(title: String, source: String) throws -> Self {
        // Never round-trip the source through the static preview renderer.
        let preview = fragment(source).replacing(#/(?i)<img\b[^>]*?\ssrc\s*=\s*["'](images/ai-[^"']+)["'][^>]*>/#) { match in
            NotebookImage(path: String(match.1)) == nil ? String(match.0) : "<p>[笔记配图]</p>"
        }
        let value = Self(title: title, body: AssistantHTML.streamingText(preview), html: source)
        guard value.valid else { throw HakoError(message: "请检查富文本标题、HTML 标签及正文长度。") }
        return value
    }

    // The same palette travels with generated HTML and is available before any reader script runs.
    static let appearance = """
    <style id="hako-note-appearance">
    :root {
      color-scheme: light dark;
      --note-bg: #ffffff; --note-text: #202124; --note-muted: #63646b;
      --note-card: #f5f5f7; --note-border: #dedee4; --note-accent: #0964c8;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --note-bg: #000000; --note-text: #f2f2f4; --note-muted: #aaaab0;
        --note-card: #242427; --note-border: #424247; --note-accent: #79b2ff;
      }
    }
    :where(body) { color: var(--note-text); background: var(--note-bg); accent-color: var(--note-accent); }
    :where(a) { color: var(--note-accent); }
    :where(small, figcaption, caption) { color: var(--note-muted); }
    :where(th, code, pre:not(.mermaid), .note-card) { background-color: var(--note-card); }
    :where(th, td, hr) { border-color: var(--note-border); }
    :where(.note-card) { padding: 1em; border-radius: 14px; }
    </style>
    """ + "\n"

    static func fragment(_ source: String) -> String {
        source.hasPrefix(appearance) ? String(source.dropFirst(appearance.count)) : source
    }

    static func generatedRich(title: String, source: String) throws -> Self {
        let content = fragment(source)
        var value = try rich(title: title, source: content)
        value.html = appearance + content
        guard value.valid else { throw HakoError(message: "富文本过长，请精简后重试。") }
        return value
    }

    static func readerDocument(_ source: String, scripts: Bool = false) -> String {
        let authorized = scripts ? " \(NotebookScripts.scheme):" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'\(authorized); style-src 'unsafe-inline' https:; img-src data: blob: notebook-image: https:; media-src data: blob: https:; font-src data: https:; worker-src 'none'; base-uri 'none'; form-action 'none'; frame-src 'none'; connect-src https:">
        <meta name="referrer" content="no-referrer">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        \(appearance)
        <style>
        :root { font: -apple-system-body; }
        body { margin: 16px 20px 24px; line-height: 1.55; overflow-wrap: anywhere; }
        h2,h3,h4 { line-height: 1.3; margin: 1em 0 .5em; }
        body > :first-child { margin-top: 0; }
        img,video,canvas,svg { max-width: 100%; }
        .echarts { width: 100%; height: clamp(240px, 75vw, 420px); }
        .mermaid { margin-inline: 0; text-align: center; white-space: pre-wrap; }
        .mermaid svg { display: block; margin: auto; max-width: 100%; height: auto; }
        .mermaid[data-processed] { white-space: normal; }
        table,pre { display: block; overflow-x: auto; }
        table { border-collapse: collapse; }
        th,td { border: 1px solid var(--note-border); padding: .4em .65em; }
        blockquote { margin-inline: 0; padding-inline-start: 1em; border-inline-start: 3px solid var(--note-border); }
        button,input,select { font: inherit; }
        </style>
        <script>document.dispatchEvent(new Event('notebook-reader-ready'))</script>
        </head><body>\(fragment(source))</body></html>
        """
    }

    static let htmlPrefix = "<!doctype html>\n<meta charset=\"utf-8\">\n"
    private static let header = htmlPrefix + "<h1>"
    var file: String {
        guard let html else { return markdown }
        let safeTitle = title.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return Self.header + safeTitle + "</h1>\n" + html + "\n"
    }

    static func readHTML(_ raw: String) throws -> Self {
        guard raw.hasPrefix(header), raw.hasSuffix("\n"), let split = raw.range(of: "</h1>\n") else {
            throw HakoError(message: "仓库中的 HTML 笔记缺少标题，已停止同步。")
        }
        let title = String(raw[..<split.lowerBound].dropFirst(header.count))
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        let value = try rich(title: title, source: String(raw[split.upperBound...].dropLast()))
        guard value.file == raw else {
            throw HakoError(message: "仓库中的富文本笔记包含不支持的格式，未覆盖原文件。")
        }
        return value
    }
}

extension String {
    var notebookTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct NotebookChange: Codable, Identifiable {
    enum Source: String, Codable {
        case manual = "手动编辑", assistant = "AI 整理", image = "插入配图", undo = "撤销", remote = "GitHub 同步"
    }
    var id = UUID()
    var date = Date()
    let source: Source
    let messageID: UUID?
    let before: NotebookText?
    let after: NotebookText?
    var reverses: UUID?

    var summary: String {
        guard let after else { return "已移除" }
        guard let before else { return String(after.body.prefix(140)) }
        if before.markdown == after.markdown && before.html != after.html { return "已更新富文本排版或交互" }
        let old = before.markdown.components(separatedBy: "\n")
        let new = after.markdown.components(separatedBy: "\n")
        var removed = [String](), added = [String]()
        for item in new.difference(from: old) {
            switch item {
            case .remove(_, let line, _): removed.insert(line, at: 0)
            case .insert(_, let line, _): added.append(line)
            }
        }
        return [removed, added].map { $0.joined(separator: "\n").notebookTrimmed }
            .filter { !$0.isEmpty }.joined(separator: " → ")
    }
}

struct NotebookPage: Codable, Identifiable {
    let id: UUID
    var pinned = false
    var changes: [NotebookChange] = []
    var content: NotebookText? { changes.last?.after }
    var revision: UUID? { changes.last?.id }
    var updated: Date { changes.last?.date ?? .distantPast }
    var remoteText: String?
    // Paths are relative to the selected notebook. An explicit "" moves to its root.
    var remoteFilename: String?
    var pendingFolder: String?
    var remoteFolder: String { NotebookFolder.parent(remoteFilename ?? "") }
    var folder: String { pendingFolder ?? remoteFolder }
    var needsMove: Bool { !localCopy && file != nil && folder != remoteFolder }
    // Existing filenames stay put until the note title is explicitly changed.
    var filenameTitle: String?
    var localCopy = false
    static let removed = "<!-- hako-notebook-removed -->\n"
    var format: NotebookContentFormat? { content?.format ?? changes.last?.before?.format }
    var file: String? { content?.file ?? (remoteFilename == nil ? nil : Self.removed) }
    var dirty: Bool {
        guard !localCopy, let file else { return false }
        return file != remoteText
    }
}

enum NotebookMode: Codable, Equatable {
    case automatic, chat, page(UUID), reading(UUID), create

    var readOnly: Bool {
        get {
            switch self {
            case .chat, .reading: true
            default: false
            }
        }
        set {
            guard newValue != readOnly else { return }
            if let id = targetID {
                self = newValue ? .reading(id) : .page(id)
            } else {
                self = newValue ? .chat : .automatic
            }
        }
    }

    var targetID: UUID? {
        switch self {
        case .page(let id), .reading(let id): id
        default: nil
        }
    }
}

struct NotebookProposal: Codable, Identifiable, Equatable {
    let id: UUID
    let revision: UUID?
    let text: NotebookText
    var folder: String?
}

struct NotebookOrganization: Codable, Equatable {
    enum Action: Codable, Equatable {
        case create(String)
        case relocate(String, String)
        case move(UUID, String)
        case remove(String)
    }
    let actions: [Action]
    let summary: [String]
    private let folders: Set<String>
    private let locations: [UUID: String]

    init(actions: [Action], book: NotebookBook) throws {
        guard (1...50).contains(actions.count) else { throw NotebookBook.stale }
        self.actions = actions
        folders = book.folders
        locations = Self.locations(book)
        var preview = book
        summary = try Self.apply(actions, to: &preview)
    }

    private static func locations(_ book: NotebookBook) -> [UUID: String] {
        book.pages.filter { $0.value.content != nil }.mapValues(\.folder)
    }

    func commit(to book: inout NotebookBook) throws {
        guard folders == book.folders, locations == Self.locations(book) else { throw NotebookBook.stale }
        var next = book
        guard try Self.apply(actions, to: &next) == summary else { throw NotebookBook.stale }
        book = next
    }

    private static func apply(_ actions: [Action], to book: inout NotebookBook) throws -> [String] {
        var rows = [String]()
        for action in actions {
            switch action {
            case .create(let path):
                guard !path.isEmpty, !book.folders.contains(path) else { throw NotebookBook.stale }
                try book.ensureFolder(path)
                rows.append("新建文件夹 · \(path)")
            case .relocate(let from, let to):
                guard !from.isEmpty, !to.isEmpty, from != to, NotebookFolder.valid(to) else { throw NotebookBook.stale }
                let count = book.visible.filter { NotebookFolder.contains($0.folder, in: from) }.count
                try book.setFolder(from, name: NotebookFolder.leaf(to), in: NotebookFolder.parent(to))
                rows.append("移动文件夹 · \(from) → \(to)（\(count) 篇）")
            case .move(let id, let destination):
                guard let page = book.pages[id], let title = page.content?.title,
                      page.folder != destination, !page.localCopy else { throw NotebookBook.stale }
                try book.movePage(id, to: destination)
                rows.append("移动《\(title)》· \(page.folder.isEmpty ? "根目录" : page.folder) → \(destination.isEmpty ? "根目录" : destination)")
            case .remove(let path):
                try book.removeEmptyFolder(path)
                rows.append("删除空文件夹 · \(path)")
            }
        }
        return rows
    }
}

struct NotebookDrawing: Codable, Equatable {
    enum Status: String, Codable { case proposed, submitted, complete }
    struct Destination: Codable, Equatable {
        let id: UUID
        let revision: UUID?
        let title: String
        let format: NotebookContentFormat

        var label: String {
            revision == nil ? "新建《\(title)》· \(format.rawValue)" : "追加到《\(title)》末尾"
        }
    }
    let prompt: String
    var destination: Destination?
    var model: String?
    var status: Status = .proposed

    init(prompt: String) throws {
        let text = prompt.notebookTrimmed
        guard (1...32_000).contains(text.count) else { throw HakoError(message: "图片描述为空或过长。") }
        self.prompt = text
    }
}

// Status lines are plain text only. Reject snippets copied from draft data.
enum NotebookStatus {
    static func safe(_ raw: String?, excluding notes: [NotebookText]) -> String? {
        guard let value = raw?.notebookTrimmed, !value.isEmpty, value.utf8.count <= 180,
              value.count <= 60, value.allSatisfy({ $0.isLetter || $0.isNumber || " ，。！、…,.!".contains($0) })
        else { return nil }
        let normalized = value.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !normalized.isEmpty else { return nil }
        for note in notes {
            let title = note.title.notebookTrimmed
            if !title.isEmpty && value.localizedCaseInsensitiveContains(title) { return nil }
            let body = note.body.lowercased().filter { $0.isLetter || $0.isNumber }
            if !body.isEmpty && normalized.contains(body) { return nil }
            let width = min(5, normalized.count)
            for start in normalized.indices {
                let part = normalized[start...].prefix(width)
                if part.count < width { break }
                if body.contains(part) { return nil }
            }
        }
        return value
    }
}

// Only name and the result summary enter model history. Detail fields stay local.
struct NotebookToolReceipt: Codable, Equatable {
    let name: String
    let result: String
    var arguments: String?
    var output: String?

    // Keep memory mutations out of conversation summaries, including persisted receipts.
    var changesMemory: Bool {
        ["remember", "update_memory", "forget_memory", NotebookTurn.Tool.editMemory.rawValue].contains(name)
    }
}

struct NotebookMessage: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let thread: UUID
    let input: String
    var mode: NotebookMode
    var newNoteFormat: NotebookContentFormat?
    var photoCount: Int?
    var summary: String {
        guard let photoCount else { return input }
        return "[\(photoCount) 张图片]" + (input.isEmpty ? "" : " " + input)
    }
    var reply: String?
    // nil for an ordinary answer, false for an open question, true for yes/no.
    var asksConfirmation: Bool?
    var searchSources: [WebSearchSource]?
    var toolReceipts: [NotebookToolReceipt]?
    var clipNotice: String?
    var failedWebpage: NotebookWebClip?
    var webDisabled: Bool?
    var draftPictures: [String]?
    var writeFeedback: String?
    var drawing: NotebookDrawing?
    var thinking: String?
    var answeredLocally: Bool?
    var proposal: NotebookProposal?
    var additionalDrafts: [NotebookProposal]?
    var batchChanges: [UUID: UUID]?
    var drafts: [NotebookProposal] { proposal.map { [$0] + (additionalDrafts ?? []) } ?? [] }
    var organization: NotebookOrganization?
    var todoProposal: NotebookTodoChange?
    var todoReceipt: NotebookTodoChange?
    var pageID: UUID?
    var changeID: UUID?
    var choices: [UUID] = []
    var skippedNote: Bool?
    var pending: Bool { drawing == nil && reply == nil && proposal == nil && todoProposal == nil && organization == nil && choices.isEmpty }
    var awaitingOrganization: Bool {
        !mode.readOnly && reply == nil && drawing == nil && changeID == nil && todoReceipt == nil
    }

    var canRetarget: Bool { proposal != nil || !choices.isEmpty || skippedNote == true }

    func retargeted(to choice: NotebookMode) throws -> Self {
        guard canRetarget, !mode.readOnly, choice == .create || choice.targetID != nil && !choice.readOnly else {
            throw NotebookBook.stale
        }
        return Self(id: id, date: date, thread: thread, input: input, mode: choice,
                    newNoteFormat: newNoteFormat, photoCount: photoCount, webDisabled: webDisabled)
    }
}

// Keep the compressed photos out of the JSON rewritten on every notebook edit.
struct NotebookPhotos: Sendable {
    static let limit = 9
    let notebook: URL

    private func file(_ id: UUID) -> URL {
        notebook.deletingPathExtension().appending(path: id.uuidString + ".photos")
    }

    private func generatedFile(_ id: UUID) -> URL {
        notebook.deletingPathExtension().appending(path: id.uuidString + ".generated")
    }

    func writeGenerated(_ data: Data, id: UUID) throws {
        let url = generatedFile(id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func readGenerated(_ id: UUID) throws -> Data {
        try Data(contentsOf: generatedFile(id), options: .mappedIfSafe)
    }

    func write(_ images: [Data], for message: NotebookMessage) throws {
        guard images.count == message.photoCount, (1...Self.limit).contains(images.count),
              images.allSatisfy({ !$0.isEmpty && $0.count <= 2_000_000 }) else {
            throw HakoError(message: "请检查图片大小和数量。")
        }
        let url = file(message.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(images).write(to: url, options: [.atomic, .completeFileProtection])
    }

    func read(_ message: NotebookMessage) throws -> [Data] {
        guard let count = message.photoCount else { return [] }
        let data = try Data(contentsOf: file(message.id), options: .mappedIfSafe)
        let images = try PropertyListDecoder().decode([Data].self, from: data)
        guard images.count == count else { throw HakoError(message: "消息图片不完整。") }
        return images
    }

    func remove(_ message: NotebookMessage) throws {
        for url in [file(message.id), generatedFile(message.id)] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

/// The Markdown file is authoritative. Conversation checkpoints never write to it.
struct NotebookMemoryFile {
    static let name = "MEMORY.md"
    static let empty = "# 共享记忆\n"
    let url: URL

    init(notebook: URL) {
        url = notebook.deletingPathExtension().appending(path: Self.name)
    }

    // Only remove an adjacent display label that repeats the same reference.
    static func normalized(_ text: String) -> String {
        text.replacing(#/(?i)(<!--\h*note-id:\h*([0-9a-f-]{36})\h*-->)\h*(?:\R\h*)?[（(]\h*(?:笔记\h*)?ID\h*[:：]\h*([0-9a-f-]{36})\h*[）)]/#) { match in
            guard let id = UUID(uuidString: String(match.2)), id == UUID(uuidString: String(match.3)) else {
                return String(match.0)
            }
            return String(match.1)
        }
    }

    func load() throws -> String {
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(Self.empty.utf8).write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        }
        let raw = try String(contentsOf: url, encoding: .utf8)
        let clean = Self.normalized(raw)
        if clean != raw { try save(clean, replacing: raw) }
        return clean
    }

    func save(_ text: String, replacing previous: String) throws {
        guard try String(contentsOf: url, encoding: .utf8) == previous else { throw Self.conflict }
        try Data(Self.normalized(text).utf8).write(to: url, options: [.atomic, .completeFileProtection])
    }

    // Apply the model's Markdown patch to the same snapshot it read.
    static func editing(_ text: String, before: String, after: String) throws -> String {
        guard before != after else { throw HakoError(message: "共享记忆没有变化。") }
        if before.isEmpty {
            guard !after.notebookTrimmed.isEmpty else { throw HakoError(message: "追加内容不能为空。") }
            let separator = text.isEmpty || text.hasSuffix("\n") || after.hasPrefix("\n") ? "" : "\n"
            return normalized(text + separator + after)
        }
        guard let range = text.range(of: before, options: .literal),
              range == text.range(of: before, options: [.literal, .backwards]) else {
            throw HakoError(message: "请读取 MEMORY.md，提供能唯一定位的原文片段，必要时包含相邻内容。")
        }
        return normalized(text.replacingCharacters(in: range, with: after))
    }

    static let conflict = HakoError(message: "MEMORY.md 有其他修改，请核对本机和仓库中的共享记忆后再保存。")

    static func merge(local: String, remote: String?, baseline: String?) throws -> String {
        let base = normalized(baseline ?? empty)
        let incoming = normalized(remote ?? empty)
        let local = normalized(local)
        if local == base || local == incoming { return incoming }
        if incoming == base || (baseline == nil && incoming.isEmpty) { return local }
        // Independent appends can be combined. Never guess how to reconcile deletions or rewrites.
        if local.hasPrefix(base), incoming.hasPrefix(base) {
            let suffix = String(local.dropFirst(base.count))
            if incoming.hasSuffix(suffix) { return incoming }
            return incoming + (incoming.hasSuffix("\n") || suffix.hasPrefix("\n") ? "" : "\n") + suffix
        }
        throw conflict
    }
}

enum NotebookFolder {
    static let marker = ".hako-folder"
    static let signature = "notebook-folder\n"

    static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    static func leaf(_ path: String) -> String {
        String(path.split(separator: "/").last ?? "")
    }

    static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    static func contains(_ path: String, in folder: String) -> Bool {
        folder.isEmpty || path == folder || path.hasPrefix(folder + "/")
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name == name.notebookTrimmed && !name.hasPrefix(".") && !name.hasSuffix(".") &&
        name.utf8.count <= 255 && !["images", "todos", "memory.md"].contains(name.lowercased()) &&
        name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))) == nil
    }

    static func valid(_ path: String) -> Bool {
        path.isEmpty || path.components(separatedBy: "/").allSatisfy(validName)
    }
}

enum NotebookFlatOrder: String {
    case time, oldest, title

    var next: Self { self == .time ? .title : .time }

    private static let pinyin = Locale(identifier: "zh-Hans-CN-u-co-pinyin")

    func precedes(_ lhs: NotebookPage, _ rhs: NotebookPage) -> Bool {
        if self == .title {
            let order = (lhs.content?.title ?? "").compare(rhs.content?.title ?? "",
                options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: Self.pinyin)
            if order != .orderedSame { return order == .orderedAscending }
        }
        if lhs.updated != rhs.updated { return self == .oldest ? lhs.updated < rhs.updated : lhs.updated > rhs.updated }
        return lhs.id < rhs.id
    }
}

enum NotebookBrowserRow: Identifiable {
    case folder(String, count: Int)
    case note(NotebookPage)

    var id: String {
        switch self {
        case .folder(let path, _): "folder/" + path
        case .note(let page): "note/" + page.id.uuidString
        }
    }

    var depth: Int {
        switch self {
        case .folder(let path, _): path.split(separator: "/").count - 1
        case .note(let page): page.folder.split(separator: "/").count
        }
    }
}

struct NotebookBook: Codable {
    func browserRows(_ results: [NotebookPage], flat: Bool, expanded: Set<String>) -> [NotebookBrowserRow] {
        if flat { return results.map(NotebookBrowserRow.note) }
        let groups = Dictionary(grouping: results, by: \.folder)
        let children = Dictionary(grouping: folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                                  by: NotebookFolder.parent)
        var counts = [String: Int]()
        for (folder, notes) in groups {
            var path = folder
            while !path.isEmpty {
                counts[path, default: 0] += notes.count
                path = NotebookFolder.parent(path)
            }
        }
        var rows = [NotebookBrowserRow]()
        func append(_ parent: String) {
            for child in children[parent] ?? [] {
                rows.append(.folder(child, count: counts[child, default: 0]))
                if expanded.contains(child) { append(child) }
            }
            rows.append(contentsOf: (groups[parent] ?? []).map(NotebookBrowserRow.note))
        }
        append("")
        return rows
    }

    // Git has no empty directories. Only explicitly managed folders need marker files.
    var folderMarkers: Set<String>?
    var syncedMarkers: Set<String>?

    var folders: Set<String> {
        var result = Set<String>()
        for var path in (folderMarkers ?? []).union(pages.values.compactMap { $0.content == nil ? nil : $0.folder }) {
            while !path.isEmpty && result.insert(path).inserted { path = NotebookFolder.parent(path) }
        }
        return result
    }

    mutating func ensureFolder(_ path: String) throws {
        guard NotebookFolder.valid(path), path.utf8.count <= 2048, path.split(separator: "/").count <= 32
        else { throw HakoError(message: "请使用笔记本内的相对文件夹路径，最多 32 层。") }
        var current = ""
        for part in path.split(separator: "/") {
            let next = NotebookFolder.join(current, String(part))
            if !folders.contains(next) { try setFolder(nil, name: String(part), in: current) }
            current = next
        }
    }

    mutating func confirmOrganization(_ plan: NotebookOrganization, message: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }), messages[i].mode == .automatic,
              messages[i].organization == plan, messages[i].reply == nil else { throw Self.stale }
        try plan.commit(to: &self)
        messages[i].organization = nil
        messages[i].reply = "已整理笔记目录，共 \(plan.actions.count) 项变更。"
    }

    mutating func movePage(_ id: UUID, to folder: String) throws {
        guard pages[id]?.content != nil, folder.isEmpty || folders.contains(folder) else { throw Self.stale }
        pages[id]?.pendingFolder = folder
    }

    // A nil source creates a new folder. Only owned markers and notes move.
    @discardableResult
    mutating func setFolder(_ source: String?, name: String, in parent: String) throws -> String {
        guard NotebookFolder.validName(name) else {
            throw HakoError(message: "文件夹名称无效，请避开隐藏名称、路径分隔符和保留名称 images、todos、MEMORY.md。")
        }
        let current = folders
        guard parent.isEmpty || current.contains(parent) else { throw Self.stale }
        let target = NotebookFolder.join(parent, name)
        if let source {
            guard current.contains(source) else { throw Self.stale }
            guard !NotebookFolder.contains(parent, in: source) else {
                throw HakoError(message: "不能移动到自己或自己的子文件夹。")
            }
        }
        guard !current.contains(where: { $0 != source && $0.lowercased() == target.lowercased() }) else {
            throw HakoError(message: "目标位置已有同名文件夹。")
        }
        var markers = folderMarkers ?? []
        if let source {
            func relocated(_ path: String) -> String {
                NotebookFolder.contains(path, in: source) ? target + String(path.dropFirst(source.count)) : path
            }
            markers = Set(markers.map(relocated))
            for (id, page) in pages where NotebookFolder.contains(page.folder, in: source) {
                pages[id]?.pendingFolder = relocated(page.folder)
            }
        }
        markers.insert(target)
        folderMarkers = markers
        return target
    }

    mutating func removeEmptyFolder(_ path: String) throws {
        guard folders.contains(path), !folders.contains(where: { $0.hasPrefix(path + "/") }),
              !pages.values.contains(where: { $0.content != nil && $0.folder == path }) else {
            throw HakoError(message: "只能删除空文件夹。")
        }
        folderMarkers?.remove(path)
    }

    var pages: [UUID: NotebookPage] = [:]
    var messages: [NotebookMessage] = []
    var memories: [UUID: NotebookMemory]?
    var syncedMemory: String?
    var head: String?
    private var todoList: NotebookTodos?
    var todos: NotebookTodos {
        get { todoList ?? NotebookTodos() }
        set { todoList = newValue }
    }

    var pendingFiles: Int {
        pages.values.filter { $0.dirty || $0.needsMove }.count + todos.dirtyYears.count
            + (folderMarkers ?? []).symmetricDifference(syncedMarkers ?? []).count
    }

    func canAnswer(_ question: NotebookMessage, mode: NotebookMode) -> Bool {
        guard question.asksConfirmation == true, question.reply != nil, question.mode == mode,
              messages.last(where: { $0.thread == question.thread })?.id == question.id else { return false }
        if let id = question.pageID { return pages[id]?.content != nil }
        return true
    }

    func relatedThread(for pageID: UUID) -> UUID? {
        guard let page = pages[pageID], page.content != nil else { return nil }
        let edits = Set(page.changes.compactMap(\.messageID))
        return messages.last { message in
            message.mode.targetID == pageID || message.pageID == pageID ||
                message.batchChanges?[pageID] != nil || edits.contains(message.id) ||
                message.drafts.contains { $0.id == pageID } || message.drawing?.destination?.id == pageID
        }?.thread
    }

    func conversationMode(_ thread: UUID) -> NotebookMode {
        guard let last = messages.last(where: { $0.thread == thread }) else { return .automatic }
        switch last.mode {
        case .chat: return .chat
        case .reading(let id): return pages[id]?.content == nil ? .chat : last.mode
        case .page(let id) where pages[id]?.content != nil: return last.mode
        default: return .automatic
        }
    }

    func conversationFormat(_ thread: UUID) -> NotebookContentFormat? {
        messages.last { $0.thread == thread && ($0.mode == .automatic || $0.mode == .create) }?.newNoteFormat
    }

    func search(_ query: String, flatOrder: NotebookFlatOrder? = nil) -> [NotebookPage] {
        let key = query.notebookTrimmed
        return pages.values.filter { page in
            guard let text = page.content else { return false }
            return key.isEmpty || text.title.localizedCaseInsensitiveContains(key) || text.body.localizedCaseInsensitiveContains(key)
        }.sorted {
            if let flatOrder { return flatOrder.precedes($0, $1) }
            if $0.pinned != $1.pinned { return $0.pinned }
            return NotebookFlatOrder.time.precedes($0, $1)
        }
    }

    var visible: [NotebookPage] { search("") }

    static var stale: HakoError { HakoError(message: "笔记已有新版本，请查看最新内容后重试。") }

    mutating func startDrawing(_ message: NotebookMessage, prompt: String, model: String, insert: Bool) throws {
        guard let index = messages.firstIndex(where: { $0.id == message.id }),
              let previous = message.drawing, previous.status != .complete,
              messages[index].drawing == previous else { throw Self.stale }
        var drawing = try NotebookDrawing(prompt: prompt)
        if insert {
            guard let target = previous.destination, !messages[index].mode.readOnly,
                  pages[target.id]?.revision == target.revision else {
                throw HakoError(message: "目标笔记已变更，尚未发起生图。请重新提出配图要求或选择仅生成图片。")
            }
            drawing.destination = target
        }
        drawing.model = model
        // Persist before dispatch. After an interruption never replay a potentially billed request automatically.
        drawing.status = .submitted
        messages[index].drawing = drawing
    }

    mutating func finishDrawing(_ id: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == id }), messages[i].drawing?.status == .submitted
        else { throw Self.stale }
        messages[i].drawing?.status = .complete
        messages[i].reply = "已生成一张 AI 图片。"
    }

    mutating func toggle(_ item: NotebookTaskItem, in page: NotebookPage) throws {
        try changeTask(item, in: page, title: item.title, done: !item.done)
    }

    mutating func changeTask(_ item: NotebookTaskItem, in page: NotebookPage, title: String?, done: Bool) throws {
        guard var value = page.content, value.html == nil else { throw Self.stale }
        var lines = value.body.components(separatedBy: "\n")
        guard lines.indices.contains(item.id), let current = NotebookTaskItem(index: item.id, line: lines[item.id]),
              current.title == item.title, current.done == item.done else { throw Self.stale }
        if let title {
            guard !title.notebookTrimmed.isEmpty, !title.contains(where: \.isNewline) else {
                throw HakoError(message: "请填写单行待办内容。")
            }
            lines[item.id] = (done ? "- [x] " : "- [ ] ") + title.notebookTrimmed
        } else {
            lines.remove(at: item.id)
        }
        value.body = lines.joined(separator: "\n")
        try write(page.id, revision: page.revision, text: value, source: .manual)
    }

    @discardableResult
    mutating func write(_ id: UUID, revision: UUID?, text: NotebookText?,
                        source: NotebookChange.Source, message: UUID? = nil, reverses: UUID? = nil) throws -> UUID {
        var page = pages[id] ?? NotebookPage(id: id)
        guard page.revision == revision else { throw Self.stale }
        if let text {
            if let format = page.format, format != text.format { throw Self.stale }
            if source == .manual && text.html != nil {
                throw HakoError(message: "富文本笔记仅支持通过 AI 修改。")
            }
        }
        guard text?.valid != false, page.content != text else { throw HakoError(message: "请检查笔记标题和正文。") }
        let change = NotebookChange(source: source, messageID: message, before: page.content, after: text, reverses: reverses)
        page.localCopy = false
        page.changes.append(change)
        pages[id] = page
        return change.id
    }

    mutating func discardPending(_ item: NotebookMessage) throws {
        guard let i = messages.firstIndex(where: { $0.id == item.id }),
              messages[i].awaitingOrganization, messages[i].drafts == item.drafts,
              messages[i].choices == item.choices, messages[i].todoProposal == item.todoProposal
        else { throw Self.stale }
        if item.proposal != nil || !item.choices.isEmpty {
            try discardSuggestion(item.id)
        } else if let plan = item.organization {
            guard messages[i].organization == plan else { throw Self.stale }
            messages[i].organization = nil
            messages[i].reply = "已放弃本次目录整理。"
        } else if item.todoProposal != nil {
            messages[i].todoProposal = nil
            messages[i].reply = "已放弃建议，待办未变更。"
        } else {
            messages[i].reply = "已废弃本次整理。"
        }
    }

    mutating func discardSuggestion(_ message: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }),
              messages[i].proposal != nil || !messages[i].choices.isEmpty else { throw Self.stale }
        messages[i].proposal = nil
        messages[i].additionalDrafts = nil
        messages[i].writeFeedback = nil
        messages[i].clipNotice = nil
        messages[i].draftPictures = nil
        messages[i].choices = []
        messages[i].pageID = nil
        messages[i].skippedNote = true
        messages[i].reply = "本次未保存。"
    }

    mutating func stage(_ proposals: [NotebookProposal], message: UUID, feedback: String?) throws {
        guard !proposals.isEmpty, Set(proposals.map(\.id)).count == proposals.count,
              let i = messages.firstIndex(where: { $0.id == message }), messages[i].pending,
              proposals.count == 1 || messages[i].mode == .automatic else { throw Self.stale }
        for draft in proposals {
            guard pages[draft.id]?.revision == draft.revision, draft.text.valid,
                  pages[draft.id]?.content != draft.text,
                  draft.revision != nil || messages[i].newNoteFormat == nil || messages[i].newNoteFormat == draft.text.format
            else { throw Self.stale }
        }
        try stage(proposals[0], message: message, feedback: NotebookStatus.safe(feedback, excluding: proposals.map(\.text)),
                  additional: Array(proposals.dropFirst()))
    }

    mutating func stage(_ proposal: NotebookProposal, message: UUID, feedback: String? = nil) throws {
        try stage(proposal, message: message, feedback: feedback, additional: [])
    }

    private mutating func stage(_ proposal: NotebookProposal, message: UUID, feedback: String?,
                                additional: [NotebookProposal]) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }),
              messages[i].pending, !messages[i].mode.readOnly else { throw Self.stale }
        switch messages[i].mode {
        case .page(let id): guard id == proposal.id, proposal.revision != nil else { throw Self.stale }
        case .create: guard proposal.revision == nil else { throw Self.stale }
        default: break
        }
        let page = pages[proposal.id]
        guard proposal.revision == page?.revision, proposal.text.valid else { throw Self.stale }
        if let format = messages[i].newNoteFormat, proposal.revision == nil, format != proposal.text.format { throw Self.stale }
        if page?.content == proposal.text {
            messages[i].pageID = proposal.id
            messages[i].reply = "已记录，内容没有变化。"
        } else {
            messages[i].proposal = proposal
            messages[i].additionalDrafts = additional.isEmpty ? nil : additional
            messages[i].thinking = nil
            messages[i].writeFeedback = NotebookStatus.safe(feedback, excluding: [proposal.text])
            retireEarlierDrafts(at: i)
        }
    }

    // A new note keeps its draft ID through title and format changes. Existing
    // notes already use their page ID. Only retire matching items after validation.
    private mutating func retireEarlierDrafts(at index: Int) {
        let current = messages[index]
        let ids = Set(current.drafts.map(\.id))
        for i in 0..<index where messages[i].thread == current.thread && messages[i].proposal != nil {
            let drafts = messages[i].drafts
            let remaining = drafts.filter { !ids.contains($0.id) }
            guard remaining.count < drafts.count else { continue }
            if let paths = messages[i].draftPictures {
                let reused = Set(current.drafts.flatMap { $0.text.images.map(\.path) })
                let retained = Set(remaining.flatMap { $0.text.images.map(\.path) })
                let moved = paths.filter(reused.contains)
                let kept = paths.filter(retained.contains)
                if !moved.isEmpty { messages[index].draftPictures = (messages[index].draftPictures ?? []) + moved }
                messages[i].draftPictures = kept.isEmpty ? nil : kept
            }
            messages[i].proposal = remaining.first
            messages[i].additionalDrafts = remaining.count > 1 ? Array(remaining.dropFirst()) : nil
            messages[i].writeFeedback = nil
            if remaining.isEmpty {
                messages[i].clipNotice = nil
                messages[i].reply = "草稿已由新版替换。"
            }
        }
    }

    mutating func revise(_ proposal: NotebookProposal, message: UUID, edited: NotebookText) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }), messages[i].drafts == [proposal],
              proposal.revision == nil, proposal.text.html == nil, edited.html == nil, edited.valid else { throw Self.stale }
        messages[i].proposal = NotebookProposal(id: proposal.id, revision: nil, text: edited, folder: proposal.folder)
    }

    private mutating func saveDraft(_ draft: NotebookProposal, message: UUID) throws -> UUID {
        if let folder = draft.folder {
            guard draft.revision == nil else { throw Self.stale }
            try ensureFolder(folder)
        }
        let revision = try write(draft.id, revision: draft.revision, text: draft.text, source: .assistant, message: message)
        if let folder = draft.folder { try movePage(draft.id, to: folder) }
        return revision
    }

    mutating func confirm(_ proposals: [NotebookProposal], message: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }), messages[i].mode == .automatic,
              messages[i].reply == nil, messages[i].drafts == proposals, proposals.count > 1 else { throw Self.stale }
        var next = self
        var changes = [UUID: UUID]()
        for draft in proposals {
            guard changes[draft.id] == nil else { throw Self.stale }
            changes[draft.id] = try next.saveDraft(draft, message: message)
        }
        next.messages[i].batchChanges = changes
        next.messages[i].reply = "已保存 \(changes.count) 篇笔记"
        next.messages[i].draftPictures = nil
        next.messages[i].proposal = nil
        next.messages[i].additionalDrafts = nil
        self = next
    }

    mutating func confirm(_ proposal: NotebookProposal, message: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }),
              messages[i].drafts == [proposal], messages[i].reply == nil, !messages[i].mode.readOnly,
              pages[proposal.id]?.revision == proposal.revision else { throw Self.stale }
        let text = proposal.text
        var next = self
        let change = try next.saveDraft(proposal, message: message)
        self = next
        messages[i].changeID = change
        messages[i].pageID = proposal.id
        messages[i].reply = (proposal.revision == nil ? "已新建 · " : "已更新 · ") + text.title
        messages[i].draftPictures = nil
        messages[i].proposal = nil
    }

    mutating func undo(_ id: UUID) throws {
        if let i = messages.firstIndex(where: { $0.id == id }), let changes = messages[i].batchChanges {
            var next = self
            for (page, revision) in changes {
                guard let change = pages[page]?.changes.last, change.id == revision, change.messageID == id else { throw Self.stale }
                try next.undoChange(revision, in: page)
            }
            self = next
            return
        }
        guard let i = messages.firstIndex(where: { $0.id == id }),
              let pageID = messages[i].pageID, let change = pages[pageID]?.changes.last,
              change.id == messages[i].changeID, change.messageID == id else { throw Self.stale }
        try undoChange(change.id, in: pageID)
    }

    mutating func undoChange(_ changeID: UUID, in pageID: UUID) throws {
        guard let page = pages[pageID], let change = page.changes.first(where: { $0.id == changeID }) else { throw Self.stale }
        let restored = try page.reverting(change)
        try write(pageID, revision: page.revision, text: restored, source: .undo, message: change.messageID, reverses: changeID)
        if let i = messages.firstIndex(where: { $0.batchChanges?[pageID] == changeID }) {
            messages[i].batchChanges?[pageID] = nil
            messages[i].writeFeedback = nil
            if messages[i].batchChanges?.isEmpty == true {
                messages[i].batchChanges = nil
                messages[i].reply = "已撤销这组笔记变更。"
            } else {
                messages[i].reply = "已撤销其中一篇笔记的变更。"
            }
        }
        if let i = messages.firstIndex(where: { $0.changeID == changeID }) {
            messages[i].reply = "已撤销 · " + (change.after?.title ?? "")
            messages[i].changeID = nil
            messages[i].writeFeedback = nil
            messages[i].clipNotice = nil
        }
    }

    mutating func addTask(_ title: String, to page: NotebookPage) throws {
        guard var text = page.content, text.html == nil, !title.notebookTrimmed.isEmpty, !title.contains(where: \.isNewline) else {
            throw HakoError(message: "请填写单行待办内容。")
        }
        if !text.body.isEmpty && !text.body.hasSuffix("\n") { text.body += "\n" }
        text.body += "- [ ] " + title.notebookTrimmed
        try write(page.id, revision: page.revision, text: text, source: .manual)
    }
}
