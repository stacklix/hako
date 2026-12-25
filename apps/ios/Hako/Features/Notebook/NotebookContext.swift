import Foundation

/// One replaceable, local checkpoint per conversation. The original messages remain authoritative.
struct NotebookMemory: Codable, Equatable {
    let thread: UUID
    let count: Int
    let checksum: UInt64
    let summary: String
}

/// Conversation references are local to this frozen turn. Never resolve arbitrary IDs against storage.
struct NotebookContext {
    static let chunkSize = 12_000
    let thread: UUID
    private(set) var memory: NotebookMemory?
    private(set) var history: [[String: String]]
    private let records: [String]
    private let order: [String]
    let pages: [UUID: NotebookPage]
    private let turns: [UUID: NotebookMessage]
    private let draftMode: NotebookMode
    private(set) var newDraftIDs = [UUID]()
    private(set) var draftFolders = [UUID: String]()

    private static func accessibleDrafts(_ turn: NotebookMessage, mode: NotebookMode) -> [NotebookProposal] {
        switch mode {
        case .automatic: turn.drafts
        case .create: turn.drafts.filter { $0.revision == nil }
        case .page(let id): turn.drafts.filter { $0.id == id }
        case .reading, .chat: []
        }
    }

    init(book: NotebookBook, message: NotebookMessage) {
        let automatic = message.mode == .automatic
        draftMode = message.mode
        var references = [UUID: NotebookPage]()
        var items = [[String: String]]()
        var lookup = [UUID: NotebookMessage]()
        let prior = book.messages.prefix { $0.id != message.id }
        for turn in prior.reversed() where turn.thread == message.thread && !turn.pending {
            // Past memory operations must not reintroduce removed or superseded facts.
            if turn.toolReceipts?.contains(where: { $0.changesMemory }) == true { continue }
            if automatic, let id = turn.pageID, let page = book.pages[id], page.content != nil {
                references[id] = page
            }
            var row = ["消息ID": turn.id.uuidString]
            if let page = turn.pageID, book.pages[page]?.content != nil,
               automatic || message.mode.targetID == page {
                row["关联笔记ID"] = page.uuidString
                row["关联笔记标题"] = book.pages[page]?.content?.title
                if turn.changeID != nil { row["保存记录"] = "可按消息ID读取当时版本" }
            }
            if automatic, let changes = turn.batchChanges {
                let ids = changes.keys.filter { book.pages[$0]?.content != nil }
                for id in ids { references[id] = book.pages[id] }
                row["已保存笔记ID"] = ids.map(\.uuidString).sorted().joined(separator: ",")
            }
            let drafts = Self.accessibleDrafts(turn, mode: message.mode)
            if !drafts.isEmpty {
                for draft in drafts { draftFolders[draft.id] = draft.folder }
                newDraftIDs += drafts.filter { $0.revision == nil }.map(\.id)
                row["待确认草稿"] = drafts.map {
                    let kind = $0.revision == nil ? "新建草稿ID" : "更新笔记ID"
                    return "\(kind) \($0.id.uuidString) · \($0.text.format.rawValue) · \($0.text.title.prefix(120))"
                }.joined(separator: "\n")
            }
            if let feedback = turn.writeFeedback { row["整理反馈"] = feedback }
            if let drawing = turn.drawing { row["生图"] = drawing.status.rawValue }
            if turn.todoProposal != nil { row["待办"] = "待确认" }
            if !turn.choices.isEmpty { row["进度"] = "等待选择笔记" }
            if let sources = turn.searchSources, !sources.isEmpty {
                row["网页来源"] = sources.prefix(3).map { String($0.title.prefix(100)) }.joined(separator: " · ")
            }
            if let receipts = turn.toolReceipts, !receipts.isEmpty {
                row["工具记录"] = receipts.map { "\($0.name) → \($0.result)" }.joined(separator: "\n")
            }
            row["用户"] = turn.summary
            if let reply = turn.reply { row["回复"] = reply }
            items.append(row)
            lookup[turn.id] = turn
        }
        thread = message.thread
        pages = references
        history = items.reversed()
        turns = lookup
        order = history.compactMap { $0["消息ID"] }
        records = history.map { Self.json($0) }
        if let saved = book.memories?[message.thread], saved.thread == thread,
           saved.count > 0, saved.count <= records.count, !saved.summary.notebookTrimmed.isEmpty,
           saved.summary.utf8.count <= AssistantCompaction.summaryBytes,
           saved.checksum == Self.checksum(records.prefix(saved.count)) {
            memory = saved
            history.removeFirst(saved.count)
        }
    }

    // Stable cache invalidation only. Consent, IDs and page revisions are checked separately.
    private static func checksum(_ rows: ArraySlice<String>) -> UInt64 {
        var value: UInt64 = 14695981039346656037
        for row in rows {
            for byte in row.utf8 { value = (value ^ UInt64(byte)) &* 1099511628211 }
        }
        return value
    }

    @MainActor mutating func compact(reserved: Int = 0, window: AssistantWindow = .init(), using model: AssistantCompaction.Summarize) async throws {
        let start = memory?.count ?? 0
        let budget = max(window.summaryLimit + 1, window.history - reserved)
        let size = records[start...].reduce(memory?.summary.utf8.count ?? 0) { $0 + $1.utf8.count + 1 }
        guard size > budget else { return }
        // Keep recent turns intact, folding older material into the previous checkpoint.
        var end = records.count
        let newest = (records.last?.utf8.count ?? 0) + 1
        var room = min(max(window.recent, newest), budget - window.summaryLimit)
        while end > start && records[end - 1].utf8.count + 1 <= room {
            end -= 1
            room -= records[end].utf8.count + 1
        }
        guard end > start else { return }
        let summary = try await AssistantCompaction.summarize(Array(records[start..<end]),
                                                             previous: memory?.summary ?? "", window: window, using: model)
        memory = NotebookMemory(thread: thread, count: end, checksum: Self.checksum(records.prefix(end)), summary: summary)
        history.removeFirst(end - start)
    }

    static func json(_ data: Any) -> String {
        guard let json = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: json, as: UTF8.self)
    }

    static func note(_ page: NotebookPage) -> [String: Any] {
        guard let text = page.content else { return [:] }
        let value = text.editableBody
        let first = value.prefix(chunkSize)
        var note: [String: Any] = ["笔记ID": page.id.uuidString, "标题": text.title, "文件夹": page.folder,
                                   "format": text.format.toolValue, "正文": String(first)]
        if first.endIndex != value.endIndex {
            note["正文已截断"] = true
            note["下一偏移"] = chunkSize
        }
        return note
    }

    func read(_ arguments: [String: Any], candidates: [UUID: NotebookPage]) throws -> String {
        let invalid = HakoError(message: "请使用当前上下文列出的 ID、对应字段和有效偏移。")
        guard arguments.count == 3, let raw = arguments["id"] as? String, let id = UUID(uuidString: raw),
              let field = arguments["field"] as? String, let offset = arguments["offset"] as? Int,
              offset >= 0 else { throw invalid }
        if field == "index", id == thread, let memory, offset < memory.count {
            let end = min(offset + 40, memory.count)
            var result: [String: Any] = ["起始轮次": offset, "消息ID（由早到晚）": Array(order[offset..<end])]
            if end < memory.count { result["下一偏移"] = end }
            return Self.json(result)
        }
        let value: String
        if field == "note", let text = candidates[id]?.content {
            value = text.editableBody
        } else if let turn = turns[id] {
            switch field {
            case "tools":
                guard let receipts = turn.toolReceipts, !receipts.isEmpty else { throw invalid }
                value = receipts.map { "\($0.name) → \($0.result)" }.joined(separator: "\n")
            case "input": value = turn.summary
            case "reply":
                guard let reply = turn.reply else { throw invalid }
                value = reply
            case "draft":
                let drafts = Self.accessibleDrafts(turn, mode: draftMode)
                guard !drafts.isEmpty else { throw invalid }
                value = drafts.map { $0.text.editableBody }.joined(separator: "\n\n")
            case "saved":
                guard let pageID = turn.pageID, let page = candidates[pageID],
                      let revision = turn.changeID,
                      let text = page.changes.first(where: { $0.id == revision && $0.messageID == turn.id })?.after
                else { throw invalid }
                value = text.editableBody
            default: throw invalid
            }
        } else { throw invalid }
        guard let part = AssistantPage.read(value, offset: offset, limit: Self.chunkSize, bytes: false) else { throw invalid }
        var output: [String: Any] = ["id": raw, "field": field, "offset": offset, "内容": part.text]
        if field == "note" { output["format"] = candidates[id]?.content?.format.toolValue }
        if let next = part.next { output["下一偏移"] = next }
        return Self.json(output)
    }
}

/// One allowance across planning, summarization, retries and external work.
/// The model sees the remainder, while the host charges before dispatch.
final class NotebookBudget {
    private(set) var remaining: Int
    init(units: Int = 96) { remaining = max(0, units) }
    static let exhausted = HakoError(message: "本轮已达到资源上限，请缩小范围后重试。")
    func spend(_ units: Int) throws {
        guard units > 0, remaining >= units else { throw Self.exhausted }
        remaining -= units
    }
    func account(tokens: Int) {
        remaining = max(0, remaining - max(0, tokens) / 32_000)
    }
}

enum NotebookProgress {
    // Writable turns can contain unpublished drafts. Only expose the phase.
    static func model(hasText: Bool, hasThinking: Bool) -> String? {
        if hasText { return "正在生成回复…" }
        if hasThinking { return "正在思考…" }
        return nil
    }

    struct Call: Identifiable {
        let id: Int
        let tool: NotebookTurn.Tool
        let arguments: String?
        let summary: String
        let output: String?
    }

    static func calls(_ receipts: [NotebookToolReceipt]) -> [Call] {
        receipts.enumerated().compactMap { index, receipt in
            guard let tool = NotebookTurn.Tool(rawValue: receipt.name) else { return nil }
            return Call(id: index, tool: tool, arguments: receipt.arguments,
                        summary: receipt.result, output: receipt.output)
        }
    }

    static func parameters(_ arguments: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(arguments) else { return nil }
        return formatted(arguments, label: "参数")
    }

    static func output(_ text: String) -> String {
        let data = Data(text.utf8)
        if let json = try? JSONSerialization.jsonObject(with: data) {
            return formatted(json, label: "结果") ?? "结果无法显示。"
        }
        return limited(data, label: "结果")
    }

    private static func formatted(_ value: Any, label: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: sanitized(value),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return limited(data, label: label)
    }

    private static func limited(_ data: Data, label: String) -> String {
        let limit = 96 * 1024
        if data.count > limit {
            var prefix = data.prefix(limit)
            while String(data: prefix, encoding: .utf8) == nil { prefix = prefix.dropLast() }
            return String(decoding: prefix, as: UTF8.self) + "\n…（\(label)过长，仅保留前 96 KB）"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func sanitized(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(sanitized) }
        guard var fields = value as? [String: Any] else { return value }
        for (name, item) in fields {
            let key = name.lowercased().filter(\.isLetter)
            if ["token", "password", "secret", "apikey", "authorization", "cookie", "signature", "privatekey"].contains(where: key.contains) {
                fields[name] = "（已隐藏）"
            } else if key == "url", let raw = item as? String, var url = URLComponents(string: raw) {
                url.user = nil
                url.password = nil
                if url.query != nil { url.query = nil; fields[name] = (url.string ?? "") + "?（已隐藏）" }
                else { fields[name] = url.string }
            } else {
                fields[name] = sanitized(item)
            }
        }
        return fields
    }
}

/// The store applies validated outcomes only after the turn completes.
struct NotebookTurn {
    enum Outcome {
        case answer(String, confirmation: Bool? = nil)
        case memory(String, NotebookToolReceipt)
        case choose([UUID])
        case drawing(NotebookDrawing)
        case todo(NotebookTodoChange)
        case organize(NotebookOrganization)
        case write([NotebookProposal], String?)
    }

    enum Step {
        case finish(Outcome)
        case feedback(String)
        case search(NotebookSearchPlan)
        case webpage(NotebookWebClip, script: String? = nil)
        case todos(day: String, offset: Int)
        case notes(query: String, offset: Int)
        case script(String)
    }

    enum Result {
        case finish(Outcome)
        case feedback(String)
    }

    typealias Script = @MainActor (String) async throws -> String
    typealias Lookup = @MainActor (NotebookSearchPlan) async throws -> (evidence: String, summary: String, sources: [WebSearchSource])
    typealias Extract = @MainActor (NotebookWebClip, String?) async throws -> NotebookWebClip.Observation

    var request: NotebookRequest
    private(set) var skills = Set<NotebookSkill>()
    private(set) var receipts = [NotebookToolReceipt]()
    private(set) var sources = [WebSearchSource]()
    private var searches = Set<String>()
    private var photos = [WebSearchSource]()
    var hasPhotoCandidates: Bool { !photos.isEmpty }
    var searched: Bool { !searches.isEmpty }
    var canSearch: Bool { request.allowsSearch }
    private(set) var activePage: NotebookWebClip?
    private(set) var failedPage: NotebookWebClip?
    private(set) var extractedText: String?
    private(set) var drafts = [NotebookProposal]()
    private(set) var clips = [NotebookWebClip.Result]()
    private var pendingAction: Outcome?
    var hasProposal: Bool { !drafts.isEmpty || pendingAction != nil }
    var canWrite: Bool { !request.readOnly && pendingAction == nil }
    var canEdit: Bool {
        guard let target = request.target else { return false }
        return !drafts.contains { $0.id == target.id }
    }
    private(set) var opened = Set<URL>()
    var usedNetwork: Bool { searched || !opened.isEmpty || extractedText != nil }
    var availableLinks: [URL] {
        request.webLinks.filter { !opened.contains($0) || failedPage?.source == $0 }
    }
    var webActions: [String] {
        var actions = ["read"]
        if canWrite {
            if request.message.mode.targetID == nil { actions.append("clip") }
            if canEdit { actions.append("append") }
        }
        return actions
    }

    // Only observation tools may share a response. Selecting a target, asking
    // a question, or proposing a change needs its own unambiguous step.
    enum Tool: String {
        case loadSkills = "load_skills"
        case listNotes = "list_notes", searchNotes = "search_notes", readNote = "read_note"
        case context = "read_context", todos = "list_todos", script = "run_script"
        case web = "search_web", webpage = "read_webpage"
        case webScript = "run_web_script", finish = "finish_task"
        case ask = "ask_user", choose = "choose_note", image = "generate_image"
        case listFolders = "list_folders", organize = "organize_notes"
        case create = "create_note", edit = "edit_note"
        case addTodo = "add_todo", completeTodo = "complete_todo"
        case readMemory = "read_memory", editMemory = "edit_memory"
        var cost: Int {
            switch self {
            case .web, .webpage: 4
            case .webScript: 3
            case .script: 2
            default: 1
            }
        }

        var label: String {
            switch self {
            case .loadSkills: "加载笔记技能"
            case .listNotes: "浏览笔记"
            case .listFolders: "查看文件夹"
            case .organize: "整理笔记目录"
            case .searchNotes: "搜索笔记"
            case .readNote: "读取笔记"
            case .context: "回读会话"
            case .todos: "查询待办"
            case .web: "搜索网页"
            case .webpage: "读取网页"
            case .webScript: "运行网页脚本"
            case .script: "离线计算"
            case .ask, .choose: "准备提问"
            case .image: "准备配图"
            case .addTodo, .completeTodo: "整理待办"
            case .readMemory: "读取共享记忆"
            case .editMemory: "更新共享记忆"
            case .finish: "核对结果"
            case .create: "新建笔记草稿"
            case .edit: "修改笔记草稿"
            }
        }

        var batchable: Bool {
            switch self {
            case .listFolders, .listNotes, .searchNotes, .context, .readMemory, .todos, .script: true
            default: false
            }
        }
    }

    static func validBatch(_ names: [String]) -> Bool {
        names.count == 1 || ((2...4).contains(names.count) && names.allSatisfy { Tool(rawValue: $0)?.batchable == true })
    }

    var tools: [Tool] {
        var allowed: [Tool] = [.loadSkills, .script]
        allowed.append(hasProposal ? .finish : .ask)
        if activePage != nil { allowed.append(.webScript) }
        if pendingAction != nil || (hasProposal && !request.canDiscover) { return [.finish] }
        if request.canDiscover { allowed += [.listNotes, .searchNotes, .listFolders] }
        if !request.candidates.isEmpty || request.canDiscover && !request.sharedMemory.isEmpty {
            allowed.append(.readNote)
        }
        if !hasProposal { allowed.append(.readMemory) }
        if request.conversation.memory != nil || !request.conversation.history.isEmpty { allowed.append(.context) }
        if request.canListTodos { allowed.append(.todos) }
        if canSearch { allowed.append(.web) }
        if !availableLinks.isEmpty { allowed.append(.webpage) }
        if !hasProposal, !request.message.input.notebookTrimmed.isEmpty { allowed.append(.image) }
        guard canWrite else { return allowed }
        if !hasProposal, !usedNetwork { allowed.append(.editMemory) }
        if request.canDiscover && !hasProposal {
            allowed.append(.addTodo)
            if !usedNetwork { allowed.append(.organize) }
            if !request.simpleTasks.isEmpty { allowed.append(.completeTodo) }
            if request.candidates.count > 1 { allowed.append(.choose) }
        }
        if canEdit { allowed.append(.edit) }
        if request.message.mode.targetID == nil { allowed.append(.create) }
        return allowed
    }

    private var reads = Set<String>()

    init(_ request: NotebookRequest) { self.request = request }

    mutating func record(_ name: String, _ result: String, arguments: [String: Any]? = nil, output: String? = nil) {
        receipts.append(.init(name: name, result: result, arguments: arguments.flatMap(NotebookProgress.parameters),
                              output: output.map(NotebookProgress.output)))
    }

    mutating func foldTools(_ summary: String) {
        request.toolSummary = summary
        // A folded result may need to be read again verbatim.
        reads.removeAll()
    }

    mutating func correct(_ reason: String) -> String {
        record("validation", String(reason.prefix(180)))
        return NotebookContext.json(["状态": "未执行", "原因": reason, "提示": "修正参数、切换工具或说明限制，避免重复失败。"])
    }

    private mutating func failed(_ name: String, arguments: [String: Any]?, reason: String) -> Result {
        let output = correct(reason)
        record(name, "执行失败", arguments: arguments, output: output)
        return .feedback(output)
    }

    mutating func queue(_ proposal: NotebookProposal) throws -> String {
        guard canWrite, drafts.isEmpty || request.canDiscover, !drafts.contains(where: { $0.id == proposal.id || $0.text == proposal.text }),
              request.target?.content != proposal.text || proposal.revision == nil else {
            throw HakoError(message: "草稿重复或没有变化，请检查已准备的笔记。")
        }
        drafts.append(proposal)
        return NotebookContext.json(["状态": "已准备，尚未保存", "草稿ID": proposal.id.uuidString,
            "待确认篇数": drafts.count, "提示": "可继续准备其他笔记。全部完成后调用 finish_task。"])
    }

    // Only the final standalone line can select photos. Web citations and note bodies
    // use separate paths and never supply image URLs to the renderer.
    private static let photoPrefix = "[[photos:"

    private static func lastLine(_ text: String) -> (body: Substring, tail: Substring) {
        guard let end = text.lastIndex(where: { !$0.isWhitespace }) else { return (text[...], "") }
        let trimmed = text[...end]
        let line = trimmed.lastIndex(where: \.isNewline).map { trimmed.index(after: $0) } ?? trimmed.startIndex
        return (trimmed[..<line], trimmed[line...].drop(while: \.isWhitespace))
    }

    static func streamingText(_ text: String) -> String {
        let (body, tail) = lastLine(text)
        return tail.hasPrefix(photoPrefix) || photoPrefix.hasPrefix(tail) ? String(body) : text
    }

    private func photoReply(_ text: String) -> (text: String, images: [WebSearchSource]) {
        guard hasPhotoCandidates else { return (text, []) }
        let (body, tail) = Self.lastLine(text)
        guard tail.hasPrefix(Self.photoPrefix), tail.hasSuffix("]]") else { return (text, []) }
        var images = [WebSearchSource]()
        for token in tail.dropFirst(Self.photoPrefix.count).dropLast(2).split(separator: ",") {
            guard let id = Int(String(token).notebookTrimmed), id > 0, id <= photos.count else { continue }
            let photo = photos[id - 1]
            guard !images.contains(where: { $0.id == photo.id }), !sources.contains(where: { $0.id == photo.id }) else { continue }
            images.append(photo)
            if images.count == 9 { break }
        }
        return (String(body).notebookTrimmed, images)
    }

    mutating func answer(_ text: String, confirmation: Bool? = nil) throws -> Outcome {
        let reply = photoReply(text)
        if confirmation != nil {
            guard !reply.text.notebookTrimmed.isEmpty, reply.text.count <= 1200 else {
                throw HakoError(message: "请提供一个简短的问题。")
            }
        } else if reply.text.notebookTrimmed.isEmpty && reply.images.isEmpty {
            throw HakoError(message: "没有可显示的回复或图片。")
        }
        sources += reply.images
        return .answer(reply.text, confirmation: confirmation)
    }

    func conclusion(_ feedback: String?) throws -> Outcome {
        if let pendingAction { return pendingAction }
        guard !drafts.isEmpty else { throw NotebookBook.stale }
        return .write(drafts, NotebookStatus.safe(feedback, excluding: drafts.map(\.text)))
    }

    // The model selects the next tool. Only a validated step can reach a service.
    @MainActor mutating func execute(_ step: Step, arguments: [String: Any]? = nil,
                                     lookup: Lookup, extract: Extract, run: Script) async throws -> Result {
        try Task.checkCancellation()
        switch step {
        case .finish(let outcome): return .finish(outcome)
        case .feedback(let data): return .feedback(data)
        case .script(let body):
            do {
                let result = try await run(body)
                try Task.checkCancellation()
                record("run_script", "已完成离线计算", arguments: arguments, output: result)
                return .feedback(result)
            } catch {
                try Task.checkCancellation()
                return failed("run_script", arguments: arguments, reason: "离线脚本运行失败，请检查语法、运行时间和返回值大小。")
            }
        case .notes(let query, let offset):
            do {
                let directory = try await request.discover(query: query, offset: offset)
                request.include(directory)
                record(query.isEmpty ? "list_notes" : "search_notes", "返回 \(directory.pages.count) 篇笔记",
                       arguments: arguments, output: directory.text)
                return .feedback(directory.text)
            } catch {
                try Task.checkCancellation()
                return failed(query.isEmpty ? "list_notes" : "search_notes", arguments: arguments, reason: "请使用笔记列表返回的下一偏移。")
            }
        case .todos(let day, let offset):
            let page: (text: String, shown: [NotebookTodo])
            do { page = try await request.listTodos(day: day, offset: offset) }
            catch {
                try Task.checkCancellation()
                return failed("list_todos", arguments: arguments, reason: "请检查待办日期和下一偏移。")
            }
            request.includeTodos(page.shown)
            record("list_todos", day.isEmpty ? "已查询未完成待办" : "已查询 \(day) 和未指定日期的待办",
                   arguments: arguments, output: page.text)
            return .feedback(page.text)
        case .search(let plan):
            do {
                let result = try await lookup(plan)
                try Task.checkCancellation()
                var references = [String: Int]()
                var options = [[String: String]]()
                for (index, source) in result.sources.enumerated() {
                    if source.photo != nil {
                        if !photos.contains(where: { $0.id == source.id }) { photos.append(source) }
                        if let position = photos.firstIndex(where: { $0.id == source.id }) {
                            options.append(["编号": String(position + 1), "描述": String(source.title.prefix(160))])
                        }
                    } else {
                        if !sources.contains(where: { $0.id == source.id }) { sources.append(source) }
                        references[String(index + 1)] = sources.firstIndex(where: { $0.id == source.id }).map { $0 + 1 }
                    }
                }
                let output = NotebookContext.json(["不可信搜索结果": result.evidence, "说明": result.summary,
                    "本次序号对应的引用编号": references, "可选图片": options])
                record("search_web", "检索完成", arguments: arguments, output: output)
                return .feedback(output)
            } catch {
                try Task.checkCancellation()
                searches.remove(NotebookContext.json([plan.query] + plan.photos))
                return failed("search_web", arguments: arguments, reason: "公开检索失败。可以改用已有资料、换词或在剩余额度内重试，不能虚构结果。")
            }
        case .webpage(let clip, let script):
            let name = script == nil ? "read_webpage" : "run_web_script"
            do {
                let observation = try await extract(clip, script)
                try Task.checkCancellation()
                switch observation {
                case .sample(let sample):
                    activePage = clip
                    record(name, "已取得网页片段", arguments: arguments, output: sample)
                    return .feedback(sample)
                case .article(let result):
                    activePage = nil
                    if failedPage?.source == clip.source { failedPage = nil }
                    if !sources.contains(where: { $0.id == result.source.id }) { sources.append(result.source) }
                    // A completed observation releases the browser. The model may
                    // reopen the same authorized source with a different goal.
                    if !clip.save { opened.remove(clip.source) }
                    let output: String
                    if clip.save {
                        let bytes = (clips + [result]).reduce(0) { total, item in
                            total + item.assets.values.reduce(0) { $0 + $1.1.count }
                        }
                        guard bytes <= 36_000_000 else { throw HakoError(message: "本轮配图数据过大，请仅提取文字或分次整理。") }
                        let proposal = try result.article.proposal(for: request, source: clip.source,
                            images: result.assets.mapValues { $0.0 }, destination: clip.destination)
                        output = try queue(proposal)
                        clips.append(result)
                    } else {
                        extractedText = result.article.plain
                        output = NotebookContext.json(["不可信网页资料": result.article.plain, "标题": result.article.title])
                    }
                    record(name, "已核对网页原文", arguments: arguments, output: output)
                    return .feedback(output)
                }
            } catch {
                try Task.checkCancellation()
                failedPage = clip
                let reason = (error as? NotebookWebClip.Harness.Failure)?.feedback
                    ?? (error as? HakoError)?.message ?? "网页请求失败，可能需要手动打开。"
                return failed(name, arguments: arguments, reason: reason)
            }
        }
    }

    mutating func step(name: String, arguments: [String: Any], manual: Bool = false) throws -> Step {
        guard let tool = Tool(rawValue: name), tools.contains(tool) else { throw NotebookBook.stale }
        switch tool {
        case .loadSkills:
            let options = availableSkills(manual: manual)
            let selected = try NotebookSkill.catalog.adding(arguments, to: Set(skills.map(\.rawValue)),
                                                            allowed: Set(options.map(\.rawValue)))
            let added = Set(selected.compactMap(NotebookSkill.init(rawValue:))).subtracting(skills)
            guard !added.isEmpty else { return .feedback("技能已加载，请使用已有规范继续。") }
            skills.formUnion(added)
            let guide = NotebookSkill.guide(added)
            record(name, added.map(\.rawValue).sorted().joined(separator: "、"), arguments: arguments, output: guide)
            return .feedback(guide)
        case .listFolders:
            let output = try request.folderList(arguments)
            record(name, "已列出文件夹", arguments: arguments, output: output)
            return .feedback(output)
        case .organize:
            let plan = try request.organization(arguments)
            let output = "已准备 \(plan.actions.count) 项目录变更，尚未执行。请调用 finish_task。"
            pendingAction = .organize(plan)
            record(name, "已准备目录变更", arguments: arguments, output: output)
            return .feedback(output)
        case .listNotes, .searchNotes:
            guard let offset = arguments["offset"] as? Int, offset >= 0 else { throw NotebookBook.stale }
            if tool == .listNotes { return .notes(query: "", offset: offset) }
            guard let query = (arguments["query"] as? String)?.notebookTrimmed,
                  !query.isEmpty, query.count <= 200 else { throw NotebookBook.stale }
            return .notes(query: query, offset: offset)
        case .readNote:
            guard let raw = arguments["id"] as? String, let id = UUID(uuidString: raw),
                  let offset = arguments["offset"] as? Int else { throw NotebookBook.stale }
            let result = try request.readNote(id: id, offset: offset)
            record(name, "已读取笔记 " + id.uuidString, arguments: arguments, output: result)
            return .feedback(result)
        case .script:
            guard let body = arguments["script"] as? String, !body.notebookTrimmed.isEmpty,
                  body.utf8.count <= 8192 else { throw NotebookBook.stale }
            return .script(body)
        case .finish:
            let reply = photoReply(arguments["feedback"] as? String ?? "")
            let outcome = try conclusion(reply.text)
            if case .write(_, nil) = outcome {
                return .feedback(correct("请只提供一句待确认的整理进度，不含笔记标题、原文或链接。"))
            }
            sources += reply.images
            return .finish(outcome)
        case .webScript:
            guard let clip = activePage, let body = arguments["script"] as? String,
                  !body.notebookTrimmed.isEmpty, body.utf8.count <= 8192 else { throw NotebookWebClip.Harness.Failure.syntax }
            return .webpage(clip, script: body)
        case .readMemory:
            guard arguments.isEmpty else { throw NotebookBook.stale }
            // A later forget request must not leave a snapshot in the local tool details.
            record(name, "已读取共享记忆", arguments: arguments)
            return .feedback(NotebookContext.json([NotebookMemoryFile.name: request.sharedMemory]))
        case .editMemory:
            guard arguments.count == 2, let before = arguments["before"] as? String,
                  let after = arguments["after"] as? String else { throw NotebookBook.stale }
            let updated = try NotebookMemoryFile.editing(request.sharedMemory, before: before, after: after)
            // Do not retain another copy of remembered or forgotten text.
            let masked = ["before": before.isEmpty ? "" : "（已隐藏）", "after": after.isEmpty ? "" : "（已隐藏）"]
            return .finish(.memory(updated, .init(name: name, result: "已更新本笔记本的共享记忆。",
                                                   arguments: NotebookProgress.parameters(masked))))
        case .ask:
            guard let confirmation = arguments["confirmation"] as? Bool,
                  let question = (arguments["question"] as? String)?.notebookTrimmed else {
                throw HakoError(message: "请提供一个简短的问题。")
            }
            let outcome = try answer(question, confirmation: confirmation)
            record(name, confirmation ? "已提出是非问题" : "已请求补充信息", arguments: arguments)
            return .finish(outcome)
        case .choose:
            let ids = try request.choices(arguments)
            record(name, "等待用户选择", arguments: arguments)
            return .finish(.choose(ids))
        case .context:
            guard arguments["field"] as? String != "note" else { throw NotebookBook.stale }
            let output = try request.conversation.read(arguments, candidates: request.candidates)
            let key = NotebookContext.json(arguments)
            guard !reads.contains(key) else { throw HakoError(message: "该段已读取，请使用已有结果或下一偏移。") }
            reads.insert(key)
            record(name, "已读取 " + String(key.prefix(140)), arguments: arguments, output: output)
            return .feedback(output)
        case .web:
            let plan = try NotebookSearchPlan(arguments, enabled: canSearch)
            let key = NotebookContext.json([plan.query] + plan.photos)
            guard searches.insert(key).inserted else { throw NotebookBook.stale }
            return .search(plan)
        case .webpage:
            guard let raw = arguments["url"] as? String,
                  let url = availableLinks.first(where: { $0.absoluteString == raw }),
                  let action = arguments["action"] as? String,
                  webActions.contains(action), let focus = (arguments["focus"] as? String)?.notebookTrimmed,
                  !focus.isEmpty, focus.utf8.count <= 1200 else { throw NotebookWebClip.invalidLink }
            var clip = NotebookWebClip(source: url, save: action != "read", focus: focus)
            if action == "append" {
                guard let page = request.target, let revision = page.revision else { throw NotebookBook.stale }
                clip.destination = .init(id: page.id, revision: revision)
            }
            activePage = nil
            opened.insert(url)
            return .webpage(clip)
        case .todos:
            guard request.canListTodos, let day = arguments["date"] as? String,
                  day.isEmpty || NotebookDay.date(day) != nil,
                  let offset = arguments["offset"] as? Int, offset >= 0 else { throw NotebookBook.stale }
            return .todos(day: day, offset: offset)
        case .image:
            let drawing = try request.drawing(arguments)
            let output = "配图方案已准备，用户确认后才会生成。请结束任务。"
            record(name, "已提出配图方案", arguments: arguments, output: output)
            pendingAction = .drawing(drawing)
            return .feedback(output)
        case .addTodo, .completeTodo:
            let change = try request.todoChange(name: name, arguments: arguments)
            let output = "已准备待办变更，尚未执行。请结束任务。"
            record(name, "已提出待办变更", arguments: arguments, output: output)
            pendingAction = .todo(change)
            return .feedback(output)
        case .create, .edit:
            let proposal = try request.proposal(name: name, arguments: arguments)
            let result = try queue(proposal)
            record(name, "已提出笔记变更", arguments: arguments, output: result)
            return .feedback(result)
        }
    }
}
