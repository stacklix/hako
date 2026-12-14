import SwiftUI
import UIKit

struct WorkshopInlineProse: View {
    let source: String
    var projectPath = ""
    var style: UIFont.TextStyle = .subheadline
    var bold = false
    var muted = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var parsed: (source: String, value: AttributedString)?

    var body: some View {
        WorkshopSelectableText(value: parsed?.source == source ? parsed!.value : AttributedString(source),
                               projectPath: projectPath, style: style, bold: bold, muted: muted,
                               dynamicTypeSize: dynamicTypeSize, open: { openURL($0) })
            .task(id: source) {
                let source = source
                let value = await Task.detached(priority: .userInitiated) {
                    (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
                }.value
                guard !Task.isCancelled else { return }
                parsed = (source, value)
            }
    }
}

enum WorkshopSelectableTextBuilder {
    struct Span { let range: NSRange; let text: String }
    struct Result { let text: NSAttributedString; let copies: [Span] }

    static func build(_ value: AttributedString, font: UIFont, color: UIColor, projectPath: String) -> Result {
        let text = NSMutableAttributedString(string: "")
        var copies: [Span] = []
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 5
        for run in value.runs {
            let content = String(value[run.range].characters)
            let range = NSRange(location: text.length, length: content.utf16.count)
            let intent = run.inlinePresentationIntent ?? []
            var traits = font.fontDescriptor.symbolicTraits
            if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
            if intent.contains(.emphasized) { traits.insert(.traitItalic) }
            let descriptor = font.fontDescriptor.withSymbolicTraits(traits) ?? font.fontDescriptor
            var attributes: [NSAttributedString.Key: Any] = [.font: UIFont(descriptor: descriptor, size: font.pointSize),
                .foregroundColor: color, .paragraphStyle: paragraph]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if intent.contains(.code) {
                attributes[.font] = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: traits.contains(.traitBold) ? .bold : .regular)
                attributes[.backgroundColor] = UIColor(HakoStyle.line)
                if run.link == nil {
                    copies.append(Span(range: range, text: content))
                    attributes[.textItemTag] = "workshop-code:\(range.location)"
                }
            }
            if let url = run.link, WorkshopBrowserLink.allows(url) || WorkshopProjectLink(url: url, projectPath: projectPath) != nil {
                attributes[.link] = url
            }
            // Copyable text contains only source characters, never display arrows or internal copy URLs.
            text.append(NSAttributedString(string: content, attributes: attributes))
        }
        return Result(text: text, copies: copies)
    }
}

struct WorkshopSelectableText: UIViewRepresentable {
    let value: AttributedString
    let projectPath: String
    let style: UIFont.TextStyle
    let bold: Bool
    let muted: Bool
    let dynamicTypeSize: DynamicTypeSize
    let open: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(open: open) }
    func makeUIView(context: Context) -> WorkshopSelectionTextView {
        let view = WorkshopSelectionTextView(usingTextLayoutManager: true)
        view.isEditable = false; view.isSelectable = true; view.isScrollEnabled = false
        view.backgroundColor = .clear; view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        view.contentInsetAdjustmentBehavior = .never
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: WorkshopSelectionTextView, context: Context) {
        var font = UIFont.preferredFont(forTextStyle: style, compatibleWith: view.traitCollection)
        if bold, let descriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) { font = UIFont(descriptor: descriptor, size: font.pointSize) }
        let rendered = WorkshopSelectableTextBuilder.build(value, font: font, color: UIColor(muted ? HakoStyle.muted : HakoStyle.text), projectPath: projectPath)
        context.coordinator.open = open
        view.linkTextAttributes = [.foregroundColor: UIColor(HakoStyle.link), .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.tintColor = UIColor(HakoStyle.link)
        context.coordinator.apply(rendered, to: view)
        view.accessibilityHint = context.coordinator.copies.isEmpty ? "长按可选择文本" : "轻点行内代码复制该段，长按可选择文本"
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WorkshopSelectionTextView, context: Context) -> CGSize? {
        guard let width = proposal.width else {
            let bounds = uiView.attributedText.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            return CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        }
        guard width.isFinite, width > 0 else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
    static func dismantleUIView(_ view: WorkshopSelectionTextView, coordinator: Coordinator) { view.delegate = nil }

    final class Coordinator: NSObject, UITextViewDelegate {
        var copies: [WorkshopSelectableTextBuilder.Span] = []
        private var pending: WorkshopSelectableTextBuilder.Result?
        var open: (URL) -> Void
        init(open: @escaping (URL) -> Void) { self.open = open }
        func apply(_ rendered: WorkshopSelectableTextBuilder.Result, to view: UITextView) {
            let previous = view.attributedText ?? NSAttributedString(string: "")
            let changed = previous.string != rendered.text.string
            // Streaming must not change the text under an active selection or its copy ranges.
            if changed && view.selectedRange.length > 0 { pending = rendered; return }
            pending = nil; copies = rendered.copies
            if !previous.isEqual(to: rendered.text) {
                let selected = view.selectedRange
                view.attributedText = rendered.text
                view.selectedRange = changed ? NSRange(location: 0, length: 0) : selected
                view.invalidateIntrinsicContentSize()
            }
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.selectedRange.length == 0, let pending { self.pending = nil; apply(pending, to: textView) }
        }
        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            switch textItem.content {
            case .link(let url):
                return UIAction(title: "打开链接") { [weak self] _ in self?.open(url) }
            case .tag(let tag):
                guard let span = copies.first(where: { tag == "workshop-code:\($0.range.location)" && $0.range == textItem.range }) else { return nil }
                return UIAction(title: "复制代码") { [weak textView] _ in
                    guard let textView, textView.selectedRange.length == 0,
                          WorkshopSelectionCopy.text(textView.attributedText.string, range: span.range) == span.text else { return }
                    HakoClipboard.copy(span.text)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    UIAccessibility.post(notification: .announcement, argument: "已复制")
                }
            default: return defaultAction
            }
        }
    }
}

final class WorkshopSelectionTextView: UITextView {
    override func copy(_ sender: Any?) {
        guard let selected = WorkshopSelectionCopy.text(attributedText.string, range: selectedRange) else { return }
        HakoClipboard.copy(selected)
    }
}
