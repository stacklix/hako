import Foundation
#if os(iOS)
import WebKit
#endif

/// The user supplies the entry point. Model code gets only bounded read tools.
struct NotebookWebClip: Codable {
    let source: URL
    let save: Bool
    var focus: String?
    struct Destination: Codable {
        let id: UUID
        let revision: UUID
    }
    var destination: Destination?

    // Identify eligible URLs, without inferring an action from the surrounding text.
    static func links(in input: String) -> [URL] {
        var seen = Set<URL>()
        return NotebookWebLinks.matches(in: input).map(\.url).filter { permits($0) && seen.insert($0).inserted }
    }

    enum Observation {
        case sample(String)
        case article(Result)
    }

    struct Result {
        let article: Article
        let source: WebSearchSource
        var assets = [URL: (NotebookImage, Data)]()
        var notice: String?
        var destination: Destination?
    }

    static let invalidLink = HakoError(message: "只能读取不含登录凭据的公开 HTTPS 网页。请检查链接或直接粘贴正文。")
    static let empty = HakoError(message: "未能自动提取正文。请点消息下方的「打开网页提取」，等正文显示后再提取，或选中需要的文字。")

    static func permits(_ url: URL) -> Bool {
        guard WebSearchSource.publicPhoto(url), url.absoluteString.utf8.count <= 4096,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
        let sensitive = ["token", "access_token", "auth", "authorization", "key", "api_key", "password", "signature", "x-amz-signature"]
        return !(parts.queryItems ?? []).contains { sensitive.contains($0.name.lowercased()) }
    }


    /// Generated code may request public GETs on the final page's origin.
    /// Site scripts run separately, without access to this bridge.
    struct Access {
        let base: URL
        private(set) var remaining = 16
        private(set) var opens = 2
        private(set) var reads = 4
        private(set) var scrolls = 4
        private(set) var snapshots = 4
        private(set) var bytesLeft = 8_000_000
        init(base: URL) { self.base = base }

        func address(_ raw: String) throws -> URL {
            guard raw.utf8.count <= 4096, !raw.contains("\\"),
                  let url = URL(string: raw, relativeTo: base)?.absoluteURL,
                  NotebookWebClip.permits(url), url.host?.lowercased() == base.host?.lowercased() else {
                throw NotebookWebClip.invalidLink
            }
            return url
        }

        mutating func charge(_ bytes: Int) throws {
            guard bytes >= 0, bytes <= bytesLeft else { throw Self.limit }
            bytesLeft -= bytes
        }

        static let limit = HakoError(message: "已达到本次网页读取的操作或数据上限。")
        mutating func reserve(_ op: String) throws {
            guard remaining > 0 else { throw Self.limit }
            remaining -= 1
            switch op {
            case "open" where opens > 0: opens -= 1
            case "fetch" where reads > 0: reads -= 1
            case "scroll" where scrolls > 0: scrolls -= 1
            case "html" where snapshots > 0: snapshots -= 1
            case "waitFor": break
            default: throw Self.limit
            }
        }
    }

    enum Capture {
        case selection(Article)
        case page(String, URL)
    }

    /// The model writes a new program on each attempt. Only bounded source
    /// excerpts and known failure types are sent back, never arbitrary errors.
    enum Harness {
        enum Failure: String, Error {
            case syntax, timeout, invalid, empty, network, query, type, runtime, unverified

            var feedback: String {
                switch self {
                case .syntax: "脚本语法错误或过长，请只提交异步函数体。"
                case .timeout: "脚本超时，请减少重复扫描和等待。"
                case .invalid: "返回格式无效。检查 title 和 blocks，以及 text、heading、image 的类型。"
                case .empty: "没有提取到正文。检查原始数据，必要时等待动态渲染或查看响应片段。"
                case .network: "读取工具失败。检查同源限制、选择器及剩余次数。"
                case .query: "DOM 查询失败。请缩小选择范围并使用原始响应或查询结果的 html。"
                case .type: "类型错误。检查 await、空节点、属性名和 JSON 结构。"
                case .runtime: "函数执行出错。检查数据格式与脚本语法。"
                case .unverified: "标题、文字或图片无法在原始来源中验证。使用节点原文和原始图片属性，不要改写。"
                }
            }
        }

        // Limit disclosure to the configured model. No cookies or response headers
        // are included. Treat even the samples as untrusted public content.
        static func sample(_ source: String) -> String {
            let text = source as NSString
            let offsets = text.length <= 6000 ? [0] : [0, text.length / 2 - 1000, text.length - 2000]
            let excerpt = offsets.map { start in
                text.substring(with: NSRange(location: start, length: min(text.length - start, offsets.count == 1 ? 6000 : 2000)))
            }.joined(separator: "\n…\n")
            return excerpt
                .replacing(#/(?i)(?:password|secret|token|authorization|cookie|api[_-]?key|nonce|csrf|value)["'\s:=]+[^\s"'<>]+/#, with: "[已遮盖]")
                .replacing(#/[?][^\s"'<>]+/#, with: "?…")
                .replacing(#/[A-Za-z0-9_+=\/-]{48,}/#, with: "[…]")
        }

        static func validate(_ article: Article) throws -> Article {
            let title = article.title.notebookTrimmed
            guard !title.isEmpty, title.count <= 180, article.blocks.count <= 4000 else { throw Failure.invalid }
            var seen = Set<URL>(), blocks = [Article.Block]()
            var bytes = 0
            for block in article.blocks {
                if let url = block.image {
                    guard block.text == nil, NotebookWebClip.permits(url) else { throw Failure.invalid }
                    if seen.insert(url).inserted { blocks.append(block) }
                } else {
                    guard let text = block.text, !text.notebookTrimmed.isEmpty else { throw Failure.invalid }
                    bytes += text.utf8.count
                    guard bytes <= 480_000 else { throw Failure.invalid }
                    blocks.append(block)
                }
            }
            guard bytes > 0 else { throw Failure.empty }
            return Article(title: title, blocks: blocks)
        }

        private struct Inspection: Decodable { let inspect: String }

        enum Output {
            case inspect(String)
            case article(Article)
        }

        static func parse(_ output: String) throws -> Output {
            if let failure = Failure(rawValue: output) { throw failure }
            guard output.utf8.count <= 1_000_000 else { throw Failure.invalid }
            let data = Data(output.utf8)
            if let inspection = try? JSONDecoder().decode(Inspection.self, from: data) {
                return .inspect(sample(inspection.inspect))
            }
            guard let article = try? JSONDecoder().decode(Article.self, from: data) else { throw Failure.invalid }
            return .article(try validate(article))
        }
    }

    struct Article: Decodable {
        struct Block: Decodable {
            var text: String?
            var image: URL?
            var heading: Bool?
        }
        let title: String
        let blocks: [Block]
        var plain: String { blocks.compactMap(\.text).joined(separator: "\n\n") }

        func proposal(for request: NotebookRequest, source: URL, images: [URL: NotebookImage],
                      destination: Destination? = nil) throws -> NotebookProposal {
            guard !request.readOnly else { throw NotebookBook.stale }
            let page: NotebookPage?
            if let destination {
                guard let current = request.target, current.id == destination.id, current.revision == destination.revision
                else { throw NotebookBook.stale }
                page = current
            } else {
                guard request.message.mode.targetID == nil else { throw NotebookBook.stale }
                page = nil
            }
            let rich = (page?.content?.format ?? request.message.newNoteFormat) == .html
            func escape(_ text: String) -> String {
                text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            }
            func literal(_ text: String) -> String {
                text.replacing(#/([\\\x60*_\[\]<>!~#])/#) { "\\" + String($0.1) }
            }
            var lines = [String]()
            if let original = page?.content {
                lines.append(original.html ?? original.body)
                lines.append(rich ? "<h2>\(escape(title))</h2>" : "## " + literal(title))
            }
            for block in blocks {
                if let url = block.image, let image = images[url] {
                    lines.append(rich ? "<figure><img src=\"\(image.path)\" alt=\"网页配图\" style=\"max-width:100%\"></figure>" : "![网页配图](\(image.path))")
                } else if let text = block.text {
                    let tag = block.heading == true ? "h3" : "p"
                    lines.append(rich ? "<\(tag)>" + escape(text).replacingOccurrences(of: "\n", with: "<br>") + "</\(tag)>" :
                        (block.heading == true ? "### " : "") + literal(text))
                }
            }
            let link = source.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            lines.append(rich ? "<p><a href=\"\(escape(link))\">原文链接</a></p>" : "[原文链接](\(link))")
            let body = lines.joined(separator: "\n\n")
            let name = page?.content?.title ?? title
            let text = rich ? try NotebookText.rich(title: name, source: body) : NotebookText(title: name, body: body)
            guard text.valid, Set(images.values).isSubset(of: text.images) else {
                throw HakoError(message: "无法完整插入网页。请检查笔记格式或选择新建笔记。")
            }
            return NotebookProposal(id: page?.id ?? UUID(), revision: page?.revision, text: text)
        }
    }
}

#if os(iOS)
extension NotebookWebClip {
    // URLSession handles DNS and routing. Reapply URL policy on every redirect.
    @concurrent static func download(_ url: URL, using session: URLSession, types: Set<String>, limit: Int, restrictedTo origin: URL? = nil) async throws -> (Data, HTTPURLResponse) {
        var current = url
        for _ in 0...4 {
            try Task.checkCancellation()
            guard permits(current), origin == nil || origin?.host?.lowercased() == current.host?.lowercased() else { throw invalidLink }
            var request = URLRequest(url: current)
            request.setValue(types.sorted().joined(separator: ", "), forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw empty }
            switch http.statusCode {
            case 301, 302, 303, 307, 308:
                guard let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: current)?.absoluteURL else { throw invalidLink }
                current = next
                continue
            case 401, 403: throw HakoError(message: "网站拒绝公开访问或需要登录，请复制正文后再发送。")
            case 404, 410: throw HakoError(message: "找不到公开内容，请检查链接或确认原文是否已删除。")
            case 429: throw HakoError(message: "网站限制了访问频率，请稍后重试。")
            case 200: break
            default: throw HakoError(message: "网页读取失败（HTTP \(http.statusCode)）。")
            }
            guard types.contains(http.mimeType ?? "") else { throw HakoError(message: "该链接未返回可读取的网页或纯文本。") }
            let large = HakoError(message: "网页文件过大，请分段复制正文。")
            guard http.expectedContentLength <= limit else { throw large }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw large }
                data.append(byte)
            }
            return (data, http)
        }
        throw HakoError(message: "网页跳转次数过多，请发送最终页面的链接。")
    }

    // Calculation uses a blank, non-persistent view with no registered native handlers.
    @MainActor static func calculate(_ body: String) async throws -> String {
        guard body.utf8.count <= 8192 else { throw Harness.Failure.invalid }
        let value = try await script(arguments: ["script": body, "html": "", "url": ""], session: nil)
        guard value.hasPrefix("{"), value.utf8.count <= 32_768 else { throw Harness.Failure.invalid }
        return value
    }

    @MainActor static func script(arguments: [String: Any], session: NotebookClipBrowser?) async throws -> String {
        guard let file = Bundle.main.url(forResource: "notebook-clip-runner", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8) else {
            throw HakoError(message: "缺少网页正文提取组件。")
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if let session {
            configuration.userContentController.addScriptMessageHandler(session, contentWorld: .defaultClient, name: "clipTool")
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        session?.runner = view
        defer {
            configuration.userContentController.removeScriptMessageHandler(forName: "clipTool", contentWorld: .defaultClient)
            session?.runner = nil
        }
        // The only code evaluated in the blank document is the bundled harness.
        let result = try await view.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
        guard let json = result as? String else { throw empty }
        return json
    }

    /// Exactly one active source per turn. Retrying a script reuses the same
    /// browser allowance. Changing pages releases the old view and markup.
    @MainActor final class Session {
        private let network = HTTPTransport.makeSession(requestTimeout: 12, resourceTimeout: 20)
        private let progress: @MainActor @Sendable (String) -> Void
        private var browser: NotebookClipBrowser?
        private var markup = ""
        private var source: URL?

        init(progress: @escaping @MainActor @Sendable (String) -> Void) {
            self.progress = progress
        }

        func close() {
            browser?.close()
            browser = nil
            markup = ""
            network.invalidateAndCancel()
        }

        func observe(_ clip: NotebookWebClip, script: String?, captured: Capture?) async throws -> Observation {
            if let script {
                guard let browser, source == clip.source, script.utf8.count <= 8192 else { throw Harness.Failure.invalid }
                let output = try await browser.execute(script, html: markup)
                switch try Harness.parse(output) {
                case .inspect(let value): return .sample(NotebookContext.json(["不可信来源片段": value, "额度": browser.budget]))
                case .article(let article):
                    let result = try await clip.collect(article, network: network, progress: progress)
                    browser.close()
                    self.browser = nil
                    markup = ""
                    return .article(result)
                }
            }
            browser?.close()
            browser = nil
            markup = ""
            source = clip.source
            let base: URL
            switch captured {
            case .selection(let article):
                return .article(try await clip.collect(article, network: network, progress: progress))
            case .page(let html, let url):
                guard permits(url), url.host?.lowercased() == clip.source.host?.lowercased() else { throw invalidLink }
                markup = html
                base = url
            case nil:
                let (data, response) = try await download(clip.source, using: network,
                    types: ["text/html", "application/xhtml+xml", "text/plain", "application/json"], limit: 4_000_000)
                markup = try decode(data, encodingName: response.textEncodingName)
                base = response.url ?? clip.source
            }
            try Task.checkCancellation()
            let view = NotebookClipBrowser(base: base, network: network, progress: progress)
            browser = view
            return .sample(NotebookContext.json(["不可信来源片段": Harness.sample(markup), "额度": view.budget,
                "提取范围": clip.focus ?? "", "长度": markup.utf16.count]))
        }
    }

    static func decode(_ data: Data, encodingName: String?) throws -> String {
        let encoding = encodingName.map {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringConvertIANACharSetNameToEncoding($0 as CFString)))
        } ?? .utf8
        guard let text = String(data: data, encoding: encoding) else { throw HakoError(message: "未能识别网页文字编码，请复制正文后再发送。") }
        return text
    }

    @concurrent func collect(_ article: Article, network: URLSession,
                             progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> Result {
        try Task.checkCancellation()
        var result = Result(article: article, source: WebSearchSource(title: save ? "查看原文" : article.title, url: source), destination: destination)
        guard save else { return result }
        let candidates = article.blocks.compactMap(\.image)
        let urls = candidates.filter(Self.permits).prefix(NotebookPhotos.limit)
        if !urls.isEmpty { await progress("正在收录网页配图…") }
        for batchStart in stride(from: 0, to: urls.count, by: 3) {
            try Task.checkCancellation()
            await withTaskGroup(of: (URL, NotebookImage, Data)?.self) { group in
                for url in urls.dropFirst(batchStart).prefix(3) {
                    group.addTask {
                        guard let (data, _) = try? await Self.download(url, using: network, types: ["image/png", "image/jpeg", "image/webp"], limit: 3_000_000),
                              let image = try? NotebookImage(id: UUID(), data: data) else { return nil }
                        return (url, image, data)
                    }
                }
                for await item in group {
                    if let (url, image, data) = item { result.assets[url] = (image, data) }
                }
            }
        }
        try Task.checkCancellation()
        if !candidates.isEmpty {
            result.notice = "已提取 \(result.assets.count)/\(candidates.count) 张配图，未收录的图片可在原文查看。"
        }
        return result
    }
}
#endif
