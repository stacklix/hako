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
            precondition(changes["deletions"] == [["path": "daily/原名.md"]])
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
            target["tree"] = ["entries": [["name": "test.md", "type": "blob", "mode": 0o100644]]]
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
        var entries = [String: String]()
        for key in Set(files.keys).union(binaries.keys) where key.hasPrefix(prefix) {
            let path = String(key.dropFirst(prefix.count))
            entries[String(path.split(separator: "/")[0])] = path.contains("/") ? "tree" : "blob"
        }
        return .init(head: head, entries: entries.map { .init(name: $0.key, kind: $0.value) })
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
    func commit(data: [String: Data], deleting: Set<String>, expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        let text = data.filter { !$0.key.contains("images/") }.mapValues { String(decoding: $0, as: UTF8.self) }
        let result = try await commit(files: text, expectedHead: expectedHead, message: message)
        if case .committed = result {
            for path in deleting { files[path] = nil }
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

    private static func progressTests() {
        precondition(NotebookProgress.model(hasText: false, hasThinking: false) == nil)
        precondition(NotebookProgress.model(hasText: false, hasThinking: true) == "正在思考…")
        precondition(NotebookProgress.model(hasText: true, hasThinking: true) == "正在生成回复…")
        precondition(NotebookProgress.model(hasText: true, hasThinking: false) == "正在生成回复…")
        let calls = NotebookProgress.calls([
            .init(name: "read_note", result: "内部信息"),
            .init(name: "validation", result: "未执行"),
            .init(name: "run_script", result: "脚本结果"),
            .init(name: "read_note", result: "另一篇笔记"),
            .init(name: "edit_note", result: "修改内容")
        ])
        precondition(calls.map(\.tool.label) == ["读取笔记", "离线计算", "读取笔记", "修改笔记草稿"])
        precondition(calls.map(\.id) == [0, 2, 3, 4] && calls.allSatisfy { $0.arguments == nil })
        precondition(calls[0].summary == "内部信息" && calls[0].output == nil)
        let sanitized = NotebookProgress.output(#"[{"password":"sensitive","nested":{"count":3}}]"#)
        precondition(!sanitized.contains("sensitive") && sanitized.contains("已隐藏") && sanitized.contains("count"))
        let longOutput = NotebookProgress.output("a" + String(repeating: "字", count: 40_000))
        precondition(longOutput.contains("结果过长") && !longOutput.contains("�") && longOutput.utf8.count < 100_000)
        precondition(NotebookProgress.parameters([:]) != nil)
        let filtered = NotebookProgress.parameters(["url": "https://example.invalid/?key=sensitive",
                                                    "nested": [["access_token": "sensitive"]]])
        precondition(filtered?.contains("sensitive") == false)
        let large = NotebookProgress.parameters(["body": String(repeating: "字", count: 100_000)])
        precondition(large?.contains("参数过长") == true && large!.utf8.count < 100_000)
        print("Notebook progress: thinking, reply, ordered tool labels and hidden payloads passed")
    }

    private static func relatedThreadTests() throws {
        var book = NotebookBook()
        let id = UUID(), other = UUID()
        let note = NotebookText(title: "同名笔记", body: "正文")
        try book.write(id, revision: nil, text: note, source: .manual)
        try book.write(other, revision: nil, text: note, source: .manual)
        book.messages = [.init(thread: UUID(), input: note.title, mode: .page(other))]
        precondition(book.relatedThread(for: id) == nil)
        let edit = NotebookMessage(thread: UUID(), input: "更新", mode: .automatic)
        book.messages.append(edit)
        try book.write(id, revision: book.pages[id]?.revision, text: .init(title: "改名", body: "正文"),
                       source: .assistant, message: edit.id)
        precondition(book.relatedThread(for: id) == edit.thread)
        var multi = NotebookMessage(thread: UUID(), input: "整理成两篇", mode: .automatic)
        multi.batchChanges = [id: UUID(), other: UUID()]
        book.messages.append(multi)
        precondition(book.relatedThread(for: id) == multi.thread)
        var automatic = NotebookMessage(thread: UUID(), input: "继续", mode: .automatic)
        automatic.pageID = id
        book.messages.append(automatic)
        precondition(book.relatedThread(for: id) == automatic.thread)
        let reading = NotebookMessage(thread: UUID(), input: "总结", mode: .reading(id))
        book.messages.append(reading)
        book.messages.append(.init(thread: UUID(), input: "不相关", mode: .chat))
        precondition(book.relatedThread(for: id) == reading.thread && book.relatedThread(for: other) == multi.thread)
        let pending = NotebookMessage(thread: UUID(), input: "继续写", mode: .page(id))
        book.messages.append(pending)
        precondition(book.relatedThread(for: id) == pending.thread)
        book.messages.removeAll()
        precondition(book.relatedThread(for: id) == nil)
        print("Notebook page chat: same-title isolation, changes, batches, latest references and new chat passed")
    }

    @MainActor static func webClipTests() async throws {
        var book = NotebookBook()
        let url = "https://news.example.invalid/articles/1234567890123456789?lang=zh"
        func request(_ input: String, mode: NotebookMode = .automatic, format: NotebookContentFormat? = nil) throws -> NotebookRequest {
            try NotebookRequest(book: book, message: .init(thread: UUID(), input: input, mode: mode, newNoteFormat: format))
        }
        let save = try request(url + "\n\n把这个页面的内容保存到笔记中")
        var clipping = NotebookTurn(save)
        let clipArgs = ["url": url, "action": "clip", "focus": "保留正文和配图"]
        guard case .webpage(let clip, nil) = try clipping.step(name: "read_webpage", arguments: clipArgs)
        else { preconditionFailure("Model selected clip") }
        precondition(clip.save && clip.source.absoluteString == url)
        var access = NotebookWebClip.Access(base: clip.source)
        let sameSite = try access.address("/article?view=full")
        precondition(sameSite.host == clip.source.host && sameSite.path == "/article")
        for denied in ["//other.example.invalid/", "http://news.example.invalid/", "https://127.0.0.1/",
                       "https://news.example.invalid:8000/", "/private?access_token=secret", "file:///tmp/page"] {
            precondition((try? access.address(denied)) == nil)
        }
        for _ in 0..<4 { try access.reserve("fetch") }
        precondition((try? access.reserve("fetch")) == nil)
        precondition((try? access.reserve("eval")) == nil)
        try access.charge(8_000_000)
        precondition((try? access.charge(1)) == nil)
        // A page may import a CDN script without giving the worker that origin.
        let cdn = "https://cdn.example.invalid/script.js"
        precondition(NotebookWebClip.permits(URL(string: cdn)!))
        precondition((try? access.address(cdn)) == nil)
        precondition((try? access.address("https://news.example.invalid.other.invalid/")) == nil)
        precondition((try? access.address("https://api.news.example.invalid/")) == nil)
        var nextTask = NotebookWebClip.Access(base: clip.source)
        try nextTask.reserve("fetch")
        precondition(nextTask.remaining == 15 && nextTask.bytesLeft == 8_000_000)
        let nextAddress = try nextTask.address("/api/article")
        precondition(nextAddress.host == clip.source.host && nextAddress.path == "/api/article")
        for _ in 0..<4 { try nextTask.reserve("html") }
        precondition((try? nextTask.reserve("html")) == nil)
        precondition((try? nextTask.reserve("extract")) == nil)
        typealias Harness = NotebookWebClip.Harness
        guard case .inspect(let fragment) = try Harness.parse(#"{"inspect":"动态结构"}"#),
              case .article(let live) = try Harness.parse(#"{"title":"接口","blocks":[{"text":"动态正文"}]}"#)
        else { preconditionFailure() }
        precondition(live.plain == "动态正文" && fragment == "动态结构")
        let bookmark = try request("创建一个笔记，用来收藏各种链接\n第一个 " + url)
        var mode = NotebookMode.automatic
        mode.readOnly.toggle()
        precondition(mode == .chat)
        mode.readOnly.toggle()
        precondition(mode == .automatic)
        let selected = UUID()
        mode = .page(selected)
        mode.readOnly.toggle()
        precondition(mode == .reading(selected))
        mode.readOnly.toggle()
        precondition(mode == .page(selected))
        var webDisabled = false
        for disabled in [true, false] {
            webDisabled.toggle()
            let outgoing = NotebookMessage(thread: UUID(), input: "查看网页 " + url, mode: .automatic,
                                           webDisabled: webDisabled ? true : nil)
            let turn = NotebookTurn(try NotebookRequest(book: NotebookBook(), message: outgoing))
            precondition(turn.tools.contains(.web) == !disabled && turn.tools.contains(.webpage) == !disabled)
        }
        var collecting = NotebookTurn(bookmark)
        let write = try collecting.step(name: "create_note", arguments: ["format": "markdown", "title": "链接收藏夹", "body": "- " + url])
        let neverSearch: NotebookTurn.Lookup = { _ in preconditionFailure("Unexpected search") }
        let neverOpen: NotebookTurn.Extract = { _, _ in preconditionFailure("Unexpected webpage read") }
        guard case .feedback = try await collecting.execute(write, lookup: neverSearch, extract: neverOpen, run: { _ in preconditionFailure() })
        else { preconditionFailure("Bookmark without fetching") }
        precondition(collecting.drafts.first?.text.body == "- " + url && !collecting.usedNetwork && collecting.sources.isEmpty)
        var ambiguous = NotebookTurn(try request(url))
        guard case .finish(.answer(_, true)) = try ambiguous.step(name: "ask_user", arguments: ["confirmation": true, "question": "要保存原文吗？"])
        else { preconditionFailure("Bare link may require clarification") }
        precondition(!ambiguous.usedNetwork)
        var question = ambiguous.request.message
        question.reply = "要保存原文吗？"
        question.asksConfirmation = true
        var history = NotebookBook()
        history.messages = [question]
        var followUp = NotebookMessage(thread: question.thread, input: "是", mode: .automatic)
        let confirmed = try NotebookRequest(book: history, message: followUp)
        precondition(confirmed.webLinks == [clip.source])
        history.messages[0].asksConfirmation = false
        let open = try NotebookRequest(book: history, message: followUp)
        precondition(open.webLinks == [clip.source] && !history.canAnswer(history.messages[0], mode: .automatic))
        history.messages[0].asksConfirmation = nil
        let unrelated = try NotebookRequest(book: history, message: followUp)
        precondition(unrelated.webLinks.isEmpty)
        history.messages[0].asksConfirmation = true
        followUp.webDisabled = true
        let denied = try NotebookRequest(book: history, message: followUp)
        precondition(denied.webLinks.isEmpty)
        var readOnly = NotebookTurn(try request("总结网页 " + url, mode: .chat))
        precondition((try? readOnly.step(name: "read_webpage", arguments: clipArgs)) == nil)
        let readArgs = ["url": url, "action": "read", "focus": "网页表格"]
        let readStep = try readOnly.step(name: "read_webpage", arguments: readArgs)
        precondition((try? readOnly.step(name: "read_webpage", arguments: readArgs)) == nil)
        var offline = NotebookTurn(try NotebookRequest(book: book, message:
            .init(thread: UUID(), input: "保存 " + url, mode: .automatic, webDisabled: true)))
        precondition((try? offline.step(name: "read_webpage", arguments: clipArgs)) == nil)
        precondition(offline.request.webLinks.isEmpty && !offline.request.readOnly)
        var multiple = NotebookTurn(try request(url + "\n" + cdn + "\n" + url))
        precondition(multiple.availableLinks.count == 2)
        precondition((try? multiple.step(name: "read_webpage", arguments: ["url": url + "&x=1", "action": "read", "focus": "网页表格"])) == nil)
        precondition((try? multiple.step(name: "read_webpage", arguments: ["url": url, "action": "unknown"])) == nil)
        precondition(!multiple.usedNetwork)
        let firstRead = try multiple.step(name: "read_webpage", arguments: readArgs)
        precondition(multiple.availableLinks.map(\.absoluteString) == [cdn])
        for link in ["http://news.example.invalid", "https://localhost/a", "https://127.0.0.1/", "https://[::1]/",
                     "https://name@news.example.invalid/", "https://news.example.invalid/?token=test"] {
            precondition(!NotebookWebClip.permits(URL(string: link)!))
        }
        let photo = URL(string: "https://photo.example.invalid/img.jpg")!
        let image = NotebookImage(path: "images/ai-" + UUID().uuidString.lowercased() + ".jpg")!
        let article = NotebookWebClip.Article(title: "标题", blocks: [.init(text: "第一段"), .init(image: photo),
            .init(text: "<script>不可执行</script>"), .init(text: "最后一段")])
        let extract: NotebookTurn.Extract = { plan, script in
            precondition(plan.source == clip.source)
            if script == nil { return .sample("来源片段") }
            if script == "timeout" { throw Harness.Failure.timeout }
            return .article(.init(article: article, source: .init(title: article.title, url: plan.source)))
        }
        let neverRun: NotebookTurn.Script = { _ in preconditionFailure() }
        _ = try await readOnly.execute(readStep, lookup: neverSearch, extract: extract, run: neverRun)
        _ = try await clipping.execute(.webpage(clip), lookup: neverSearch, extract: extract, run: neverRun)
        precondition(readOnly.tools.contains(.webScript))
        precondition(readOnly.modelTools(manual: true, remaining: 90) == [.loadSkills])
        precondition((try? readOnly.step(name: "load_skills", arguments: ["skills": ["search"]], manual: true)) == nil)
        _ = try readOnly.step(name: "load_skills", arguments: ["skills": ["webpage"]], manual: true)
        precondition(readOnly.modelTools(manual: true, remaining: 87) == [.webScript])
        for _ in 0..<4 {
            let retry = try readOnly.step(name: "run_web_script", arguments: ["script": "timeout"])
            guard case .feedback(let diagnostic) = try await readOnly.execute(retry, lookup: neverSearch, extract: extract, run: neverRun)
            else { preconditionFailure() }
            precondition(diagnostic.contains("超时") && readOnly.failedPage?.source == clip.source)
        }
        precondition((try? readOnly.step(name: "run_web_script", arguments: ["script": String(repeating: "a", count: 8193)])) == nil)
        let fix = try readOnly.step(name: "run_web_script", arguments: ["script": "return await query('p')"])
        let finishClip = try clipping.step(name: "run_web_script", arguments: ["script": "return await query('article')"])
        guard case .feedback(let evidence) = try await readOnly.execute(fix, lookup: neverSearch, extract: extract, run: neverRun),
              case .feedback = try await clipping.execute(finishClip, lookup: neverSearch, extract: extract, run: neverRun)
        else { preconditionFailure("Read returns content, clip prepares an intact draft") }
        precondition(evidence.contains("第一段") && clipping.drafts.count == 1 && clipping.clips[0].article.plain == article.plain)
        precondition(readOnly.sources.count == 1 && readOnly.failedPage == nil && !readOnly.tools.contains(.webScript))
        precondition(readOnly.usedNetwork && readOnly.availableLinks.contains(clip.source))
        _ = try await multiple.execute(firstRead, lookup: neverSearch, extract: { _, _ in throw NotebookWebClip.empty }, run: neverRun)
        precondition(multiple.failedPage?.source == clip.source && multiple.availableLinks.contains(clip.source))
        let raw = #"<p>第一段</p><input value="hidden-secret"><a href="/a?key=private">链接</a>"#
        let prompt = Harness.sample(raw)
        precondition(prompt.contains("第一段") && !prompt.contains("hidden-secret") && !prompt.contains("key=private"))
        guard case .article(let filtered) = try Harness.parse(#"{"title":"标题","blocks":[{"text":"最后一段"},{"image":"https://photo.example.invalid/img.jpg"},{"text":"第一段"}]}"#)
        else { preconditionFailure() }
        precondition(filtered.plain == "最后一段\n\n第一段" && filtered.blocks[1].image == photo)
        for invalid: [NotebookWebClip.Article.Block] in [[], [.init(image: photo)], [.init(text: " ")],
            [.init(text: "混合", image: photo)], [.init(text: "正文"), .init(image: URL(string:"file:///tmp/private"))]] {
            precondition((try? Harness.validate(.init(title: "标题", blocks: invalid))) == nil)
        }
        let proposal = try article.proposal(for: save, source: clip.source, images: [photo: image])
        precondition(proposal.text.body.contains(clip.source.absoluteString) && proposal.text.images == [image])
        book.messages.append(save.message)
        book.messages[0].thinking = "第一段"
        try book.stage(proposal, message: save.message.id, feedback: "已将材料分段，请确认。")
        precondition(book.messages[0].thinking == nil && book.messages[0].writeFeedback == "已将材料分段，请确认。")
        precondition(NotebookStatus.safe(article.plain, excluding: [proposal.text]) == nil)
        precondition(book.pages.isEmpty)
        try book.confirm(proposal, message: save.message.id)
        let restored = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(restored.messages[0].writeFeedback == "已将材料分段，请确认。" && restored.messages[0].proposal == nil)
        precondition(book.pages[proposal.id]?.content == proposal.text)
        var appending = NotebookTurn(try request(url, mode: .page(proposal.id)))
        precondition((try? appending.step(name: "read_webpage", arguments: clipArgs)) == nil)
        let appendArgs = ["url": url, "action": "append", "focus": "正文"]
        guard case .webpage(let more, nil) = try appending.step(name: "read_webpage", arguments: appendArgs),
              let destination = more.destination else { preconditionFailure() }
        let append = try article.proposal(for: appending.request, source: clip.source, images: [:], destination: destination)
        var automatic = NotebookTurn(try request(url))
        precondition((try? automatic.step(name: "read_webpage", arguments: appendArgs)) == nil)
        let directory = try await automatic.request.discover(query: "", offset: 0)
        automatic.request.include(directory)
        _ = try automatic.step(name: "read_note", arguments: ["id": proposal.id.uuidString, "offset": 0])
        guard case .webpage(let autoClip, nil) = try automatic.step(name: "read_webpage", arguments: appendArgs)
        else { preconditionFailure() }
        precondition(autoClip.destination?.id == proposal.id && autoClip.focus == "正文")
        let stale = NotebookWebClip.Destination(id: proposal.id, revision: UUID())
        precondition((try? article.proposal(for: automatic.request, source: clip.source, images: [:], destination: stale)) == nil)
        var manual = try request(url)
        precondition((try? manual.resumeClip(stale)) == nil && manual.target == nil)
        try manual.resumeClip(destination)
        precondition(manual.target?.id == proposal.id)
        var blocked = try request(url, mode: .create)
        precondition((try? blocked.resumeClip(destination)) == nil)
        precondition(append.id == proposal.id && append.revision != nil && append.text.body.hasPrefix(proposal.text.body))
        let rich = try article.proposal(for: request(url, format: .html), source: clip.source, images: [photo: image])
        precondition(rich.text.images == [image] && rich.text.html!.contains("&lt;script&gt;") && !rich.text.html!.contains("<script>"))
        precondition((try? article.proposal(for: request(url, mode: .chat), source: clip.source, images: [:])) == nil)
        print("Notebook web clips: bounded script loop, validated script results, attribution, inert markup, pictures, preview and confirmation passed")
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
        let matches = try service.results(data)
        precondition(Set(matches.map(\.title)) == ["Railway Station", "AI-generated", "valley.jpg"])
        precondition(matches.allSatisfy { $0.credit == "作者 · CC0" })
        var message = NotebookMessage(thread: UUID(), input: "看看照片", mode: .chat)
        let lookup = try NotebookRequest(book: NotebookBook(), message: message)
        let offline = try NotebookRequest(book: NotebookBook(), message: .init(thread: UUID(), input: "帮我总结", mode: .chat, webDisabled: true))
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
        precondition(document.questions == ["还有哪些待办？"])
        precondition(NotebookMarkdown("普通正文").questions.isEmpty)
        precondition(document.tasks.contains { !$0.done && $0.title.contains("购买硬盘") })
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
            "edits": [["before": "", "after": "总预算 3000 元"]]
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

    private static func discardPendingTests() throws {
        var book = NotebookBook()
        let page = UUID()
        let original = NotebookText(title: "行程", body: "原计划")
        try book.write(page, revision: nil, text: original, source: .manual)
        let first = NotebookMessage(thread: UUID(), input: "地图路线", mode: .automatic, photoCount: 1)
        var proposal = NotebookMessage(thread: first.thread, input: "改一下", mode: .page(page))
        proposal.proposal = .init(id: page, revision: book.pages[page]?.revision, text: .init(title: "行程", body: "草稿"))
        proposal.draftPictures = ["draft.png"]
        proposal.writeFeedback = "已起草。"
        var choosing = NotebookMessage(thread: UUID(), input: "选哪篇", mode: .automatic)
        choosing.choices = [page]
        var todo = NotebookMessage(thread: first.thread, input: "订酒店", mode: .automatic)
        let item = NotebookTodo(day: "2026-01-01", title: "订酒店")
        todo.todoProposal = .init(before: nil, after: item)
        let chat = NotebookMessage(thread: first.thread, input: "只聊天", mode: .chat)
        var complete = NotebookMessage(thread: first.thread, input: "已完成", mode: .automatic)
        complete.reply = "已回答"
        let pending = [first, proposal, choosing, todo]
        book.messages = pending + [chat, complete]
        precondition(book.messages.filter(\.awaitingOrganization).map(\.id) == pending.map(\.id))
        var outdated = first
        outdated.proposal = proposal.proposal
        for invalid in [outdated, chat, complete] {
            precondition((try? book.discardPending(invalid)) == nil)
        }
        for message in pending {
            try book.discardPending(message)
            precondition((try? book.discardPending(message)) == nil)
        }
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(!book.messages.contains(where: \.awaitingOrganization))
        precondition(book.messages.prefix(4).map(\.input) == pending.map(\.input))
        precondition(book.messages[0].photoCount == 1 && !book.messages[0].pending)
        precondition(book.messages[1].draftPictures == nil && book.messages[1].writeFeedback == nil)
        precondition(book.messages[2].choices.isEmpty && book.messages[3].todoProposal == nil)
        precondition(book.pages[page]?.content == original && book.todos.items.isEmpty)
        precondition(book.messages[4].pending && book.messages[5].reply == complete.reply)
        print("Notebook pending: discard failed messages, drafts, choices and todo proposals without changing saved data passed")
    }

    private static func draftReplacementTests() throws {
        var book = NotebookBook()
        let thread = UUID()
        let first = NotebookMessage(thread: thread, input: "整理资料", mode: .automatic)
        let other = NotebookMessage(thread: UUID(), input: "别的会话", mode: .automatic)
        let follow = NotebookMessage(thread: thread, input: "做成一个富文本吧", mode: .automatic)
        let image = NotebookImage(path: "images/ai-" + UUID().uuidString.lowercased() + ".png")!
        let old = NotebookProposal(id: UUID(), revision: nil, text: .init(title: "原稿", body: image.markdown))
        let sibling = NotebookProposal(id: UUID(), revision: nil, text: .init(title: "行程", body: "明天出发"))
        let unrelated = NotebookProposal(id: UUID(), revision: nil, text: old.text)
        book.messages = [first, other, follow]
        try book.stage([old, sibling], message: first.id, feedback: "请确认。")
        book.messages[0].draftPictures = [image.path]
        try book.stage(unrelated, message: other.id)
        var turn = NotebookTurn(try NotebookRequest(book: book, message: follow))
        var args = ["format": "html", "title": "改名", "body": "<p>内容</p>" + image.html, "replaces": unrelated.id.uuidString]
        precondition((try? turn.step(name: "create_note", arguments: args)) == nil)
        args["replaces"] = old.id.uuidString
        _ = try turn.step(name: "create_note", arguments: args)
        precondition(book.messages[0].drafts == [old, sibling])
        try book.stage(turn.drafts, message: follow.id, feedback: nil)
        let rich = turn.drafts[0]
        precondition(rich.id == old.id && rich.text.html != nil)
        precondition(book.messages[0].drafts == [sibling] && book.messages[1].drafts == [unrelated])
        precondition(book.messages[0].draftPictures == nil && book.messages[2].draftPictures == [image.path])
        precondition((try? book.confirm([old, sibling], message: first.id)) == nil)
        let again = NotebookMessage(thread: thread, input: "再改回来", mode: .automatic)
        book.messages.append(again)
        let request = try NotebookRequest(book: book, message: again)
        let latest = try request.proposal(name: "create_note", arguments: [
            "format": "markdown", "title": "最后一版", "body": "结束", "replaces": rich.id.uuidString])
        try book.stage(latest, message: again.id)
        precondition(!book.messages[2].awaitingOrganization && !book.messages[2].canRetarget && !book.messages[2].pending)
        precondition((try? book.confirm(rich, message: follow.id)) == nil)
        try book.confirm(latest, message: again.id)
        precondition(book.visible.count == 1 && book.pages[old.id]?.content == latest.text)
        let edit = NotebookMessage(thread: thread, input: "再补一行", mode: .page(old.id))
        let next = NotebookMessage(thread: thread, input: "再改一次", mode: .page(old.id))
        book.messages += [edit, next]
        for item in [edit, next] {
            try book.stage(.init(id: old.id, revision: book.pages[old.id]?.revision,
                                 text: .init(title: "行程", body: item.input)), message: item.id)
        }
        precondition(!book.messages[4].awaitingOrganization && book.messages[5].awaitingOrganization)
        print("Notebook drafts: format changes, repeated revisions, partial batches and thread isolation passed")
    }

    private static func writingGuideTests() async throws {
        let remote = NotebookRemoteFixture()
        remote.files = ["AGENTS.md": "共用写作约定", "alpha/AGENTS.md": "忽略目录内的约定"]
        let alpha = NotebookSync(repository: remote, directory: "/alpha")
        let beta = NotebookSync(repository: remote, directory: "beta")
        func request(_ mode: NotebookMode) throws -> NotebookRequest {
            try NotebookRequest(book: NotebookBook(), message: .init(thread: UUID(), input: "记下来", mode: mode))
        }
        func guide(_ prompt: String) throws -> [String: String]? {
            let parts = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as! [[String: Any]]
            return parts.first?["笔记写入规范"] as? [String: String]
        }
        var chat = try request(.chat)
        try await chat.loadWritingGuide(from: alpha)
        precondition(remote.checks == 0 && !chat.prompt.contains("笔记写入规范"))
        var first = try request(.automatic)
        try await first.loadWritingGuide(from: alpha)
        let full = try guide(first.prompt)
        let compact = try guide(first.payload(includeHistory: false))
        precondition(full == ["当前笔记本目录": "alpha", "AGENTS.md": "共用写作约定"] && compact == full)
        var second = try request(.create)
        try await second.loadWritingGuide(from: beta)
        let other = try guide(second.prompt)
        precondition(other == ["当前笔记本目录": "beta", "AGENTS.md": "共用写作约定"])
        remote.head = "two"
        remote.files["AGENTS.md"] = "更新后的规则"
        try await second.loadWritingGuide(from: beta)
        precondition(second.prompt.contains("更新后的规则") && !first.prompt.contains("更新后的规则"))
        remote.files["AGENTS.md"] = nil
        try await first.loadWritingGuide(from: alpha)
        precondition(!first.prompt.contains("笔记写入规范"))
        let root = NotebookSync(repository: remote, directory: "/")
        var local = NotebookBook()
        let id = UUID()
        try local.write(id, revision: nil, text: .init(title: "AGENTS", body: "普通笔记"), source: .manual)
        let (saved, _) = try await root.run(local)
        precondition(remote.files["AGENTS.md"] == nil && saved.pages[id]?.remoteFilename?.hasPrefix("AGENTS-") == true)
        remote.files["AGENTS.md"] = "<!-- note-id: \(UUID().uuidString) -->\n# 规范示例"
        remote.head = "three"
        let (restored, _) = try await root.run(NotebookBook())
        precondition(restored.visible.count == 1 && restored.pages[id] != nil)
        remote.privateRemote = false
        let reads = remote.reads
        do {
            try await second.loadWritingGuide(from: beta)
            preconditionFailure("Public repositories must not supply writing instructions")
        } catch is HakoError {}
        precondition(remote.reads == reads && !second.prompt.contains("更新后的规则"))
        print("Notebook writing guide: repository scope, reload, read-only, privacy and compaction passed")
    }

    private static func sharedMemoryTests() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = NotebookMemoryFile(notebook: dir.appending(path: "a.json"))
        let other = NotebookMemoryFile(notebook: dir.appending(path: "b.json"))
        let empty = try file.load()
        precondition(file.url == dir.appending(path: "a/MEMORY.md") && empty == NotebookMemoryFile.empty)
        let thread = UUID()
        let input = "我喜欢简短回答，以后都按这个偏好来。"
        var message = NotebookMessage(thread: thread, input: input, mode: .automatic)
        var turn = NotebookTurn(try NotebookRequest(book: NotebookBook(), message: message, sharedMemory: empty))
        let value = "回答时优先使用简洁的表达。"
        let args = ["before": "", "after": "- " + value + "\n"]
        precondition(turn.tools.contains(.readMemory) && turn.tools.contains(.editMemory))
        precondition(NotebookTurn.validBatch(["read_memory", "list_notes"]))
        precondition(!NotebookTurn.validBatch(["edit_memory", "list_notes"]))
        guard case .feedback(let raw) = try turn.step(name: "read_memory", arguments: [:])
        else { preconditionFailure() }
        precondition(raw.contains("MEMORY.md") && raw.contains("共享记忆"))
        precondition(turn.receipts.last?.name == "read_memory" && turn.receipts.last?.output == nil)
        guard case .finish(.memory(let updated, let receipt)) = try turn.step(name: "edit_memory", arguments: args)
        else { preconditionFailure("The model may summarize the user's preference") }
        precondition(updated == empty + "- " + value + "\n" && receipt.changesMemory && turn.drafts.isEmpty)
        for mode in [NotebookMode.chat, .automatic] {
            let current = NotebookMessage(thread: thread, input: mode == .chat ? input : "", mode: mode)
            var restricted = NotebookTurn(try NotebookRequest(book: NotebookBook(), message: current))
            precondition(restricted.tools.contains(.readMemory) && !restricted.tools.contains(.editMemory))
            precondition((try? restricted.step(name: "edit_memory", arguments: args)) == nil)
        }
        precondition((try? turn.step(name: "edit_memory", arguments: ["after": value])) == nil)
        precondition((try? turn.step(name: "edit_memory", arguments: ["path": "other.md", "before": "", "after": value])) == nil)
        try file.save(updated, replacing: empty)
        precondition((try? file.save("丢失更新", replacing: empty)) == nil)
        var book = NotebookBook()
        message.reply = "已记住"
        message.toolReceipts = [receipt]
        book.messages = [message,
                         .init(thread: thread, input: "临时信息", mode: .chat, reply: "会话私有")]
        let next = NotebookMessage(thread: UUID(), input: "我的习惯？", mode: .chat)
        let request = try NotebookRequest(book: book, message: next, sharedMemory: file.load())
        precondition(request.prompt.contains(value) && request.payload(includeHistory: false).contains(value))
        precondition(!request.prompt.contains("临时信息") && !request.prompt.contains("会话私有"))
        let isolated = try NotebookRequest(book: NotebookBook(), message: next, sharedMemory: other.load())
        precondition(!isolated.prompt.contains(value))
        let remote = NotebookRemoteFixture()
        remote.files["MEMORY.md"] = "另一本"
        var sync = NotebookSync(repository: remote, directory: "/daily", memory: updated)
        let (saved, _) = try await sync.run(book)
        precondition(remote.files["daily/MEMORY.md"] == updated && remote.files["MEMORY.md"] == "另一本")
        let (restored, _) = try await NotebookSync(repository: remote, directory: "/daily").run(NotebookBook())
        precondition(restored.syncedMemory == updated && restored.visible.isEmpty && restored.messages.isEmpty)
        remote.files["daily/MEMORY.md"] = updated + "- 周末休息\n"
        remote.head = UUID().uuidString
        sync.memory = updated + "- 使用中文\n"
        let (merged, _) = try await sync.run(saved)
        precondition(merged.syncedMemory == updated + "- 周末休息\n- 使用中文\n")
        remote.files["daily/MEMORY.md"] = "远程重写"
        remote.head = UUID().uuidString
        sync.memory = "本机重写"
        let conflict = try? await sync.run(merged)
        precondition(conflict == nil && remote.files["daily/MEMORY.md"] == "远程重写")
        try file.save(empty, replacing: updated)
        let after = try NotebookRequest(book: book, message: .init(thread: thread, input: "你好", mode: .automatic),
                                        sharedMemory: file.load())
        precondition(!after.prompt.contains(value) && after.prompt.contains("临时信息"))
        print("Notebook shared memory: file tools, local files, cross-thread loading, isolation, removal and private sync passed")
    }

    private static func readingScrollTests() {
        var scroll = NotebookReadingScroll()
        func move(_ distance: CGFloat) {
            scroll.update(NotebookReadingScroll.offset(distance - 20, height: 1_000, viewport: 440, top: 20, bottom: 20))
        }
        precondition(NotebookReadingScroll.offset(30, height: 300, viewport: 400, top: 20, bottom: 20) == 0)
        scroll.begin(at: 0)
        for y in [100, 300, 600, 640, 600, 592, 587] { move(CGFloat(y)); precondition(!scroll.showsButton) }
        move(586)
        precondition(scroll.showsButton)
        scroll.end()
        precondition(scroll.showsButton)
        scroll.begin(at: 586)
        move(500)
        move(509)
        precondition(scroll.showsButton)
        move(510)
        precondition(!scroll.showsButton)
        move(80)
        precondition(scroll.showsButton)
        move(79)
        precondition(!scroll.showsButton)
        move(400)
        move(375)
        precondition(scroll.showsButton)
        // The button resets tracking before the return animation starts.
        scroll = NotebookReadingScroll()
        for y in [320, 200, 100, 0, -20] { move(CGFloat(y)); precondition(!scroll.showsButton) }
        scroll.begin(at: 0)
        move(300)
        scroll.end()
        move(200)
        precondition(!scroll.showsButton)
        print("Notebook reader: scroll direction, thresholds, insets, bounce and return to top passed")
    }

    @MainActor private static func syncRetryTests() async throws {
        var attempts = 0
        var delays = [Duration]()
        try await NotebookSync.withRetries(isCurrent: { true }, wait: { delays.append($0) }) {
            attempts += 1
            if attempts < 5 { throw URLError(.networkConnectionLost) }
        }
        precondition(attempts == 5 && delays == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])

        attempts = 0
        delays.removeAll()
        do {
            try await NotebookSync.withRetries(isCurrent: { true }, wait: { delays.append($0) }) {
                attempts += 1
                throw HakoError(message: String(attempts))
            }
            preconditionFailure("Persistent failure must surface")
        } catch let error as HakoError {
            precondition(error.message == "5" && attempts == 5 && delays.count == 4)
        }

        var current = true
        attempts = 0
        do {
            try await NotebookSync.withRetries(isCurrent: { current }, wait: { _ in current = false }) {
                attempts += 1
                throw URLError(.networkConnectionLost)
            }
            preconditionFailure("A different notebook must stop retries")
        } catch is CancellationError { precondition(attempts == 1) }
        do {
            try await NotebookSync.withRetries(isCurrent: { true }, wait: { _ in preconditionFailure() }) {
                throw CancellationError()
            }
            preconditionFailure("Cancellation must stop retries immediately")
        } catch is CancellationError {}

        // Simulate losing the response after the server assigned a commit.
        let remote = NotebookRemoteFixture()
        remote.files["导入.md"] = "# 导入\n正文"
        let sync = NotebookSync(repository: remote, directory: "/")
        var committedHead: String?
        attempts = 0
        try await NotebookSync.withRetries(isCurrent: { true }, wait: { _ in }) {
            attempts += 1
            let (result, conflicts) = try await sync.run(NotebookBook())
            if committedHead == nil {
                committedHead = remote.head
                throw URLError(.networkConnectionLost)
            }
            precondition(conflicts == 0 && result.visible.count == 1 && result.head == committedHead)
        }
        precondition(attempts == 2 && remote.head == committedHead)
        print("Notebook sync: fifth-attempt recovery, failure limit, scope, cancellation and lost commit response passed")
    }

    private static func remoteImportTests() async throws {
        let remote = NotebookRemoteFixture()
        let sync = NotebookSync(repository: remote, directory: "notes")
        let legacy = "notes/" + UUID().uuidString.lowercased() + ".html"
        let html = "<!DOCTYPE html><html lang=\"zh\"><head><title>旅行计划</title></head><body><p>周六</p></body></html>"
        let md = "# 采购清单\r\n- 牛奶\r\n"
        let originals = ["notes/采购.md": md, "notes/周末.html": html,
                         "notes/无标题.md": "明天去公园", "notes/片段.html": "<p>正文</p>",
                         "notes/资料.md": "---\ntags: [one]\n---\n# 资料\n\n原文\n"]
        let untouched = ["notes/README.md": "# 仓库说明", "notes/CONTRIBUTING.md": "# 提交规范",
                         "notes/other/文章.md": "# 隔离", legacy: html, "其他.md": "另一本笔记"]
        remote.files = untouched.merging(originals) { _, new in new }
        var before = NotebookBook()
        before.head = remote.head
        remote.stale = true
        let failed = try? await sync.run(before)
        precondition(failed == nil && remote.files["notes/采购.md"] == md)
        remote.stale = false
        let (book, conflicts) = try await sync.run(before)
        precondition(conflicts == 0 && book.visible.count == originals.count && book.pendingFiles == 0)
        for (path, original) in originals {
            let format: NotebookContentFormat = path.hasSuffix(".md") ? .markdown : .html
            let decoded = try NotebookNoteFile.decode(remote.files[path]!, format: format)!
            precondition(decoded.text == original && book.pages[decoded.id]?.remoteFilename == String(path.dropFirst(6)))
        }
        for (path, raw) in untouched { precondition(remote.files[path] == raw) }
        precondition(book.visible.contains { $0.content?.title == "采购清单" && $0.content?.body == "- 牛奶" })
        precondition(book.visible.contains { $0.content?.title == "无标题" && $0.content?.body == "明天去公园" })
        precondition(book.visible.contains { $0.content?.title == "旅行计划" && $0.content?.html == html })
        precondition(book.visible.contains { $0.content?.title == "片段" })
        let head = remote.head
        let (second, _) = try await sync.run(NotebookBook())
        precondition(Set(second.pages.keys) == Set(book.pages.keys) && remote.head == head)
        let (again, _) = try await sync.run(book)
        precondition(again.pages.count == originals.count && remote.head == head)
        remote.files["notes/采购.md"] = md + "- 鸡蛋\n"
        remote.head = "changed"
        let (updated, _) = try await sync.run(again)
        precondition(Set(updated.pages.keys) == Set(book.pages.keys))
        precondition(updated.visible.contains { $0.content?.body.contains("鸡蛋") == true })
        let id = updated.visible.first { $0.content?.title == "采购清单" }!.id
        let edited = NotebookNoteFile.encode("---\r\ntags: [one]\r\n---\r\n# 食材\r\n- 牛奶\r\n", id: id, format: .markdown)
        remote.files["notes/采购.md"] = edited
        remote.head = "heading-changed"
        let (changed, _) = try await sync.run(updated)
        precondition(changed.pages[id]?.remoteFilename == "食材.md" && changed.pages[id]?.content?.title == "食材")
        precondition(remote.files["notes/采购.md"] == nil && remote.files["notes/食材.md"] == edited)
        let htmlData = remote.files.removeValue(forKey: "notes/周末.html")!
        remote.files["notes/自定义.html"] = htmlData
        remote.head = "path-changed"
        let (aligned, _) = try await sync.run(changed)
        precondition(remote.files["notes/自定义.html"] == htmlData && remote.files["notes/旅行计划.html"] == nil)
        var swap = aligned
        let other = aligned.visible.first { $0.content?.title == "资料" }!.id
        try swap.write(id, revision: aligned.pages[id]?.revision, text: .init(title: "资料", body: "一"), source: .manual)
        try swap.write(other, revision: aligned.pages[other]?.revision, text: .init(title: "食材", body: "二"), source: .manual)
        let newID = UUID()
        try swap.write(newID, revision: nil, text: .init(title: "旅行计划", body: "新计划"), source: .manual)
        let (swapped, _) = try await sync.run(swap)
        precondition(swapped.pages[newID]?.remoteFilename == "旅行计划.md" && remote.files["notes/自定义.html"] == htmlData)
        precondition(swapped.pages[id]?.remoteFilename == "资料.md" && swapped.pages[other]?.remoteFilename == "食材.md")
        let (fresh, _) = try await sync.run(NotebookBook())
        precondition(fresh.pages[id]?.content?.body == "一" && fresh.pages[other]?.content?.body == "二")
        print("Notebook GitHub import: missing IDs, file preservation, scope, repeat sync and stale writes passed")
    }

    private static func memoryReferenceTests() async throws {
        let id = UUID().uuidString
        let reference = "- 以后收藏链接时，统一使用《链接收藏》<!-- note-id: \(id) -->"
        let repeated = reference + "（笔记 ID：" + id.lowercased() + "）。"
        let clean = reference + "。"
        let different = reference + "（笔记 ID：" + UUID().uuidString + "）。"
        precondition(NotebookMemoryFile.normalized(different) == different)
        precondition(NotebookMemoryFile.normalized(repeated + "\n" + different) == clean + "\n" + different)
        let edit = try NotebookMemoryFile.editing("", before: "", after: repeated)
        precondition(edit == clean && NotebookMemoryFile.normalized(edit) == edit)
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = NotebookMemoryFile(notebook: dir.appending(path: "notes.json"))
        _ = try file.load()
        try Data(repeated.utf8).write(to: file.url)
        let loaded = try file.load()
        precondition(loaded == clean && (try? String(contentsOf: file.url, encoding: .utf8)) == clean)
        let remote = NotebookRemoteFixture()
        remote.files["MEMORY.md"] = repeated
        let (book, _) = try await NotebookSync(repository: remote, directory: "/").run(NotebookBook())
        precondition(book.syncedMemory == clean && remote.files["MEMORY.md"] == clean)
        print("Notebook shared memory: one ID per reference, distinct IDs retained, local and remote cleanup passed")
    }

    private static func noteIdentityTests() async throws {
        let sample = UUID()
        for format in [NotebookContentFormat.markdown, .html] {
            let content = format == .html ? "<!doctype html>\n<meta charset=\"utf-8\">\n<p>Example</p>" : "---\ntitle: Example\n---\n# Example"
            let file = NotebookNoteFile.encode(content, id: sample, format: format)
            let decoded = try NotebookNoteFile.decode(file, format: format)
            precondition(decoded?.id == sample && decoded?.text == content)
            let unknown = file.replacingOccurrences(of: "note-id", with: "hako-note-id")
            let ignored = try NotebookNoteFile.decode(unknown, format: format)
            precondition(ignored == nil)
        }
        let remote = NotebookRemoteFixture()
        let old = UUID().uuidString.lowercased() + ".md"
        remote.files = [old: "# 旧笔记\n\n不导入\n", "说明.md": "保留"]
        var book = NotebookBook()
        let thread = UUID()
        let creation = NotebookMessage(thread: thread, input: "整理收藏", mode: .automatic)
        book.messages = [creation]
        let request = try NotebookRequest(book: book, message: creation)
        let draft = try request.proposal(name: "create_note", arguments: ["format": "html", "title": "链接收藏", "body": "<p>原链接</p>"])
        try book.stage(draft, message: creation.id)
        try book.confirm(draft, message: creation.id)
        let id = draft.id
        let message = NotebookMessage(thread: thread, input: "添加记忆，以后链接收藏，都使用这个笔记", mode: .automatic)
        var turn = NotebookTurn(try NotebookRequest(book: book, message: message, sharedMemory: NotebookMemoryFile.empty))
        precondition(turn.request.prompt.contains(id.uuidString) && turn.request.prompt.contains("链接收藏"))
        _ = try turn.step(name: "read_memory", arguments: [:])
        let read: [String: Any] = ["id": id.uuidString, "offset": 0]
        _ = try turn.step(name: "read_note", arguments: read)
        let rule = "- 收藏链接时追加到《链接收藏》<!-- note-id: \(id.uuidString) -->。\n"
        guard case .finish(.memory(let memory, _)) = try turn.step(name: "edit_memory", arguments: ["before": "", "after": rule])
        else { preconditionFailure() }
        precondition(memory == NotebookMemoryFile.empty + rule && !memory.contains("这个笔记"))
        let sync = NotebookSync(repository: remote, directory: "/", memory: memory)
        let (uploaded, _) = try await sync.run(book)
        let key = id.uuidString.lowercased()
        precondition(remote.files["链接收藏.html"]?.contains("<meta name=\"note-id\" content=\"\(key)\">") == true)
        var renamed = uploaded
        let updated = try NotebookText.rich(title: "网页收藏", source: "<p>原链接</p>")
        try renamed.write(id, revision: uploaded.pages[id]?.revision, text: updated, source: .assistant)
        remote.stale = true
        let stale = try? await sync.run(renamed)
        precondition(stale == nil && remote.files["链接收藏.html"] != nil && remote.files["网页收藏.html"] == nil)
        remote.stale = false
        let (saved, _) = try await sync.run(renamed)
        precondition(remote.files["链接收藏.html"] == nil && saved.pages[id]?.remoteFilename == "网页收藏.html")
        var more = saved
        let other = UUID()
        try more.write(other, revision: nil, text: updated, source: .assistant)
        for title in ["MEMORY", "说明", "资料/笔记", String(repeating: "大", count: 100)] {
            try more.write(UUID(), revision: nil, text: .init(title: title, body: "正文"), source: .manual)
        }
        let (complete, _) = try await sync.run(more)
        precondition(complete.pages[other]?.remoteFilename == "网页收藏-" + other.uuidString.lowercased().prefix(8) + ".html")
        precondition(remote.files["说明.md"] == "保留" && remote.files[old] == "# 旧笔记\n\n不导入\n")
        precondition(remote.files["MEMORY.md"] == memory && remote.files["资料_笔记.md"]?.hasPrefix("<!-- note-id: ") == true)
        precondition(remote.files.keys.allSatisfy { $0.utf8.count <= 255 && !$0.contains("/") })
        let (restored, _) = try await NotebookSync(repository: remote, directory: "/").run(NotebookBook())
        precondition(restored.visible.count == 6 && restored.pages[id]?.remoteFilename == "网页收藏.html")
        let next = NotebookMessage(thread: UUID(), input: "收藏一个链接", mode: .automatic)
        var follow = NotebookTurn(try NotebookRequest(book: restored, message: next, sharedMemory: restored.syncedMemory!))
        guard case .feedback(let text) = try follow.step(name: "read_note", arguments: read) else { preconditionFailure() }
        precondition(text.contains("网页收藏") && follow.request.target?.id == id)
        var limited = try NotebookRequest(book: restored, message: .init(thread: UUID(), input: "修改", mode: .page(other)), sharedMemory: memory)
        precondition((try? limited.readNote(id: id, offset: 0)) == nil)
        var foreign = try NotebookRequest(book: NotebookBook(), message: next, sharedMemory: memory)
        precondition((try? foreign.readNote(id: id, offset: 0)) == nil)
        remote.files["重复.html"] = remote.files["网页收藏.html"]
        remote.head = "duplicate"
        let invalid = try? await sync.run(complete)
        precondition(invalid == nil && remote.head == "duplicate")
        print("Notebook identity: model-written references, metadata, stable IDs, rename, filename collisions and cross-device restore passed")
    }

    private static func memoryChangeTests() async throws {
        let thread = UUID()
        let empty = NotebookMemoryFile.empty
        let target = "常住上海，喜欢骑行"
        let original = empty + "- " + target + "\n- 出差去上海\n  住在市区\n"
        let change = "把记忆里的常住城市从上海改成杭州"
        let args = ["before": "常住上海", "after": "常住杭州"]
        var book = NotebookBook()
        func makeTurn(_ input: String, memory: String, mode: NotebookMode = .automatic) throws -> NotebookTurn {
            let message = NotebookMessage(thread: thread, input: input, mode: mode)
            return NotebookTurn(try NotebookRequest(book: book, message: message, sharedMemory: memory))
        }
        var turn = try makeTurn(change, memory: original)
        guard case .finish(.memory(let edited, let updateReceipt)) = try turn.step(name: "edit_memory", arguments: args)
        else { preconditionFailure("Explicit corrections should update memory directly") }
        precondition(edited == empty + "- 常住杭州，喜欢骑行\n- 出差去上海\n  住在市区\n")
        precondition(updateReceipt.changesMemory && turn.drafts.isEmpty)
        var saved = turn.request.message
        saved.reply = updateReceipt.result
        saved.toolReceipts = [updateReceipt]
        book.messages.append(saved)

        let remove = "忘掉我出差住宿的那条记忆"
        var forgetting = try makeTurn(remove, memory: edited)
        let forgetArgs = ["before": "- 出差去上海\n  住在市区\n", "after": ""]
        guard case .finish(.memory(let remaining, let forgetReceipt)) = try forgetting.step(name: "edit_memory", arguments: forgetArgs)
        else { preconditionFailure("An exact multi-line memory can be forgotten") }
        precondition(remaining == empty + "- 常住杭州，喜欢骑行\n" && forgetReceipt.changesMemory)
        precondition(forgetReceipt.arguments?.contains("已隐藏") == true && !forgetReceipt.arguments!.contains("上海"))
        var removed = forgetting.request.message
        removed.reply = forgetReceipt.result
        removed.toolReceipts = [forgetReceipt]
        book.messages.append(removed)
        let after = try makeTurn("还有什么偏好？", memory: remaining)
        precondition(!after.request.prompt.contains("上海") && !after.request.prompt.contains("住宿"))
        let next = try NotebookRequest(book: book, message: .init(thread: UUID(), input: "你好", mode: .chat),
                                       sharedMemory: remaining)
        precondition(next.prompt.contains("常住杭州") && !next.prompt.contains("上海"))
        let remote = NotebookRemoteFixture()
        var sync = NotebookSync(repository: remote, directory: "/", memory: original)
        let (initial, _) = try await sync.run(book)
        sync.memory = edited
        let (changed, _) = try await sync.run(initial)
        precondition(remote.files["MEMORY.md"] == edited)
        sync.memory = remaining
        _ = try await sync.run(changed)
        precondition(remote.files["MEMORY.md"] == remaining && book.pages.isEmpty)

        var readOnly = try makeTurn(remove, memory: original, mode: .chat)
        precondition(!readOnly.tools.contains(.editMemory))
        precondition((try? readOnly.step(name: "edit_memory", arguments: forgetArgs)) == nil)
        var noMemory = try makeTurn(remove, memory: empty)
        precondition((try? noMemory.step(name: "edit_memory", arguments: forgetArgs)) == nil)
        var duplicate = try makeTurn(change, memory: original + "- " + target + "\n")
        precondition((try? duplicate.step(name: "edit_memory", arguments: args)) == nil)
        for bad in [["before": "上海"], ["before": "缺失"], ["after": "常住上海"]] {
            let invalid = args.merging(bad) { _, new in new }
            precondition((try? turn.step(name: "edit_memory", arguments: invalid)) == nil)
        }
        precondition((try? NotebookMemoryFile.editing("甲甲", before: "甲", after: "乙")) == nil)
        precondition((try? NotebookMemoryFile.editing("手动偏好\n\n其他内容", before: "手动偏好\n", after: "")) == "\n其他内容")
        precondition((try? NotebookMemoryFile.editing("### 习惯\n* 茶", before: "* 茶", after: "* 咖啡")) == "### 习惯\n* 咖啡")
        print("Notebook memory changes: exact updates, forget, ambiguity, privacy, isolation and sync passed")
    }

    private static func conversationLinkTests() {
        let url = "https://news.example.invalid/article/2130369758831034744?a=key-z_Y&s=46#part2"
        let message = url + "\n\n把这个页面的内容保存到笔记中"
        let first = NotebookWebLinks.matches(in: message)
        precondition(first.count == 1 && first[0].url.absoluteString == url && message[first[0].range] == url)
        let other = "http://docs.example.invalid/a(b)"
        let text = "📎 参考（\(url)），再看 (\(other)). 或 www.example.invalid/p。"
        let links = NotebookWebLinks.matches(in: text)
        precondition(links.map { $0.url.absoluteString } == [url, other, "https://www.example.invalid/p"])
        precondition(links.map { String(text[$0.range]) } == [url, other, "www.example.invalid/p"])
        for invalid in ["javascript:alert(1)", "file:///tmp/file", "custom://open", "https://user@host.invalid/", "普通文本"] {
            precondition(NotebookWebLinks.matches(in: invalid).isEmpty)
        }
        print("Notebook links: original text, query strings, fragments, balanced punctuation, multiple URLs and scheme filtering passed")
    }

    @MainActor private static func conversationContextTests() async throws {
        let thread = UUID(), page = UUID(), other = UUID()
        var book = NotebookBook()
        let text = String(repeating: "长文📖", count: 6_000) + "\n最后的段落"
        let data = NotebookText(title: "剪藏", body: text)
        var clip = NotebookMessage(thread: thread, input: "保存网页", mode: .automatic)
        clip.toolReceipts = [.init(name: "read_webpage", result: "已提取", arguments: "仅本机查看的调用参数",
                                   output: "仅本机查看的返回结果")]
        clip.thinking = "不能发送的思考摘要"
        book.messages.append(clip)
        let proposal = NotebookProposal(id: page, revision: nil, text: data)
        try book.stage(proposal, message: clip.id)
        let follow = NotebookMessage(thread: thread, input: "只需要正文部分", mode: .automatic)
        let draft = try NotebookRequest(book: book, message: follow)
        let draftArgs: [String: Any] = ["field": "draft", "id": clip.id.uuidString, "offset": 12_000]
        let tail = try draft.conversation.read(draftArgs, candidates: [:])
        precondition(draft.prompt.contains("待确认草稿") && tail.contains("最后的段落"))
        try book.confirm(proposal, message: clip.id)
        book.messages[0].thinking = "不能发送的思考摘要"
        var hidden = NotebookMessage(thread: UUID(), input: "无关会话", mode: .chat)
        hidden.reply = "不可读取的内容"
        book.messages.append(hidden)
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        let request = try NotebookRequest(book: book, message: follow)
        precondition(request.target == nil && request.prompt.contains(page.uuidString) && request.prompt.contains("read_webpage"))
        let toolText = try request.conversation.read(["field": "tools", "id": clip.id.uuidString, "offset": 0], candidates: [:])
        precondition(!request.prompt.contains("仅本机查看") && !toolText.contains("仅本机查看"))
        var asking = NotebookTurn(request)
        precondition((try? asking.step(name: "ask_user", arguments: ["confirmation": true, "question": " "])) == nil)
        guard case .finish(.answer(let question, true)) = try asking.step(
            name: "ask_user", arguments: ["confirmation": true, "question": "确定按这个方向转换吗？"])
        else { preconditionFailure() }
        var conversation = book
        var asked = follow
        asked.reply = question
        asked.asksConfirmation = true
        asked.pageID = page
        conversation.messages.append(asked)
        precondition(conversation.canAnswer(asked, mode: .automatic) && !conversation.canAnswer(asked, mode: .chat))
        conversation.messages.append(.init(thread: UUID(), input: "另一个会话", mode: .automatic))
        precondition(conversation.canAnswer(asked, mode: .automatic))
        conversation.messages.append(.init(thread: thread, input: "是", mode: .automatic))
        precondition(!conversation.canAnswer(asked, mode: .automatic) && conversation.pages[page]?.content == data)
        print("Notebook confirmations: structured question, active mode, thread isolation and one-shot reply passed")
        precondition(!request.prompt.contains("下一偏移") && !request.prompt.contains("不能发送的思考摘要"))
        precondition(!request.prompt.contains("不可读取的内容") && !request.prompt.contains("最后的段落"))
        precondition((try? request.conversation.read(draftArgs, candidates: [:])) == nil)
        let hiddenArgs: [String: Any] = ["field": "reply", "id": hidden.id.uuidString, "offset": 0]
        precondition((try? request.conversation.read(hiddenArgs, candidates: [:])) == nil)
        let args: [String: Any] = ["field": "note", "id": page.uuidString, "offset": 12_000]
        var turn = NotebookTurn(request)
        let invalidSearch: [String: Any] = ["query": "123456789012345", "photos": [String]()]
        precondition((try? turn.step(name: "search_web", arguments: invalidSearch)) == nil && !turn.searched)
        _ = turn.correct("校验失败")
        precondition(!turn.tools.contains(.edit))
        guard case .feedback(let start) = try turn.step(name: "read_note", arguments: ["id": page.uuidString, "offset": 0])
        else { preconditionFailure() }
        precondition(start.contains("下一偏移") && turn.tools.contains(.edit))
        guard case .feedback(let part) = try turn.step(name: "read_note", arguments: ["id": page.uuidString, "offset": 12_000]) else { preconditionFailure() }
        precondition(part.contains("最后的段落") && !part.contains("下一偏移"))
        precondition((try? turn.step(name: "read_context", arguments: args)) == nil)
        _ = turn.correct("重复")
        precondition(turn.correct("超限").contains("未执行"))
        let change: [String: Any] = ["edits": [["before": "最后的段落", "after": "修改后"]]]
        guard case .feedback = try turn.step(name: "edit_note", arguments: change),
              let update = turn.drafts.first
        else { preconditionFailure() }
        precondition(update.id == page && update.text.body.hasSuffix("修改后") && book.pages[page]?.content == data)
        let encoded = try JSONEncoder().encode(turn.receipts)
        let receipts = try JSONDecoder().decode([NotebookToolReceipt].self, from: encoded)
        let calls = NotebookProgress.calls(receipts)
        precondition(calls.map(\.tool) == [.readNote, .readNote, .edit])
        let parameters = try calls.map { call -> [String: Any] in
            try JSONSerialization.jsonObject(with: Data(call.arguments!.utf8)) as! [String: Any]
        }
        precondition(parameters[0]["id"] as? String == page.uuidString && parameters[0]["offset"] as? Int == 0)
        precondition(parameters[1]["id"] as? String == page.uuidString && parameters[1]["offset"] as? Int == 12_000)
        precondition((parameters[2]["edits"] as? [[String: String]])?.first?["after"] == "修改后")
        precondition(calls[0].output == NotebookProgress.output(start) && calls[1].output == NotebookProgress.output(part))
        precondition(calls[2].output?.contains("已准备，尚未保存") == true)
        print("Notebook tool details: persisted per-call arguments, results, nested edits and history isolation passed")

        try book.write(other, revision: nil, text: .init(title: "另一个", body: "独立资料"), source: .manual)
        let explicit = try NotebookRequest(book: book, message: .init(thread: thread, input: "只读", mode: .reading(other)))
        precondition((try? explicit.conversation.read(args, candidates: explicit.candidates)) == nil)
        let saved: [String: Any] = ["field": "saved", "id": clip.id.uuidString, "offset": 12_000]
        precondition((try? explicit.conversation.read(saved, candidates: explicit.candidates)) == nil)
        var revised = book
        try revised.write(page, revision: revised.pages[page]?.revision,
                          text: .init(title: "剪藏", body: "修改后的内容"), source: .manual)
        let newer = try NotebookRequest(book: revised, message: follow)
        let savedTail = try newer.conversation.read(saved, candidates: newer.candidates)
        precondition(savedTail.contains("最后的段落") && !newer.prompt.contains("修改后的内容"))
        precondition(!newer.prompt.contains("最后的段落"))
        let unrelated = NotebookMessage(thread: thread, input: "如果可以，请精简措辞", mode: .automatic)
        let contextual = try NotebookRequest(book: revised, message: unrelated)
        precondition(!contextual.readOnly && contextual.target == nil && contextual.candidates[page] != nil)
        let multi = try NotebookRequest(book: book, message: .init(thread: thread, input: "另一个", mode: .automatic))
        var selection = NotebookTurn(multi)
        let selectArgs: [String: Any] = ["id": other.uuidString, "offset": 0]
        precondition((try? selection.step(name: "read_note", arguments: selectArgs)) == nil)
        let search = try selection.step(name: "search_notes", arguments: ["query": "独立", "offset": 0])
        guard case .feedback(let found) = try await selection.execute(search, lookup: { _ in preconditionFailure() },
            extract: { _, _ in preconditionFailure() }, run: { _ in preconditionFailure() })
        else { preconditionFailure() }
        precondition(found.contains(other.uuidString) && selection.request.target == nil)
        guard case .feedback(let note) = try selection.step(name: "read_note", arguments: selectArgs)
        else { preconditionFailure() }
        precondition(selection.request.target?.id == other && note.contains("独立资料"))
        var read = NotebookMessage(thread: thread, input: "读取网页", mode: .chat)
        read.reply = text
        read.toolReceipts = [.init(name: "search_web", result: "检索完成")]
        for index in 0..<40 {
            var item = NotebookMessage(thread: thread, input: "第\(index)轮", mode: .chat)
            item.reply = String(repeating: "素材", count: 500)
            book.messages.append(item)
        }
        book.messages.append(read)
        book.messages.append(follow)
        var later = NotebookMessage(thread: thread, input: "重试后续", mode: .chat)
        later.reply = "未来消息"
        book.messages.append(later)
        var bounded = try NotebookRequest(book: book, message: follow)
        let original = bounded.conversation.history
        var batches = [String]()
        try await bounded.conversation.compact { prior, material in
            precondition(material.utf8.count <= AssistantCompaction.batchBytes)
            precondition(prior.isEmpty == batches.isEmpty)
            batches.append(material)
            return "保留剪藏和第十九轮的决定"
        }
        guard let checkpoint = bounded.conversation.memory else { preconditionFailure() }
        precondition(checkpoint.count == original.count - 1 && bounded.target == nil && bounded.candidates[page] != nil)
        precondition(bounded.conversation.history.last?["回复"] == text)
        precondition(bounded.prompt.contains("第十九轮的决定") && !bounded.prompt.contains("未来消息"))
        let material = batches.joined(separator: "\n")
        precondition(batches.count > 1 && material.contains("第19轮") && !material.contains("不可读取的内容"))
        precondition(!material.contains("不能发送的思考摘要") && !material.contains("未来消息"))
        let indexArgs: [String: Any] = ["field": "index", "id": thread.uuidString, "offset": 0]
        let index = try bounded.conversation.read(indexArgs, candidates: [:])
        precondition(index.contains(clip.id.uuidString) && index.contains("下一偏移"))
        let oldArgs: [String: Any] = ["field": "input", "id": clip.id.uuidString, "offset": 0]
        let raw = try bounded.conversation.read(oldArgs, candidates: [:])
        precondition(raw.contains("保存网页"))
        book.memories = [thread: checkpoint]
        let stored = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        var cached = try NotebookRequest(book: stored, message: follow)
        precondition(cached.conversation.memory == checkpoint)
        try await cached.conversation.compact { _, _ in preconditionFailure("unexpected repeated summary") }
        var updated = stored
        updated.messages[0].reply = "已撤销"
        var stale = try NotebookRequest(book: updated, message: follow)
        precondition(stale.conversation.memory == nil)
        let unchanged = stale.conversation.history
        do {
            try await stale.conversation.compact { _, _ in "  " }
            preconditionFailure()
        } catch is AssistantCompaction.InvalidSummary {}
        precondition(stale.conversation.memory == nil && stale.conversation.history == unchanged)
        let oversized = String(repeating: "文🧑‍💻", count: 6_000) + "中部事实" + text
        var parts = [String]()
        let result = try await AssistantCompaction.summarize([oversized], previous: "已有摘要") { previous, part in
            precondition(!previous.isEmpty && part.utf8.count <= AssistantCompaction.batchBytes)
            parts.append(part)
            return "增量更新"
        }
        precondition(result == "增量更新" && parts.joined() == oversized)
        print("Notebook memory: semantic batches, full Unicode coverage, cached prefix, invalidation, raw lookup and failure isolation passed")
        let receiptArgs: [String: Any] = ["field": "tools", "id": read.id.uuidString, "offset": 0]
        let receiptPage = try bounded.conversation.read(receiptArgs, candidates: [:])
        precondition(receiptPage.contains("检索完成") && !receiptPage.contains("最后的段落"))
        let replyArgs: [String: Any] = ["field": "reply", "id": read.id.uuidString, "offset": 12_000]
        let reply = try bounded.conversation.read(replyArgs, candidates: [:])
        precondition(reply.contains("最后的段落"))
        var offline = NotebookTurn(try NotebookRequest(book: book, message: .init(thread: thread, input: "查询", mode: .chat, webDisabled: true)))
        let query: [String: Any] = ["query": "公开资料", "photos": [String]()]
        precondition((try? offline.step(name: "search_web", arguments: query)) == nil)
        precondition((try? offline.step(name: "edit_note", arguments: change)) == nil)
        _ = try turn.step(name: "search_web", arguments: query)
        precondition(turn.searched && (try? turn.step(name: "search_web", arguments: query)) == nil)
        precondition(NotebookTurn.validBatch(["list_notes", "search_notes", "list_todos", "run_script"]))
        precondition(!NotebookTurn.validBatch(["list_notes", "edit_note"]))
        precondition(!NotebookTurn.validBatch(["read_note", "read_note"]))
        precondition(!NotebookTurn.validBatch(Array(repeating: "run_script", count: 5)))
        precondition(!offline.tools.contains(.web) && !offline.tools.contains(.listNotes))
        let script = ["script": "return 17 * 3"]
        let compute = try offline.step(name: "run_script", arguments: script)
        guard case .feedback(let value) = try await offline.execute(compute, arguments: script, lookup: { _ in preconditionFailure() },
            extract: { _, _ in preconditionFailure() }, run: { body in
                precondition(body == "return 17 * 3")
                return "51"
            }) else { preconditionFailure() }
        precondition(value == "51" && !offline.usedNetwork && offline.receipts.last?.result.contains("17") == false)
        precondition(offline.receipts.last?.arguments?.contains("return 17 * 3") == true)
        precondition(offline.receipts.last?.output == "51")
        _ = try await offline.execute(compute, arguments: script, lookup: { _ in preconditionFailure() },
            extract: { _, _ in preconditionFailure() }, run: { _ in throw NotebookBook.stale })
        let failure = NotebookProgress.calls(offline.receipts).last
        precondition(failure?.tool == .script && failure?.output?.contains("离线脚本运行失败") == true)
        guard case .finish(.answer(_, false)) = try offline.step(name: "ask_user",
            arguments: ["question": "想提取哪部分？", "confirmation": false]) else { preconditionFailure() }
        let secondSearch = try turn.step(name: "search_web", arguments: ["query": "城市", "photos": ["地铁"]])
        let sample = URL(string: "https://search.example.invalid/page")!
        let photo = URL(string: "https://photo.example.invalid/rail.jpg")!
        let response = try await turn.execute(secondSearch, lookup: { _ in
            ("[1] 城市", "图片", [.init(title: "城市", url: sample), .init(title: "地铁", url: sample, photo: photo)])
        }, extract: { _, _ in preconditionFailure() }, run: { _ in preconditionFailure() })
        guard case .feedback(let data) = response else { preconditionFailure() }
        precondition(data.contains("地铁") && turn.sources.count == 1)
        precondition(NotebookTurn.Tool(rawValue: "select_photos") == nil)
        precondition(NotebookTurn.streamingText("地铁 [1]\n[[pho") == "地铁 [1]\n")
        precondition(NotebookTurn.streamingText("地铁 [1]\n[[photos:1]]\n") == "地铁 [1]\n")
        precondition(NotebookTurn.streamingText("地铁 [1]") == "地铁 [1]")
        var draftReply = turn
        guard case .feedback = try draftReply.step(name: "finish_task", arguments: ["feedback": "修改后\n[[photos:1]]"])
        else { preconditionFailure() }
        precondition(draftReply.sources == turn.sources)
        guard case .finish(.write(_, "已整理，请确认。")) = try draftReply.step(name: "finish_task",
            arguments: ["feedback": "已整理，请确认。\n[[photos:1]]"]) else { preconditionFailure() }
        precondition(draftReply.sources.last?.photo == photo)
        var answerTurn = NotebookTurn(multi)
        let images = (1...11).map { index in
            WebSearchSource(title: "车站 \(index)", url: sample, photo: sample.appendingPathComponent("\(index).jpg"))
        }
        let searchPhotos = try answerTurn.step(name: "search_web", arguments: ["query": "城市", "photos": ["车站"]])
        _ = try await answerTurn.execute(searchPhotos, lookup: { _ in
            ("[1] 城市", "图片", [.init(title: "城市", url: sample)] + images)
        }, extract: { _, _ in preconditionFailure() }, run: { _ in preconditionFailure() })
        var questionTurn = answerTurn
        precondition((try? questionTurn.answer("[[photos:999]]")) == nil && questionTurn.sources.count == 1)
        guard case .finish(.answer("是这个车站吗？", true)) = try questionTurn.step(name: "ask_user",
            arguments: ["question": "是这个车站吗？\n[[photos:2]]", "confirmation": true]) else { preconditionFailure() }
        precondition(questionTurn.sources.last == images[1])
        guard case .answer("地铁 [1]", nil) = try answerTurn.answer("地铁 [1]\r\n[[photos:2, 0,2,-1,12,abc,1,3,4,5,6,7,8,9,10,11]]\n")
        else { preconditionFailure() }
        precondition(answerTurn.sources.first?.url == sample && answerTurn.sources.count == 10)
        precondition(Array(answerTurn.sources.dropFirst()) == [images[1], images[0]] + Array(images[2..<9]))
        print("Notebook photos: final answer, question, draft, streaming, web citations, order and limits passed")
        _ = try turn.step(name: "search_web", arguments: ["query": "第三次检索", "photos": [String]()])
        precondition(turn.canSearch)
        _ = try turn.step(name: "search_web", arguments: ["query": "第四次检索", "photos": [String]()])
        print("Notebook context: clip follow-ups, progressive reads, compact history, scope, tool corrections and write isolation passed")
    }

    @MainActor private static func suggestionTests() async throws {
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
        precondition(request.candidates.isEmpty && !request.prompt.contains("城市") && !request.prompt.contains("餐桌"))
        let first = try await request.discover(query: "元旦方案", offset: 0)
        let second = try await request.discover(query: "元旦方案", offset: 30)
        precondition(first.text.contains("下一偏移") && first.pages.count == 30 && second.pages.count == 30)
        precondition(Set(first.pages.map(\.id)).isDisjoint(with: second.pages.map(\.id)))
        request.include(first)
        request.include(second)
        let ids = second.pages.map(\.id)
        precondition((try? request.choices(["ids": [ids[0].uuidString, outside.uuidString]])) == nil)
        precondition((try? request.choices(["ids": [ids[0].uuidString, ids[0].uuidString]])) == nil)
        precondition((try? request.choices(["ids": ids.map(\.uuidString)])) == nil)
        var choosing = NotebookTurn(request)
        guard case .finish(.choose(let choices)) = try choosing.step(name: "choose_note",
            arguments: ["ids": [ids[1].uuidString, ids[0].uuidString]]) else { preconditionFailure() }
        precondition(choices == [ids[1], ids[0]])
        book.messages[0].choices = choices
        let redirected = try book.messages[0].retargeted(to: .page(outside))
        precondition(redirected.photoCount == 1 && redirected.input == message.input && redirected.pending)
        precondition(book.messages[0].choices.count == 2)
        try book.discardSuggestion(message.id)
        precondition(book.messages[0].skippedNote == true && !book.messages[0].pending)
        book.messages[0] = try book.messages[0].retargeted(to: .create)
        let fresh = try NotebookRequest(book: book, message: book.messages[0])
        let suggestion = try fresh.proposal(name: "create_note", arguments: ["format":"markdown", "title":"新方案", "body":"三天"])
        precondition((try? book.confirm(suggestion, message: message.id)) == nil)
        try book.stage(suggestion, message: message.id)
        let edited = NotebookText(title: "新方案调整", body: "改成四天")
        try book.revise(suggestion, message: message.id, edited: edited)
        precondition((try? book.confirm(suggestion, message: message.id)) == nil && book.pages[suggestion.id] == nil)
        let final = book.messages[0].proposal!
        try book.confirm(final, message: message.id)
        precondition(book.pages[final.id]?.content == edited && (try? book.confirm(final, message: message.id)) == nil)
        precondition((try? book.messages[0].retargeted(to: .create)) == nil)
        _ = try request.readNote(id: ids[0], offset: 0)
        precondition(request.target?.id == ids[0] && !request.prompt.contains("候选笔记"))
        print("Notebook suggestions: bounded candidates, explicit choice, skip, search, draft edits and confirmation passed")
    }

    private static func reviewTests() async throws {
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
        let index = try await NotebookTaskIndex().updated(for: book.pages)
        let firstRevision = book.pages[first]!.revision!
        let secondRevision = book.pages[second]!.revision!
        precondition(index.items.count == 2 && index.items[firstRevision]?.count == 3)
        precondition(NotebookMarkdown.questions(for: index.items[firstRevision]!) == ["还有哪些待办？"])
        let cached = NotebookReview(book: book, today: today, index: index)
        precondition(cached.remaining == review.remaining && cached.checklists.map(\.id) == review.checklists.map(\.id))
        var longBook = book
        let longID = UUID()
        let lines = (0..<500).map { "- [ ] 任务 \($0)" }.joined(separator: "\n")
        try longBook.write(longID, revision: nil, text: .init(title: "清单", body: lines), source: .manual)
        let prior = NotebookTodo(day: NotebookDay.key(yesterday), title: "昨天")
        let current = NotebookTodo(day: NotebookDay.key(today), title: "今天")
        for todo in [prior, current] { try longBook.todos.replace(nil, with: todo) }
        let longReview = NotebookReview(book: longBook, today: today)
        let rows = longReview.rows(completed: false, today: today)
        precondition(rows.count == 505 && Set(rows.map(\.id)).count == rows.count)
        precondition(rows.prefix(2).map(\.id) == [.simple(current.id), .simple(prior.id)])
        precondition(rows.filter(\.first).count == 5 && rows.filter(\.last).count == 5)
        let start = rows.firstIndex { $0.id == .note(longID, 0) }!
        precondition(rows[start].first && !rows[start].last && !rows[start + 1].first && rows[start + 499].last)
        let done = longReview.rows(completed: true, today: today)
        precondition(done.count == 1 && done[0].first && done[0].last && done[0].id == .note(first, 2))
        precondition(review.updates.map(\.pageID) == [first, second])
        let tasks = review.checklists.first { $0.id == first }!
        precondition(tasks.items.map(\.done) == [false, true, false])
        let item = tasks.items[2]
        try book.toggle(item, in: tasks.page)
        precondition(book.pages[first]?.content?.body == "周日出发\n- [ ] 订房\n- [X] 买票\n- [x] 订房")
        precondition((try? book.toggle(item, in: tasks.page)) == nil)
        let checked = NotebookReview(book: book, today: today)
        precondition(checked.modifiedToday == 1 && checked.remaining == 2 && checked.updates.count == 2)
        precondition(NotebookReview(book: book, today: today, index: index).remaining == checked.remaining)
        let refreshed = try await index.updated(for: book.pages)
        precondition(refreshed.items[firstRevision] == nil && refreshed.items[secondRevision]?.count == 1)
        precondition(NotebookReview(book: book, today: today, index: refreshed).remaining == checked.remaining)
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
        let pruned = try await refreshed.updated(for: book.pages)
        precondition(Set(pruned.items.keys) == [secondRevision])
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
        let memoryOnly = ["daily/MEMORY.md": NotebookMemoryFile.empty]
        precondition(remote.binaries.isEmpty && remote.files == memoryOnly)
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
        precondition(missing == nil && remote.files == memoryOnly)
        try first.saveAsset(image, data: png)
        try first.remove(reply)
        book.messages.removeAll()
        precondition((try? first.readAsset(image)) == png && (try? first.readGenerated(reply.id)) == nil)
        remote.stale = true
        let stale = try? await sync.run(book)
        precondition(stale == nil && remote.binaries.isEmpty && remote.files == memoryOnly)
        remote.stale = false
        let (saved, _) = try await sync.run(book)
        precondition(saved.pendingFiles == 0 && remote.binaryWrites == 1)
        precondition(remote.binaries["daily/" + image.path] == png && remote.files.count == 3)
        precondition(remote.files["daily/MEMORY.md"] == NotebookMemoryFile.empty)
        precondition(remote.files.filter { $0.key != "daily/MEMORY.md" }.values.allSatisfy {
            $0.contains(image.path) && !$0.contains(reply.input) && !$0.contains("base64")
        })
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
        precondition(!request.readOnly && request.drawingDestinations == ["chat", "current"])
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
        precondition(remote.binaries["daily/" + image.path] == png && remote.files.count == 2)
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

    private static func organizationTests() async throws {
        let message = NotebookMessage(thread: UUID(), input: "整理笔记", mode: .automatic)
        var book = NotebookBook()
        book.messages = [message]
        let id = UUID()
        try book.write(id, revision: nil, text: .init(title: "测试", body: "原文"), source: .manual)
        var turn = NotebookTurn(try NotebookRequest(book: book, message: message))
        let found = try await turn.request.discover(query: "", offset: 0)
        turn.request.include(found)
        let actions = [
            ["action":"create_folder", "source":"", "path":"课程/基础"],
            ["action":"move_note", "source":id.uuidString, "path":"课程/基础"],
            ["action":"move_folder", "source":"课程", "path":"学习"]
        ]
        precondition(turn.tools.contains(.organize) && turn.tools.contains(.listFolders))
        let listing = try turn.step(name: "list_folders", arguments: ["offset":0])
        guard case .feedback = listing else { preconditionFailure() }
        for row in [["action":"move_note", "source":UUID().uuidString, "path":""],
                    ["action":"create_folder", "source":"", "path":"../x"],
                    ["action":"remove_empty_folder", "source":"", "path":"images"]] {
            precondition((try? turn.step(name:"organize_notes", arguments:["actions":[row]])) == nil)
        }
        _ = try turn.step(name:"organize_notes", arguments:["actions":actions])
        precondition(turn.tools == [.finish])
        guard case .organize(let plan) = try turn.conclusion(nil) else { preconditionFailure() }
        book.messages[0].organization = plan
        precondition(!book.messages[0].pending && book.folders.isEmpty && book.pages[id]?.folder == "")
        var stale = book
        try stale.setFolder(nil, name:"临时", in:"")
        precondition((try? stale.confirmOrganization(plan, message:message.id)) == nil)
        try stale.discardPending(stale.messages[0])
        precondition(stale.messages[0].organization == nil && stale.pages[id]?.folder == "")
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        try book.confirmOrganization(plan, message:message.id)
        precondition(book.pages[id]?.folder == "学习/基础" && book.pages[id]?.content?.body == "原文")
        precondition((try? book.confirmOrganization(plan, message:message.id)) == nil)
        for mode in [NotebookMode.chat, .reading(id), .page(id), .create] {
            let restricted = NotebookMessage(thread: UUID(), input:"整理目录", mode:mode)
            let limited = NotebookTurn(try NotebookRequest(book:book, message:restricted))
            precondition(!limited.tools.contains(.organize) && !limited.tools.contains(.listFolders))
        }
        let create = NotebookMessage(thread: UUID(), input:"写一篇笔记", mode:.automatic)
        book.messages.append(create)
        let request = try NotebookRequest(book:book, message:create)
        let draft = try request.proposal(name:"create_note", arguments:["folder":"学习/进阶", "title":"第二篇",
            "body":"测试", "format":NotebookContentFormat.markdown.toolValue])
        try book.stage(draft, message:create.id)
        precondition(!book.folders.contains("学习/进阶"))
        try book.confirm(draft, message:create.id)
        precondition(book.pages[draft.id]?.folder == "学习/进阶")
        print("Notebook AI organization: scoped tools, atomic proposals, stale paths, rejection and nested creation passed")
    }

    private static func browserOrderTests() throws {
        var book = NotebookBook()
        let ids = (0..<5).map { _ in UUID() }
        let titles = ["张三", "李四 10", "李四 2", "阿明", "李四 2"]
        for (i, title) in titles.enumerated() {
            let id = ids[i]
            try book.write(id, revision: nil, text: .init(title: title, body: i == 3 ? "其他" : "共同关键词"), source: .manual)
            book.pages[id]?.changes[0].date = Date(timeIntervalSince1970: Double(i))
            book.pages[id]?.pendingFolder = i.isMultiple(of: 2) ? "甲/乙" : "丙"
        }
        book.pages[ids[0]]?.pinned = true
        let order = NotebookFlatOrder.time
        precondition(order.next == .title && order.next.next == .time)
        precondition(book.search("", flatOrder: .oldest).map(\.id) == ids)
        precondition(book.search("", flatOrder: order).map(\.id) == Array(ids.reversed()))
        let alphabetical = book.search("", flatOrder: order.next)
        precondition(alphabetical.map(\.id) == [ids[3], ids[4], ids[2], ids[1], ids[0]])
        let search = book.search("共同关键词", flatOrder: .title)
        precondition(search.map(\.id) == [ids[4], ids[2], ids[1], ids[0]])
        let rows = book.browserRows(search, flat: true, expanded: [])
        precondition(rows.map(\.id) == search.map { "note/" + $0.id.uuidString })
        precondition(book.visible.first?.id == ids[0])
        let tree = book.browserRows(book.search(""), flat: false, expanded: book.folders)
        let nested = tree.compactMap { row -> UUID? in
            guard case .note(let page) = row, page.folder == "甲/乙" else { return nil }
            return page.id
        }
        precondition(nested == [ids[0], ids[4], ids[2]])
        print("Notebook browser: date, pinyin, numeric, duplicate titles, filtered notes and folder pins passed")
    }

    private static func folderTests() async throws {
        let remote = NotebookRemoteFixture()
        let sync = NotebookSync(repository: remote, directory: "wiki", excludedFolders: ["独立"])
        let id = UUID()
        let raw = NotebookNoteFile.encode("---\ntags: [one]\n---\n# 原题\n\n正文\r\n", id: id, format: .markdown)
        let htmlID = UUID()
        let html = NotebookNoteFile.encode("<h1>交互</h1><p>测试</p>", id: htmlID, format: .html)
        let ignored = ["daily/秘密.md", "wiki/独立/文章.md", "wiki/.隐藏/文章.md", "wiki/images/图片.md", "wiki/甲/todos/2026.md"]
        for path in ignored { remote.files[path] = raw }
        remote.files["wiki/甲/乙/原名.md"] = raw
        remote.files["wiki/甲/乙/图.html"] = html
        var (book, _) = try await sync.run(NotebookBook())
        precondition(book.folders == ["甲", "甲/乙"] && book.visible.count == 2)
        precondition(book.pages[id]?.folder == "甲/乙" && book.pages[htmlID]?.content?.title == "交互")
        let folded = book.browserRows(book.visible, flat: false, expanded: [])
        let one = book.browserRows(book.visible, flat: false, expanded: ["甲"])
        let open = book.browserRows(book.visible, flat: false, expanded: book.folders)
        let flat = book.browserRows(book.visible, flat: true, expanded: [])
        precondition(folded.map(\.id) == ["folder/甲"] && one.map(\.id) == ["folder/甲", "folder/甲/乙"])
        precondition(open.map(\.depth) == [0, 1, 2, 2])
        precondition(flat.map(\.id) == book.visible.map { "note/" + $0.id.uuidString })
        precondition(open.suffix(2).map(\.id) == flat.map(\.id))
        for bad in ["", ".", ".隐藏", "../越界", "a/b", "images", "TODOS", "MEMORY.md", "甲"] {
            precondition((try? book.setFolder(nil, name: bad, in: "")) == nil)
        }
        precondition((try? book.setFolder("甲", name: "新", in: "甲/乙")) == nil)
        precondition((try? book.removeEmptyFolder("甲/乙")) == nil)
        try book.setFolder(nil, name: "项目", in: "")
        try book.setFolder(nil, name: "空", in: "项目")
        try book.setFolder("甲", name: "数学", in: "项目")
        precondition(book.pendingFiles > 0)
        let roundTrip = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        let (sent, _) = try await sync.run(roundTrip)
        precondition(remote.files["wiki/项目/数学/乙/原名.md"] == raw && remote.files["wiki/甲/乙/原名.md"] == nil)
        precondition(remote.files["wiki/项目/数学/乙/图.html"] == html && sent.pendingFiles == 0)
        var (fresh, _) = try await sync.run(NotebookBook())
        precondition(fresh.folders == ["项目", "项目/数学", "项目/数学/乙", "项目/空"])
        try fresh.removeEmptyFolder("项目/空")
        let (cleaned, _) = try await sync.run(fresh)
        precondition(!cleaned.folders.contains("项目/空") && remote.files["wiki/项目/空/.hako-folder"] == nil)
        var local = cleaned
        try local.movePage(id, to: "")
        let (moved, _) = try await sync.run(local)
        precondition(remote.files["wiki/原名.md"] == raw && moved.pages[id]?.folder == "")
        remote.files["wiki/新位置/原名.md"] = remote.files.removeValue(forKey: "wiki/原名.md")
        remote.head = "remoteMove"
        let (pulled, conflicts) = try await sync.run(moved)
        precondition(pulled.pages[id]?.folder == "新位置" && conflicts == 0 && pulled.visible.count == 2)
        var concurrent = moved
        try concurrent.movePage(id, to: "项目")
        let conflict = try? await sync.run(concurrent)
        precondition(conflict == nil && remote.files["wiki/新位置/原名.md"] == raw)
        remote.files["wiki/副本.md"] = raw
        remote.head = "duplicate"
        let duplicate = try? await sync.run(pulled)
        precondition(duplicate == nil)
        for path in ignored { precondition(remote.files[path] == raw) }
        print("Notebook folders: nested Markdown and HTML, empty directories, moves, isolation and conflict checks passed")
    }

    private static func rootTests() async throws {
        let service = GitHubService(settings: .named("example/test", branch: "main"), tokenProvider: { "fixture" },
                                    apiRoot: URL(string: "https://fixture.invalid"))
        let bytes = try await service.readData(at: "daily/images/test.png", revision: "snapshot")
        precondition(bytes == Data([255, 0, 1]))
        let written = try await service.commit(data: ["daily/images/test.png": bytes, "daily/note.md": Data("笔记".utf8)],
                                               deleting: ["daily/原名.md"], expectedHead: "snapshot", message: .init(headline: "配图"))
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
        remote.files["notes/嵌套.md"] = "nested"
        _ = try await root.run(book)
        let encoded = NotebookNoteFile.encode(note.markdown, id: id, format: .markdown)
        precondition(remote.files.count == 4 && remote.files["采购.md"] == encoded)
        precondition(remote.files["MEMORY.md"] == NotebookMemoryFile.empty)
        let (restored, _) = try await root.run(NotebookBook())
        precondition(restored.visible.count == 1 && restored.pages[id]?.content == note)
        precondition(remote.files["README.md"] == "untouched")
        let daily = NotebookSync(repository: remote, directory: "/daily")
        _ = try await daily.run(book)
        precondition(remote.files["daily/采购.md"] == encoded)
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
        precondition(library.excludedFolders(for: a, catalog: catalog) == ["daily"])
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
        let yearEnd = NotebookDay.date("2026-12-31")!
        let newYear = NotebookDay.date("2027-01-01")!
        precondition(NotebookDay.display(yearEnd, today: yearEnd) == yearEnd.formatted(.dateTime.month().day()))
        precondition(NotebookDay.display(yearEnd, today: newYear) == yearEnd.formatted(.dateTime.year().month().day()))
        precondition(NotebookDay.display(newYear, today: yearEnd) == newYear.formatted(.dateTime.year().month().day()))
        let remote = NotebookRemoteFixture()
        let path = "daily/todos/2026.md"
        remote.files = ["daily/todos/README.md": "保留", "todos/2026.md": "其他笔记本"]
        let sync = NotebookSync(repository: remote, directory: "/daily")
        let (sent, _) = try await sync.run(book)
        precondition(sent.pendingFiles == 0 && remote.files[path] == expected && remote.files.count == 5)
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

    private static func todoConversationTests() async throws {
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
        var next = try NotebookRequest(book: book, message: complete)
        precondition(next.simpleTasks.isEmpty && !next.prompt.contains(change.after.id.uuidString))
        precondition((try? next.todoChange(name: "complete_todo", arguments: ["id": change.after.id.uuidString])) == nil)
        let pending = try await next.listTodos(day: "", offset: 0)
        next.includeTodos(pending.shown)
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
        let listed = try await all.listTodos(day: "", offset: 0)
        precondition(listed.text.contains("订酒店") && listed.text.contains("下班买牛奶") && !listed.text.contains("买票"))
        for mode in [NotebookMode.chat, .page(page), .reading(page), .create] {
            let other = NotebookMessage(thread: UUID(), input: "买牛奶", mode: mode)
            let scoped = try NotebookRequest(book: book, message: other)
            precondition(scoped.simpleTasks.isEmpty && (try? scoped.todoChange(name: "add_todo", arguments: args)) == nil)
        }
        let weekly = NotebookMessage(thread: UUID(), input: "帮我整理一份本周待办。", mode: .automatic)
        let summary = try NotebookRequest(book: book, message: weekly)
        let weeklyItems = try await summary.listTodos(day: "", offset: 0)
        precondition(weeklyItems.text == listed.text)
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

    @MainActor private static func agendaTests() async throws {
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
        var turn = NotebookTurn(try request("What is on my schedule?"))
        let args: [String: Any] = ["date": "2026-12-31", "offset": 0]
        let step = try turn.step(name: "list_todos", arguments: args)
        let result = try await turn.execute(step, lookup: { _ in preconditionFailure() }, extract: { _, _ in preconditionFailure() }, run: { _ in preconditionFailure() })
        guard case .feedback(let answer) = result else { preconditionFailure("Return list to the model") }
        precondition(answer.contains("取快递") && answer.contains("未指定日期") && answer.contains("看酒店"))
        precondition(!["买牛奶", "订车票", "昨天的事", "给家人打电话"].contains(where: answer.contains))
        let found = turn.request.simpleTasks.first { $0.title == "取快递" }!
        guard case .feedback = try turn.step(name: "complete_todo", arguments: ["id": found.id.uuidString]),
              case .finish(.todo(let completion)) = try turn.step(name: "finish_task", arguments: [:])
        else { preconditionFailure("Allow the model to reuse returned IDs") }
        precondition(completion.after.done && !turn.usedNetwork)
        let tomorrow = try await request("明天有哪些任务？").listTodos(day: "2027-01-01", offset: 0).text
        precondition(tomorrow.contains("2027-01-01") && tomorrow.contains("给家人打电话") && !tomorrow.contains("取快递"))
        for mode in [NotebookMode.chat, .create] {
            var scoped = NotebookTurn(try request("我今天有哪些事情", mode: mode))
            precondition((try? scoped.step(name: "list_todos", arguments: args)) == nil)
        }
        for mode in [NotebookMode.page(note), .reading(note)] {
            let scoped = try await request("我今天有哪些事情", mode: mode).listTodos(day: "", offset: 0)
            precondition(scoped.text.contains("看酒店") && !scoped.text.contains("取快递"))
        }
        let add = try request("今天可以新增待办，取快递吗？")
        let topic = try request("今天旅行有哪些事情？")
        precondition(!add.readOnly && topic.target == nil && !topic.prompt.contains("看酒店"))
        book = NotebookBook()
        let empty = try await request("我今天有哪些事情").listTodos(day: "", offset: 0)
        precondition(empty.shown.isEmpty && empty.text.contains("未完成待办"))
        print("Notebook agenda: natural queries, scoped reads, undated tasks, empty list and year boundary passed")
    }

    private static func unifiedNoteToolTests() throws {
        let thread = UUID()
        let create = NotebookMessage(thread: thread, input: "新建笔记", mode: .automatic)
        let initial = try NotebookRequest(book: NotebookBook(), message: create)
        precondition((try? initial.proposal(name: "create_note", arguments: ["title": "无格式", "body": "内容"])) == nil)
        for format in NotebookContentFormat.allCases {
            var book = NotebookBook()
            book.messages = [create]
            let start = format == .html ? "<section>开头" : "开头"
            let end = format == .html ? "</section>" : ""
            let long = String(repeating: "中", count: NotebookContext.chunkSize)
            let source = start + "甲乙\n丙丁\n相同 相同" + long + "最后内容" + end
            let draft = try initial.proposal(name: "create_note", arguments: [
                "format": format.toolValue, "title": "原题", "body": source
            ])
            try book.stage(draft, message: create.id)
            try book.confirm(draft, message: create.id)
            let message = NotebookMessage(thread: thread, input: "更新", mode: .automatic)
            var turn = NotebookTurn(try NotebookRequest(book: book, message: message))
            let key = draft.id.uuidString
            guard case .feedback(let first) = try turn.step(name: "read_note", arguments: ["id": key, "offset": 0]),
                  case .feedback(let last) = try turn.step(name: "read_note", arguments: ["id": key, "offset": NotebookContext.chunkSize])
            else { preconditionFailure() }
            precondition(first.contains(format.toolValue) && first.contains("下一偏移") && !first.contains("最后内容"))
            precondition(last.contains("最后内容") && turn.tools.contains(.edit))
            for invalid in [
                [["before": "相同", "after": "有歧义"]],
                [["before": "甲乙", "after": "覆盖"], ["before": "乙", "after": "重叠"]],
                [["before": "甲乙", "after": "已改"], ["before": "已改", "after": "不能串行匹配"]],
                [["before": "不存在", "after": "失败"], ["before": "", "after": "忽略"]]
            ] {
                precondition((try? turn.step(name: "edit_note", arguments: ["edits": invalid])) == nil && turn.drafts.isEmpty)
            }
            let extra = format == .html ? "<p>附录</p>" : "附录"
            _ = try turn.step(name: "edit_note", arguments: ["title": "新题", "edits": [
                ["before": "最后", "after": ""], ["before": "乙\n丙", "after": "一\n二"],
                ["before": "", "after": extra]
            ]])
            let expected = start + "甲一\n二丁\n相同 相同" + long + "内容" + end + "\n" + extra
            let update = turn.drafts[0]
            precondition(update.text.editableBody == expected && update.text.format == format && update.text.title == "新题")
            precondition(book.pages[draft.id]?.content == draft.text)
        }
        var book = NotebookBook()
        let id = UUID()
        let document = try NotebookText.rich(title: "页面", source: "<html><body><p>原文</p></body></html>")
        try book.write(id, revision: nil, text: document, source: .remote)
        let page = try NotebookRequest(book: book, message: .init(thread: thread, input: "追加", mode: .page(id)))
        let appended = try page.proposal(name: "edit_note", arguments: ["edits": [["before": "", "after": "<p>新增</p>"]]])
        precondition(appended.text.html == "<html><body><p>原文</p>\n<p>新增</p></body></html>")
        print("Notebook tools: Markdown and HTML creation, chunked reads, unique atomic patches, deletion and append passed")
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
        let arguments = ["format": "html", "title": title, "body": source]
        let md = ["format": "markdown", "title": title, "body": "周六"]
        precondition((try? request.proposal(name: "create_note", arguments: md)) == nil)
        let first = try request.proposal(name: "create_note", arguments: arguments)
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
        precondition(readerDocument.contains("connect-src https:") && readerDocument.contains("frame-src 'none'"))
        precondition(readerDocument.components(separatedBy: "<body>").first?.contains("notebook-reader-ready") == true)
        let external = "<script src=\"https://\(UUID().uuidString)/library.js\"></script><p>行程</p>"
        let online = NotebookText.readerDocument(external)
        precondition(online.contains("script-src 'unsafe-inline';") && !online.contains("notebook-script:"))
        precondition(online.contains(external) && !online.contains("script-src 'unsafe-inline' https:"))
        precondition(online.contains("connect-src https:") && online.contains("img-src data: blob: notebook-image: https:"))
        precondition(online.contains("frame-src 'none'") && online.contains("form-action 'none'"))
        precondition(online.contains("no-referrer") && !online.contains("unsafe-eval"))
        precondition(online.contains("font-src data: https:") && online.contains("style-src 'unsafe-inline' https:"))
        try externalScriptTests()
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
        precondition(page.format == .html && page.content == value && book.messages[0].newNoteFormat == .html)
        precondition((try? book.addTask("修改", to: page)) == nil)
        let changed = try NotebookText.rich(title: title, source: "<p>改写</p>")
        precondition((try? book.write(id, revision: page.revision, text: changed, source: .manual)) == nil)
        precondition((try? book.write(id, revision: page.revision, text: .init(title: title, body: "纯文本"), source: .manual)) == nil)
        let reader = try NotebookRequest(book: book, message: .init(thread: thread, input: "总结这篇笔记", mode: .reading(id)))
        let editArgs = ["edits": [["before": "东线", "after": "西线"]]]
        precondition(reader.readOnly && (try? reader.proposal(name: "edit_note", arguments: editArgs)) == nil)
        let markdown = try NotebookRequest(book: book, message: .init(thread: UUID(), input: "另写一篇", mode: .create, newNoteFormat: .markdown))
        precondition((try? markdown.proposal(name: "create_note", arguments: arguments)) == nil)
        let edit = NotebookMessage(thread: thread, input: "改走西线", mode: .page(id))
        book.messages.append(edit)
        let update = try NotebookRequest(book: book, message: edit)
        precondition(!update.prompt.contains("仅在本机展示的思考摘要"))
        precondition(update.prompt.contains(#""format":"html""#) && update.prompt.contains("东线"))
        precondition(!update.prompt.contains("hako-note-appearance"))
        precondition(NotebookTurn(update).tools.contains(.edit) && !NotebookTurn(update).tools.contains(.create))
        let newSource = source.replacingOccurrences(of: "东线", with: "西线")
        let replacement = try update.proposal(name: "edit_note", arguments: editArgs)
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
        let path = "daily/" + sent.pages[id]!.remoteFilename!
        precondition(remote.files[path] == NotebookNoteFile.encode(value.file, id: id, format: .html))
        precondition(remote.files["daily/手写.md"] == NotebookNoteFile.encode("# 手写\n\n- [ ] 订票\n", id: note, format: .markdown))
        precondition(remote.files.count == 3 && value.file.utf8.count < source.utf8.count + theme.utf8.count + 128)
        precondition(remote.files.values.allSatisfy { !$0.contains("仅在本机展示的思考摘要") })
        let (restored, _) = try await sync.run(NotebookBook())
        precondition(restored.pendingFiles == 0 && restored.pages[id]?.content == value && restored.visible.count == 2)
        var local = sent
        try local.write(id, revision: local.pages[id]?.revision, text: changed, source: .assistant)
        remote.files[path] = NotebookNoteFile.encode(replacement.text.file, id: id, format: .html)
        remote.head = "remote-html"
        let (conflict, count) = try await sync.run(local)
        precondition(count == 1 && conflict.visible.contains { $0.localCopy && $0.content?.html == changed.html })
        precondition(conflict.pages[id]?.content == replacement.text)
        var deleting = conflict
        try deleting.write(id, revision: deleting.pages[id]?.revision, text: nil, source: .manual)
        _ = try await sync.run(deleting)
        precondition(remote.files[path] == NotebookNoteFile.encode(NotebookPage.removed, id: id, format: .html) && remote.files.count == 3)
        let (deleted, _) = try await sync.run(restored)
        precondition(deleted.pages[id]?.content == nil && deleted.pages[note]?.content != nil)
        print("Notebook rich text: formats, inline script round-trip, static previews, AI-only writes, revision undo, mixed sync, conflicts and deletion passed")
    }

    private static func externalScriptTests() throws {
        let host = UUID().uuidString.lowercased() + ".invalid"
        let base = "https://\(host)/lib.js"
        let first = URL(string: base + "?v=1&lang=zh")!
        let second = URL(string: base + "?v=2")!
        let sample = """
        <!-- <script src="\(base)/comment"></script> -->
        <script data-src="\(base)/ignored">let a = 1</script>
        <script defer src="\(base)?v=1&amp;lang=zh"></script>
        <SCRIPT data-x="src='decoy'" SRC = '\(first.absoluteString)'></SCRIPT>
        <script src=\(second.absoluteString)></script>
        <script src="http://\(host)/bad.js"></script>
        """
        let blocked = NotebookScripts(sample, allowed: [])
        precondition(blocked.pending == [first, second] && blocked.routes.isEmpty)
        precondition(blocked.html.contains("let a = 1") && blocked.html.contains("/comment"))
        let trusted = NotebookScripts(sample, allowed: [first, URL(string: base)!])
        precondition(trusted.pending == [second] && trusted.routes.count == 1)
        precondition(trusted.routes["notebook-script:///0.js"] == first)
        precondition(trusted.html.components(separatedBy: "notebook-script:///0.js").count == 3)
        precondition(NotebookScripts.address("https://user:password@\(host)/x.js") == nil)
        precondition(NotebookScripts.address(base + "?token=private") == nil)
        precondition(NotebookScripts.address("https://127.0.0.1/script.js") == nil)
        precondition(NotebookScripts.address(base + "#fragment")?.absoluteString == base)
        let network = NotebookText.readerDocument(trusted.html, scripts: true)
        precondition(network.contains("connect-src https:") && !network.contains("script-src 'unsafe-inline' https:"))
        precondition(network.contains("script-src 'unsafe-inline' notebook-script:;") && network.contains("worker-src 'none'"))
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        NotebookScripts.save([first], scope: "a", defaults: defaults)
        precondition(NotebookScripts.load(scope: "a", defaults: defaults) == [first])
        precondition(NotebookScripts.load(scope: "b", defaults: defaults).isEmpty)
        NotebookScripts.save([], scope: "a", defaults: defaults)
        precondition(NotebookScripts.load(scope: "a", defaults: defaults).isEmpty)
        print("Notebook scripts: extraction, exact authorization, isolation, revocation and CSP passed")
    }

    private static func agentBatchTests() throws {
        let budget = NotebookBudget(units: 40)
        for _ in 0..<13 { try budget.spend(2) }
        budget.account(tokens: 64_000)
        precondition(budget.remaining == 12 && (try? budget.spend(13)) == nil)
        let small = AssistantWindow(16_000), large = AssistantWindow(128_000)
        let reported = AssistantWindow(8192)
        precondition(reported.capacity == 8192 && reported.ceiling == 4096)
        precondition(small.shouldFold(reported: 11_000, priorBytes: 20_000, addedBytes: 3000, images: 0))
        precondition(!large.shouldFold(reported: 11_000, priorBytes: 20_000, addedBytes: 3000, images: 0))
        precondition(!small.shouldFold(reported: 2000, priorBytes: 20_000, addedBytes: 3000, images: 0))
        var book = NotebookBook()
        let message = NotebookMessage(thread: UUID(), input: "整理成两篇", mode: .automatic)
        book.messages.append(message)
        var turn = NotebookTurn(try NotebookRequest(book: book, message: message))
        _ = try turn.step(name: "create_note", arguments: ["format": "markdown", "title": "春", "body": "这段文字不能泄露"])
        _ = try turn.step(name: "create_note", arguments: ["format": "markdown", "title": "夏", "body": "另篇正文"])
        precondition(!turn.tools.contains(.ask) && !turn.tools.contains(.addTodo))
        guard case .feedback = try turn.step(name: "finish_task", arguments: ["feedback": "另篇正文"])
        else { preconditionFailure("Do not display a copied second draft") }
        guard case .finish(.write(let drafts, let feedback)) = try turn.step(name: "finish_task",
            arguments: ["feedback": "已分成两份草稿，请核对。"]) else { preconditionFailure() }
        precondition(drafts.count == 2 && feedback != nil && book.pages.isEmpty)
        precondition(NotebookStatus.safe("这段文字不能泄露", excluding: drafts.map(\.text)) == nil)
        try book.stage(drafts, message: message.id, feedback: feedback)
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition((try? book.confirm(drafts[0], message: message.id)) == nil)
        var discarded = book
        try discarded.discardPending(discarded.messages[0])
        precondition(discarded.messages[0].drafts.isEmpty && discarded.pages.isEmpty)
        var stale = book
        try stale.write(drafts[1].id, revision: nil, text: drafts[0].text, source: .manual)
        precondition((try? stale.confirm(drafts, message: message.id)) == nil && stale.pages[drafts[0].id] == nil)
        try book.confirm(drafts, message: message.id)
        precondition(book.visible.count == 2 && book.messages[0].batchChanges?.count == 2)
        var changed = book
        try changed.write(drafts[1].id, revision: changed.pages[drafts[1].id]?.revision, text: drafts[0].text, source: .manual)
        precondition((try? changed.undo(message.id)) == nil && changed.visible.count == 2)
        try book.undo(message.id)
        precondition(book.visible.isEmpty && book.messages[0].batchChanges == nil)
        print("Notebook agent: budget, measured context, multi-note review, atomic confirm and undo passed")
    }

    static func skillTests() throws {
        let thread = UUID()
        let url = "https://example.test/article"
        var history = NotebookMessage(thread: thread, input: "历史信息", mode: .automatic)
        history.reply = "已回答"
        var book = NotebookBook()
        book.messages = [history]
        func make(_ text: String, _ mode: NotebookMode = .automatic, offline: Bool = false) throws -> NotebookTurn {
            let message = NotebookMessage(thread: thread, input: text, mode: mode, webDisabled: offline ? true : nil)
            return NotebookTurn(try NotebookRequest(book: book, message: message, sharedMemory: "偏好简洁"))
        }
        let system = NotebookSkill.system
        precondition(system.contains("私人笔记助手") && system.contains("禁止向外部工具"))
        precondition(system.utf8.count < 3200 && !system.contains("剩余额度"))
        for skill in NotebookSkill.allCases {
            precondition(system.contains(skill.rawValue) && !system.contains(skill.instructions))
        }
        let simple = try make("你好")
        var turn = try make("网页、图表、生成图片、记住、待办 " + url)
        let plain = simple.modelTools(manual: false, remaining: 94)
        precondition(plain.contains(.loadSkills) && plain.contains(.create) && plain.allSatisfy { $0.skill == nil })
        precondition(turn.skills.isEmpty && turn.modelTools(manual: false, remaining: 65) == plain)
        let parts = try JSONSerialization.jsonObject(with: Data(simple.request.prompt.utf8)) as! [[String: Any]]
        let prefix = String(NotebookContext.json(Array(parts.dropLast())).dropLast())
        precondition(simple.request.prompt.hasPrefix(prefix) && parts.last?["当前消息"] as? String == "你好")
        precondition(prefix.contains("偏好简洁") && prefix.contains("历史信息") && turn.request.prompt.hasPrefix(prefix))
        precondition(simple.runtime(manual: false, remaining: 94) != simple.runtime(manual: false, remaining: 65))
        precondition(!NotebookTurn.validBatch(["load_skills", "list_notes"]))
        func load(_ names: [String], into value: inout NotebookTurn, manual: Bool = false) throws -> String {
            let step = try value.step(name: "load_skills", arguments: ["skills": names], manual: manual)
            guard case .feedback(let result) = step else { preconditionFailure() }
            return result
        }
        for bad in [[], ["webpage", "../file"], ["unknown"]] {
            precondition((try? load(bad, into: &turn)) == nil && turn.skills.isEmpty)
        }
        let guide = try load(["charts", "webpage", "charts"], into: &turn)
        precondition(turn.skills == [.rich_text, .charts, .webpage])
        precondition(guide.contains("--note-text") && guide.contains("echarts.init") && guide.contains("browser.waitFor"))
        precondition(!guide.contains("edit_memory") && !guide.contains("generate_image"))
        let again = try load(["charts"], into: &turn)
        precondition(!again.contains("echarts.init"))
        precondition(turn.modelTools(manual: false, remaining: 60).contains(.webpage))
        precondition(!turn.modelTools(manual: false, remaining: 3).contains(.webpage))
        precondition(turn.receipts.allSatisfy { !$0.result.contains("browser.waitFor") })
        turn.foldTools("此前已加载技能")
        precondition(NotebookSkill.guide(turn.skills) == guide)
        let more = try load(["image", "todos", "memory", "search"], into: &turn)
        precondition(more.contains("generate_image") && !more.contains("--note-text"))
        let all = turn.modelTools(manual: false, remaining: 50)
        precondition(all.contains(.image) && all.contains(.addTodo) && all.contains(.editMemory) && all.contains(.web))
        precondition(!all.contains(.loadSkills) && simple.skills.isEmpty)

        var limited = try make("只读", .chat, offline: true)
        precondition((try? load(["search"], into: &limited)) == nil)
        precondition((try? load(["webpage"], into: &limited)) == nil)
        _ = try load(["memory", "image"], into: &limited)
        let allowed = limited.modelTools(manual: false, remaining: 55)
        precondition(allowed.contains(.readMemory) && !allowed.contains(.editMemory) && !allowed.contains(.create))
        precondition(limited.request.drawingDestinations == ["chat"])
        precondition(limited.runtime(manual: false, remaining: 55).contains("禁止检索"))
        print("Notebook skills: stable prefix \(system.utf8.count) bytes, model selection, permissions and compaction passed")
    }

    @MainActor static func main() async throws {
        readingScrollTests()
        try skillTests()
        try agentBatchTests()
        await sessionTests()
        progressTests()
        try relatedThreadTests()
        try searchTests()
        try await webClipTests()
        try providerTests()
        try libraryTests()
        try attachmentTests()
        try await imageSyncTests()
        try await rootTests()
        try browserOrderTests()
        try await folderTests()
        try await organizationTests()
        try editingTests()
        try await suggestionTests()
        try discardPendingTests()
        try draftReplacementTests()
        try await writingGuideTests()
        try await sharedMemoryTests()
        try await noteIdentityTests()
        try await syncRetryTests()
        try await remoteImportTests()
        try await memoryReferenceTests()
        try await memoryChangeTests()
        conversationLinkTests()
        try await conversationContextTests()
        try await reviewTests()
        try await todoTests()
        try await todoConversationTests()
        try await agendaTests()
        try unifiedNoteToolTests()
        try await richTextTests()
        var book = NotebookBook()
        let thread = UUID()
        let first = NotebookMessage(thread: thread, input: "记一下杭州行程", mode: .automatic)
        book.messages.append(first)
        let initial = try NotebookRequest(book: book, message: first)
        let creation = try initial.proposal(name: "create_note", arguments: [
            "format": "markdown", "title": "杭州周末游", "body": "周六出发\n预算 2000 元\n- [ ] 订酒店"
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
        precondition(!read.readOnly && read.target == nil && read.candidates[id] != nil)
        precondition((try? read.proposal(name: "edit_note", arguments: [:])) == nil)
        let chat = NotebookMessage(thread: thread, input: "记住另一个想法", mode: .chat)
        let chatOnly = try NotebookRequest(book: book, message: chat)
        precondition(chatOnly.readOnly && chatOnly.target == nil)

        let move = NotebookMessage(thread: thread, input: "那就改成周日，预算不变", mode: .automatic)
        book.messages.append(move)
        var request = try NotebookRequest(book: book, message: move)
        _ = try request.readNote(id: id, offset: 0)
        let sunday = try request.proposal(name: "edit_note", arguments: [
            "edits": [["before": "周六出发", "after": "周日出发"]]
        ])
        try book.stage(sunday, message: move.id)
        try book.confirm(sunday, message: move.id)
        let stay = NotebookMessage(thread: UUID(), input: "杭州那趟的酒店订好了，花了 680 元", mode: .automatic)
        book.messages.append(stay)
        var next = try NotebookRequest(book: book, message: stay)
        let hotels = try await next.discover(query: "酒店", offset: 0)
        next.include(hotels)
        _ = try next.readNote(id: id, offset: 0)
        let hotel = try next.proposal(name: "edit_note", arguments: [
            "edits": [["before": "- [ ] 订酒店", "after": "- [x] 订酒店"], ["before": "", "after": "费用 680 元"]]
        ])
        try book.stage(hotel, message: stay.id)
        precondition(book.pages[id]?.content == sunday.text)
        try book.confirm(hotel, message: stay.id)
        book = try JSONDecoder().decode(NotebookBook.self, from: JSONEncoder().encode(book))
        precondition(book.visible.count == 1 && book.pages[id]?.content?.body == "周日出发\n预算 2000 元\n- [x] 订酒店\n费用 680 元")
        let followUp = NotebookMessage(thread: stay.thread, input: "还剩多少钱？", mode: .automatic)
        var balance = try NotebookRequest(book: book, message: followUp)
        precondition(!balance.prompt.contains("预算 2000 元"))
        _ = try balance.readNote(id: id, offset: 0)
        precondition(!balance.readOnly && balance.target?.id == id)
        precondition(balance.prompt.contains("预算 2000 元") && balance.prompt.contains("费用 680 元"))
        precondition((try? balance.proposal(name: "edit_note", arguments: [:])) == nil)
        precondition((try? book.undo(move.id)) == nil)
        try book.undo(stay.id)
        precondition(book.pages[id]?.content == sunday.text)

        let duplicate = UUID()
        try book.write(duplicate, revision: nil, text: .init(title: "苏州行程", body: "订酒店"), source: .manual)
        let unclear = NotebookMessage(thread: UUID(), input: "酒店订好了", mode: .automatic)
        var ambiguous = try NotebookRequest(book: book, message: unclear)
        let rooms = try await ambiguous.discover(query: "酒店", offset: 0)
        ambiguous.include(rooms)
        precondition(ambiguous.candidates.count == 2 && ambiguous.target == nil)
        let manual = NotebookMessage(thread: thread, input: "补充费用", mode: .page(duplicate))
        book.messages.append(manual)
        let targeted = try NotebookRequest(book: book, message: manual)
        let proposal = try targeted.proposal(name: "edit_note", arguments: [
            "edits": [["before": "", "after": "费用 680 元"]]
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
        precondition(remote.files.count == 3 && !remote.files.values.contains(where: { $0.contains(first.input) }))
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
        let path = "notes/" + local.pages[id]!.remoteFilename!
        remote.files[path] = NotebookNoteFile.encode("# 行程\n\n远程改动\n", id: id, format: .markdown)
        remote.head = "new"
        let (merged, conflicts) = try await sync.run(local)
        precondition(conflicts == 1 && merged.visible.contains(where: { $0.localCopy && $0.content?.body == "我改过了" }))
        precondition(merged.pages[id]?.content?.body == "远程改动" && remote.files.count == 3)
        let renamed = "notes/行程.md"
        precondition(merged.pages[id]?.remoteFilename == "行程.md" && remote.files[renamed] != nil)
        precondition(path == renamed || remote.files[path] == nil)
        remote.files[renamed] = nil
        remote.head = "removed"
        let (kept, _) = try await sync.run(merged)
        precondition(remote.files[renamed] == nil && kept.pages[id]?.localCopy == true)
        print("Notebook: conversation, protected edits, undo, persistence, matching, privacy, sync and conflicts passed")
    }
}
