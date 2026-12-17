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

    let simple: [NotebookTodo]
    let modifiedToday: Int
    let remaining: Int
    let updates: [Update]
    let checklists: [Checklist]

    init(book: NotebookBook, today: Date, calendar: Calendar = .current) {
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
            let items = NotebookMarkdown(value.body).tasks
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
}

struct NotebookText: Codable, Equatable {
    var title: String
    var body: String
    // Rich notes keep a plain body for search, previews and history.
    private(set) var html: String?
    var format: NotebookContentFormat { html == nil ? .markdown : .html }
    var markdown: String { "# " + title + "\n\n" + body + "\n" }
    var valid: Bool {
        guard !title.notebookTrimmed.isEmpty, !title.contains(where: \.isNewline) else { return false }
        guard let html else { return true }
        return html.utf8.count <= 128_000 && html.range(of: #"<[a-zA-Z][^>]*>"#, options: .regularExpression) != nil
    }

    static func rich(title: String, source: String) throws -> Self {
        // Never round-trip the source through the static preview renderer.
        let preview = fragment(source).replacing(#/(?i)<img\b[^>]*?\ssrc\s*=\s*["'](images/ai-[^"']+)["'][^>]*>/#) { match in
            NotebookImage(path: String(match.1)) == nil ? String(match.0) : "<p>[AI 生成图片]</p>"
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

    static func hasOnlineResources(_ source: String) -> Bool {
        let fragment = Self.fragment(source)
        return fragment.localizedCaseInsensitiveContains("https://") &&
            fragment.contains(#/(?i)<(?:script|link|img|style|source)\b/#)
    }

    static func readerDocument(_ source: String, online: Bool = false) -> String {
        let remote = online ? " https:" : ""
        let connections = online ? "https:" : "'none'"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'\(remote); style-src 'unsafe-inline'\(remote); img-src data: blob: notebook-image:\(remote); media-src data: blob:; font-src data:\(remote); worker-src \(online ? "blob: https:" : "'none'"); base-uri 'none'; form-action 'none'; frame-src 'none'; connect-src \(connections)">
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

    private static let header = "<!doctype html>\n<meta charset=\"utf-8\">\n<h1>"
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
    var localCopy = false
    static let removed = "<!-- hako-notebook-removed -->\n"
    var format: NotebookContentFormat? { content?.format ?? changes.last?.before?.format }
    var file: String? { content?.file ?? (remoteText == nil ? nil : Self.removed) }
    var dirty: Bool { !localCopy && file != remoteText }
    var filename: String { id.uuidString.lowercased() + (format ?? .markdown).suffix }
}

enum NotebookMode: Codable, Equatable {
    case automatic, chat, page(UUID), reading(UUID), create

    var readOnly: Bool {
        switch self {
        case .chat, .reading: true
        default: false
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
    var searchSources: [WebSearchSource]?
    var drawing: NotebookDrawing?
    var thinking: String?
    var answeredLocally: Bool?
    var proposal: NotebookProposal?
    var todoProposal: NotebookTodoChange?
    var todoReceipt: NotebookTodoChange?
    var pageID: UUID?
    var changeID: UUID?
    var choices: [UUID] = []
    var skippedNote: Bool?
    var pending: Bool { drawing == nil && reply == nil && proposal == nil && todoProposal == nil && choices.isEmpty }

    var canRetarget: Bool { proposal != nil || !choices.isEmpty || skippedNote == true }

    func retargeted(to choice: NotebookMode) throws -> Self {
        guard canRetarget, !mode.readOnly, choice == .create || choice.targetID != nil && !choice.readOnly else {
            throw NotebookBook.stale
        }
        return Self(id: id, date: date, thread: thread, input: input, mode: choice,
                    newNoteFormat: newNoteFormat, photoCount: photoCount)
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

struct NotebookBook: Codable {
    var pages: [UUID: NotebookPage] = [:]
    var messages: [NotebookMessage] = []
    var head: String?
    private var todoList: NotebookTodos?
    var todos: NotebookTodos {
        get { todoList ?? NotebookTodos() }
        set { todoList = newValue }
    }

    var pendingFiles: Int { pages.values.filter(\.dirty).count + todos.dirtyYears.count }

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

    func search(_ query: String) -> [NotebookPage] {
        let key = query.notebookTrimmed
        return visible.filter { page in
            guard let text = page.content else { return false }
            return key.isEmpty || text.title.localizedCaseInsensitiveContains(key) || text.body.localizedCaseInsensitiveContains(key)
        }
    }

    var visible: [NotebookPage] {
        pages.values.filter { $0.content != nil }.sorted {
            $0.pinned == $1.pinned ? $0.updated > $1.updated : $0.pinned
        }
    }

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

    mutating func discardSuggestion(_ message: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }),
              messages[i].proposal != nil || !messages[i].choices.isEmpty else { throw Self.stale }
        messages[i].proposal = nil
        messages[i].choices = []
        messages[i].pageID = nil
        messages[i].skippedNote = true
        messages[i].reply = "本次未保存。"
    }

    mutating func stage(_ proposal: NotebookProposal, message: UUID) throws {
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
        }
    }

    mutating func revise(_ proposal: NotebookProposal, message: UUID, edited: NotebookText) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }), messages[i].proposal == proposal,
              proposal.revision == nil, proposal.text.html == nil, edited.html == nil, edited.valid else { throw Self.stale }
        messages[i].proposal = NotebookProposal(id: proposal.id, revision: nil, text: edited)
    }

    mutating func confirm(_ proposal: NotebookProposal, message: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == message }),
              messages[i].proposal == proposal, messages[i].reply == nil, !messages[i].mode.readOnly,
              pages[proposal.id]?.revision == proposal.revision else { throw Self.stale }
        let text = proposal.text
        let change = try write(proposal.id, revision: proposal.revision, text: text, source: .assistant, message: message)
        messages[i].changeID = change
        messages[i].pageID = proposal.id
        messages[i].reply = (proposal.revision == nil ? "已新建 · " : "已更新 · ") + text.title
        messages[i].proposal = nil
    }

    mutating func undo(_ id: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == id }),
              let pageID = messages[i].pageID, let change = pages[pageID]?.changes.last,
              change.id == messages[i].changeID, change.messageID == id else { throw Self.stale }
        try undoChange(change.id, in: pageID)
    }

    mutating func undoChange(_ changeID: UUID, in pageID: UUID) throws {
        guard let page = pages[pageID], let change = page.changes.first(where: { $0.id == changeID }) else { throw Self.stale }
        let restored = try page.reverting(change)
        try write(pageID, revision: page.revision, text: restored, source: .undo, message: change.messageID, reverses: changeID)
        if let i = messages.firstIndex(where: { $0.changeID == changeID }) {
            messages[i].reply = "已撤销 · " + (change.after?.title ?? "")
            messages[i].changeID = nil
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
