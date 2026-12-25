import Foundation
import WebKit
import SwiftUI

/// Per-clip capabilities. The offline runner and the live website never share a web
/// view, message handler, content world, cookie store or native object.
@MainActor final class NotebookClipBrowser: NSObject, ObservableObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    typealias Clip = NotebookWebClip
    private var access: Clip.Access
    private let progress: @MainActor @Sendable (String) -> Void
    weak var runner: WKWebView?
    private var browser: WKWebView?
    private var opening: URL?
    @Published private(set) var loaded = false
    @Published private(set) var failed = false
    private var pending: Task<Void, Never>?
    private var stopped = false
    private let network: URLSession?
    var budget: String {
        "\n剩余操作 \(access.remaining)，打开 \(access.opens)，GET \(access.reads)，滚动 \(access.scrolls)，DOM \(access.snapshots)。"
    }
    init(base: URL, network: URLSession?, progress: @escaping @MainActor @Sendable (String) -> Void) {
        self.network = network
        access = .init(base: base)
        self.progress = progress
    }

    private func disposeBrowser() {
        browser?.navigationDelegate = nil
        browser?.uiDelegate = nil
        browser?.stopLoading()
        browser = nil
        opening = nil
        loaded = false
        failed = false
    }

    func close() {
        stopped = true
        pending?.cancel()
        disposeBrowser()
        runner?.evaluateJavaScript("globalThis.cancelClip?.()", in: nil, in: .defaultClient, completionHandler: nil)
    }

    func execute(_ body: String, html: String) async throws -> String {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        defer {
            pending?.cancel()
            pending = nil
            disposeBrowser()
        }
        let output = try await withTaskCancellationHandler {
            try await Clip.script(arguments: ["script": body, "html": html, "url": access.base.absoluteString], session: self)
        } onCancel: {
            Task { @MainActor [weak self] in self?.close() }
        }
        try Task.checkCancellation()
        if access.remaining == 0 && output == "network" { throw Clip.Access.limit }
        return output
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard !stopped, pending == nil, let runner, message.webView === runner, message.frameInfo.isMainFrame,
              let data = message.body as? [String: Any], let op = data["op"] as? String,
              let arg = data["arg"] as? String, arg.utf8.count <= 4096 else {
            replyHandler(nil, "invalid")
            return
        }
        let ms = (data["ms"] as? NSNumber)?.intValue ?? 0
        pending = Task { @MainActor in
            defer { if !Task.isCancelled { pending = nil } }
            do {
                try Task.checkCancellation()
                try access.reserve(op)
                let value = try await perform(op, arg, ms)
                try Task.checkCancellation()
                replyHandler(value, nil)
            } catch {
                replyHandler(nil, "unavailable")
            }
        }
    }

    private func perform(_ op: String, _ arg: String, _ ms: Int) async throws -> Any {
        switch op {
        case "fetch":
            guard let network else { throw Clip.invalidLink }
            let url = try access.address(arg)
            progress("正在请求公开内容…")
            let (data, response) = try await Clip.download(url, using: network, types: [
                "text/html", "application/xhtml+xml", "text/plain", "application/json"
            ], limit: min(access.bytesLeft, 2_000_000), restrictedTo: access.base)
            try Task.checkCancellation()
            try access.charge(data.count)
            let text = try Clip.decode(data, encodingName: response.textEncodingName)
            return text
        case "open":
            progress("正在打开动态网页…")
            try await open(access.address(arg))
            return true
        case "waitFor":
            guard !arg.isEmpty, arg.utf8.count <= 256 else { throw Clip.invalidLink }
            progress("正在等待网页内容加载…")
            let until = ContinuousClock.now.advanced(by: .milliseconds(min(8000, max(ms, 200))))
            repeat {
                let value = try await evaluate("return !!document.querySelector(selector)", selector: arg)
                if value as? Bool == true { return true }
                try await Task.sleep(for: .milliseconds(200))
            } while ContinuousClock.now < until
            return false
        case "scroll":
            progress("正在滚动加载更多内容…")
            _ = try await evaluate("window.scrollBy(0, Math.max(560, window.innerHeight)); return true")
            try await Task.sleep(for: .milliseconds(650))
            return true
        case "html":
            guard arg.utf8.count <= 256 else { throw Clip.invalidLink }
            progress("正在读取渲染后的网页…")
            return try await markup(selector: arg)
        default: throw Clip.invalidLink
        }
    }

    fileprivate func capture() async throws -> Clip.Capture {
        guard let base = browser?.url, (try? access.address(base.absoluteString)) != nil else { throw Clip.invalidLink }
        if let selected = try await evaluate("return window.getSelection()?.toString().trim().slice(0,120001)") as? String,
           !selected.isEmpty {
            guard selected.count <= 120_000 else { throw Clip.Access.limit }
            return .selection(.init(title: String((browser?.title ?? base.host ?? "网页").prefix(180)), blocks: [.init(text: selected)]))
        }
        return .page(try await markup(selector: ""), base)
    }

    private func markup(selector: String) async throws -> String {
        guard let base = browser?.url, (try? access.address(base.absoluteString)) != nil else { throw Clip.invalidLink }
        let result = try await evaluate("""
            const root = selector ? document.querySelector(selector) : document.documentElement;
            if (!root) return "";
            const html = root.outerHTML;
            return html.length <= 4000000 ? html : null;
            """, selector: selector)
        guard let html = result as? String else { throw Clip.Access.limit }
        try access.charge(html.utf8.count)
        return html
    }

    // The website only receives fixed DOM operations. A selector is a value,
    // never interpolated into a program in the website's world.
    private func evaluate(_ code: String, selector: String = "") async throws -> Any? {
        try Task.checkCancellation()
        guard let browser, loaded, !failed else { throw Clip.empty }
        let value = try await browser.callAsyncJavaScript(code, arguments: ["selector": selector], in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        return value
    }

    fileprivate func start(_ url: URL) -> WKWebView {
        // The page can load its own subresources. Only the offline runner
        // has a tool bridge, and only Access.address can authorize an open.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        browser = view
        opening = url
        view.navigationDelegate = self
        view.uiDelegate = self
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
        return view
    }

    private func open(_ url: URL) async throws {
        disposeBrowser()
        try Task.checkCancellation()
        _ = start(url)
        let deadline = ContinuousClock.now.advanced(by: .seconds(14))
        while !loaded && !failed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard loaded, !failed else {
            disposeBrowser()
            throw HakoError(message: "动态网页未能加载完成，请点「打开网页提取」查看页面。")
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === browser, !loaded, navigationAction.targetFrame?.isMainFrame == true,
              navigationAction.request.httpMethod == "GET", let url = navigationAction.request.url,
              (try? access.address(url.absoluteString)) != nil,
              url == opening || (opening == nil && navigationAction.navigationType == .other) else { return .cancel }
        self.opening = nil
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard webView === browser, navigationResponse.isForMainFrame, navigationResponse.canShowMIMEType,
              let url = navigationResponse.response.url, (try? access.address(url.absoluteString)) != nil else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === browser, let url = webView.url, (try? access.address(url.absoluteString)) != nil { loaded = true }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === browser { failed = true }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === browser { failed = true }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === browser { failed = true }
    }
}

/// A fresh visible web view for user-initiated extraction. It has no script runner.
struct NotebookClipPreview: View {
    struct Target: Identifiable {
        let id: UUID
        let url: URL
    }

    let target: Target
    let onCapture: (NotebookWebClip.Capture) -> Void
    @StateObject private var reader: NotebookClipBrowser
    @State private var busy = false
    @State private var issue: String?

    init(target: Target, onCapture: @escaping (NotebookWebClip.Capture) -> Void) {
        self.target = target
        self.onCapture = onCapture
        _reader = StateObject(wrappedValue: NotebookClipBrowser(base: target.url, network: nil, progress: { _ in }))
    }

    var body: some View {
        SettingsSheet(title: "打开网页提取", isBusy: busy, saveEnabled: reader.loaded && !reader.failed,
                      onSave: capture, saveInProgress: busy, saveAccessibilityLabel: "提取网页正文", saveTitle: "提取") {
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text(target.url.host ?? "网页").font(.subheadline.weight(.medium)).lineLimit(1)
                    Text("点「提取」会将网页片段交给模型生成提取脚本。若先选中文字，则只收录选区，不发送给模型。此页面不共享浏览器登录状态。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
                }.padding()
                Divider()
                if reader.failed {
                    ContentUnavailableView("网页加载失败", systemImage: "network.slash",
                                           description: Text("请检查网络，或从浏览器复制正文后发送。"))
                } else {
                    Page(reader: reader, url: target.url)
                        .overlay { if !reader.loaded { ProgressView() } }
                }
            }
        }
        .onDisappear { reader.close() }
    }

    private func capture() {
        guard !busy else { return }
        busy = true
        issue = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                onCapture(try await reader.capture())
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private struct Page: UIViewRepresentable {
        let reader: NotebookClipBrowser
        let url: URL
        func makeUIView(context: Context) -> WKWebView { reader.start(url) }
        func updateUIView(_ view: WKWebView, context: Context) {}
    }
}
