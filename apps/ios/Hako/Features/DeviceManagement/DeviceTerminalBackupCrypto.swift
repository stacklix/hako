import Foundation
import WebKit

// Run the same vendored Argon2id/AES-GCM worker as Sora Web, with no network,
// persistent website data, credentials logging or server-side password handling.
@MainActor final class DeviceTerminalBackupCrypto: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private var ready: CheckedContinuation<Void, Error>?
    private var deadline: Task<Void, Never>?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        view.navigationDelegate = self
    }

    static func run(_ input: [String: Any]) async throws -> [String: Any] {
        let engine = DeviceTerminalBackupCrypto()
        return try await withTaskCancellationHandler {
            try await engine.process(input)
        } onCancel: { Task { @MainActor in engine.cancel() } }
    }

    private func process(_ input: [String: Any]) async throws -> [String: Any] {
        guard let page = Bundle.main.url(forResource: "terminal-backup-crypto", withExtension: "html"),
              let argon = Bundle.main.url(forResource: "connection-backup-argon", withExtension: "js"),
              let worker = Bundle.main.url(forResource: "connection-backup-worker", withExtension: "js") else {
            throw HakoError(message: "连接备份组件缺失，请重新安装应用。")
        }
        let library = try String(contentsOf: argon, encoding: .utf8)
        let protocolScript = try String(contentsOf: worker, encoding: .utf8)
        let importLine = "importScripts('connection-backup-argon.js');"
        guard protocolScript.components(separatedBy: importLine).count == 2 else { throw CocoaError(.coderReadCorrupt) }
        let source = library + "\n" + protocolScript.replacingOccurrences(of: importLine, with: "")
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(65)) } catch { return }
            self?.cancel()
        }
        defer { deadline?.cancel(); view.stopLoading(); view.navigationDelegate = nil }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            view.loadFileURL(page, allowingReadAccessTo: page)
        }
        try Task.checkCancellation()
        let result = try await view.callAsyncJavaScript("return await window.hakoBackup(input, source)",
            arguments: ["input": input, "source": source], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard let reply = result as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
        if let error = reply["error"] as? String { throw HakoError(message: error) }
        guard let value = reply["result"] as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
        return value
    }

    private func cancel() {
        ready?.resume(throwing: CancellationError()); ready = nil
        view.evaluateJavaScript("window.hakoBackupCancel?.()", completionHandler: nil)
        view.stopLoading()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready?.resume(); ready = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        ready?.resume(throwing: error); ready = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        ready?.resume(throwing: error); ready = nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
    }
}
