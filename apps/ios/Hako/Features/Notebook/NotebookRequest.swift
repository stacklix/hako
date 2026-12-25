import Foundation

/// Discovery and edits share a frozen snapshot. Listing never selects a write target.
struct NotebookRequest {
    let message: NotebookMessage
    let sharedMemory: String
    private var writingGuide: (directory: String, text: String)?
    var conversation: NotebookContext
    var toolSummary = ""
    private(set) var candidates: [UUID: NotebookPage]
    private(set) var target: NotebookPage?
    let readOnly: Bool
    let allowsSearch: Bool
    private(set) var simpleTasks = [NotebookTodo]()
    let webLinks: [URL]
    private let notebook: NotebookBook?
    var canDiscover: Bool { notebook != nil }

    // Scanning a large notebook must not block typing or scrolling on the main actor.
    @concurrent static func prepare(book: NotebookBook, message: NotebookMessage, sharedMemory: String) async throws -> Self {
        try Self(book: book, message: message, sharedMemory: sharedMemory)
    }

    init(book: NotebookBook, message: NotebookMessage, sharedMemory: String = "") throws {
        self.message = message
        self.sharedMemory = sharedMemory
        let input = message.input.notebookTrimmed
        readOnly = message.mode.readOnly || input.isEmpty
        allowsSearch = !input.isEmpty && message.webDisabled != true
        conversation = NotebookContext(book: book, message: message)
        let automatic = message.mode == .automatic
        notebook = automatic ? book : nil
        var links = NotebookWebClip.links(in: input)
        if allowsSearch, links.isEmpty {
            let earlier = book.messages.prefix { $0.id != message.id }
            for prior in earlier.reversed() where prior.thread == message.thread {
                guard prior.asksConfirmation != nil, prior.mode == message.mode, prior.webDisabled != true else { break }
                links = NotebookWebClip.links(in: prior.input)
                if !links.isEmpty { break }
            }
        }
        webLinks = allowsSearch ? links : []
        switch message.mode {
        case .chat, .create: candidates = [:]
        case .page(let id), .reading(let id):
            guard let page = book.pages[id], page.content != nil else { throw NotebookBook.stale }
            candidates = [id: page]
            target = page
        case .automatic:
            candidates = conversation.pages
        }
    }

    struct Directory {
        let pages: [NotebookPage]
        let text: String
    }

    @concurrent func discover(query: String, offset: Int) async throws -> Directory {
        guard let notebook, offset >= 0 else { throw NotebookBook.stale }
        try Task.checkCancellation()
        let found = notebook.search(query)
        try Task.checkCancellation()
        guard offset == 0 || offset < found.count else { throw NotebookBook.stale }
        let end = min(offset + 30, found.count)
        let pages = Array(found[offset..<end])
        let rows = pages.compactMap { page -> [String: String]? in
            guard let content = page.content else { return nil }
            var row = ["id": page.id.uuidString, "文件夹": page.folder, "标题": String(content.title.prefix(180)),
                       "格式": content.format.rawValue, "更新日期": NotebookDay.key(page.updated)]
            if !query.isEmpty, let match = content.body.range(of: query, options: .caseInsensitive) {
                let start = content.body.index(match.lowerBound, offsetBy: -40, limitedBy: content.body.startIndex) ?? content.body.startIndex
                row["匹配片段"] = String(content.body[start...].prefix(160))
            }
            return row
        }
        var result: [String: Any] = ["笔记": rows, "总数": found.count]
        if end < found.count { result["下一偏移"] = end }
        return Directory(pages: pages, text: NotebookContext.json(result))
    }

    mutating func include(_ directory: Directory) {
        for page in directory.pages { candidates[page.id] = page }
    }

    mutating func readNote(id: UUID, offset: Int) throws -> String {
        if offset == 0, candidates[id] == nil, let page = notebook?.pages[id], page.content != nil,
           sharedMemory.range(of: id.uuidString, options: .caseInsensitive) != nil {
            candidates[id] = page
        }
        guard let page = candidates[id], offset >= 0 else { throw NotebookBook.stale }
        if offset == 0 {
            target = page
            return NotebookContext.json(NotebookContext.note(page))
        }
        guard target?.id == id else { throw NotebookBook.stale }
        return try conversation.read(["field": "note", "id": id.uuidString, "offset": offset], candidates: candidates)
    }

    mutating func resumeClip(_ destination: NotebookWebClip.Destination) throws {
        guard !readOnly, let page = notebook?.pages[destination.id] ?? target,
              page.id == destination.id, page.revision == destination.revision,
              page.content != nil else { throw NotebookBook.stale }
        target = page
    }

    // A model-selected read of the frozen checklist, scoped to the user's selected mode.
    var canListTodos: Bool { canDiscover || message.mode.targetID != nil }

    @concurrent func listTodos(day: String, offset: Int) async throws -> (text: String, shown: [NotebookTodo]) {
        guard canListTodos, day.isEmpty || NotebookDay.date(day) != nil, offset >= 0 else { throw NotebookBook.stale }
        var rows = [[String: String]]()
        var simple = [NotebookTodo]()
        if let notebook {
            simple = notebook.todos.items.filter { !$0.done && (day.isEmpty || $0.day == day) }
            rows = simple.map { ["id": $0.id.uuidString, "日期": $0.day, "待办": $0.title] }
        }
        let pages = notebook?.visible ?? Array(candidates.values)
        for page in pages {
            try Task.checkCancellation()
            guard let content = page.content, content.html == nil else { continue }
            for item in NotebookMarkdown(content.body).tasks where !item.done {
                rows.append(["笔记": content.title, "日期": "未指定日期", "待办": item.title])
            }
        }
        guard offset < rows.count || offset == 0 else { throw NotebookBook.stale }
        let end = min(rows.count, offset + 40)
        var result: [String: Any] = ["未完成待办": Array(rows[offset..<end]), "总数": rows.count]
        if end < rows.count { result["下一偏移"] = end }
        return (NotebookContext.json(result), Array(simple.dropFirst(offset).prefix(40)))
    }

    mutating func includeTodos(_ tasks: [NotebookTodo]) {
        for item in tasks where !simpleTasks.contains(where: { $0.id == item.id }) { simpleTasks.append(item) }
    }

    func folderList(_ args: [String: Any]) throws -> String {
        guard let notebook, args.count == 1, let offset = args["offset"] as? Int, offset >= 0 else { throw NotebookBook.stale }
        let paths = notebook.folders.sorted()
        guard offset == 0 || offset < paths.count else { throw NotebookBook.stale }
        let end = min(offset + 40, paths.count)
        var result: [String: Any] = ["文件夹": Array(paths[offset..<end]), "总数": paths.count]
        if end < paths.count { result["下一偏移"] = end }
        return NotebookContext.json(result)
    }

    func organization(_ args: [String: Any]) throws -> NotebookOrganization {
        guard let notebook, !readOnly, args.count == 1,
              let rows = args["actions"] as? [[String: String]], (1...50).contains(rows.count) else { throw NotebookBook.stale }
        let invalid = HakoError(message: "请核对目录、笔记 ID 与操作参数。先创建目标文件夹，再移动笔记。")
        let actions = try rows.map { row -> NotebookOrganization.Action in
            guard let path = row["path"], let source = row["source"], row.count == 3,
                  NotebookFolder.valid(path), path.utf8.count <= 2048, path.split(separator: "/").count <= 32 else { throw invalid }
            switch row["action"] {
            case "create_folder" where source.isEmpty: return .create(path)
            case "move_folder": return .relocate(source, path)
            case "move_note":
                guard let id = UUID(uuidString: source), candidates[id]?.content != nil else { throw invalid }
                return .move(id, path)
            case "remove_empty_folder" where source.isEmpty: return .remove(path)
            default: throw invalid
            }
        }
        return try NotebookOrganization(actions: actions, book: notebook)
    }

    func choices(_ arguments: [String: Any]) throws -> [UUID] {
        guard canDiscover, !readOnly, let raw = arguments["ids"] as? [String], (2...3).contains(raw.count) else {
            throw NotebookBook.stale
        }
        let ids = raw.compactMap(UUID.init(uuidString:))
        guard Set(ids).count == raw.count, ids.allSatisfy({ candidates[$0] != nil }) else { throw NotebookBook.stale }
        return ids
    }

    // Freeze the guide for this turn, including prompt rebuilds after compaction.
    mutating func loadWritingGuide(from sync: NotebookSync) async throws {
        writingGuide = nil
        guard !readOnly, let text = try await sync.writingGuide() else { return }
        guard let directory = NotebookSync.normalizedDirectory(sync.directory) else {
            throw HakoError(message: "笔记目录无效。")
        }
        writingGuide = (directory, text)
    }

    var prompt: String { payload(includeHistory: true) }

    func payload(includeHistory: Bool) -> String {
        // Put reusable history before the new input, date and turn-specific constraints.
        var background: [String: Any] = [:]
        if let writingGuide {
            background["笔记写入规范"] = ["当前笔记本目录": writingGuide.directory,
                                      NotebookSync.writingGuideName: writingGuide.text]
        }
        if sharedMemory != NotebookMemoryFile.empty, !sharedMemory.notebookTrimmed.isEmpty {
            background["本笔记本共享记忆"] = sharedMemory
        }
        if let memory = conversation.memory {
            background["历史摘要"] = memory.summary
            background["已压缩轮次"] = memory.count
            background["会话ID"] = memory.thread.uuidString
        }
        var context: [String: Any] = ["当前消息": message.input]
        if !toolSummary.isEmpty { context["本轮较早工具摘要"] = toolSummary }
        if !conversation.newDraftIDs.isEmpty {
            context["可替换的新建草稿ID"] = conversation.newDraftIDs.map(\.uuidString)
        }
        context["新建格式"] = message.newNoteFormat?.rawValue ?? "自动"
        context["今天"] = NotebookDay.key(message.date)
        if let tomorrow = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: message.date) {
            context["明天"] = NotebookDay.key(tomorrow)
        }
        if !webLinks.isEmpty { context["可读取的用户链接"] = webLinks.map(\.absoluteString) }
        if let count = message.photoCount { context["当前图片数"] = count }
        if message.mode == .create { context["用户选择"] = "新建一篇，不更新已有笔记" }
        if let page = target {
            context.merge(NotebookContext.note(page)) { _, value in value }
            context["指定此篇"] = message.mode.targetID == page.id
        }
        var parts = [[String: Any]]()
        if !background.isEmpty { parts.append(background) }
        if includeHistory && !conversation.history.isEmpty { parts.append(["最近对话": conversation.history]) }
        parts.append(context)
        return NotebookContext.json(parts)
    }

    // A polite question can propose an illustration. Only the user's confirmation can dispatch it.
    var drawingDestinations: [String] {
        guard !readOnly else { return ["chat"] }
        var options = ["chat"]
        if target != nil { options.append("current") }
        if message.mode.targetID == nil { options.append("new") }
        return options
    }

    func drawing(_ arguments: [String: Any]) throws -> NotebookDrawing {
        let invalid = HakoError(message: "无法确定配图位置，请指定笔记后重试。")
        guard !message.input.notebookTrimmed.isEmpty, let prompt = arguments["prompt"] as? String,
              let destination = arguments["destination"] as? String, drawingDestinations.contains(destination)
        else { throw invalid }
        var drawing = try NotebookDrawing(prompt: prompt)
        switch destination {
        case "current":
            guard let page = target, let content = page.content, let revision = page.revision else { throw invalid }
            drawing.destination = .init(id: page.id, revision: revision, title: content.title, format: content.format)
        case "new":
            guard let title = (arguments["title"] as? String)?.notebookTrimmed,
                  !title.isEmpty, !title.contains(where: \.isNewline) else { throw invalid }
            drawing.destination = .init(id: UUID(), revision: nil, title: title, format: message.newNoteFormat ?? .markdown)
        default: break
        }
        return drawing
    }

    func todoChange(name: String, arguments: [String: Any]) throws -> NotebookTodoChange {
        let invalid = HakoError(message: "请明确待办内容和日期后重试。")
        guard message.mode == .automatic, !readOnly else { throw invalid }
        if name == "add_todo", let title = arguments["title"] as? String, let day = arguments["date"] as? String {
            let item = NotebookTodo(day: day, title: title.notebookTrimmed)
            guard item.valid, !title.contains(where: \.isNewline) else { throw invalid }
            return NotebookTodoChange(before: nil, after: item)
        }
        guard name == "complete_todo", let raw = arguments["id"] as? String,
              let item = simpleTasks.first(where: { $0.id == UUID(uuidString: raw) }) else { throw invalid }
        var completed = item
        completed.done = true
        return NotebookTodoChange(before: item, after: completed)
    }

    /// Resolve every edit against the exact source exposed by read_note.
    private func editedBody(_ content: NotebookText, edits: [[String: String]]) throws -> String {
        let original = content.editableBody
        var replacements = [(range: Range<String.Index>, after: String)]()
        var additions = [String]()
        for edit in edits {
            guard edit.count == 2, let before = edit["before"], let after = edit["after"], before != after else {
                throw HakoError(message: "请用 before 和 after 提供实际变更。")
            }
            if before.isEmpty {
                guard !after.notebookTrimmed.isEmpty else { throw HakoError(message: "追加内容不能为空。") }
                additions.append(after)
                continue
            }
            guard let range = original.range(of: before, options: .literal),
                  range == original.range(of: before, options: [.literal, .backwards]) else {
                throw HakoError(message: "请核对正文源码，before 必须唯一匹配，可包含相邻内容。")
            }
            replacements.append((range, after))
        }
        var body = ""
        var cursor = original.startIndex
        for replacement in replacements.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard cursor <= replacement.range.lowerBound else {
                throw HakoError(message: "修改范围重叠，请合并为一处修改。")
            }
            body += original[cursor..<replacement.range.lowerBound]
            body += replacement.after
            cursor = replacement.range.upperBound
        }
        body += original[cursor...]
        if !additions.isEmpty {
            // Imported HTML may be a whole document rather than a fragment.
            let end = content.format == .html
                ? body.range(of: #"(?i)</(?:body|html)\s*>\s*(?:</html\s*>\s*)?\z"#, options: .regularExpression)?.lowerBound
                : nil
            let insertion = end ?? body.endIndex
            var extra = ""
            for addition in additions {
                let previous = extra.last ?? body[..<insertion].last
                if previous?.isNewline == false && addition.first?.isNewline == false { extra += "\n" }
                extra += addition
            }
            body.insert(contentsOf: extra, at: insertion)
        }
        return body
    }

    func proposal(name: String, arguments: [String: Any]) throws -> NotebookProposal {
        let invalid = HakoError(message: "未能准确定位要修改的内容。请指定笔记或补充说明后重试。")
        guard !readOnly else { throw invalid }
        func newDraft(_ text: NotebookText) throws -> NotebookProposal {
            let ids = conversation.newDraftIDs
            if ids.isEmpty && arguments["replaces"] == nil || arguments["replaces"] as? String == "" {
                return NotebookProposal(id: UUID(), revision: nil, text: text)
            }
            guard let raw = arguments["replaces"] as? String, let id = UUID(uuidString: raw), ids.contains(id)
            else { throw HakoError(message: "修改未保存的新建草稿时，replaces 填原草稿ID，独立新建填空字符串。") }
            return NotebookProposal(id: id, revision: nil, text: text)
        }
        if name == "create_note" {
            guard message.mode.targetID == nil, let raw = arguments["format"] as? String,
                  let format = NotebookContentFormat.allCases.first(where: { $0.toolValue == raw }),
                  message.newNoteFormat == nil || message.newNoteFormat == format,
                  let title = (arguments["title"] as? String)?.notebookTrimmed,
                  let body = arguments["body"] as? String else { throw invalid }
            let text = format == .html ? try NotebookText.generatedRich(title: title, source: body)
                : NotebookText(title: title, body: body.notebookTrimmed)
            guard text.valid else { throw invalid }
            var draft = try newDraft(text)
            if let raw = arguments["folder"] {
                guard let path = raw as? String, NotebookFolder.valid(path),
                      path.utf8.count <= 2048, path.split(separator: "/").count <= 32 else { throw invalid }
                draft.folder = path.isEmpty ? nil : path
            } else {
                draft.folder = conversation.draftFolders[draft.id]
            }
            return draft
        }
        guard name == "edit_note", let page = target, let content = page.content,
              arguments.keys.allSatisfy({ $0 == "title" || $0 == "edits" }),
              let edits = arguments["edits"] as? [[String: String]],
              edits.count <= 20 else { throw invalid }
        let title = (arguments["title"] as? String)?.notebookTrimmed ?? content.title
        let body = try editedBody(content, edits: edits)
        let text: NotebookText
        if let html = content.html {
            text = html.hasPrefix(NotebookText.appearance)
                ? try .generatedRich(title: title, source: body)
                : try .rich(title: title, source: body)
        } else {
            text = NotebookText(title: title, body: body)
        }
        guard text.valid, text != content else { throw invalid }
        return NotebookProposal(id: page.id, revision: page.revision, text: text)
    }
}
