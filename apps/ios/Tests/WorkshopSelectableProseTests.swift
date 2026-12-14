import SwiftUI
import UIKit

@main struct WorkshopSelectableProseTests {
    @MainActor static func main() throws {
        let source = "中文 👋 **加粗**、`hello 🌍` 和 [链接](https://example.com/path)"
        let parsed = try AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        let built = WorkshopSelectableTextBuilder.build(parsed, font: font, color: .label, projectPath: "/project")
        precondition(built.text.string == "中文 👋 加粗、hello 🌍 和 链接", "Decorative arrows and internal copy URLs must never enter copyable text")
        precondition(built.copies.count == 1 && built.copies[0].text == "hello 🌍")
        precondition((built.text.string as NSString).substring(with: built.copies[0].range) == built.copies[0].text)
        precondition(built.text.attribute(.link, at: built.copies[0].range.location, effectiveRange: nil) == nil,
            "Inline code must not be a synthetic URL that the system can copy instead of its characters")
        let coordinator = WorkshopSelectableText.Coordinator(open: { _ in })
        let view = WorkshopSelectionTextView(usingTextLayoutManager: true)
        coordinator.apply(built, to: view)
        view.selectedRange = (view.text as NSString).range(of: "hello 🌍")
        let next = WorkshopSelectableTextBuilder.build(AttributedString("下一条消息"), font: font, color: .label, projectPath: "/project")
        coordinator.apply(next, to: view)
        precondition(view.text == built.text.string, "A streaming update must not replace an active selection")
        view.selectedRange = NSRange(location: 0, length: 0)
        coordinator.textViewDidChangeSelection(view)
        precondition(view.text == "下一条消息" && coordinator.copies.isEmpty, "Clearing the selection resumes the latest text with matching copy ranges")
        _ = WorkshopInlineProse(source: source)
        _ = WorkshopInlineProse(source: source, style: .headline, bold: true, muted: true)
        print("PASS: native selectable prose, exact text, Unicode code ranges and streaming selection isolation")
    }
}
