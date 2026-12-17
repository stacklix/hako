import Foundation

/// A frozen context. Only the supplied note revision or matching open todos can be changed.
struct NotebookRequest {
    let message: NotebookMessage
    let recent: [NotebookMessage]
    private(set) var candidates: [NotebookPage]
    let readOnly: Bool
    let allowsSearch: Bool
    let sources: [UUID: String]
    let simpleTasks: [NotebookTodo]
    private var taskSummary: String?
    private(set) var localAnswer: String?
    var target: NotebookPage? { candidates.count == 1 ? candidates.first : nil }
    private let allowsIllustration: Bool

    // Scanning a large notebook must not block typing or scrolling on the main actor.
    @concurrent static func prepare(book: NotebookBook, message: NotebookMessage) async throws -> Self {
        try Self(book: book, message: message)
    }

    init(book: NotebookBook, message: NotebookMessage) throws {
        self.message = message
        let input = message.input.notebookTrimmed
        let searchAllowed = !input.isEmpty && !["不要联网", "不联网", "不用联网", "禁止联网", "不要搜索", "仅根据笔记", "只根据笔记", "不要上网"].contains(where: input.contains)
        allowsSearch = searchAllowed
        let restricted = message.mode.readOnly || input.isEmpty || input.hasPrefix("总结这篇笔记") ||
            ["如果", "假如", "要不要", "会不会", "为什么", "不要记", "不用记", "先不记", "怎么回事", "只聊不记", "不要保存", "别保存"].contains(where: input.contains)
        let prior = book.messages.prefix { $0.id != message.id }
            .filter { $0.thread == message.thread && $0.reply != nil }
        recent = Array(prior.suffix(6))
        sources = ["之前", "上次", "为什么", "历史", "原来"].contains(where: input.contains)
            ? Dictionary(book.messages.map { ($0.id, $0.summary) }, uniquingKeysWith: { first, _ in first }) : [:]
        let automatic = message.mode == .automatic
        let query = input.trimmingCharacters(in: CharacterSet(charactersIn: "？?。！!"))
        let day = automatic && message.photoCount == nil ? Self.agendaDay(query, at: message.date) : nil
        let overview = automatic && message.photoCount == nil && [
            "还有哪些待办", "我还有哪些待办", "我还有哪些事情没做", "还有哪些事情没做", "列出所有待办",
            "我还有什么没做", "有哪些未完成的待办", "查看待办清单", "所有未完成待办"
        ].contains(query)
        let asksForList = input.contains("待办") && ["整理", "哪些", "查看", "列出", "汇总", "有什么", "有哪些"].contains(where: input.contains)
            && !["新增", "添加", "记下", "新建"].contains(where: input.contains)
        let general = automatic && (day != nil || overview || asksForList &&
            !book.visible.contains(where: { page in page.content.map { input.contains($0.title) } ?? false }))
        allowsIllustration = !restricted && !general
        readOnly = restricted || general || input.hasSuffix("?") || input.hasSuffix("？")
        if general {
            candidates = []
            simpleTasks = []
            let review = NotebookReview(book: book, today: message.date)
            let notes = review.checklists.flatMap { group in
                group.items.filter { !$0.done }.map { "- 《\(group.page.content?.title ?? "")》· \($0.title)" }
            }
            if let day {
                let items = review.simple.filter { !$0.done && $0.day == day }.map { "- " + $0.title }
                var answer = items.isEmpty ? "\(day) 没有未完成的简单待办。" :
                    "**\(day) 的待办（\(items.count) 项）**\n\n" + items.joined(separator: "\n")
                if !notes.isEmpty {
                    answer += "\n\n**笔记待办（未指定日期）**\n\n" + notes.joined(separator: "\n")
                }
                localAnswer = answer
                return
            }
            let lines = review.simple.filter { !$0.done }.map { "- \($0.day) · \($0.title)" } + notes
            taskSummary = lines.isEmpty ? "暂无未完成待办。" : lines.joined(separator: "\n")
            if overview { localAnswer = taskSummary }
            return
        }
        let keys = Self.terms(input)
        simpleTasks = automatic && !input.isEmpty ? Array(book.todos.items.lazy.filter {
            !$0.done && (input.localizedCaseInsensitiveContains($0.title) || !Self.terms($0.title).isDisjoint(with: keys))
        }.prefix(30)) : []
        switch message.mode {
        case .chat, .create: candidates = []
        case .page(let id), .reading(let id):
            guard let page = book.pages[id], page.content != nil else { throw NotebookBook.stale }
            candidates = [page]
        case .automatic:
            let last = prior.reversed().first { $0.pageID != nil }?.pageID
            let pool = book.visible
            let matches = Self.match(input, in: pool)
            let publicQuery = searchAllowed && ["搜图", "实拍", "照片", "图片", "联网", "最新", "上网查"].contains(where: input.contains)
                && !["插入", "配图", "放进", "加到", "附到"].contains(where: input.contains)
            if matches.count > 1, publicQuery || input.contains("提醒我") || input.contains("简单待办") ||
                (!simpleTasks.isEmpty && ["已完成", "已经", "办好了"].contains(where: input.contains)) {
                candidates = []
            } else if matches.isEmpty, let last, let page = pool.first(where: { $0.id == last }),
               !["新建", "另记", "单独记"].contains(where: input.contains),
               ["改", "那", "这个", "它", "这篇", "配图", "插入", "取消", "补充", "加上", "还有", "还剩", "剩下", "之前", "上次", "为什么", "如果", "继续", "完成", "照旧", "不变"].contains(where: input.contains) {
                candidates = [page]
            } else {
                candidates = matches
            }
        }
    }

    // Only match a whole agenda question. A date in an instruction or a note title
    // must not redirect a write or a topic-specific question to the global checklist.
    private static func agendaDay(_ query: String, at date: Date) -> String? {
        let text = query.filter { !$0.isWhitespace && $0 != "，" && $0 != "," }
        let prefix = #"^(?:请)?(?:帮我|给我)?(?:看看|看下|查看|列出|列一下|查一下|整理一下|告诉我)?(?:我)?"#
        let day = #"(?:今天|今日|明天|明日)(?:我)?(?:的)?(?:还)?"#
        let tasks = #"(?:待办事项|待办清单|待办|任务|事情|事儿|事|安排|日程|计划)"#
        let action = #"(?:需要|应该|要|得)?(?:做|办|处理|完成)"#
        let question = #"(?:有(?:哪些|什么|啥|多少|几件)?|哪些|什么|啥)"#
        let list = "(?:未完成的|没做的|\(action)的)?\(tasks)"
        let body = "(?:\(list)|\(question)(?:\(list)(?:没做|没完成|\(action))?|\(action)的)|\(action)(?:什么|哪些|啥)\(tasks)?)"
        guard text.range(of: prefix + day + body + #"(?:吗|呢|啊)?$"#, options: .regularExpression) != nil else {
            return nil
        }
        let offset = text.contains("明") ? 1 : 0
        return Calendar(identifier: .gregorian).date(byAdding: .day, value: offset, to: date).map(NotebookDay.key)
    }

    private static func terms(_ value: String) -> Set<String> {
        let chars = value.lowercased()
        return Set(zip(chars, chars.dropFirst()).compactMap { a, b in
            guard (a.isLetter || a.isNumber) && (b.isLetter || b.isNumber) else { return nil }
            return String(a) + String(b)
        })
    }

    private static func match(_ input: String, in pages: [NotebookPage]) -> [NotebookPage] {
        let exact = pages.filter { page in
            guard let title = page.content?.title else { return false }
            return input.localizedCaseInsensitiveContains(title)
        }
        if !exact.isEmpty {
            return Array(exact.sorted { ($0.content?.title.count ?? 0) > ($1.content?.title.count ?? 0) }.prefix(6))
        }
        let keys = terms(input).subtracting(["记下", "一下", "记一", "改成", "好了", "可以", "已经", "笔记", "帮我", "一个", "之前", "今天", "明天"])
        guard !keys.isEmpty else { return [] }
        let scored = pages.compactMap { page -> (NotebookPage, Int)? in
            guard !Task.isCancelled, let text = page.content else { return nil }
            let score = keys.intersection(terms(text.title)).count * 4 + keys.intersection(terms(text.body)).count
            return score > 0 ? (page, score) : nil
        }
        // Bound both the context sent to the model and the number of choices in chat.
        let best = scored.map(\.1).max() ?? 0
        return scored.filter { $0.1 * 2 >= best }.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
    }

    func selectedPages(_ arguments: [String: Any]) throws -> [NotebookPage] {
        guard candidates.count > 1, let ids = arguments["ids"] as? [String], (1...3).contains(ids.count) else {
            throw NotebookBook.stale
        }
        let pages = ids.compactMap { raw in candidates.first { $0.id == UUID(uuidString: raw) } }
        guard Set(pages.map(\.id)).count == ids.count else { throw NotebookBook.stale }
        return pages
    }

    mutating func resolveMatch(_ arguments: [String: Any]) throws {
        candidates = try selectedPages(arguments)
    }

    var prompt: String {
        let chat = recent.map { ["用户": String($0.summary.prefix(600)), "回复": String(($0.reply ?? "").prefix(600))] }
        var context: [String: Any] = ["最近对话": chat, "当前消息": message.input]
        context["新建格式"] = message.newNoteFormat?.rawValue ?? "自动"
        context["今天"] = NotebookDay.key(message.date)
        if let tomorrow = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: message.date) {
            context["明天"] = NotebookDay.key(tomorrow)
        }
        if let taskSummary { context["当前笔记本未完成待办"] = String(taskSummary.prefix(12000)) }
        if !simpleTasks.isEmpty {
            context["相关简单待办"] = simpleTasks.map { ["id": $0.id.uuidString, "日期": $0.day, "内容": $0.title] }
        }
        if let count = message.photoCount { context["当前图片数"] = count }
        if candidates.count > 1 {
            context["候选笔记"] = candidates.map { page in
                ["id": page.id.uuidString, "标题": String((page.content?.title ?? "").prefix(120)),
                 "摘要": String((page.content?.body ?? "").prefix(360))]
            }
        }
        if message.mode == .create { context["用户选择"] = "新建一篇，不更新已有笔记" }
        if let page = target, let content = page.content {
            context["标题"] = content.title
            context["原格式"] = content.format.rawValue
            if let source = content.html {
                let html = NotebookText.fragment(source)
                context["HTML 正文"] = readOnly ? String(html.prefix(12000)) : html
                if readOnly && html.count > 12000 { context["正文已截断"] = true }
            } else {
                context["正文"] = String(content.body.prefix(12000))
                if content.body.count > 12000 { context["正文已截断"] = true }
            }
            context["指定此篇"] = message.mode.targetID == page.id
            if !sources.isEmpty {
                context["最近改动"] = page.changes.suffix(5).map { change in
                    ["变更": String(change.summary.prefix(400)),
                     "原话": String((change.messageID.flatMap { sources[$0] } ?? "来源不可用").prefix(400))]
                }
            }
        }
        let data = try? JSONSerialization.data(withJSONObject: context, options: [.sortedKeys])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? message.input
    }

    // A polite question can propose an illustration. Only the user's confirmation can dispatch it.
    var drawingDestinations: [String] {
        guard allowsIllustration else { return ["chat"] }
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

    /// Replace only unique complete lines, simultaneously. Never run a model-generated patch as code.
    func proposal(name: String, arguments: [String: Any]) throws -> NotebookProposal {
        let invalid = HakoError(message: "未能准确定位要修改的内容。请指定笔记或补充说明后重试。")
        guard !readOnly else { throw invalid }
        if name == "create_html" || name == "edit_html" {
            guard let title = arguments["title"] as? String, let html = arguments["html"] as? String else { throw invalid }
            let text = try NotebookText.generatedRich(title: title.notebookTrimmed, source: html)
            if name == "edit_html" {
                guard let page = target, page.content?.html != nil else { throw invalid }
                return NotebookProposal(id: page.id, revision: page.revision, text: text)
            }
            guard message.mode.targetID == nil, message.newNoteFormat != .markdown else { throw invalid }
            return NotebookProposal(id: UUID(), revision: nil, text: text)
        }
        if name == "create_note", message.newNoteFormat != .html, let title = arguments["title"] as? String,
           let body = arguments["body"] as? String {
            if case .page = message.mode { throw invalid }
            let text = NotebookText(title: title.notebookTrimmed, body: body.notebookTrimmed)
            guard text.valid else { throw invalid }
            return NotebookProposal(id: UUID(), revision: nil, text: text)
        }
        guard name == "edit_note", let page = target, var text = page.content, text.html == nil,
              let edits = arguments["edits"] as? [[String: String]], let extra = arguments["append"] as? String,
              edits.count <= 20 else { throw invalid }
        let original = text.body.components(separatedBy: "\n")
        var lines = original, indices = Set<Int>()
        for edit in edits {
            guard let before = edit["before"], !before.notebookTrimmed.isEmpty,
                  let after = edit["after"], !after.contains(where: \.isNewline),
                  let index = original.firstIndex(of: before), index == original.lastIndex(of: before),
                  indices.insert(index).inserted else { throw invalid }
            lines[index] = after
        }
        let addition = extra.notebookTrimmed
        if !addition.isEmpty && !lines.joined(separator: "\n").contains(addition) {
            if lines == [""] { lines = [addition] } else { lines.append(addition) }
        }
        text.body = lines.joined(separator: "\n")
        guard text.valid else { throw invalid }
        return NotebookProposal(id: page.id, revision: page.revision, text: text)
    }
}
