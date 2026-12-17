import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Isolate the repository client from the network, including the root tree query.
enum HTTPTransport {
    static let shared = URLSession.shared
    static func data(for request: URLRequest, using session: URLSession, secrets: [String], logBody: Bool) async throws -> (Data, URLResponse) {
        precondition(!logBody)
        if request.httpMethod == "GET" {
            precondition(request.url?.path == "/repos/example/test/contents/daily/images/test.png")
            precondition(request.url?.query == "ref=snapshot")
            precondition(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            return (Data([255, 0, 1]), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let query = body["query"] as! String
        if query.contains("HakoCommit") {
            let vars = body["variables"] as! [String: Any]
            let input = vars["input"] as! [String: Any]
            let changes = input["fileChanges"] as! [String: [[String: String]]]
            let additions = changes["additions"]!
            precondition(input["expectedHeadOid"] as? String == "snapshot" && additions.count == 2)
            precondition(additions[0]["contents"] == Data([255, 0, 1]).base64EncodedString())
            precondition(additions[1]["contents"] == Data("笔记".utf8).base64EncodedString())
            let json = #"{"data":{"createCommitOnBranch":{"commit":{"oid":"new","signature":{"isValid":true,"wasSignedByGitHub":true}}}}}"#
            return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let vars = body["variables"] as! [String: String]
        precondition(vars["ref"] == "refs/heads/main")
        var target: [String: Any] = ["oid": "snapshot"]
        var result = [String: Any]()
        if let path = vars["path"] {
            precondition(query.contains("file(path: $path)"))
            target["file"] = NSNull()
            result["errors"] = [["type": path == "denied" ? "FORBIDDEN" : "NOT_FOUND",
                                 "path": ["repository", "ref", "target", "file"], "message": "Unavailable"]]
        } else {
            precondition(query.contains("tree { entries") && !query.contains("file(path:"))
            target["tree"] = ["entries": [["name": "test.md", "type": "blob"]]]
        }
        result["data"] = ["repository": ["ref": ["target": target]]]
        return (try JSONSerialization.data(withJSONObject: result),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private final class NotebookRemoteFixture: GitHubRemoteRepository {
    var configuredOption: GitHubRepositoryOption? = .init(id: "notes", fullName: "example/personal", branch: "master", isPrivate: true)
    var storageScope = "fixture"
    var privateRemote = true
    var checks = 0
    var reads = 0
    var stale = false
    var files = [String: String]()
    var binaries = [String: Data]()
    var binaryReads = 0
    var binaryWrites = 0
    var head = "one"
    func remoteIsPrivate() async throws -> Bool { checks += 1; return privateRemote }
    func listFiles(in directory: String) async throws -> GitHubDirectorySnapshot {
        reads += 1
        let prefix = directory == "/" ? "" : directory + "/"
        return .init(head: head, entries: Set(files.keys).union(binaries.keys).compactMap { key in
            guard key.hasPrefix(prefix) else { return nil }
            let name = String(key.dropFirst(prefix.count))
            return name.contains("/") ? nil : .init(name: name, kind: "blob")
        })
    }
    func readFile(at path: String, revision: String?) async throws -> GitHubFileSnapshot {
        precondition(revision == head)
        return .init(head: head, text: files[path], lastCommitAt: nil)
    }
    func commit(files: [String: String], expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        precondition(expectedHead == head && privateRemote)
        if stale { return .staleHead }
        self.files.merge(files) { _, new in new }
        head = UUID().uuidString
        return .committed(head)
    }
    func readData(at path: String, revision: String) async throws -> Data {
        precondition(revision == head && privateRemote)
        binaryReads += 1
        guard let data = binaries[path] else { throw NotebookImage.invalid }
        return data
    }
    func commit(data: [String: Data], expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        let text = data.filter { !$0.key.contains("images/") }.mapValues { String(decoding: $0, as: UTF8.self) }
        let result = try await commit(files: text, expectedHead: expectedHead, message: message)
        if case .committed = result {
            for (path, value) in data where path.contains("images/") {
                binaryWrites += 1
                binaries[path] = value
            }
        }
        return result
    }
}

@main struct NotebookTests {
    @MainActor private static func sessionTests() async {
        final class Session {
            var text = "正在生成"
        }
        let sessions = NotebookSessions<String, Session>()
        let scope = "account-a/book-a"
        var first: Session? = sessions.open(scope) { Session() }
        let running = ObjectIdentifier(first!)
        let task = Task { @MainActor [owner = first!] in owner.text = "已完成" }
        first = nil // Pop the only view before the task starts.
        let reopened = sessions.open(scope) { fatalError("Created a duplicate session") }
        precondition(ObjectIdentifier(reopened) == running && reopened.text == "正在生成")
        let other = sessions.open("account-b/book-a") { Session() }
        precondition(other !== reopened)
        await task.value
        precondition(reopened.text == "已完成")
        _ = sessions.open("account-a/book-b") { Session() }
        var reloaded = false
        _ = sessions.open("account-a/book-b") { reloaded = true; return Session() }
        precondition(reloaded)

        let retry = NotebookMessage(thread: UUID(), input: "重试", mode: .chat)
        let last = NotebookMessage(thread: UUID(), input: "另一段对话", mode: .automatic)
        let messages = [retry, last]
        sessions.remember(retry.thread, in: scope)
        precondition(sessions.thread(in: scope, messages: messages, working: retry.id, draft: last.thread) == retry.thread)
        precondition(sessions.thread(in: scope, messages: messages, working: nil, draft: nil) == retry.thread)
        precondition(sessions.thread(in: scope, messages: messages, working: nil, draft: last.thread) == last.thread)
        precondition(sessions.thread(in: "other", messages: messages, working: nil, draft: nil) == last.thread)
        precondition(sessions.thread(in: scope, messages: [last], working: nil, draft: nil) == last.thread)
        print("Notebook sessions: leave, rejoin, completion, scope isolation, idle release and retry selection passed")
    }

    static func searchTests() throws {
        let args: [String: Any] = ["query": "景区开放日期", "photos": ["山谷", "山谷"]]
        precondition((try? NotebookSearchPlan(args, enabled: false)) == nil)
        let plan = try NotebookSearchPlan(args, enabled: true)
        precondition(plan.photos == ["山谷"])
        precondition((try? NotebookSearchPlan(["query": "test@private", "photos": [String]()], enabled: true)) == nil)
        let endpoint = URL(string: "https://api.example.invalid/search")!
        let service = NotebookCommons(endpoint: endpoint, mediaHosts: ["img.example.invalid"])
        let url = try service.url(for: "山谷")
        precondition(url.host == endpoint.host && url.query(percentEncoded: false)?.contains("山谷") == true)
        let source = "https://api.example.invalid/file"
        let entries = WebSearchSource.pages([["url": source, "title": "A", "snippet": "B"], ["url": source],
                                            ["url": "javascript:alert(1)"], ["url": "https://user@api.example.invalid"]])
        precondition(entries.count == 1 && entries.first?.snippet == "B")
        func page(_ name: String, host: String = "img.example.invalid") -> [String: Any] {
            let image: [String: Any] = [
                "thumburl": "https://\(host)/photo.jpg", "descriptionurl": source + "/" + name,
                "mime": "image/jpeg", "extmetadata": ["Artist": ["value": "<a>作者</a>"], "LicenseShortName": ["value": "CC0"]]
            ]
            return ["title": "File:" + name, "imageinfo": [image]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["query": ["pages": [
            page("Railway Station"), page("AI-generated"), page("a", host: "other.example.invalid"), page("valley.jpg")
        ]]])
        let matches = try service.results(data, term: "山谷")
        precondition(matches.count == 1 && matches.first?.title == "valley.jpg" && matches.first?.credit == "作者 · CC0")
        var message = NotebookMessage(thread: UUID(), input: "看看照片", mode: .chat)
        let lookup = try NotebookRequest(book: NotebookBook(), message: message)
        let offline = try NotebookRequest(book: NotebookBook(), message: .init(thread: UUID(), input: "不要联网，帮我总结", mode: .chat))
        precondition(lookup.allowsSearch && lookup.readOnly && !offline.allowsSearch)
        message.searchSources = matches
        let restored = try JSONDecoder().decode(NotebookMessage.self, from: JSONEncoder().encode(message))
        precondition(restored.searchSources == matches)
        print("Notebook search: automatic and offline requests, attribution, filtering, sources and history passed")
    }

    private static func providerTests() throws {
        let endpoints = ["qianfan": URL(string: "https://q.example.invalid/search")!,
                         "tavily": URL(string: "https://t.example.invalid/search")!]
        var settings = WebSearchSettings()
        precondition(settings.provider == .model && settings.issue == nil)
        settings.provider = .qianfan
        precondition(settings.issue != nil)
        settings.qianfanKey = " q-key "
        settings.tavilyKey = "t-key"
        let page = "https://example.invalid/article"
        let image = "https://cdn.example.invalid/photo.jpg"
        for provider in [WebSearchProvider.qianfan, .tavily] {
            settings.provider = provider
            let saved = try JSONDecoder().decode(WebSearchSettings.self, from: JSONEncoder().encode(settings.normalized))
            precondition(saved.provider == provider && saved.qianfanKey == "q-key" && saved.tavilyKey == "t-key")
            let baidu = provider == .qianfan
            for photos in [true, false] {
                let request = try saved.request("风景", photos: photos, endpoints: endpoints)
                precondition(request.url == endpoints[provider.rawValue] && request.httpMethod == "POST")
                precondition(request.value(forHTTPHeaderField: "Authorization") == (baidu ? "Bearer q-key" : "Bearer t-key"))
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains("-key"))
                if baidu {
                    let filter = (body["resource_type_filter"] as! [[String: Any]])[0]
                    precondition(filter["type"] as? String == (photos ? "image" : "web"))
                    precondition((body["messages"] as? [[String: String]])?.first?["content"] == "风景")
                } else {
                    precondition(body["query"] as? String == "风景" && body["include_images"] as? Bool == photos)
                    precondition(body["search_depth"] as? String == "basic")
                }
            }
            let row: [String: Any] = ["url": page, "type": "web", "title": "标题", "content": "摘要",
                                      "images": [["url": image, "description": "实拍"]]]
            let pic: [String: Any] = ["type": "image", "url": page, "image": ["url": image, "caption": "实拍"]]
            let response: [String: Any] = baidu ? ["references": [row, row, pic]] :
                ["results": [row, row], "images": [["url": image], ["url": "https://router.local/p.jpg"]]]
            let data = try JSONSerialization.data(withJSONObject: response)
            let pages = try provider.decode(data, status: 200, photos: false)
            let pictures = try provider.decode(data, status: 200, photos: true)
            precondition(pages.sources.count == 1 && pages.evidence == "[1] 标题\n摘要")
            precondition(pictures.sources.count == 1 && pictures.sources.first?.photo?.absoluteString == image)
            precondition(pictures.sources.first?.url.absoluteString == page && pictures.sources.first?.title == "实拍")
            precondition((try? provider.decode(data, status: 401, photos: false)) == nil)
            precondition((try? provider.decode(Data("{}".utf8), status: 200, photos: false)) == nil)
            precondition((try? settings.request("x", photos: true, endpoints: [:])) == nil)
        }
        print("Web search: selection, credentials, payloads, web and image sources and failures passed")
    }

    private static func editingTests() throws {
        let id = UUID()
        var book = NotebookBook()
        let blank = NotebookText(title: "采购", body: "")
        precondition(blank.valid && !NotebookText(title: " ", body: "有内容").valid)
        let trip = NotebookText(title: "元旦广州两天一夜家庭游方案", body: """
        # 元旦广州两天一夜家庭游方案

        **时间**：2027 年元旦假期
        **人员**：3 大 1 小
        **原则**：行程轻松

        ## Day 1

        - 上午乘高铁
        """)
        precondition(trip.excerpt == "时间：2027 年元旦假期\n人员：3 大 1 小\n原则：行程轻松\nDay 1")
        let created = NotebookDifference.rows(nil, trip)
        precondition(created.map(\.label) == ["标题", "正文"] && created.allSatisfy { !$0.new.isEmpty })
        var spaced = trip
        spaced.body += "\n\n"
        precondition(NotebookDifference.rows(trip, spaced).map(\.label) == ["排版"])
        precondition(NotebookDifference.rows(trip, blank).contains { $0.label == "正文" && !$0.old.isEmpty && $0.new.isEmpty })
        precondition(blank.excerpt.isEmpty && trip.file.contains("**时间**"))
        let reading = NotebookMarkdown(trip.body).blocks(title: trip.title)
        precondition(reading.count == 5 && reading[3] == .heading(2, "Day 1"))
        precondition(reading.last == .item(marker: "•", level: 0, text: "上午乘高铁"))
        let budget = NotebookMarkdown("""
        ## 预算估算（仅供参考）

        | 项目 | 估算金额 |
        | --- | ---: |
        | 高铁往返（3大） | 约 450 元 |
        | 住宿（1晚2间） | 约 800–1400 元 |
        | 餐饮（2天） | 约 600–900 元 |
        | 门票 + 市内交通 | 约 300–400 元 |
        | **合计** | 约 2150–3150 元 |

        ### 带宝宝提示
        - [ ] 备好推车
        """)
        let blocks = budget.blocks(title: trip.title)
        guard blocks.count == 3, case .table(let table) = blocks[1] else { fatalError("Expected one budget table") }
        precondition(table.headers == ["项目", "估算金额"] && table.alignments == [.leading, .trailing])
        precondition(table.rows.count == 5 && table.rows.last == ["**合计**", "约 2150–3150 元"])
        precondition(budget.tasks.count == 1 && blocks.last == .heading(3, "带宝宝提示"))
        let reply = budget.lines.map(\.text).joined(separator: "\r\n")
        precondition(NotebookMarkdown.replyBlocks(reply) == blocks + [.item(marker: "☐", level: 0, text: "备好推车")])
        let checklist = "# 今日\n- [X] **已完成**\n  - [ ] 下一步\n> 提醒\n1. 买票"
        precondition(NotebookMarkdown.replyBlocks(checklist) == [
            .heading(1, "今日"), .item(marker: "☑", level: 0, text: "**已完成**"),
            .item(marker: "☐", level: 1, text: "下一步"), .quote("提醒"), .item(marker: "1.", level: 0, text: "买票")
        ])
        precondition(NotebookMarkdown.replyBlocks("~~~swift\n- [ ] 示例") == [.code("- [ ] 示例")])
        precondition(!AssistantHTML.containsHTML(reply) && AssistantHTML.containsHTML("<p>答复</p>"))
        let example = NotebookMarkdown("A | B\n:---: | ---\nx\\|y | z\n\n~~~\n| a | b |\n| --- | --- |\n- [ ] 原样展示\n~~~")
        let samples = example.blocks(title: "")
        guard samples.count == 2, case .table(let escaped) = samples.first, case .code = samples.last else { fatalError("Expected table and code") }
        precondition(escaped.rows == [["x|y", "z"]] && escaped.alignments == [.center, .leading] && example.tasks.isEmpty)
        precondition(NotebookMarkdown("普通 | 文字\n没有分隔行").blocks(title: "").count == 2)
        let creation = try book.write(id, revision: nil, text: blank, source: .manual)
        try book.addTask("购买硬盘", to: book.pages[id]!)
        let todo = book.pages[id]!.content!
        precondition(todo.body == "- [ ] 购买硬盘")
        let taskChange = book.pages[id]!.revision!
        let body = "总预算 6000 元\n" + todo.body + "\n支出 主板 899 元"
        let purchase = NotebookText(title: "采购", body: body)
        let change = try book.write(id, revision: taskChange, text: purchase, source: .manual)
        let document = NotebookMarkdown(body)
        precondition(document.values(.body) == ["总预算 6000 元", "支出 主板 899 元"])
        precondition(document.questions == ["还有哪些待办？", "总结这篇笔记"])
        precondition(document.answer("还剩多少预算？") == nil && document.answer("支出有哪些？") == nil)
        precondition(document.answer("还有哪些待办？")?.contains("购买硬盘") == true)
        let updated = NotebookText(title: "采购", body: body.replacingOccurrences(of: "6000", with: "7500"))
        let rows = NotebookDifference.rows(purchase, updated)
        precondition(rows.map(\.label) == ["正文"] && rows.first?.new == "总预算 7500 元")
        let edit = try book.write(id, revision: change, text: updated, source: .manual)
        precondition((try? book.undoChange(creation, in: id)) == nil)
        precondition((try? book.undoChange(change, in: id)) == nil)
        try book.toggle(document.tasks[0], in: book.pages[id]!)
        try book.undoChange(edit, in: id)
        let restored = NotebookMarkdown(book.pages[id]!.content!.body)
        precondition(restored.values(.body) == document.values(.body) && restored.tasks[0].done)
        precondition((try? book.undoChange(edit, in: id)) == nil)
        let reader = NotebookMessage(thread: UUID(), input: "预算改为 50", mode: .reading(id))
        book.messages.append(reader)
        let request = try NotebookRequest(book: book, message: reader)
        precondition(request.readOnly && request.prompt.contains("主板") && !request.prompt.contains("预算明细"))
        let writer = NotebookMessage(thread: UUID(), input: "再加一行", mode: .page(id))
        let editable = try NotebookRequest(book: book, message: writer)
        let appended = try editable.proposal(name: "edit_note", arguments: [
            "edits": [[String: String]](), "append": "总预算 3000 元"
        ])
        precondition(appended.text.body.hasSuffix("总预算 3000 元") && appended.text.body.hasPrefix("总预算 6000 元"))
        let proposal = NotebookProposal(id: id, revision: book.pages[id]?.revision, text: updated)
        precondition((try? book.stage(proposal, message: reader.id)) == nil)
        let encoded = try JSONEncoder().encode(book)
        let decoded = try JSONDecoder().decode(NotebookBook.self, from: encoded)
        precondition(decoded.pages[id]?.changes.last?.reverses == edit)
        precondition(decoded.messages.last?.mode == .reading(id))

        for kind in NotebookFormat.allCases {
            var body = "📓杭州"
            let selection = body.index(after: body.startIndex)..<body.endIndex
            let range = kind.apply(to: &body, selection: selection)
            precondition(body[range] == "杭州")
            precondition(body == (kind == .bold ? "📓**杭州**" : "📓\n" + kind.prefix + "杭州"))
        }
        print("Notebook editing: title only, amounts as plain text, task insert, read-only scope, diff and field undo passed")
    }

    private static func suggestionTests() throws {
        var book = NotebookBook()
        for i in 1...128 {
            try book.write(UUID(), revision: nil, text: .init(title: "元旦方案 \(i)", body: "城市 \(i) 备忘"), source: .manual)
        }
        let outside = UUID()
        try book.write(outside, revision: nil, text: .init(title: "新家采购", body: "餐桌"), source: .manual)
        precondition(book.search("　餐桌 ").map(\.id) == [outside] && book.search("元旦方案").count == 128)
        let message = NotebookMessage(thread: UUID(), input: "给元旦方案加一天", mode: .automatic, photoCount: 1)
        let prefix = String(repeating: "相同内容", count: 100)
        let change = NotebookDifference(label: "富文本", old: prefix + "上午", new: prefix + "下午").snippet
        precondition(change.old.hasSuffix("上午") && change.new.hasSuffix("下午") && change.new.count < 30)
        book.messages.append(message)
        var request = try NotebookRequest(book: book, message: message)
        let ids = request.candidates.map(\.id)
        precondition(ids.count == 6 && request.prompt.contains("候选笔记") && !request.prompt.contains("餐桌"))
        precondition((try? request.selectedPages(["ids": [outside.uuidString]])) == nil)
        precondition((try? request.selectedPages(["ids": [ids[0].uuidString, ids[0].uuidString]])) == nil)
        precondition((try? request.selectedPages(["ids": ids.map(\.uuidString)])) == nil)
        try request.resolveMatch(["ids": [ids[1].uuidString, ids[0].uuidString]])
        precondition(request.candidates.map(\.id) == [ids[1], ids[0]])
        book.messages[0].choices = request.candidates.map(\.id)
        let redirected = try book.messages[0].retargeted(to: .page(outside))
        precondition(redirected.photoCount == 1 && redirected.input == message.input && redirected.pending)
        precondition(book.messages[0].choices.count == 2)
        try book.discardSuggestion(message.id)
        precondition(book.messages[0].skippedNote == true && !book.messages[0].pending)
        book.messages[0] = try book.messages[0].retargeted(to: .create)
        let fresh = try NotebookRequest(book: book, message: book.messages[0])
        let suggestion = try fresh.proposal(name: "create_note", arguments: ["title":"新方案", "body":"三天"])
        precondition((try? book.confirm(suggestion, message: message.id)) == nil)
        try book.stage(suggestion, message: message.id)
        let edited = NotebookText(title: "新方案调整", body: "改成四天")
        try book.revise(suggestion, message: message.id, edited: edited)
        precondition((try? book.confirm(suggestion, message: message.id)) == nil && book.pages[suggestion.id] == nil)
        let final = book.messages[0].proposal!
        try book.confirm(final, message: message.id)
        precondition(book.pages[final.id]?.content == edited && (try? book.confirm(final, message: message.id)) == nil)
        precondition((try? book.messages[0].retargeted(to: .create)) == nil)
        try request.resolveMatch(["ids": [ids[0].uuidString]])
        precondition(request.target?.id == ids[0] && !request.prompt.contains("候选笔记"))
        print("Notebook suggestions: bounded candidates, explicit choice, skip, search, draft edits and confirmation passed")
    }

    private static func reviewTests() throws {
        func summary(_ before: NotebookText?, _ after: NotebookText) -> String {
            NotebookChange(source: .assistant, messageID: nil, before: before, after: after).reviewSummary
        }
        let route = try NotebookText.rich(title: "行程", source: """
        <p>周末出发</p><pre class="mermaid">flowchart LR
          subgraph D1["Day 1"]
          A --> B
          end</pre><script>run()</script>
        """)
        let revised = try NotebookText.rich(title: "行程", source: """
        <p>周末出发</p><div class="mermaid">flowchart LR
          A --> C</div><script>draw()</script>
        """)
        precondition(summary(nil, route) == "周末出发")
        precondition(summary(route, revised) == "已更新图表")
        let prose = try NotebookText.rich(title: "行程", source: "<p>周日回家</p><code>run()</code>")
        precondition(summary(route, prose) == "周日回家")
        let code = NotebookText(title: "示例", body: "```\nprint(123)\n```")
        precondition(summary(nil, code) == "已添加代码示例")
        let mixed = NotebookText(title: "旅行", body: "## 旅行\n~~~mermaid\nflowchart LR\nA --> B\n~~~\n- [x] 订房")
        precondition(summary(nil, mixed) == "已完成 · 订房")
        var book = NotebookBook()
        let first = UUID(), second = UUID()
        let today = Date.now
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let text = NotebookText(title: "行程", body: "周日出发\n- [ ] 订房\n- [X] 买票\n- [ ] 订房")
        try book.write(first, revision: nil, text: text, source: .manual)
        try book.write(second, revision: nil, text: .init(title: "生活", body: "- [ ] 购物"), source: .manual)
        book.pages[second]?.changes[0].date = yesterday
        book.pages[second]?.pinned = true
        let review = NotebookReview(book: book, today: today)
        precondition(review.modifiedToday == 1 && review.remaining == 3 && review.checklists.count == 2)
        precondition(review.updates.map(\.pageID) == [first, second])
        let tasks = review.checklists.first { $0.id == first }!
        precondition(tasks.items.map(\.done) == [false, true, false])
        let item = tasks.items[2]
        try book.toggle(item, in: tasks.page)
        precondition(book.pages[first]?.content?.body == "周日出发\n- [ ] 订房\n- [X] 买票\n- [x] 订房")
        precondition((try? book.toggle(item, in: tasks.page)) == nil)
        let checked = NotebookReview(book: book, today: today)
        precondition(checked.modifiedToday == 1 && checked.remaining == 2 && checked.updates.count == 2)
        try book.toggle(checked.checklists.first { $0.id == first }!.items[2], in: book.pages[first]!)
        precondition(book.pages[first]?.content == text)
        let latest = NotebookReview(book: book, today: today)
        precondition(latest.updates.map(\.pageID) == [first, second])
        precondition(latest.updates.first?.id == book.pages[first]?.revision)
        precondition(latest.remaining == 3 && book.pages[first]?.changes.count == 3)
        var expanded = book
        let third = UUID(), fourth = UUID()
        try expanded.write(third, revision: nil, text: text, source: .manual)
        try expanded.write(fourth, revision: nil, text: text, source: .manual)
        expanded.pages[third]?.changes[0].date = today.addingTimeInterval(-60)
        expanded.pages[fourth]?.changes[0].date = today.addingTimeInterval(-120)
        let recent = NotebookReview(book: expanded, today: today)
        precondition(recent.updates.map(\.pageID) == [first, third, fourth])
        try book.write(first, revision: book.pages[first]?.revision, text: nil, source: .manual)
        let deleted = NotebookReview(book: book, today: today)
        precondition(deleted.modifiedToday == 0 && deleted.remaining == 1 && deleted.updates.count == 1)
        precondition(deleted.checklists.map(\.id) == [second])
        print("Notebook review: latest change per note, three-note limit, same titles, day counts, tasks and deletion passed")
    }

    private static func attachmentTests() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photos = NotebookPhotos(notebook: folder.appending(path: "one.json"))
        let other = NotebookPhotos(notebook: folder.appending(path: "two.json"))
        let message = NotebookMessage(thread: UUID(), input: "", mode: .automatic, photoCount: 2)
        let images = [Data([1, 2]), Data([3, 4])]
        try photos.write(images, for: message)
        let decoded = try JSONDecoder().decode(NotebookMessage.self, from: JSONEncoder().encode(message))
        let request = try NotebookRequest(book: NotebookBook(), message: decoded)
        precondition(request.readOnly && request.prompt.contains("当前图片数") && decoded.summary.contains("2 张图片"))
        let loaded = try photos.read(decoded)
        precondition(loaded == images && (try? other.read(decoded)) == nil)
        precondition((try? photos.write([images[0]], for: decoded)) == nil)
        var proposal = decoded
        proposal.drawing = try NotebookDrawing(prompt: "  纸船  ")
        precondition(!proposal.pending && proposal.drawing?.prompt == "纸船")
        precondition((try? NotebookDrawing(prompt: "  ")) == nil)
        var book = NotebookBook()
        book.messages.append(proposal)
        try book.startDrawing(proposal, prompt: "蓝色纸船", model: "art", insert: false)
        precondition((try? book.startDrawing(proposal, prompt: "重复生成", model: "art", insert: false)) == nil)
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(!book.messages[0].pending && book.messages[0].drawing?.status == .submitted)
        try photos.writeGenerated(images[1], id: decoded.id)
        let generated = try photos.readGenerated(decoded.id)
        let attachments = try photos.read(decoded)
        precondition(generated == images[1] && attachments == images && (try? other.readGenerated(decoded.id)) == nil)
        try book.finishDrawing(decoded.id)
        precondition(book.messages.first?.drawing?.status == .complete && book.pendingFiles == 0)
        precondition((try? book.finishDrawing(decoded.id)) == nil)
        let direct = NotebookMessage(thread: UUID(), input: "日落", mode: .chat)
        precondition((try? book.startDrawing(direct, prompt: direct.input, model: "art", insert: false)) == nil)
        precondition(book.messages.count == 1)
        try photos.remove(decoded)
        precondition((try? photos.readGenerated(decoded.id)) == nil)
        print("Notebook: image proposals, single dispatch, generated image isolation and cleanup passed")
        precondition((try? photos.read(decoded)) == nil)
        print("Notebook: local attachments, ordering, isolation, read-only image input and deletion passed")
    }

    private static func imageSyncTests() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = NotebookPhotos(notebook: dir.appending(path: "first.json"))
        let second = NotebookPhotos(notebook: dir.appending(path: "second.json"))
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        var reply = NotebookMessage(thread: UUID(), input: "私密提示词", mode: .chat)
        let image = try NotebookImage(id: reply.id, data: png)
        precondition(NotebookImage(path: "../" + image.path) == nil && NotebookImage(path: image.path) == image)
        precondition(NotebookImage(path: image.path + "?a=1") == nil)
        let fenced = NotebookText(title: "代码", body: "~~~\n" + image.markdown + "\n~~~")
        precondition(fenced.images.isEmpty)
        var book = NotebookBook()
        let request = try NotebookRequest(book: book, message: reply)
        reply.drawing = try request.drawing(["prompt": reply.input, "destination": "chat"])
        book.messages.append(reply)
        try book.startDrawing(reply, prompt: reply.input, model: "drawing", insert: false)
        let inserted = try book.completeDrawing(reply.id, data: png, photos: first)
        precondition(!inserted && !first.hasAsset(image))
        try first.writeGenerated(png, id: reply.id)
        let remote = NotebookRemoteFixture()
        let sync = NotebookSync(repository: remote, directory: "/daily", photos: first)
        _ = try await sync.run(book)
        precondition(remote.binaries.isEmpty && remote.files.isEmpty)
        let md = UUID(), html = UUID()
        try book.write(md, revision: nil, text: .init(title: "旅行", body: "计划"), source: .manual)
        let revision = book.pages[md]!.revision
        try book.insertImage(image, into: md, revision: revision, newTitle: "", format: .markdown)
        let content = book.pages[md]!.content!
        precondition(content.body == "计划\n\n" + image.markdown && content.images == [image])
        precondition((try? content.appending(image)) == nil)
        precondition((try? book.insertImage(image, into: md, revision: revision, newTitle: "", format: .markdown)) == nil)
        try book.insertImage(image, into: html, revision: nil, newTitle: "插图", format: .html)
        let rich = book.pages[html]!.content!
        precondition(rich.images == [image] && rich.file.contains(image.html))
        precondition((try? NotebookText.rich(title: "示例", source: "<p>说明</p>").appending(image))?.images == [image])
        var undo = book
        try undo.undoChange(undo.pages[md]!.revision!, in: md)
        precondition(undo.pages[md]?.content?.body == "计划")
        let missing = try? await sync.run(book)
        precondition(missing == nil && remote.files.isEmpty)
        try first.saveAsset(image, data: png)
        try first.remove(reply)
        book.messages.removeAll()
        precondition((try? first.readAsset(image)) == png && (try? first.readGenerated(reply.id)) == nil)
        remote.stale = true
        let stale = try? await sync.run(book)
        precondition(stale == nil && remote.binaries.isEmpty && remote.files.isEmpty)
        remote.stale = false
        let (saved, _) = try await sync.run(book)
        precondition(saved.pendingFiles == 0 && remote.binaryWrites == 1)
        precondition(remote.binaries["daily/" + image.path] == png && remote.files.count == 2)
        precondition(remote.files.values.allSatisfy { $0.contains(image.path) && !$0.contains(reply.input) && !$0.contains("base64") })
        let restore = NotebookSync(repository: remote, directory: "daily", photos: second)
        let (restored, _) = try await restore.run(NotebookBook())
        precondition(restored.pages[md]?.content == content, "Markdown restore: \(String(describing: restored.pages[md]?.content))")
        precondition(restored.pages[html]?.content == rich, "HTML restore: \(String(describing: restored.pages[html]?.content?.body)) expected \(rich.body), same source \(restored.pages[html]?.content?.html == rich.html)")
        precondition((try? second.readAsset(image)) == png && remote.binaryReads == 1)
        _ = try await restore.run(restored)
        precondition(remote.binaryReads == 1 && remote.binaryWrites == 1)
        let root = NotebookRemoteFixture()
        _ = try await NotebookSync(repository: root, directory: "/", photos: first).run(book)
        precondition(root.binaries[image.path] == png)
        root.binaries[image.path] = Data([1])
        let broken = try? await NotebookSync(repository: root, directory: "/",
            photos: NotebookPhotos(notebook: dir.appending(path: "third.json"))).run(NotebookBook())
        precondition(broken == nil)
        try await illustrationTests(photos: first, png: png)
        print("Notebook: Markdown and HTML images, private binary sync, cache, deletion, revision checks and conflicts passed")
    }

    private static func illustrationTests(photos: NotebookPhotos, png: Data) async throws {
        let id = UUID(), thread = UUID()
        var book = NotebookBook()
        let text = try NotebookText.generatedRich(title: "周末行程", source: "<p>去海边</p>")
        try book.write(id, revision: nil, text: text, source: .assistant)
        var message = NotebookMessage(thread: thread, input: "不能直接生成图片，插入笔记吗？", mode: .page(id))
        let args = ["destination": "current", "prompt": "沙滩上的纸船"]
        let request = try NotebookRequest(book: book, message: message)
        precondition(request.readOnly && request.drawingDestinations == ["chat", "current"])
        precondition((try? request.drawing(["destination": "new", "title": "其他", "prompt": "船"])) == nil)
        for mode in [NotebookMode.chat, .reading(id)] {
            var read = message
            read.mode = mode
            let restricted = try NotebookRequest(book: book, message: read)
            precondition((try? restricted.drawing(args)) == nil)
        }
        message.drawing = try request.drawing(args)
        book.messages.append(message)
        let original = book
        var changed = book
        try changed.write(id, revision: changed.pages[id]?.revision, text: nil, source: .manual)
        precondition((try? changed.startDrawing(message, prompt: "船", model: "art", insert: true)) == nil)
        try changed.startDrawing(message, prompt: "船", model: "art", insert: false)
        precondition(changed.messages[0].drawing?.destination == nil)
        try book.startDrawing(message, prompt: "纸船", model: "art", insert: true)
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(book.pages[id]?.content == text && book.messages[0].drawing?.destination?.id == id)
        let image = try NotebookImage(id: message.id, data: png)
        try photos.writeGenerated(png, id: message.id)
        var stale = book
        try stale.write(id, revision: stale.pages[id]?.revision, text: nil, source: .manual)
        let overwritten = try stale.completeDrawing(message.id, data: png, photos: photos)
        precondition(!overwritten && stale.pages[id]?.content == nil && stale.messages[0].drawing?.status == .complete)
        precondition(stale.messages[0].pageID == nil && !photos.hasAsset(image) && (try? photos.readGenerated(message.id)) == png)
        let inserted = try book.completeDrawing(message.id, data: png, photos: photos)
        precondition(inserted && book.pages[id]?.content?.images == [image] && book.messages[0].pageID == id)
        precondition((try? book.completeDrawing(message.id, data: png, photos: photos)) == nil)
        let remote = NotebookRemoteFixture()
        _ = try await NotebookSync(repository: remote, directory: "/daily", photos: photos).run(book)
        precondition(remote.binaries["daily/" + image.path] == png && remote.files.count == 1)
        var fresh = NotebookMessage(thread: thread, input: "画一张日落并新建笔记", mode: .create)
        let create = try NotebookRequest(book: original, message: fresh)
        fresh.drawing = try create.drawing(["destination": "new", "title": "海边", "prompt": "日落"])
        book.messages.append(fresh)
        try book.startDrawing(fresh, prompt: "日落", model: "art", insert: true)
        let created = try book.completeDrawing(fresh.id, data: png, photos: photos)
        let page = book.pages[fresh.drawing!.destination!.id]
        precondition(created && page?.content?.title == "海边" && page?.format == .markdown && page?.content?.images.count == 1)
        print("Notebook: confirmed illustration, read-only, stale and duplicate guards, creation and sync passed")
    }

    private static func rootTests() async throws {
        let service = GitHubService(settings: .named("example/test", branch: "main"), tokenProvider: { "fixture" },
                                    apiRoot: URL(string: "https://fixture.invalid"))
        let bytes = try await service.readData(at: "daily/images/test.png", revision: "snapshot")
        precondition(bytes == Data([255, 0, 1]))
        let written = try await service.commit(data: ["daily/images/test.png": bytes, "daily/note.md": Data("笔记".utf8)],
                                               expectedHead: "snapshot", message: .init(headline: "配图"))
        precondition(written == .committed("new"))
        let tree = try await service.listFiles(in: "/")
        precondition(tree.head == "snapshot" && tree.entries.first?.name == "test.md")
        let empty = try await service.listFiles(in: "notes")
        precondition(empty.head == "snapshot" && empty.entries.isEmpty)
        let forbidden = try? await service.listFiles(in: "denied")
        precondition(forbidden == nil)
        precondition(NotebookSync.normalizedDirectory("/") == "/")
        precondition(NotebookSync.normalizedDirectory("notes/work") == "notes/work")
        precondition(NotebookSync.normalizedDirectory(" /daily/work ") == "daily/work")
        for invalid in ["", "//", "//daily", "notes/", "/daily/", "a/../b", "/../notes", "/.git", ".git", "a//b"] {
            precondition(NotebookSync.normalizedDirectory(invalid) == nil)
        }
        let remote = NotebookRemoteFixture()
        let root = NotebookSync(repository: remote, directory: "/")
        let id = UUID(), note = NotebookText(title: "采购", body: "今天")
        var book = NotebookBook()
        try book.write(id, revision: nil, text: note, source: .manual)
        remote.files["README.md"] = "untouched"
        remote.files["notes/" + NotebookPage(id: UUID()).filename] = "nested"
        _ = try await root.run(book)
        precondition(remote.files.count == 3 && remote.files[book.pages[id]!.filename] == note.markdown)
        let (restored, _) = try await root.run(NotebookBook())
        precondition(restored.visible.count == 1 && restored.pages[id]?.content == note)
        precondition(remote.files["README.md"] == "untouched")
        let daily = NotebookSync(repository: remote, directory: "/daily")
        _ = try await daily.run(book)
        precondition(remote.files["daily/" + book.pages[id]!.filename] == note.markdown)
        precondition(!remote.files.keys.contains { $0.hasPrefix("/") })
        let (loaded, _) = try await daily.run(NotebookBook())
        precondition(loaded.pages[id]?.content == note)
        print("Notebook: root upload, restore and unrelated file isolation passed")
    }

    @MainActor private static func libraryTests() throws {
        let suite = "NotebookTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = GitHubProfile(settings: .named("example/one", branch: "main"))
        let second = GitHubProfile(settings: .named("example/two", branch: "main"))
        let exposed = GitHubProfile(settings: .named("example/public", branch: "main"), isPrivate: false)
        var catalog = GitHubCatalog()
        for profile in [first, second, exposed] { try catalog.update(profile) }
        try catalog.save(over: GitHubCatalog(), defaults: defaults)
        try GitHubSelection.notebook.save(second.id, for: GitHubCatalog.options(for: .notebook, defaults: defaults), defaults: defaults)
        var library = try NotebookLibrary.load(defaults)
        precondition(library.items.isEmpty)
        @MainActor func save(_ book: NotebookConfiguration, _ repository: String?) throws {
            try library.save(book, repository: repository, catalog: GitHubCatalog.load(defaults), defaults: defaults)
            library = try NotebookLibrary.load(defaults)
            catalog = try GitHubCatalog.load(defaults)
        }
        var a = NotebookConfiguration(name: "个人", automatic: false)
        var b = NotebookConfiguration(name: "工作")
        try save(a, first.id)
        precondition(library.active == a && catalog.profile(for: .notebook, slot: a.id) == first)
        precondition((try? save(b, first.id)) == nil)
        precondition((try? save(b, exposed.id)) == nil)
        b.directory = " /daily "
        try save(b, first.id)
        precondition(library.active?.directory == "daily" && library.items.count == 2)
        precondition(catalog.consumers(of: first.id) == [.notebook])
        precondition((try? catalog.remove(first.id)) == nil)
        a.directory = "daily"
        precondition((try? save(a, first.id)) == nil)
        try save(a, second.id)
        b.directory = "/daily"
        precondition((try? save(b, second.id)) == nil)
        precondition(catalog.profile(for: .notebook, slot: a.id) == second)
        precondition(catalog.profile(for: .notebook, slot: b.id) == first)
        a.name = "旅行"
        try save(a, second.id)
        try save(library.items[1], first.id)
        precondition(library.activeID == b.id && library.items.first == a)
        try save(NotebookConfiguration(name: "本机一"), nil)
        try save(NotebookConfiguration(name: "本机二"), nil)
        precondition(library.items.count == 4 && library.active?.name == "本机二")
        print("Notebook: creation, scoped bindings, private repositories, duplicate paths and switching passed")
    }

    private static func todoTests() async throws {
        var book = NotebookBook()
        let milk = NotebookTodo(day: "2026-12-16", title: "买牛奶")
        let parcel = NotebookTodo(day: milk.day, title: "取快递", done: true)
        let previous = NotebookTodo(day: "2025-12-31", title: "整理照片")
        let older = NotebookTodo(day: "2026-02-01", title: "交电费")
        for item in [older, milk, previous, parcel] { try book.todos.replace(nil, with: item) }
        let expected = "# 2026 年待办\n\n### 2026-12-16\n\n- [ ] 买牛奶\n- [x] 取快递\n\n### 2026-02-01\n\n- [ ] 交电费\n"
        precondition(book.todos.markdown("2026") == expected)
        precondition(book.visible.isEmpty && book.pendingFiles == 2)
        let review = NotebookReview(book: book, today: .now)
        precondition(review.remaining == 3 && review.modifiedToday == 0 && review.updates.isEmpty)
        precondition(NotebookDay.date("2024-02-29") != nil && NotebookDay.date("2026-02-29") == nil)
        precondition(NotebookDay.date("2026-1-1") == nil)
        let remote = NotebookRemoteFixture()
        let path = "daily/todos/2026.md"
        remote.files = ["daily/todos/README.md": "保留", "todos/2026.md": "其他笔记本"]
        let sync = NotebookSync(repository: remote, directory: "/daily")
        let (sent, _) = try await sync.run(book)
        precondition(sent.pendingFiles == 0 && remote.files[path] == expected && remote.files.count == 4)
        precondition(remote.files["daily/todos/README.md"] == "保留" && remote.files["todos/2026.md"] == "其他笔记本")
        let (restored, _) = try await sync.run(NotebookBook())
        precondition(restored.todos.items.count == 4 && restored.visible.isEmpty && restored.pendingFiles == 0)
        var local = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(sent))
        var moved = milk
        moved.day = "2027-01-01"
        moved.title = "买鲜奶"
        try local.todos.replace(milk, with: moved)
        precondition(local.pendingFiles == 2 && (try? local.todos.replace(milk, with: nil)) == nil)
        remote.files[path] = expected.replacingOccurrences(of: "- [ ] 交电费", with: "- [x] 交电费")
        remote.head = "remote"
        let (both, _) = try await sync.run(local)
        precondition(both.todos.items.first == moved && both.todos.items.first { $0.title == "交电费" }?.done == true)
        precondition(remote.files[path]?.contains("买牛奶") == false && remote.files["daily/todos/2027.md"]?.contains("买鲜奶") == true)
        var during = local
        try during.todos.replace(previous, with: nil)
        try during.todos.finishSync(from: local.todos, result: both.todos)
        precondition(during.todos.items.count == 3 && during.todos.dirtyYears == ["2025"])
        let (removed, _) = try await sync.run(during)
        precondition(remote.files["daily/todos/2025.md"] == "# 2025 年待办\n" && removed.pendingFiles == 0)

        var conflict = removed
        try conflict.todos.replace(parcel, with: nil)
        remote.files[path] = remote.files[path]!.replacingOccurrences(of: "取快递", with: "取包裹")
        remote.head = "conflict"
        let failed = try? await sync.run(conflict)
        precondition(failed == nil && remote.files[path]?.contains("取包裹") == true)
        remote.files[path] = expected + "未知内容\n"
        let malformed = try? await sync.run(conflict)
        precondition(malformed == nil && remote.files[path]?.hasSuffix("未知内容\n") == true)
        var parallel = sent.todos
        let bread = NotebookTodo(day: milk.day, title: "买面包")
        try parallel.replace(nil, with: bread)
        let withBills = expected.replacingOccurrences(of: "- [x] 取快递", with: "- [x] 取快递\n- [ ] 缴费")
        try parallel.pull(year: "2026", raw: withBills)
        precondition(parallel.items.filter { $0.day == milk.day }.map(\.title) == ["买牛奶", "取快递", "买面包", "缴费"])
        var retry = sent.todos
        try retry.replace(nil, with: bread)
        try retry.pull(year: "2026", raw: parallel.markdown("2026"))
        precondition(retry.items.count == parallel.items.count && retry.dirtyYears.isEmpty)

        let root = NotebookRemoteFixture()
        let rootSync = NotebookSync(repository: root, directory: "/")
        _ = try await rootSync.run(book)
        precondition(root.files["todos/2026.md"] == expected)
        print("Notebook todos: date grouping, annual Markdown, root, isolation, roundtrip, conflicts and concurrent edits passed")
    }

    private static func todoConversationTests() throws {
        var book = NotebookBook()
        let add = NotebookMessage(thread: UUID(), input: "提醒我下班买牛奶", mode: .automatic)
        book.messages.append(add)
        let request = try NotebookRequest(book: book, message: add)
        let args = ["title": "下班买牛奶", "date": "2026-12-16"]
        let change = try request.todoChange(name: "add_todo", arguments: args)
        try book.applyTodo(change, message: add.id, confirm: true)
        precondition(!book.messages[0].pending && book.todos.items.isEmpty)
        try book.applyTodo(change, message: add.id, confirm: false)
        precondition(book.visible.isEmpty && book.todos.items == [change.after])
        let complete = NotebookMessage(thread: add.thread, input: "牛奶已经买了", mode: .automatic)
        book.messages.append(complete)
        let next = try NotebookRequest(book: book, message: complete)
        precondition(next.simpleTasks == [change.after])
        let done = try next.todoChange(name: "complete_todo", arguments: ["id": change.after.id.uuidString])
        precondition((try? next.todoChange(name: "complete_todo", arguments: ["id": UUID().uuidString])) == nil)
        try book.applyTodo(done, message: complete.id, confirm: false)
        precondition(book.todos.items.first?.done == true && (try? book.undoTodo(add.id)) == nil)
        try book.undoTodo(complete.id)
        let page = UUID()
        try book.write(page, revision: nil, text: .init(title: "杭州旅行", body: "- [ ] 订酒店\n- [x] 买票"), source: .manual)
        let query = NotebookMessage(thread: add.thread, input: "我还有哪些事情没做？", mode: .automatic)
        let all = try NotebookRequest(book: book, message: query)
        precondition(all.localAnswer?.contains("订酒店") == true && all.localAnswer?.contains("下班买牛奶") == true)
        precondition(all.localAnswer?.contains("买票") == false && (try? all.todoChange(name: "add_todo", arguments: args)) == nil)
        for mode in [NotebookMode.chat, .page(page), .reading(page), .create] {
            let other = NotebookMessage(thread: UUID(), input: "买牛奶", mode: mode)
            let scoped = try NotebookRequest(book: book, message: other)
            precondition(scoped.simpleTasks.isEmpty && (try? scoped.todoChange(name: "add_todo", arguments: args)) == nil)
        }
        let weekly = NotebookMessage(thread: UUID(), input: "帮我整理一份本周待办。", mode: .automatic)
        let summary = try NotebookRequest(book: book, message: weekly)
        precondition(summary.readOnly && summary.prompt.contains("订酒店") && summary.prompt.contains("下班买牛奶"))
        let cleaning = NotebookMessage(thread: UUID(), input: "新增待办，整理书桌", mode: .automatic)
        let writable = try NotebookRequest(book: book, message: cleaning)
        precondition(!writable.readOnly)
        let note = book.pages[page]!
        let task = NotebookMarkdown(note.content!.body).tasks[0]
        try book.changeTask(task, in: note, title: "订民宿", done: false)
        let updated = book.pages[page]!
        try book.changeTask(NotebookMarkdown(updated.content!.body).tasks[0], in: updated, title: nil, done: false)
        precondition(book.pages[page]?.content?.body == "- [x] 买票")
        print("Notebook todos: AI proposals, completion, scope, overview, note edit and undo passed")
    }

    private static func agendaTests() throws {
        var book = NotebookBook()
        let date = NotebookDay.date("2026-12-31")!
        let note = UUID()
        try book.write(note, revision: nil, text: .init(title: "旅行", body: "- [ ] 看酒店\n- [x] 订车票"), source: .manual)
        for item in [NotebookTodo(day: "2026-12-30", title: "昨天的事"),
                     NotebookTodo(day: "2026-12-31", title: "取快递"),
                     NotebookTodo(day: "2026-12-31", title: "买牛奶", done: true),
                     NotebookTodo(day: "2027-01-01", title: "给家人打电话")] {
            try book.todos.replace(nil, with: item)
        }
        func request(_ text: String, mode: NotebookMode = .automatic) throws -> NotebookRequest {
            let message = NotebookMessage(date: date, thread: UUID(), input: text, mode: mode)
            return try NotebookRequest(book: book, message: message)
        }
        for text in ["我今天有哪些事情", "今天我要做什么？", "今天有什么安排", "今天还有啥事要做吗？", "帮我看看今日的待办清单", "今天还有什么要做的"] {
            let query = try request(text)
            let answer = query.localAnswer ?? ""
            precondition(query.readOnly && query.target == nil && answer.contains("取快递"), text)
            precondition(answer.contains("未指定日期") && answer.contains("看酒店"))
            precondition(!["买牛奶", "订车票", "昨天的事", "给家人打电话"].contains(where: answer.contains))
        }
        let tomorrow = try request("明天有哪些任务？").localAnswer ?? ""
        precondition(tomorrow.contains("2027-01-01") && tomorrow.contains("给家人打电话") && !tomorrow.contains("取快递"))
        for mode in [NotebookMode.chat, .page(note), .reading(note), .create] {
            let scoped = try request("我今天有哪些事情", mode: mode)
            precondition(scoped.localAnswer == nil && !scoped.prompt.contains("取快递"))
        }
        let add = try request("今天新增待办，取快递")
        let topic = try request("今天旅行有哪些事情？")
        precondition(!add.readOnly && add.localAnswer == nil && topic.target?.id == note)
        book = NotebookBook()
        let empty = try request("我今天有哪些事情")
        precondition(empty.localAnswer?.contains("没有未完成") == true)
        print("Notebook agenda: natural queries, scoped reads, undated tasks, empty list and year boundary passed")
    }

    private static func richTextTests() async throws {
        let thread = UUID()
        var book = NotebookBook()
        let message = NotebookMessage(thread: thread, input: "整理一篇行程", mode: .automatic, newNoteFormat: .html)
        book.messages.append(message)
        let request = try NotebookRequest(book: book, message: message)
        let title = "出发 <计划> & 路线"
        let source = """
        <h2>周六</h2><p onclick="x()">走<strong>东线</strong></p><script>bad()</script><img src="x"><ul><li>看海</li></ul>
        <div class="echarts" id="trend"></div>
        <script>echarts.init(document.getElementById('trend')).setOption({series:[{type:'pie',data:[1,2]}]})</script>
        <pre class="mermaid">flowchart TD
        A-->B</pre>
        """
        let arguments = ["title": title, "html": source]
        let md = ["title": title, "body": "周六"]
        precondition((try? request.proposal(name: "create_note", arguments: md)) == nil)
        let first = try request.proposal(name: "create_html", arguments: arguments)
        let id = first.id
        let value = first.text
        precondition(!value.excerpt.contains("bad()") && value.excerpt.contains("走东线"))
        precondition(value.format == .html && value.body.contains("走东线") && !value.body.contains("<strong>"))
        precondition(value.file.contains("<strong>东线</strong>") && value.file.contains("&lt;计划&gt; &amp;"))
        let theme = NotebookText.appearance
        precondition(value.html == theme + source && value.file.contains(theme + source))
        precondition(theme.contains("color-scheme: light dark") && theme.contains("@media (prefers-color-scheme: dark)"))
        for key in ["bg", "text", "muted", "card", "border", "accent"] {
            precondition(theme.components(separatedBy: "--note-" + key + ":").count == 3)
        }
        let document = NotebookText.readerDocument(value.html!)
        precondition(document.components(separatedBy: theme).count == 2 && document.contains("<body>" + source))
        precondition(!value.body.contains("--note-") && !value.excerpt.contains("color-scheme"))
        precondition((try? NotebookText.generatedRich(title: title, source: "没有 HTML")) == nil)
        precondition(!value.body.contains("bad()") && AssistantHTML(source)?.fragment.contains("<script") == false)
        let interactive = "<button id=\"count\">0</button><script>document.getElementById('count').onclick = e => e.target.textContent++</script>"
        let demo = try NotebookText.rich(title: "计数器", source: interactive)
        let roundtrip = try NotebookText.readHTML(demo.file)
        precondition(roundtrip.html == interactive && roundtrip == demo)
        let readerDocument = NotebookText.readerDocument(interactive)
        precondition(readerDocument.contains(interactive) && readerDocument.contains("script-src 'unsafe-inline'"))
        precondition(readerDocument.contains("connect-src 'none'") && readerDocument.contains("frame-src 'none'"))
        precondition(readerDocument.components(separatedBy: "<body>").first?.contains("notebook-reader-ready") == true)
        let external = "<script src=\"https://\(UUID().uuidString)/library.js\"></script><p>行程</p>"
        precondition(NotebookText.hasOnlineResources(external) && !NotebookText.hasOnlineResources(interactive))
        let offline = NotebookText.readerDocument(external)
        let online = NotebookText.readerDocument(external, online: true)
        precondition(offline.contains(external) && !offline.contains("script-src 'unsafe-inline' https:"))
        precondition(online.contains(external) && online.contains("script-src 'unsafe-inline' https:"))
        precondition(online.contains("connect-src https:") && online.contains("img-src data: blob: notebook-image: https:"))
        precondition(online.contains("frame-src 'none'") && online.contains("form-action 'none'"))
        precondition(online.contains("no-referrer") && !online.contains("unsafe-eval"))
        precondition(NotebookText.readerDocument(external) == offline)
        try book.stage(first, message: message.id)
        precondition((try? book.revise(first, message: message.id, edited: value)) == nil)
        precondition(book.visible.isEmpty)
        try book.confirm(first, message: message.id)
        book.messages[0].thinking = "仅在本机展示的思考摘要"
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(book.messages[0].thinking == "仅在本机展示的思考摘要")
        precondition(book.conversationFormat(thread) == .html && book.conversationFormat(UUID()) == nil)
        var switching = book
        switching.messages.append(.init(thread: thread, input: "继续聊", mode: .reading(id)))
        precondition(switching.conversationMode(thread) == .reading(id) && switching.conversationFormat(thread) == .html)
        switching.pages[id] = nil
        precondition(switching.conversationMode(thread) == .chat)
        switching.messages.append(.init(thread: thread, input: "另开", mode: .automatic))
        precondition(switching.conversationMode(thread) == .automatic && switching.conversationFormat(thread) == nil)
        let page = book.pages[id]!
        precondition(page.filename.hasSuffix(".html") && page.content == value && book.messages[0].newNoteFormat == .html)
        precondition((try? book.addTask("修改", to: page)) == nil)
        let changed = try NotebookText.rich(title: title, source: "<p>改写</p>")
        precondition((try? book.write(id, revision: page.revision, text: changed, source: .manual)) == nil)
        precondition((try? book.write(id, revision: page.revision, text: .init(title: title, body: "纯文本"), source: .manual)) == nil)
        let reader = try NotebookRequest(book: book, message: .init(thread: thread, input: "总结这篇笔记", mode: .reading(id)))
        precondition(reader.readOnly && (try? reader.proposal(name: "edit_html", arguments: arguments)) == nil)
        let markdown = try NotebookRequest(book: book, message: .init(thread: UUID(), input: "另写一篇", mode: .create, newNoteFormat: .markdown))
        precondition((try? markdown.proposal(name: "create_html", arguments: arguments)) == nil)
        let edit = NotebookMessage(thread: thread, input: "改走西线", mode: .page(id))
        book.messages.append(edit)
        let update = try NotebookRequest(book: book, message: edit)
        precondition(!update.prompt.contains("仅在本机展示的思考摘要"))
        precondition(update.prompt.contains("HTML 正文") && update.prompt.contains("东线"))
        precondition(!update.prompt.contains("hako-note-appearance"))
        precondition((try? update.proposal(name: "edit_note", arguments: ["edits": [], "append": "测试"])) == nil)
        let newSource = source.replacingOccurrences(of: "东线", with: "西线")
        let replacement = try update.proposal(name: "edit_html", arguments: ["title": title, "html": newSource])
        precondition(replacement.text.html == theme + newSource)
        let repeated = try NotebookText.generatedRich(title: title, source: replacement.text.html!)
        precondition(repeated == replacement.text)
        try book.stage(replacement, message: edit.id)
        precondition(book.pages[id]?.content == value)
        try book.confirm(replacement, message: edit.id)
        precondition(book.pages[id]?.content?.html?.contains("西线") == true)
        try book.undo(edit.id)
        precondition(book.pages[id]?.content == value)
        let remote = NotebookRemoteFixture()
        let sync = NotebookSync(repository: remote, directory: "/daily")
        let note = UUID()
        try book.write(note, revision: nil, text: .init(title: "手写", body: "- [ ] 订票"), source: .manual)
        let (sent, _) = try await sync.run(book)
        let path = "daily/" + page.filename
        precondition(remote.files[path] == value.file && remote.files["daily/" + book.pages[note]!.filename] == "# 手写\n\n- [ ] 订票\n")
        precondition(remote.files.count == 2 && value.file.utf8.count < source.utf8.count + theme.utf8.count + 128)
        precondition(remote.files.values.allSatisfy { !$0.contains("仅在本机展示的思考摘要") })
        let (restored, _) = try await sync.run(NotebookBook())
        precondition(restored.pendingFiles == 0 && restored.pages[id]?.content == value && restored.visible.count == 2)
        var local = sent
        try local.write(id, revision: local.pages[id]?.revision, text: changed, source: .assistant)
        remote.files[path] = replacement.text.file
        remote.head = "remote-html"
        let (conflict, count) = try await sync.run(local)
        precondition(count == 1 && conflict.visible.contains { $0.localCopy && $0.content?.html == changed.html })
        precondition(conflict.pages[id]?.content == replacement.text)
        var deleting = conflict
        try deleting.write(id, revision: deleting.pages[id]?.revision, text: nil, source: .manual)
        _ = try await sync.run(deleting)
        precondition(remote.files[path] == NotebookPage.removed && remote.files.count == 2)
        let (deleted, _) = try await sync.run(restored)
        precondition(deleted.pages[id]?.content == nil && deleted.pages[note]?.content != nil)
        print("Notebook rich text: formats, inline script round-trip, static previews, AI-only writes, revision undo, mixed sync, conflicts and deletion passed")
    }

    @MainActor static func main() async throws {
        await sessionTests()
        try searchTests()
        try providerTests()
        try libraryTests()
        try attachmentTests()
        try await imageSyncTests()
        try await rootTests()
        try editingTests()
        try suggestionTests()
        try reviewTests()
        try await todoTests()
        try todoConversationTests()
        try agendaTests()
        try await richTextTests()
        var book = NotebookBook()
        let thread = UUID()
        let first = NotebookMessage(thread: thread, input: "记一下杭州行程", mode: .automatic)
        book.messages.append(first)
        let initial = try NotebookRequest(book: book, message: first)
        let creation = try initial.proposal(name: "create_note", arguments: [
            "title": "杭州周末游", "body": "周六出发\n预算 2000 元\n- [ ] 订酒店"
        ])
        try book.stage(creation, message: first.id)
        precondition(book.visible.isEmpty && book.pendingFiles == 0)
        try book.confirm(creation, message: first.id)
        let id = creation.id
        precondition((try? book.confirm(creation, message: first.id)) == nil)
        var reverted = book
        try reverted.undo(first.id)
        precondition(reverted.visible.isEmpty && reverted.messages.first?.changeID == nil)
        let question = NotebookMessage(thread: thread, input: "如果周日去会不会更好？", mode: .automatic)
        let read = try NotebookRequest(book: book, message: question)
        precondition(read.readOnly && read.target?.id == id)
        precondition((try? read.proposal(name: "edit_note", arguments: [:])) == nil)
        let chat = NotebookMessage(thread: thread, input: "记住另一个想法", mode: .chat)
        let chatOnly = try NotebookRequest(book: book, message: chat)
        precondition(chatOnly.readOnly && chatOnly.target == nil)

        let move = NotebookMessage(thread: thread, input: "那就改成周日，预算不变", mode: .automatic)
        book.messages.append(move)
        let request = try NotebookRequest(book: book, message: move)
        let sunday = try request.proposal(name: "edit_note", arguments: [
            "edits": [["before": "周六出发", "after": "周日出发"]], "append": ""
        ])
        try book.stage(sunday, message: move.id)
        try book.confirm(sunday, message: move.id)
        let stay = NotebookMessage(thread: UUID(), input: "杭州那趟的酒店订好了，花了 680 元", mode: .automatic)
        book.messages.append(stay)
        let next = try NotebookRequest(book: book, message: stay)
        let hotel = try next.proposal(name: "edit_note", arguments: [
            "edits": [["before": "- [ ] 订酒店", "after": "- [x] 订酒店"]], "append": "费用 680 元"
        ])
        try book.stage(hotel, message: stay.id)
        precondition(book.pages[id]?.content == sunday.text)
        try book.confirm(hotel, message: stay.id)
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(book.visible.count == 1 && book.pages[id]?.content?.body == "周日出发\n预算 2000 元\n- [x] 订酒店\n费用 680 元")
        let followUp = NotebookMessage(thread: stay.thread, input: "还剩多少钱？", mode: .automatic)
        let balance = try NotebookRequest(book: book, message: followUp)
        precondition(balance.readOnly && balance.target?.id == id && balance.localAnswer == nil)
        precondition(balance.prompt.contains("预算 2000 元") && balance.prompt.contains("费用 680 元"))
        precondition((try? balance.proposal(name: "edit_note", arguments: [:])) == nil)
        precondition((try? book.undo(move.id)) == nil)
        try book.undo(stay.id)
        precondition(book.pages[id]?.content == sunday.text)

        let duplicate = UUID()
        try book.write(duplicate, revision: nil, text: .init(title: "苏州行程", body: "订酒店"), source: .manual)
        let unclear = NotebookMessage(thread: UUID(), input: "酒店订好了", mode: .automatic)
        let ambiguous = try NotebookRequest(book: book, message: unclear)
        precondition(ambiguous.candidates.count == 2 && ambiguous.target == nil)
        let manual = NotebookMessage(thread: thread, input: "补充费用", mode: .page(duplicate))
        book.messages.append(manual)
        let targeted = try NotebookRequest(book: book, message: manual)
        let proposal = try targeted.proposal(name: "edit_note", arguments: [
            "edits": [[String: String]](), "append": "费用 680 元"
        ])
        precondition(!targeted.prompt.contains("周日出发"))
        try book.stage(proposal, message: manual.id)
        try book.write(duplicate, revision: book.pages[duplicate]?.revision, text: .init(title: "苏州行程", body: "已订酒店"), source: .manual)
        precondition((try? book.confirm(proposal, message: manual.id)) == nil)
        precondition(book.messages.last?.proposal == proposal)

        let remote = NotebookRemoteFixture()
        let sync = NotebookSync(repository: remote, directory: "notes")
        precondition(NotebookSync.normalizedDirectory("../notes") == nil && NotebookSync.normalizedDirectory("a//b") == nil)
        let switched = NotebookSync(repository: remote, directory: "notes", isCurrent: { false })
        let ignored = try? await switched.run(book)
        precondition(ignored == nil && remote.checks == 0)
        remote.privateRemote = false
        let denied = try? await sync.run(book)
        precondition(denied == nil && remote.reads == 0)
        remote.privateRemote = true
        remote.stale = true
        let stale = try? await sync.run(book)
        precondition(stale == nil && remote.files.isEmpty)
        remote.stale = false
        let (uploaded, _) = try await sync.run(book)
        precondition(remote.files.count == 2 && !remote.files.values.contains(where: { $0.contains(first.input) }))
        let (restored, _) = try await sync.run(NotebookBook())
        precondition(restored.pages[id]?.content == sunday.text && restored.messages.isEmpty)
        var removed = uploaded
        try removed.write(duplicate, revision: removed.pages[duplicate]?.revision, text: nil, source: .manual)
        let (without, _) = try await sync.run(removed)
        precondition(without.visible.count == 1)
        let (deleted, _) = try await sync.run(restored)
        precondition(deleted.pages[duplicate]?.content == nil && deleted.visible.count == 1)
        var local = without
        try local.write(id, revision: local.pages[id]?.revision, text: .init(title: "行程", body: "我改过了"), source: .manual)
        let path = "notes/" + local.pages[id]!.filename
        remote.files[path] = "# 行程\n\n远程改动\n"
        remote.head = "new"
        let (merged, conflicts) = try await sync.run(local)
        precondition(conflicts == 1 && merged.visible.contains(where: { $0.localCopy && $0.content?.body == "我改过了" }))
        precondition(merged.pages[id]?.content?.body == "远程改动" && remote.files.count == 2)
        remote.files[path] = nil
        remote.head = "removed"
        let (kept, _) = try await sync.run(merged)
        precondition(remote.files[path] == nil && kept.pages[id]?.localCopy == true)
        print("Notebook: conversation, protected edits, undo, persistence, matching, privacy, sync and conflicts passed")
    }
}
