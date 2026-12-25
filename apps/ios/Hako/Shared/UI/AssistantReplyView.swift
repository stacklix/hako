import SwiftUI
import UIKit
import WebKit

struct AssistantReplyView: View {
    struct Confirmation {
        let itemSymbols: [Int: String]
    }

    let html: AssistantHTML
    var onWebLink: ((URL) -> Void)? = nil
    var onChoice: ((AssistantReplyChoices.Choice) -> Void)? = nil
    var confirmation: Confirmation? = nil
    var onPreviewSelection: () -> Void = {}
    var separatesListItems = true
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var fontSize = 14.0
    @State private var selectedItem = "0"

    var body: some View {
        if confirmation != nil, let preview = AssistantConfirmedPreview(html) {
            let item = preview.items.first { String($0.id) == selectedItem } ?? preview.items[0]
            VStack(alignment: .leading, spacing: 12) {
                rendered(preview.header)
                AssistantPreviewTabs(items: preview.items.map {
                    .init(id: String($0.id), title: $0.title, type: $0.type)
                }, selection: $selectedItem, onSelection: onPreviewSelection)
                .padding(.horizontal, 14)
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(item.id + 1) / \(preview.items.count)")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: 8) {
                        AssistantPreviewTypeBadge(type: item.type)
                        Text(item.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Label(preview.header.fragment.contains("<h2>已记账</h2>") ? "此笔已记账" : "此项已执行", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green)
                    rendered(item.body)
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
            .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
        } else {
            rendered(html)
        }
    }

    private func rendered(_ html: AssistantHTML) -> some View {
        let page = document(html)
        return AssistantHTMLLayout(document: page, onWebLink: onWebLink, onChoice: onChoice.map { action in
            { index in
                if let choice = AssistantReplyChoices(html).choices.first(where: { $0.id == index }) { action(choice) }
            }
        }).id(page)
    }

    private func document(_ html: AssistantHTML) -> String {
        let dark = colorScheme == .dark
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        func css(_ color: Color) -> String {
            let color = UIColor(color).resolvedColor(with: traits)
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            return String(format: "#%02x%02x%02x", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
        }
        let fragment = onChoice == nil ? html.fragment : AssistantReplyChoices(html).fragment
        // Decorations come from a locally confirmed receipt, never from model HTML or its attributes.
        func symbol(_ name: String, color: Color) -> String {
            let configuration = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
            guard let image = UIImage(systemName: name, withConfiguration: configuration)?
                .withTintColor(UIColor(color).resolvedColor(with: traits), renderingMode: .alwaysOriginal),
                  let data = image.pngData() else { return "" }
            return "content: ''; display: inline-block; width: 1em; height: 1em; margin-inline-end: .4em; vertical-align: -.12em; background: url('data:image/png;base64,\(data.base64EncodedString())') center / contain no-repeat;"
        }
        var confirmationStyle = ""
        if let confirmation {
            confirmationStyle = """
            main > section > h2:first-child { color: \(css(.green)); }
            main > section > h2:first-child::before { \(symbol("checkmark.circle", color: .green)) }
            main > section > p:nth-child(3) > small::before { \(symbol("clock", color: HakoStyle.muted)) }
            """
            for (index, name) in confirmation.itemSymbols.sorted(by: { $0.key < $1.key }) where index >= 0 {
                confirmationStyle += "main > section > h3:nth-of-type(\(index + 1))::before { \(symbol(name, color: .green)) }\n"
            }
        }
        return """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <style>
        :root {
            color-scheme: \(dark ? "dark" : "light"); font-size: \(fontSize)px; -webkit-text-size-adjust: 100%;
            --ink: \(css(HakoStyle.text)); --muted: \(css(HakoStyle.muted));
            --card: \(css(HakoStyle.card)); --surface: \(css(HakoStyle.background)); --line: \(css(HakoStyle.line));
            --code-background: \(css(HakoStyle.adaptive(0xf6f6f8, 0x2b2b2f)));
            --title-size: calc(17rem / 14); --label-size: calc(12rem / 14);
            --code-size: calc(13rem / 14); --title-code-size: calc(16rem / 14);
            --item-gap: calc(16rem / 14); --title-gap: calc(8rem / 14); --field-gap: calc(4rem / 14);
        }
        * { box-sizing: border-box; }
        body { margin: 0; color: var(--ink); background: transparent; font: 1rem/1.5 -apple-system, sans-serif; overflow-wrap: anywhere; }
        main { display: flow-root; }
        main > :first-child, section > :first-child { margin-top: 0; }
        main > :last-child, section > :last-child { margin-bottom: 0; }
        p, ul, ol, dl, table, blockquote, pre, hr { margin: 0 0 var(--title-gap); }
        h2, h3, h4 { margin: var(--item-gap) 0 var(--title-gap); font-size: var(--title-size); line-height: 1.4; font-weight: 600; }
        section { margin: 0 0 var(--item-gap); padding: calc(16rem / 14) 1rem; border-radius: calc(16rem / 14); background: var(--card); }
        section > h2 + p > strong:only-child { font-size: calc(24rem / 14); font-weight: 650; font-variant-numeric: tabular-nums; }
        small, caption { color: var(--muted); font-size: var(--label-size); }
        ul, ol { padding-inline-start: 1.3em; }
        li + li { margin-top: var(--title-gap); }
        \(separatesListItems ? "li:has(> p, > h3) + li { margin-top: var(--item-gap); padding-top: var(--item-gap); border-top: 1px solid var(--line); }" : "")
        li > p:first-child > strong:only-child { font-size: var(--title-size); line-height: 1.4; font-weight: 600; }
        li > ul, li > ol { margin: .25rem 0; }
        dl { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.4fr); gap: var(--field-gap) var(--title-gap); font-size: 1rem; }
        dt { color: var(--muted); font-size: var(--label-size); }
        dd { margin: 0; text-align: end; font-variant-numeric: tabular-nums; }
        table { width: 100%; table-layout: fixed; border-collapse: collapse; font-size: 1rem; font-variant-numeric: tabular-nums; }
        caption { text-align: start; margin-bottom: .28rem; }
        th, td { padding: .38rem .28rem; text-align: start; border-bottom: 1px solid var(--line); vertical-align: top; }
        th { font-weight: 600; }
        hr { border: 0; border-top: 1px solid var(--line); }
        blockquote { padding-inline-start: .6rem; border-inline-start: 2px solid var(--line); color: var(--muted); }
        code, pre { font-family: ui-monospace, monospace; background: var(--code-background); border-radius: calc(4rem / 14); }
        code { font-size: var(--code-size); padding: calc(1rem / 14) calc(3rem / 14); }
        :is(h2, h3, h4) code, li > p:first-child > strong:only-child code { font-size: var(--title-code-size); }
        pre { padding: var(--title-gap); font-size: 1rem; white-space: pre-wrap; }
        pre code { padding: 0; font-size: inherit; background: transparent; }
        a[href^="hako-choice:"] { display: block; padding: .65rem .7rem; margin: .2rem 0; border: 1px solid var(--line); border-radius: .65rem; color: inherit; text-decoration: none; background: var(--code-background); }
        a[href^="hako-choice:"]:active { opacity: .6; }
        \(AssistantTableLayout.style)
        \(confirmationStyle)
        </style></head><body><main>\(fragment)</main></body></html>
        """
    }
}

private struct AssistantHTMLLayout: View {
    let document: String
    let onWebLink: ((URL) -> Void)?
    let onChoice: ((Int) -> Void)?
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 1
    @State private var failed = false

    var body: some View {
        if failed {
            Text("这条回复暂时无法显示。")
                .foregroundStyle(.secondary)
        } else {
            let layoutWidth = width
            ZStack(alignment: .topLeading) {
                Color.clear
                if layoutWidth > 0 {
                    AssistantHTMLWebView(document: document, onWebLink: onWebLink, onChoice: onChoice, onHeight: { value in
                        if width == layoutWidth { height = value }
                    }, onFailure: {
                        if width == layoutWidth { failed = true }
                    })
                    .id(layoutWidth)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { value in
                guard value > 0, abs(value - width) > 0.5 else { return }
                width = value
                height = 1
            }
        }
    }
}

private struct AssistantHTMLWebView: UIViewRepresentable {
    let document: String
    let onWebLink: ((URL) -> Void)?
    let onChoice: ((Int) -> Void)?
    let onHeight: (CGFloat) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChoice: onChoice, onHeight: onHeight, onFailure: onFailure) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        if let onWebLink {
            configuration.dataDetectorTypes = .link
            context.coordinator.onWebLink = onWebLink
        }
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.observeHeight(of: view)
        view.loadHTMLString(document, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var onWebLink: ((URL) -> Void)?
        private let onChoice: ((Int) -> Void)?
        private let onHeight: (CGFloat) -> Void
        private let onFailure: () -> Void
        private var observation: NSKeyValueObservation?
        private var ready = false
        private var active = true

        init(onChoice: ((Int) -> Void)?, onHeight: @escaping (CGFloat) -> Void, onFailure: @escaping () -> Void) {
            self.onChoice = onChoice
            self.onHeight = onHeight
            self.onFailure = onFailure
        }

        func observeHeight(of view: WKWebView) {
            observation = view.scrollView.observe(\.contentSize, options: [.new]) { [weak self, weak view] _, _ in
                Task { @MainActor in
                    if let view { self?.reportHeight(of: view) }
                }
            }
        }

        func stop() {
            active = false
            ready = false
            observation?.invalidate()
        }

        private func reportHeight(of view: WKWebView) {
            let height = view.scrollView.contentSize.height
            if ready, view.bounds.width > 0, height.isFinite, height > 0 { onHeight(ceil(height)) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if active, action.navigationType == .linkActivated, let url, let index = AssistantReplyChoices.selection(url) {
                decisionHandler(.cancel)
                onChoice?(index)
                return
            }
            if active, action.navigationType == .linkActivated, let url, let onWebLink {
                decisionHandler(.cancel)
                onWebLink(url)
                return
            }
            let isInlineDocument = action.navigationType == .other && action.targetFrame?.isMainFrame == true
                && (url == nil || url?.absoluteString == "about:blank")
            decisionHandler(isInlineDocument ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript(AssistantTableLayout.script, in: nil, in: .defaultClient) { [weak self, weak webView] result in
                guard let self, self.active, let webView else { return }
                switch result {
                case .success:
                    self.ready = true
                    self.reportHeight(of: webView)
                case .failure: self.onFailure()
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFailure() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFailure() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure() }
    }
}
