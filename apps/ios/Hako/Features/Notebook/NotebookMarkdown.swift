import Foundation

// Shared by the Markdown and HTML readers. Only a user scroll starts tracking.
struct NotebookReadingScroll {
    private var anchor: CGFloat?
    private(set) var showsButton = false

    static func offset(_ y: CGFloat, height: CGFloat, viewport: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
        // Ignore elastic overscroll, especially the rebound at the end of a note.
        max(0, min(y + top, height + top + bottom - viewport))
    }

    mutating func begin(at y: CGFloat) { anchor = y }
    mutating func end() { anchor = nil }

    mutating func update(_ y: CGFloat) {
        if y < 80 {
            showsButton = false
            if anchor != nil { anchor = y }
            return
        }
        guard let start = anchor else { return }
        if showsButton {
            if y - start >= 10 { showsButton = false }
            anchor = showsButton ? min(start, y) : y
        } else {
            if start - y >= 14 { showsButton = true }
            anchor = showsButton ? y : max(start, y)
        }
    }
}

enum NotebookWebLinks {
    static func permits(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    // Match against the displayed string, so wrapping and Markdown markers never
    // change offsets. Keep balanced parentheses in paths and trim prose punctuation.
    static func matches(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        let pattern = #/(?i)(?:https?://|www\.)[^\s<>"“”，。；！？、【】（）《》「」『』：`]+/#
        return text.matches(of: pattern).compactMap { match in
            var raw = text[match.range]
            var parentheses = raw.filter { $0 == ")" }.count - raw.filter { $0 == "(" }.count
            var brackets = raw.filter { $0 == "]" }.count - raw.filter { $0 == "[" }.count
            while let last = raw.last {
                if last == ")", parentheses > 0 { parentheses -= 1 }
                else if last == "]", brackets > 0 { brackets -= 1 }
                else if !".,;:!?…'’".contains(last) { break }
                raw = raw.dropLast()
            }
            let prefix = raw.prefix(4).lowercased() == "www." ? "https://" : ""
            guard let url = URL(string: prefix + raw), permits(url) else { return nil }
            return (raw.startIndex..<raw.endIndex, url)
        }
    }
}

enum NotebookFormat: String, CaseIterable {
    case heading = "二级标题", bold = "粗体", bullet = "列表", task = "待办", quote = "引用"

    var prefix: String {
        switch self {
        case .heading: "## "
        case .bold: "**"
        case .bullet: "- "
        case .task: "- [ ] "
        case .quote: "> "
        }
    }

    func apply(to text: inout String, selection: Range<String.Index>) -> Range<String.Index> {
        let left = text[..<selection.lowerBound]
        let start = String(left) + (self != .bold && !left.isEmpty && left.last != "\n" ? "\n" : "") + prefix
        let selected = String(text[selection])
        let replacement = start + selected + (self == .bold ? "**" : "")
        text = replacement + text[selection.upperBound...]
        let lower = text.index(text.startIndex, offsetBy: start.count, limitedBy: text.endIndex) ?? text.endIndex
        let upper = text.index(lower, offsetBy: selected.count, limitedBy: text.endIndex) ?? text.endIndex
        return lower..<upper
    }
}

struct NotebookMarkdown {
    enum Field: String, CaseIterable {
        case body = "正文", task = "待办"
    }

    struct Line {
        let text: String
        let field: Field
    }

    let lines: [Line]
    let tasks: [NotebookTaskItem]

    init(_ body: String) {
        var fence: String?
        var items = [NotebookTaskItem]()
        lines = body.components(separatedBy: "\n").enumerated().map { index, line in
            let trimmed = line.notebookTrimmed
            if let marker = fence {
                if trimmed.hasPrefix(marker), trimmed.dropFirst(marker.count).allSatisfy({ $0 == marker.first }) { fence = nil }
            } else if let marker = Self.fenceMarker(trimmed) {
                fence = marker
            } else if let item = NotebookTaskItem(index: index, line: line) {
                items.append(item)
                return Line(text: line, field: .task)
            }
            return Line(text: line, field: .body)
        }
        tasks = items
    }

    func values(_ field: Field) -> [String] { lines.filter { $0.field == field }.map(\.text) }

    var questions: [String] { Self.questions(for: tasks) }

    static func questions(for tasks: [NotebookTaskItem]) -> [String] {
        tasks.isEmpty ? [] : ["还有哪些待办？"]
    }

    private static func fenceMarker(_ text: String) -> String? {
        guard let first = text.first, first == "`" || first == "~" else { return nil }
        let marker = text.prefix(while: { $0 == first })
        return marker.count >= 3 ? String(marker) : nil
    }

    enum Block: Equatable {
        case heading(Int, String), paragraph(String), quote(String), rule
        case item(marker: String, level: Int, text: String)
        case code(String), table(Table)
        case image(NotebookImage)
    }

    struct Table: Equatable {
        enum Alignment { case leading, center, trailing }
        let headers: [String]
        let alignments: [Alignment]
        var rows: [[String]] = []

        static func cells(_ line: String) -> [String]? {
            guard line.contains("|") else { return nil }
            var text = line.notebookTrimmed[...]
            if text.first == "|" { text.removeFirst() }
            var cells = [String](), value = ""
            while let char = text.popFirst() {
                if char == "\\", text.first == "|" {
                    value.append("|")
                    text.removeFirst()
                } else if char == "|" {
                    cells.append(value.notebookTrimmed)
                    value = ""
                } else { value.append(char) }
            }
            if !value.isEmpty { cells.append(value.notebookTrimmed) }
            return cells.isEmpty ? nil : cells
        }

        init?(_ header: String, _ divider: String) {
            guard let cells = Self.cells(header), let markers = Self.cells(divider),
                  cells.count == markers.count else { return nil }
            var positions = [Alignment]()
            for marker in markers {
                let left = marker.hasPrefix(":"), right = marker.hasSuffix(":")
                let dashes = marker.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
                guard dashes.count >= 3, dashes.allSatisfy({ $0 == "-" }) else { return nil }
                positions.append(right ? (left ? .center : .trailing) : .leading)
            }
            headers = cells
            alignments = positions
        }
    }

    // Reading layout only. Keep source lines and task indices unchanged for editing.
    func blocks(title: String) -> [Block] {
        Self.blocks(values(.body), title: title.notebookTrimmed)
    }

    // Replies have no separate title or editable task section.
    static func replyBlocks(_ source: String) -> [Block] {
        blocks(source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init), title: nil)
    }

    private static func blocks(_ body: [String], title: String?) -> [Block] {
        var blocks = [Block]()
        var index = 0
        var first = true
        while index < body.count {
            let raw = body[index]
            let line = raw.notebookTrimmed
            index += 1
            if line.isEmpty { continue }
            defer { first = false }
            if let marker = Self.fenceMarker(line) {
                var code = [String]()
                while index < body.count {
                    let next = body[index]
                    index += 1
                    let closing = next.notebookTrimmed
                    if closing.hasPrefix(marker), closing.dropFirst(marker.count).allSatisfy({ $0 == marker.first }) { break }
                    code.append(next)
                }
                blocks.append(.code(code.joined(separator: "\n")))
            } else if title != nil, let image = NotebookImage.markdownLine(line) {
                blocks.append(.image(image))
            } else if index < body.count, var table = Table(line, body[index]) {
                index += 1
                while index < body.count, let cells = Table.cells(body[index]) {
                    let width = table.headers.count
                    table.rows.append(Array(cells.prefix(width)) + Array(repeating: "", count: max(0, width - cells.count)))
                    index += 1
                }
                blocks.append(.table(table))
            } else if let heading = line.wholeMatch(of: #/(#{1,6})\s+(.+)/#) {
                let text = String(heading.2)
                if !first || title == nil || AssistantHTML.streamingText(text) != title {
                    blocks.append(.heading(heading.1.count, text))
                }
            } else if line.wholeMatch(of: #/-{3,}|\*{3,}|_{3,}/#) != nil {
                blocks.append(.rule)
            } else if line.hasPrefix(">") {
                blocks.append(.quote(String(line.dropFirst()).notebookTrimmed))
            } else if title == nil, let task = NotebookTaskItem(index: index - 1, line: line) {
                let level = min(3, raw.prefix(while: \.isWhitespace).count / 2)
                blocks.append(.item(marker: task.done ? "☑" : "☐", level: level, text: task.title))
            } else if let item = line.wholeMatch(of: #/([-+*]|[0-9]{1,9}[.)])\s+(.+)/#) {
                let level = min(3, raw.prefix(while: \.isWhitespace).count / 2)
                let marker = item.1.count == 1 ? (level == 0 ? "•" : "◦") : String(item.1)
                blocks.append(.item(marker: marker, level: level, text: String(item.2)))
            } else {
                blocks.append(.paragraph(line))
            }
        }
        return blocks
    }
}

extension NotebookText {
    // Render only the start of the saved revision. Keep the original source intact for editing and sync.
    var excerpt: String {
        let start = String(body.prefix(800)).replacing(#/!\[[^\]\n]*\]\(images/ai-[^)]+\)/#, with: "[笔记配图]")
        let text = html == nil ? AssistantHTML.streamingText(start) : start
        var lines = text.split(whereSeparator: \.isNewline).map { String($0).notebookTrimmed }.filter { !$0.isEmpty }
        if lines.first == title.notebookTrimmed { lines.removeFirst() }
        return String(lines.prefix(4).joined(separator: "\n").prefix(240))
    }
}

extension NotebookChange {
    // Compare visible prose before taking a snippet. A raw diff can start halfway through a diagram.
    var reviewSummary: String {
        guard let after else { return "已移除笔记" }
        if source == .image { return "已插入配图" }
        let old = before?.reviewLines ?? []
        let new = after.reviewLines
        var counts = Dictionary(old.map { ($0, 1) }, uniquingKeysWith: +)
        var additions = [String]()
        for line in new {
            if counts[line, default: 0] > 0 { counts[line, default: 0] -= 1 }
            else { additions.append(line) }
            if additions.count == 2 { break }
        }
        if !additions.isEmpty { return String(additions.joined(separator: " · ").prefix(120)) }
        if let removed = old.first(where: { counts[$0, default: 0] > 0 }) {
            return "已移除「\(removed.prefix(60))」"
        }
        if let before, before.title != after.title { return "已修改标题" }
        let source = after.html.map(NotebookText.fragment) ?? after.body
        let action = before == nil ? "已添加" : "已更新"
        if source.contains(#/(?i)mermaid|echarts|<svg\b|flowchart\s|sequenceDiagram/#) { return action + "图表" }
        if source.contains(#/(?i)<(?:code|pre)\b|~{3}|[\x60]{3}/#) { return action + "代码示例" }
        if before == nil { return "已新建笔记" }
        return after.html == nil ? "已更新笔记内容" : "已更新富文本排版或交互"
    }
}

private extension NotebookText {
    var reviewLines: [String] {
        let source = html.map(Self.fragment) ?? body
        guard source.utf8.count <= 128_000 else { return [] }
        let markup = (html == nil ? AssistantMarkdown.render(source) : source)
            .replacing(#/(?is)<div\b[^>]*\bclass\s*=\s*["'][^"']*\bmermaid\b[^"']*["'][^>]*>.*?(?:</div\s*>|$)/#, with: "\n")
            .replacing(#/!\[[^\]\n]*\]\([^\n)]*\)/#, with: "")
        guard let rendered = AssistantHTML(markup)?.fragment else { return [] }
        let prose = rendered.replacing(#/(?s)<(pre|code)>.*?(?:</\1>|$)/#, with: " ")
        var result = [String]()
        for raw in AssistantHTML.streamingText(prose).split(whereSeparator: \.isNewline) {
            var line = String(raw).notebookTrimmed
            if line.hasPrefix("• ") { line = String(line.dropFirst(2)) }
            if line.hasPrefix("[ ] ") { line = "待办 · " + line.dropFirst(4) }
            if line.hasPrefix("[x] ") || line.hasPrefix("[X] ") { line = "已完成 · " + line.dropFirst(4) }
            if line.isEmpty || line == title || line == "•" { continue }
            if line.contains(#/(?i)^(?:flowchart|graph|subgraph|sequenceDiagram|classDiagram)\b|-->|==>|=>|[{}]|</?\w+>|^(?:let|var|const|func|function|import)\s/#) { continue }
            result.append(line)
        }
        return result
    }
}

struct NotebookDifference {
    let label: String
    let old: String
    let new: String

    // Show the actual change even when both versions start with the same long paragraph.
    var snippet: Self {
        let shared = old.commonPrefix(with: new, options: .literal).count
        let skip = shared > 24 ? shared - 12 : 0
        func compact(_ text: String) -> String {
            let part = String(text.dropFirst(skip).prefix(180))
            let plain = label == "正文" ? AssistantHTML.streamingText(part) : part
            return (skip > 0 ? "…" : "") + (plain.isEmpty ? part : plain)
        }
        return Self(label: label, old: compact(old), new: compact(new))
    }

    static func rows(_ before: NotebookText?, _ after: NotebookText?) -> [Self] {
        var result = [Self]()
        func add(_ label: String, _ old: String?, _ new: String?) {
            if (old ?? "") != (new ?? "") { result.append(Self(label: label, old: old ?? "", new: new ?? "")) }
        }
        add("标题", before?.title, after?.title)
        if before?.html != nil || after?.html != nil {
            add("富文本", before?.body, after?.body)
            if before?.body == after?.body && before?.html != after?.html { add("排版", nil, "已更新富文本排版或交互") }
            return result
        }
        let a = NotebookMarkdown(before?.body ?? ""), b = NotebookMarkdown(after?.body ?? "")
        let titleRows = result.count
        for field in NotebookMarkdown.Field.allCases {
            let original = a.values(field).filter { !$0.notebookTrimmed.isEmpty }
            let updated = b.values(field).filter { !$0.notebookTrimmed.isEmpty }
            if before == nil || after == nil {
                add(field.rawValue, original.joined(separator: "\n"), updated.joined(separator: "\n"))
                continue
            }
            var removed = [String](), inserted = [String]()
            for change in updated.difference(from: original) {
                switch change {
                case .remove(_, let value, _): removed.insert(value, at: 0)
                case .insert(_, let value, _): inserted.append(value)
                }
            }
            for index in 0..<max(removed.count, inserted.count) {
                add(field.rawValue, index < removed.count ? removed[index] : nil,
                    index < inserted.count ? inserted[index] : nil)
            }
        }
        if result.count == titleRows, let before, let after, before.body != after.body {
            let content = { (doc: NotebookMarkdown) in doc.lines.map(\.text).filter { !$0.notebookTrimmed.isEmpty } }
            if content(a) == content(b) {
                add("排版", nil, "已调整空行")
            } else {
                add("排列顺序", before.body, after.body)
            }
        }
        return result
    }
}

extension NotebookPage {
    func reverting(_ change: NotebookChange) throws -> NotebookText? {
        let conflict = HakoError(message: "该项已有新修改，请先撤销后续修改。")
        guard change.source == .assistant || change.source == .manual || change.source == .image,
              !changes.contains(where: { $0.reverses == change.id }),
              let after = change.after, var current = content else { throw conflict }
        if change.before == nil {
            guard let index = changes.firstIndex(where: { $0.id == change.id }) else { throw conflict }
            let undone = Set(changes.compactMap(\.reverses))
            guard changes.dropFirst(index + 1).allSatisfy({ $0.source == .undo || undone.contains($0.id) }) else {
                throw conflict
            }
        }
        if current == after { return change.before }
        guard let before = change.before else { throw conflict }
        // Rich text must be restored as a whole revision, never as a patch of its plain preview.
        guard current.html == nil, after.html == nil else { throw conflict }
        if before.title != after.title {
            guard current.title == after.title else { throw conflict }
            current.title = before.title
        }
        if before.body == after.body { return current }
        if current.body == after.body { current.body = before.body; return current }

        // Only reverse independent fields. Preserve later edits in their original order.
        let a = NotebookMarkdown(before.body), b = NotebookMarkdown(after.body), c = NotebookMarkdown(current.body)
        let fields = NotebookMarkdown.Field.allCases.filter { a.values($0) != b.values($0) }
        guard !fields.isEmpty, fields.allSatisfy({ c.values($0) == b.values($0) }) else { throw conflict }
        var lines = c.lines
        for field in fields {
            let old = a.lines.filter { $0.field == field }
            let indices = lines.indices.filter { lines[$0].field == field }
            let insertion = indices.last.map { $0 + 1 } ?? min(a.lines.firstIndex { $0.field == field } ?? lines.count, lines.count)
            if old.count > indices.count { lines.insert(contentsOf: old.dropFirst(indices.count), at: insertion) }
            for (offset, index) in indices.enumerated().reversed() {
                if offset < old.count { lines[index] = old[offset] }
                else { lines.remove(at: index) }
            }
        }
        current.body = lines.map(\.text).joined(separator: "\n")
        return current
    }
}
