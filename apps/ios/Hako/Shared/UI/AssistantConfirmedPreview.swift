import Foundation

struct AssistantPreviewType: Equatable {
    enum Tone { case buy, sell, neutral }
    let title: String
    var tone: Tone {
        switch title {
        case "买入": .buy
        case "卖出": .sell
        default: .neutral
        }
    }
    var symbol: String? {
        switch tone {
        case .buy: "arrow.down.left"
        case .sell: "arrow.up.right"
        case .neutral: nil
        }
    }

    init(_ title: String) { self.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Reads the app-generated confirmation document. Only locally confirmed replies use this presentation.
/// The saved document remains complete; selecting a tab never edits or executes its contents.
struct AssistantConfirmedPreview {
    struct Item: Identifiable {
        let id: Int
        let title: String
        let body: AssistantHTML
        let type: AssistantPreviewType
    }

    let header: AssistantHTML
    let items: [Item]

    init?(_ html: AssistantHTML) {
        let source = html.fragment
        guard source.hasPrefix("<section>"), source.hasSuffix("</section>") else { return nil }
        let headings = try! NSRegularExpression(pattern: "(?s)<h3>(.*?)</h3>")
        let matches = headings.matches(in: source, range: NSRange(source.startIndex..<source.endIndex, in: source))
        guard let first = matches.first, let firstRange = Range(first.range, in: source),
              let header = AssistantHTML(String(source[..<firstRange.lowerBound]) + "</section>") else { return nil }
        var items: [Item] = []
        for (index, match) in matches.enumerated() {
            guard let heading = Range(match.range, in: source), let title = Range(match.range(at: 1), in: source) else { return nil }
            let end = index + 1 < matches.count
                ? Range(matches[index + 1].range, in: source)!.lowerBound
                : source.index(source.endIndex, offsetBy: -"</section>".count)
            let fields = String(source[heading.upperBound..<end])
            guard let body = AssistantHTML(fields) else { return nil }
            let event = try! NSRegularExpression(pattern: "(?s)<p><small>流水类型</small><br>(.*?)</p>")
            let primaryFields = fields.components(separatedBy: "<p><strong>同时")[0]
            let value = event.firstMatch(in: primaryFields, range: NSRange(primaryFields.startIndex..<primaryFields.endIndex, in: primaryFields))
                .flatMap { Range($0.range(at: 1), in: primaryFields) }.map { AssistantHTML.streamingText(String(primaryFields[$0])) }
            // An edited field includes both values. The current value follows the app-owned 改为 label.
            let current = value?.components(separatedBy: "改为：").last?.trimmingCharacters(in: .whitespacesAndNewlines)
            let headingTitle = AssistantHTML.streamingText(String(source[title]))
            let operationTitle = headingTitle.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
            items.append(.init(id: index, title: headingTitle, body: body,
                               type: AssistantPreviewType(current ?? operationTitle)))
        }
        self.header = header
        self.items = items
    }
}
