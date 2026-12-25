import SwiftUI
import WebKit

private struct NotebookMetadata: View {
    @ObservedObject var store: NotebookStore
    let id: UUID

    var body: some View {
        SettingsSheet(title: "元数据", detents: [.medium, .large]) {
            if let page = store.book.pages[id], let note = page.content {
                Form {
                    Text(verbatim: note.title).hakoFormRow()
                    LabeledContent("笔记来源", value: source(page)).hakoFormRow()
                }
            } else { ContentUnavailableView("笔记已移除", systemImage: "doc") }
        }
    }

    private func source(_ page: NotebookPage) -> String {
        switch page.changes.first?.source {
        case .manual: "手写笔记"
        case .assistant, .image: "AI 生成"
        case .remote: "仓库同步"
        default: "本机笔记"
        }
    }
}

struct NotebookDeletion {
    private(set) var page: NotebookPage?
    var presented = false

    mutating func request(_ page: NotebookPage) {
        self.page = page
        presented = true
    }
}

extension View {
    func notebookDeleteConfirmation(_ deletion: Binding<NotebookDeletion>, store: NotebookStore) -> some View {
        let title = deletion.wrappedValue.page?.content?.title ?? ""
        return hakoDeleteConfirmation(Text("删除《\(title)》？"), isPresented: deletion.presented,
            message: Text("对话会保留。同步时，仓库中的正文会替换为删除标记，配图文件和 Git 提交历史仍会保留。"),
            onDismiss: { deletion.wrappedValue = NotebookDeletion() }) {
                guard let page = deletion.wrappedValue.page else { return }
                store.save(sync: true) { try $0.write(page.id, revision: page.revision, text: nil, source: .manual) }
            }
    }
}

private extension ScrollGeometry {
    var notebookOffset: CGFloat {
        NotebookReadingScroll.offset(contentOffset.y, height: contentSize.height, viewport: containerSize.height,
                                     top: contentInsets.top, bottom: contentInsets.bottom)
    }
}

@MainActor private final class NotebookReaderScroll: ObservableObject {
    @Published private(set) var showsButton = false
    weak var webScrollView: UIScrollView?
    // Only refresh the overlay when visibility changes, not the document on every scroll.
    var tracking = NotebookReadingScroll() {
        didSet {
            if showsButton != tracking.showsButton { showsButton = tracking.showsButton }
        }
    }
}

private struct NotebookTopButton: View {
    @ObservedObject var reader: NotebookReaderScroll
    @Binding var position: ScrollPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = reader.showsButton
        Button {
            reader.tracking = NotebookReadingScroll()
            if let web = reader.webScrollView {
                web.setContentOffset(CGPoint(x: web.contentOffset.x, y: -web.adjustedContentInset.top), animated: !reduceMotion)
            } else {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.36)) { position.scrollTo(edge: .top) }
            }
        } label: {
            Image(systemName: "arrow.up.to.line")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 46, height: 46)
                .background(HakoStyle.card.opacity(0.94), in: Circle())
                .background(.thinMaterial, in: Circle())
                .overlay(Circle().stroke(.primary.opacity(0.12), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.16), radius: 7, y: 3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到顶部")
        .accessibilityHidden(!visible)
        .allowsHitTesting(visible)
        .opacity(visible ? 1 : 0)
        .scaleEffect(visible || reduceMotion ? 1 : 0.91)
        .offset(y: visible || reduceMotion ? 0 : 8)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visible)
        .padding(.trailing, 18).padding(.bottom, 22)
    }
}

struct NotebookDetail: View {
    @ObservedObject var store: NotebookStore
    let id: UUID
    let chat: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: NotebookPage?
    @State private var history = false
    @State private var metadata = false
    @State private var showsSource = false
    @State private var scriptRequest: NotebookScriptRequest?
    @State private var reviewedRevision: UUID?
    @State private var adding: NotebookPage?
    @State private var deletion = NotebookDeletion()
    @State private var reader = NotebookReaderScroll()
    @State private var markdownPosition = ScrollPosition()

    var body: some View {
        Group {
            if let page = store.book.pages[id], let content = page.content {
                VStack(spacing: 0) {
                    Divider()
                    if let source = content.html {
                        let scripts = NotebookScripts(source, allowed: store.allowedScripts)
                        Group {
                            // Wait for the choice before running inline scripts or making any
                            // page requests. Accepting a dependency should not run the page twice.
                            if scripts.pending.isEmpty || reviewedRevision == page.revision {
                                NotebookHTMLReader(title: content.title, source: scripts.html, photos: store.photos,
                                                   scripts: scripts.routes, reader: reader)
                                    .id(scripts.routes).id(page.revision)
                            } else {
                                ProgressView("等待外部 JS 授权").frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .task(id: page.revision) {
                            if let revision = page.revision, reviewedRevision != revision, !scripts.pending.isEmpty {
                                scriptRequest = NotebookScriptRequest(id: revision, urls: scripts.pending)
                            } else { scriptRequest = nil }
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                let document = NotebookMarkdown(content.body)
                                NotebookMarkdownView(blocks: document.blocks(title: content.title), photos: store.photos)
                                Divider()
                                HStack {
                                    Text("待办事项").font(.headline)
                                    Text("\(document.tasks.filter(\.done).count) / \(document.tasks.count)")
                                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                    Spacer()
                                    Button { adding = page } label: {
                                        Image(systemName: "plus").frame(width: 44, height: 44)
                                    }.accessibilityLabel("新增待办")
                                }
                                ForEach(document.tasks) { item in
                                    NotebookTaskRow(store: store, target: .note(page, item))
                                        .font(.subheadline)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                        }
                        .scrollPosition($markdownPosition)
                        .onScrollPhaseChange { previous, phase, context in
                            if phase == .tracking || (phase == .interacting && previous != .tracking) {
                                reader.tracking.begin(at: context.geometry.notebookOffset)
                            } else if phase == .idle || phase == .animating {
                                reader.tracking.end()
                            }
                        }
                        .onScrollGeometryChange(for: CGFloat.self) { $0.notebookOffset } action: { _, y in
                            reader.tracking.update(y)
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    NotebookTopButton(reader: reader, position: $markdownPosition)
                }
                .onChange(of: page.revision) { reader.tracking = NotebookReadingScroll() }
                .navigationTitle(content.title)
                .toolbar { topBar(content, page: page) }
                .sheet(isPresented: $showsSource) {
                    SettingsSheet(title: "HTML 源码") {
                        ScrollView {
                            Text(verbatim: content.file).font(.footnote.monospaced())
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                        }
                    }
                }
                .sheet(item: $scriptRequest, onDismiss: { reviewedRevision = page.revision }) { request in
                    NotebookScriptPrompt(request: request) { selected in
                        guard store.book.pages[id]?.revision == request.id else { return }
                        store.setScripts(selected, allowed: true)
                    }
                }
                .sheet(isPresented: $history) {
                    NotebookChangeHistory(store: store, id: id)
                }
                .sheet(item: $adding) { NotebookTaskEditor(store: store, target: .note($0, nil)) }
                .notebookDeleteConfirmation($deletion, store: store)
            } else {
                ContentUnavailableView("笔记已移除", systemImage: "book.closed")
            }
        }
        .onChange(of: store.book.pages[id]?.content == nil) {
            if store.book.pages[id]?.content == nil { dismiss() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .modifier(NotebookBackNavigation())
        .toolbar(.visible, for: .navigationBar)
        .fullScreenCover(item: $editing) { NotebookEditor(store: store, page: $0) }
        .sheet(isPresented: $metadata) { NotebookMetadata(store: store, id: id) }
    }

    private var otherThreadWorking: Bool {
        guard let working = store.working else { return false }
        guard let related = store.book.relatedThread(for: id) else { return true }
        return store.book.messages.last(where: { $0.id == working })?.thread != related
    }

    @ToolbarContentBuilder
    private func topBar(_ content: NotebookText, page: NotebookPage) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: content.title)
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                    .textSelection(.enabled).accessibilityAddTraits(.isHeader)
                Text(page.updated.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        NotebookToolbarActions {
            Button(action: chat) {
                NotebookCircleIcon(symbol: "bubble.left.and.bubble.right", compact: true)
                    .imageScale(.small)
            }
            .accessibilityLabel("打开笔记对话")
            .disabled(otherThreadWorking)
            if content.html == nil {
                Button { editing = page } label: { NotebookCircleIcon(symbol: "pencil", compact: true) }
                    .accessibilityLabel("编辑笔记")
            }
            Menu {
                Button(page.pinned ? "取消置顶" : "置顶", systemImage: "pin") {
                    store.save { $0.pages[id]?.pinned.toggle() }
                }
                Button("元数据", systemImage: "info.circle") { metadata = true }
                Button("修改历史", systemImage: "clock.arrow.circlepath") { history = true }
                if content.html != nil {
                    Button("查看 HTML 源码", systemImage: "chevron.left.forwardslash.chevron.right") { showsSource = true }
                }
                ShareLink(item: content.file) {
                    Label(content.html == nil ? "分享 Markdown" : "分享 HTML", systemImage: "square.and.arrow.up")
                }
                Button("删除笔记", systemImage: "trash", role: .destructive) { deletion.request(page) }
            } label: { NotebookCircleIcon(symbol: "ellipsis", compact: true) }
            .accessibilityLabel("更多笔记操作")
        }
    }
}

extension NotebookWebLinks {
    static func text(_ source: String) -> Text {
        text(AttributedString(source))
    }

    static func text(_ source: AttributedString) -> Text {
        var rendered = source
        for run in source.runs {
            if let destination = run.link, !permits(destination) {
                rendered[run.range].link = nil
            }
        }
        let plain = String(rendered.characters)
        for match in matches(in: plain) {
            guard let range = Range(match.range, in: rendered),
                  !source[range].runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true })
            else { continue }
            rendered[range].link = match.url
        }
        for run in rendered.runs where run.link != nil {
            rendered[run.range].foregroundColor = HakoStyle.link
            rendered[run.range].underlineStyle = .single
        }
        return Text(rendered)
    }
}

struct NotebookMarkdownView: View {
    let blocks: [NotebookMarkdown.Block]
    var photos: NotebookPhotos? = nil
    var conversation = false
    @ScaledMetric(relativeTo: .subheadline) private var minimumColumnWidth: CGFloat = 136

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                block(blocks[index], first: index == 0)
            }
        }
        .font(.subheadline)
        .monospacedDigit()
        .lineSpacing(3)
        .foregroundStyle(HakoStyle.text)
        .textSelection(.enabled)
    }

    private func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let rendered = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        return conversation ? NotebookWebLinks.text(rendered) : Text(rendered)
    }

    @ViewBuilder private func block(_ value: NotebookMarkdown.Block, first: Bool) -> some View {
        switch value {
        case .heading(let level, let text):
            inline(text)
                .font(level == 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, first ? 0 : level <= 2 ? 12 : 6)
                .padding(.bottom, 2)
        case .paragraph(let text):
            inline(text)
        case .image(let image):
            if let photos { NotebookInlineImage(image: image, photos: photos) }
        case .item(let marker, let level, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: marker).foregroundStyle(.secondary)
                    .fixedSize().frame(minWidth: 14, alignment: .trailing)
                inline(text)
            }.padding(.leading, CGFloat(level) * 18)
        case .quote(let text):
            inline(text).foregroundStyle(.secondary)
                .padding(.leading, 12).padding(.vertical, 3)
                .overlay(alignment: .leading) { Capsule().fill(HakoStyle.line).frame(width: 3) }
        case .rule:
            Divider().padding(.vertical, 6)
        case .code(let text):
            ScrollView(.horizontal) {
                Text(verbatim: text).font(.subheadline.monospaced()).padding(12)
            }.background(HakoStyle.background, in: RoundedRectangle(cornerRadius: 12))
        case .table(let table):
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    row(table.headers, table: table, header: true)
                    ForEach(table.rows.indices, id: \.self) { index in
                        Divider()
                        row(table.rows[index], table: table, header: false)
                    }
                }
            }
            .background(HakoStyle.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(HakoStyle.line).allowsHitTesting(false) }
            .padding(.vertical, 3)
        }
    }

    private func row(_ cells: [String], table: NotebookMarkdown.Table, header: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(cells.indices, id: \.self) { index in
                let position = table.alignments[index]
                let alignment: Alignment = position == .trailing ? .trailing : position == .center ? .center : .leading
                inline(cells[index])
                    .multilineTextAlignment(position == .trailing ? .trailing : position == .center ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11).padding(.vertical, 10)
                    .containerRelativeFrame(.horizontal, alignment: alignment) { width, _ in
                        max(minimumColumnWidth, width / CGFloat(cells.count))
                    }
            }
        }
        .fontWeight(header ? .semibold : .regular)
        .background(header ? HakoStyle.background : Color.clear)
    }
}

private struct NotebookInlineImage: View {
    let image: NotebookImage
    let photos: NotebookPhotos
    @State private var data: Data?
    @State private var loaded = false
    @State private var preview = false

    var body: some View {
        Group {
            if let data, let picture = UIImage(data: data) {
                Button { preview = true } label: {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityLabel("预览笔记配图")
                    .sheet(isPresented: $preview) { AssistantPhotoPreview(images: [data], selection: 0) }
            } else if loaded {
                Label("配图不可用，请重新同步", systemImage: "photo").foregroundStyle(.secondary)
            } else { ProgressView() }
        }
        .task(id: image) {
            loaded = false
            data = nil
            let result = await Task.detached { [photos, image] in try? photos.readAsset(image) }.value
            guard !Task.isCancelled else { return }
            data = result
            loaded = true
        }
    }
}

/// Only the detail reader runs page scripts. No cookies, native message handlers or shared web storage.
private struct NotebookHTMLReader: UIViewRepresentable {
    let title: String
    let source: String
    let photos: NotebookPhotos
    let scripts: [String: URL]
    let reader: NotebookReaderScroll
    @Environment(\.colorScheme) private var colorScheme

    // Install in the page world before the note's first inline script. Never append libraries to the note.
    private static let bundledScripts: [WKUserScript] = ["echarts-6.0.0.min", "mermaid-10.9.3.min", "notebook-charts"].compactMap { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let code = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("Missing notebook resource: \(name)")
            return nil
        }
        // ECharts checks documentElement.style during initialization. Start from the reader's head.
        let deferred = "document.addEventListener('notebook-reader-ready', () => {\n" + code + "\n}, {once:true});"
        return WKUserScript(source: deferred, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(photos: photos, images: NotebookImage.htmlPaths(source), scripts: scripts, reader: reader)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: "notebook-image")
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: NotebookScripts.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        for script in Self.bundledScripts { configuration.userContentController.addUserScript(script) }
        // Imported documents can repeat the native title. Keep the original HTML
        // and any later section with the same name intact.
        if let encoded = try? JSONEncoder().encode(title) {
            let script = #"""
            (() => {
                const title = \#(String(decoding: encoded, as: UTF8.self));
                const heading = document.body?.querySelector("h1, h2, h3, h4, h5, h6");
                const normalize = text => text.trim().replace(/\s+/g, " ").normalize();
                if (!heading || normalize(heading.textContent) !== normalize(title)) return;
                if (heading.querySelector("a, button, input, img, svg, video")) return;
                const before = document.createRange();
                before.setStart(document.body, 0);
                before.setEndBefore(heading);
                const prefix = before.cloneContents();
                prefix.querySelectorAll("script, style, noscript, template, title").forEach(node => node.remove());
                if (!prefix.textContent.trim()) heading.style.setProperty("display", "none", "important");
            })();
            """#
            configuration.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        reader.webScrollView = view.scrollView
        view.scrollView.delegate = context.coordinator
        let html = source.replacing(#/(?i)(<img\b[^>]*?\ssrc\s*=\s*["'])(images/ai-[^"']+)(["'])/#) { match in
            guard let image = NotebookImage(path: String(match.2)) else { return String(match.0) }
            return String(match.1) + "notebook-image:///" + image.path + String(match.3)
        }
        view.loadHTMLString(NotebookText.readerDocument(html, scripts: !scripts.isEmpty), baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        // Let media queries and charts react without losing scroll position or JavaScript state.
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        if view.overrideUserInterfaceStyle != style { view.overrideUserInterfaceStyle = style }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.scrollView.delegate = nil
        if coordinator.reader.webScrollView === view.scrollView { coordinator.reader.webScrollView = nil }
        view.stopLoading()
        coordinator.cancelLoads()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKURLSchemeHandler, UIScrollViewDelegate {
        let photos: NotebookPhotos
        let images: Set<NotebookImage>
        let scripts: [String: URL]
        let reader: NotebookReaderScroll
        private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(photos: NotebookPhotos, images: Set<NotebookImage>, scripts: [String: URL], reader: NotebookReaderScroll) {
            self.photos = photos
            self.images = images
            self.scripts = scripts
            self.reader = reader
        }

        private func offset(_ scroll: UIScrollView) -> CGFloat {
            let insets = scroll.adjustedContentInset
            return NotebookReadingScroll.offset(scroll.contentOffset.y, height: scroll.contentSize.height,
                                                viewport: scroll.bounds.height, top: insets.top, bottom: insets.bottom)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            reader.tracking.begin(at: offset(scrollView))
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard reader.webScrollView === scrollView else { return }
            reader.tracking.update(offset(scrollView))
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { reader.tracking.end() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            reader.tracking.end()
        }

        func cancelLoads() {
            for task in loads.values { task.cancel() }
            loads.removeAll()
        }

        // Restrict the scheme to exact references in this revision. Never expose a file URL or a directory.
        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            if let url = urlSchemeTask.request.url, let script = scripts[url.absoluteString] {
                let key = ObjectIdentifier(urlSchemeTask)
                loads[key] = Task {
                    defer { loads[key] = nil }
                    do {
                        let data = try await NotebookAgent.externalScript(script)
                        guard !Task.isCancelled else { return }
                        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                            headerFields: ["Content-Type": "text/javascript; charset=utf-8", "Access-Control-Allow-Origin": "*"])
                        guard let response else { throw URLError(.badServerResponse) }
                        urlSchemeTask.didReceive(response)
                        urlSchemeTask.didReceive(data)
                        urlSchemeTask.didFinish()
                    } catch {
                        if !Task.isCancelled { urlSchemeTask.didFailWithError(error) }
                    }
                }
                return
            }
            guard let url = urlSchemeTask.request.url,
                  let image = images.first(where: { url.absoluteString == "notebook-image:///" + $0.path }) else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let key = ObjectIdentifier(urlSchemeTask)
            loads[key] = Task { [photos] in
                let data = await Task.detached { try? photos.readAsset(image) }.value
                guard !Task.isCancelled else { return }
                defer { loads[key] = nil }
                guard let data else {
                    urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                urlSchemeTask.didReceive(URLResponse(url: url, mimeType: image.mime, expectedContentLength: data.count, textEncodingName: nil))
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            }
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
            loads.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url?.absoluteString ?? "about:blank"
            let local = url == "about:blank" || url.hasPrefix("about:blank#")
            decisionHandler(local && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }
    }
}

private struct NotebookChangeHistory: View {
    @ObservedObject var store: NotebookStore
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        let changes = store.book.pages[id]?.changes ?? []
        let reversed = Set(changes.compactMap(\.reverses))
        SettingsSheet(title: "修改历史") {
            List(changes.reversed()) { change in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(change.source.rawValue).font(.headline)
                        Spacer()
                        if reversed.contains(change.id) {
                            Text("已撤销").font(.caption).foregroundStyle(.secondary)
                        } else if change.after != nil && (change.source == .manual || change.source == .assistant || change.source == .image) {
                            NotebookUndoButton(note: change) {
                                if store.save(sync: true, { try $0.undoChange(change.id, in: id) }) {
                                    dismiss()
                                } else { error = store.error; store.error = nil }
                            }.buttonStyle(.borderless)
                        }
                    }
                    Text(change.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    if let source = change.messageID {
                        Text(store.book.messages.first { $0.id == source }?.summary ?? "来源消息已删除")
                            .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    NotebookDifferenceView(before: change.before, after: change.after)
                }.hakoFormRow()
            }
            .alert("无法撤销", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }
}

struct NotebookTaskRow: View {
    let store: NotebookStore
    let target: NotebookTaskTarget
    @State private var editing = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                store.save(sync: true) {
                    try target.save(in: &$0, title: target.title, day: target.day ?? "", done: !target.done)
                }
            } label: {
                Image(systemName: target.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel((target.done ? "标为未完成，" : "标为完成，") + (target.title ?? ""))
            Button { editing = true } label: {
                Text(verbatim: target.title ?? "").strikethrough(target.done)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.accessibilityHint("编辑或删除待办")
        }
        .buttonStyle(.plain)
        .foregroundStyle(target.done ? Color.secondary : Color.primary)
        .sheet(isPresented: $editing) { NotebookTaskEditor(store: store, target: target) }
    }
}

struct NotebookPreview: View {
    @ViewBuilder private func preview(_ text: NotebookText) -> some View {
        if let source = text.html {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: text.title).font(.headline)
                if let html = AssistantHTML(source) { AssistantReplyView(html: html) }
                ForEach(text.images.sorted { $0.path < $1.path }, id: \.self) { image in
                    NotebookInlineImage(image: image, photos: store.photos)
                }
                DisclosureGroup("查看 HTML 源码（静态预览）") {
                    Text(verbatim: source).font(.footnote.monospaced()).textSelection(.enabled)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: text.title).font(.headline)
                NotebookMarkdownView(blocks: NotebookMarkdown(text.body).blocks(title: text.title), photos: store.photos)
            }
        }
    }

    @ObservedObject var store: NotebookStore
    let message: NotebookMessage
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NotebookText

    init(store: NotebookStore, message: NotebookMessage) {
        self.store = store
        self.message = message
        _draft = State(initialValue: message.proposal?.text ?? NotebookText(title: "", body: ""))
    }

    var body: some View {
        if message.drafts.count > 1 {
            let valid = message.drafts.allSatisfy { store.book.pages[$0.id]?.revision == $0.revision }
            SettingsSheet(title: "确认 \(message.drafts.count) 篇笔记", saveEnabled: valid, onSave: {
                if store.save(sync: true, { try $0.confirm(message.drafts, message: message.id) }) { dismiss() }
            }, saveAccessibilityLabel: "全部确认保存") {
                Form {
                    Section {
                        Text(valid ? "确认后将一次保存全部草稿。" : "有笔记已变更，无法保存这组草稿。请重新整理。")
                            .foregroundStyle(valid ? Color.secondary : Color.orange).hakoFormRow()
                    }
                    ForEach(message.drafts) { item in
                        Section(item.revision == nil ? "新建笔记" : "更新笔记") {
                            if let folder = item.folder { Label(folder, systemImage: "folder").hakoFormRow() }
                            if let original = store.book.pages[item.id]?.content {
                                DisclosureGroup("查看原文") { preview(original) }.hakoFormRow()
                            }
                            preview(item.text).hakoFormRow()
                        }
                    }
                    Button("放弃全部草稿", role: .destructive) {
                        if store.save({ try $0.discardSuggestion(message.id) }) { dismiss() }
                    }.hakoFormRow()
                }
            }
        } else if let proposal = message.proposal {
            let current = store.book.pages[proposal.id]
            let valid = current?.revision == proposal.revision
            let editing = proposal.revision == nil && proposal.text.html == nil
            SettingsSheet(title: editing ? "编辑建议" : "确认修改", hasChanges: editing && draft != proposal.text,
                          saveEnabled: valid && (!editing || draft.valid), onSave: {
                let saved = store.save(sync: !editing) { book in
                    if editing { try book.revise(proposal, message: message.id, edited: draft) }
                    else { try book.confirm(proposal, message: message.id) }
                }
                if saved { dismiss() }
            }, saveAccessibilityLabel: editing ? "更新预览" : "确认写入笔记") {
                Form {
                    Section("你的消息") { Text(message.summary).hakoFormRow() }
                    if let folder = proposal.folder {
                        Section("保存位置") { Label(folder, systemImage: "folder").hakoFormRow() }
                    }
                    if !valid { Text("原笔记已有变化，请返回对话重新选择。").foregroundStyle(.red).hakoFormRow() }
                    if editing {
                        Section {
                            HakoFormTextInput(title: "标题", placeholder: "笔记标题", text: $draft.title, lineLimit: 1...1)
                            HakoFormTextInput(title: "正文 · Markdown", placeholder: "笔记内容", text: $draft.body, lineLimit: 5...20)
                        } footer: {
                            Text("右上角勾选只更新预览。返回对话后点「确认新建」才会保存笔记。")
                        }
                    } else if valid && proposal.text.html == nil {
                        Section("逐项变更") {
                            NotebookDifferenceView(before: current?.content, after: proposal.text).hakoFormRow()
                        }
                    }
                    if let original = current?.content {
                        Section("当前内容") { preview(original).hakoFormRow() }
                    }
                    Section(current == nil ? "新建笔记" : "修改后") {
                        preview(editing ? draft : proposal.text).hakoFormRow()
                    }
                    Button("放弃建议", role: .destructive) {
                        if store.save({ try $0.discardSuggestion(message.id) }) { dismiss() }
                    }.hakoFormRow()
                }
            }
        }
    }
}
