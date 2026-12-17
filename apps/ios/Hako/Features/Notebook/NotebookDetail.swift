import SwiftUI
import WebKit

struct NotebookDetail: View {
    @ObservedObject var store: NotebookStore
    let id: UUID
    let chat: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: NotebookPage?
    @State private var history = false
    @State private var showsSource = false
    @State private var onlineRevision: UUID?
    @State private var requestedRevision: UUID?
    @State private var adding: NotebookPage?
    @State private var deleting = false

    var body: some View {
        Group {
            if let page = store.book.pages[id], let content = page.content {
                Group {
                    if let source = content.html {
                        VStack(alignment: .leading, spacing: 0) {
                            heading(content, page: page).padding(.horizontal, 20).padding(.top, 20)
                            let online = onlineRevision != nil && onlineRevision == page.revision
                            NotebookHTMLReader(source: source, photos: store.photos, online: online)
                                .id(online).id(page.revision)
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                heading(content, page: page)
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
                    }
                }
                .toolbar {
                    NotebookToolbarActions {
                        Button(action: chat) { NotebookCircleIcon(symbol: "bubble.left.and.bubble.right", compact: true) }
                            .accessibilityLabel(content.html == nil ? "继续聊" : "通过 AI 修改富文本")
                            .disabled(store.working != nil)
                        if content.html == nil {
                            Button { editing = page } label: { NotebookCircleIcon(symbol: "pencil", compact: true) }
                                .accessibilityLabel("编辑笔记")
                        }
                        Menu {
                            Button(page.pinned ? "取消置顶" : "置顶", systemImage: "pin") {
                                store.save { $0.pages[id]?.pinned.toggle() }
                            }
                            Button("修改历史", systemImage: "clock.arrow.circlepath") { history = true }
                            if content.html != nil {
                                Button("查看 HTML 源码", systemImage: "chevron.left.forwardslash.chevron.right") { showsSource = true }
                            }
                            ShareLink(item: content.file) {
                                Label(content.html == nil ? "分享 Markdown" : "分享 HTML", systemImage: "square.and.arrow.up")
                            }
                            Button("删除笔记", systemImage: "trash", role: .destructive) { deleting = true }
                        } label: { NotebookCircleIcon(symbol: "ellipsis", compact: true) }
                        .accessibilityLabel("更多笔记操作")
                    }
                }
                .sheet(isPresented: $showsSource) {
                    SettingsSheet(title: "HTML 源码") {
                        ScrollView {
                            Text(verbatim: content.file).font(.footnote.monospaced())
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                        }
                    }
                }
                .alert("允许本次阅读加载在线内容？", isPresented: Binding(
                    get: { requestedRevision != nil }, set: { if !$0 { requestedRevision = nil } }
                ), presenting: requestedRevision) { revision in
                    Button("取消", role: .cancel) {}
                    Button("允许加载") { onlineRevision = revision }
                } message: { _ in
                    Text("外部脚本可以读取这篇笔记的内容并发送到第三方网站。请仅在信任来源时加载，退出阅读后失效。")
                }
                .sheet(isPresented: $history) {
                    NotebookChangeHistory(store: store, id: id)
                }
                .sheet(item: $adding) { NotebookTaskEditor(store: store, target: .note($0, nil)) }
                .hakoDeleteConfirmation(Text("删除这篇笔记？"), isPresented: $deleting,
                    message: Text("对话会保留。同步时，仓库中的正文会替换为删除标记，配图文件和 Git 提交历史仍会保留。")) {
                        store.save(sync: true) { try $0.write(id, revision: page.revision, text: nil, source: .manual) }
                    }
            } else {
                ContentUnavailableView("笔记已移除", systemImage: "book.closed")
            }
        }
        .onChange(of: store.book.pages[id]?.content == nil) {
            if store.book.pages[id]?.content == nil { dismiss() }
        }
        .navigationTitle("笔记").navigationBarTitleDisplayMode(.inline)
        .modifier(NotebookBackNavigation())
        .toolbarBackground(HakoStyle.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .fullScreenCover(item: $editing) { NotebookEditor(store: store, page: $0) }
    }

    private func heading(_ content: NotebookText, page: NotebookPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: content.title)
                .font(content.html == nil ? .title2.bold() : .title.bold()).textSelection(.enabled)
            HStack {
                Text(page.updated.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                if let source = content.html, let revision = page.revision, NotebookText.hasOnlineResources(source) {
                    Spacer()
                    if onlineRevision == revision {
                        Button("切回离线", systemImage: "wifi.slash") { onlineRevision = nil }
                    } else {
                        Button("加载在线内容", systemImage: "globe") { requestedRevision = revision }
                    }
                }
            }.font(.footnote)
            Divider()
        }
    }

}

struct NotebookMarkdownView: View {
    let blocks: [NotebookMarkdown.Block]
    var photos: NotebookPhotos? = nil
    var allowsLinks = true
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
        var rendered = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        if !allowsLinks { rendered.link = nil }
        return Text(rendered)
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
                }.buttonStyle(.plain).accessibilityLabel("预览 AI 生成图片")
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
    let source: String
    let photos: NotebookPhotos
    let online: Bool
    @Environment(\.colorScheme) private var colorScheme

    // Install in the page world before the note's first inline script. Never append libraries to the note.
    private static let scripts: [WKUserScript] = ["echarts-6.0.0.min", "mermaid-10.9.3.min", "notebook-charts"].compactMap { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let code = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("Missing notebook resource: \(name)")
            return nil
        }
        // ECharts checks documentElement.style during initialization. Start from the reader's head.
        let deferred = "document.addEventListener('notebook-reader-ready', () => {\n" + code + "\n}, {once:true});"
        return WKUserScript(source: deferred, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    func makeCoordinator() -> Coordinator { Coordinator(photos: photos, images: NotebookImage.htmlPaths(source)) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: "notebook-image")
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        for script in Self.scripts { configuration.userContentController.addUserScript(script) }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        let html = source.replacing(#/(?i)(<img\b[^>]*?\ssrc\s*=\s*["'])(images/ai-[^"']+)(["'])/#) { match in
            guard let image = NotebookImage(path: String(match.2)) else { return String(match.0) }
            return String(match.1) + "notebook-image:///" + image.path + String(match.3)
        }
        view.loadHTMLString(NotebookText.readerDocument(html, online: online), baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        // Let media queries and charts react without losing scroll position or JavaScript state.
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        if view.overrideUserInterfaceStyle != style { view.overrideUserInterfaceStyle = style }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKURLSchemeHandler {
        let photos: NotebookPhotos
        let images: Set<NotebookImage>
        private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(photos: NotebookPhotos, images: Set<NotebookImage>) {
            self.photos = photos
            self.images = images
        }

        // Restrict the scheme to exact references in this revision. Never expose a file URL or a directory.
        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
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
        if let proposal = message.proposal {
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
