import Foundation

enum WorkshopSelectionCopy {
    static func text(_ source: String, range: NSRange) -> String? {
        let units = source.utf16
        guard range.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= units.count, range.length <= units.count - range.location else { return nil }
        let selected = units.dropFirst(range.location).prefix(range.length)
        let text = String(decoding: selected, as: UTF16.self)
        // Foundation's NSRange conversion differs across platforms for split
        // surrogate pairs. Reject decoding repairs instead of copying broken text.
        guard text.utf16.elementsEqual(selected) else { return nil }
        return text
    }
}

enum WorkshopDiff {
    enum Kind { case context, addition, removal, hunk, metadata }
    struct Line {
        let text: String
        let kind: Kind
    }

    static func lines(_ source: String) -> [Line] {
        // Split at LF bytes: Swift treats CRLF as one grapheme, and the CR must
        // remain in the original text for selection/copying to stay lossless.
        let lines = source.utf8.split(separator: 0x0a, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        var inHunk = false
        return lines.enumerated().map { index, line in
            let kind: Kind
            if line.hasPrefix("@@") {
                inHunk = true; kind = .hunk
            } else if line.hasPrefix("diff --git ") || line.hasPrefix("index ") {
                inHunk = false; kind = .metadata
            } else if !inHunk && (line.hasPrefix("--- ") || line.hasPrefix("+++ ")) {
                kind = .metadata
            } else if line.hasPrefix("+") {
                kind = .addition
            } else if line.hasPrefix("-") {
                kind = .removal
            } else {
                if !line.hasPrefix(" ") && !line.hasPrefix("\\") { inHunk = false }
                kind = .context
            }
            return Line(text: line + (index < lines.count - 1 ? "\n" : ""), kind: kind)
        }
    }
}

enum WorkshopMessagePart: Equatable, Sendable {
    case text(String)
    case code(String, language: String?)
    case image(String, URL)
    case table(WorkshopMarkdownTable)
}

struct WorkshopMarkdownTable: Equatable, Sendable {
    enum Alignment: Sendable { case leading, center, trailing }
    let headers: [String]
    let alignments: [Alignment]
    let rows: [[String]]
}

enum WorkshopProse {
    indirect enum Block: Equatable, Sendable {
        case paragraph(String)
        case heading(Int, String)
        case list(ordered: Bool, start: Int, items: [Item])
        case quote([Block])
        case code(String, language: String?)
        case rule
    }
    struct Item: Equatable, Sendable {
        let checked: Bool?
        let blocks: [Block]
    }
    private struct Marker {
        let indent: Int
        let contentIndent: Int
        let number: Int?
        let delimiter: Character
        let text: String
        func matches(_ other: Self) -> Bool {
            indent == other.indent && (number == nil) == (other.number == nil) && delimiter == other.delimiter
        }
    }
    private struct Fence {
        let marker: Character
        let count: Int
        let language: String?
    }

    static func blocks(_ source: String) -> [Block] {
        parse(source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n"), depth: 0)
    }

    private static func parse(_ lines: [String], depth: Int) -> [Block] {
        guard depth < 16 else { return [.paragraph(lines.joined(separator: "\n"))] }
        var result: [Block] = [], paragraph: [String] = []
        var index = 0
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        while index < lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); index += 1; continue }
            if let fence = fence(line) {
                flush(); index += 1
                let indent = indentation(line)
                var code: [String] = []
                while index < lines.count {
                    let value = lines[index].dropFirst(indentation(lines[index]))
                    let count = value.prefix { $0 == fence.marker }.count
                    if indentation(lines[index]) <= 3, count >= fence.count,
                       value.dropFirst(count).allSatisfy({ $0 == " " || $0 == "\t" }) { index += 1; break }
                    code.append(String(lines[index].dropFirst(min(indent, indentation(lines[index]))))); index += 1
                }
                result.append(.code(code.joined(separator: "\n"), language: fence.language))
            } else if let heading = heading(line) {
                flush(); result.append(.heading(heading.0, heading.1)); index += 1
            } else if !paragraph.isEmpty, let level = setext(line) {
                result.append(.heading(level, paragraph.joined(separator: "\n"))); paragraph = []; index += 1
            } else if isRule(line) {
                flush(); result.append(.rule); index += 1
            } else if quote(line) != nil {
                flush()
                var content: [String] = []
                while index < lines.count {
                    if let value = quote(lines[index]) { content.append(value); index += 1 }
                    else if lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                        guard index + 1 < lines.count, quote(lines[index + 1]) != nil else { break }
                        content.append(""); index += 1
                    } else if !startsBlock(lines[index]) { content.append(lines[index]); index += 1 }
                    else { break }
                }
                result.append(.quote(parse(content, depth: depth + 1)))
            } else if let first = marker(line), paragraph.isEmpty || first.number == nil || first.number == 1 {
                flush()
                var items: [Item] = []
                while index < lines.count, let current = marker(lines[index]), first.matches(current), !isRule(lines[index]) {
                    var text = current.text
                    let checked: Bool?
                    if text == "[ ]" || text.hasPrefix("[ ] ") || text.hasPrefix("[ ]\t") {
                        checked = false; text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    } else if text == "[x]" || text == "[X]" || text.hasPrefix("[x] ") || text.hasPrefix("[X] ") || text.hasPrefix("[x]\t") || text.hasPrefix("[X]\t") {
                        checked = true; text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    } else { checked = nil }
                    var content = [text]
                    index += 1
                    while index < lines.count {
                        let next = lines[index]
                        if let sibling = marker(next), sibling.indent == first.indent { break }
                        if next.trimmingCharacters(in: .whitespaces).isEmpty {
                            guard index + 1 < lines.count, indentation(lines[index + 1]) >= current.contentIndent else { break }
                            content.append(""); index += 1
                        } else if indentation(next) >= current.contentIndent {
                            content.append(String(next.dropFirst(current.contentIndent))); index += 1
                        } else if content.last?.isEmpty == false && !startsBlock(next) {
                            content.append(next); index += 1
                        } else { break }
                    }
                    items.append(Item(checked: checked, blocks: parse(content, depth: depth + 1)))
                    var next = index
                    while next < lines.count && lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                    if next < lines.count, let sibling = marker(lines[next]), first.matches(sibling), !isRule(lines[next]) { index = next }
                }
                result.append(.list(ordered: first.number != nil, start: first.number ?? 1, items: items))
            } else { paragraph.append(line); index += 1 }
        }
        flush()
        return result
    }

    private static func indentation(_ line: String) -> Int { line.prefix { $0 == " " }.count }
    private static func heading(_ line: String) -> (Int, String)? {
        let indent = indentation(line)
        guard indent <= 3 else { return nil }
        let value = line.dropFirst(indent), count = value.prefix { $0 == "#" }.count
        guard (1...6).contains(count), value.dropFirst(count).first.map({ $0 == " " || $0 == "\t" }) ?? true else { return nil }
        var text = String(value.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if text.allSatisfy({ $0 == "#" }) { text = "" }
        else if let closing = text.range(of: #"[ \t]+#+[ \t]*$"#, options: .regularExpression) { text = String(text[..<closing.lowerBound]) }
        return (count, text)
    }
    private static func setext(_ line: String) -> Int? {
        guard indentation(line) <= 3 else { return nil }
        let value = line.trimmingCharacters(in: .whitespaces)
        guard let first = value.first, first == "=" || first == "-", value.allSatisfy({ $0 == first }) else { return nil }
        return first == "=" ? 1 : 2
    }
    private static func isRule(_ line: String) -> Bool {
        guard indentation(line) <= 3 else { return false }
        let value = line.filter { $0 != " " && $0 != "\t" }
        guard value.count >= 3, let first = value.first, "-*_".contains(first) else { return false }
        return value.allSatisfy { $0 == first }
    }
    private static func quote(_ line: String) -> String? {
        let indent = indentation(line)
        guard indent <= 3, line.dropFirst(indent).first == ">" else { return nil }
        var content = line.dropFirst(indent + 1)
        if content.first == " " || content.first == "\t" { content = content.dropFirst() }
        return String(content)
    }
    private static func marker(_ line: String) -> Marker? {
        let indent = indentation(line)
        guard indent <= 3 else { return nil }
        let value = line.dropFirst(indent)
        guard let first = value.first else { return nil }
        let length: Int, number: Int?, delimiter: Character
        if "-+*".contains(first) { length = 1; number = nil; delimiter = first }
        else {
            let digits = value.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let parsed = Int(digits), let end = value.dropFirst(digits.count).first, end == "." || end == ")" else { return nil }
            length = digits.count + 1; number = parsed; delimiter = end
        }
        let rest = value.dropFirst(length)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        let spaces = rest.prefix { $0 == " " || $0 == "\t" }.count
        // Four or more spaces after a marker start indented content; consume one.
        let padding = (1...4).contains(spaces) ? spaces : 1
        return Marker(indent: indent, contentIndent: indent + length + padding, number: number, delimiter: delimiter,
                      text: String(rest.dropFirst(min(padding, rest.count))))
    }
    private static func fence(_ line: String) -> Fence? {
        guard indentation(line) <= 3 else { return nil }
        let value = line.dropFirst(indentation(line))
        guard let first = value.first, first == "`" || first == "~" else { return nil }
        let count = value.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        let info = value.dropFirst(count).trimmingCharacters(in: .whitespaces)
        guard first != "`" || !info.contains("`") else { return nil }
        return Fence(marker: first, count: count, language: info.split(whereSeparator: \.isWhitespace).first.map(String.init))
    }
    private static func startsBlock(_ line: String) -> Bool {
        heading(line) != nil || isRule(line) || quote(line) != nil || fence(line) != nil || marker(line).map { $0.number == nil || $0.number == 1 } == true
    }
}

enum WorkshopMessage {
    private struct Fence {
        let marker: Character
        let count: Int
        let language: String?
    }

    static func parts(_ source: String) -> [WorkshopMessagePart] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [WorkshopMessagePart] = []
        var prose = ""
        var code = ""
        var fence: Fence?
        for (index, line) in lines.enumerated() {
            if let current = fence {
                if closes(line, fence: current) {
                    if code.hasSuffix("\n") { code.removeLast() }
                    result.append(.code(code, language: current.language))
                    code = ""
                    fence = nil
                } else {
                    code += line + (index < lines.count - 1 ? "\n" : "")
                }
            } else if let opening = opening(line) {
                result += blockParts(prose)
                prose = ""
                fence = opening
            } else {
                prose += line + (index < lines.count - 1 ? "\n" : "")
            }
        }
        if let fence { result.append(.code(code, language: fence.language)) }
        result += blockParts(prose)
        return result
    }

    private static func blockParts(_ source: String) -> [WorkshopMessagePart] {
        let lines = source.components(separatedBy: "\n")
        var result: [WorkshopMessagePart] = []
        var prose = ""
        var index = 0
        while index < lines.count {
            if index + 1 < lines.count, let headers = tableCells(lines[index]),
               let separators = tableCells(lines[index + 1]), headers.count == separators.count,
               let alignments = tableAlignments(separators) {
                result += inlineParts(prose); prose = ""
                index += 2
                var rows: [[String]] = []
                while index < lines.count, let cells = tableCells(lines[index]) {
                    rows.append(Array((cells + Array(repeating: "", count: headers.count)).prefix(headers.count)))
                    index += 1
                }
                result.append(.table(WorkshopMarkdownTable(headers: headers, alignments: alignments, rows: rows)))
            } else {
                prose += lines[index] + (index < lines.count - 1 ? "\n" : "")
                index += 1
            }
        }
        result += inlineParts(prose)
        return result
    }

    private static func tableCells(_ source: String) -> [String]? {
        let source = source.trimmingCharacters(in: .whitespaces)
        guard !source.isEmpty else { return nil }
        var cells: [String] = []
        var cell = ""
        var cursor = source.startIndex
        var sawPipe = false
        var endsWithPipe = false
        while cursor < source.endIndex {
            let character = source[cursor]
            let next = source.index(after: cursor)
            if character == "\\", next < source.endIndex {
                // Escaped pipes belong to the cell, including inside code spans.
                if source[next] == "|" { cell.append("|") }
                else { cell.append(character); cell.append(source[next]) }
                cursor = source.index(after: next); endsWithPipe = false
                continue
            }
            if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""
                sawPipe = true; endsWithPipe = true
            } else { cell.append(character); endsWithPipe = false }
            cursor = next
        }
        guard sawPipe else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if source.first == "|" { cells.removeFirst() }
        if endsWithPipe { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    private static func tableAlignments(_ cells: [String]) -> [WorkshopMarkdownTable.Alignment]? {
        var result: [WorkshopMarkdownTable.Alignment] = []
        for cell in cells {
            var value = cell[...]
            let left = value.first == ":", right = value.last == ":"
            if left { value = value.dropFirst() }
            if right { value = value.dropLast() }
            guard value.count >= 3, value.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(right ? (left ? .center : .trailing) : .leading)
        }
        return result
    }

    private static func opening(_ line: String) -> Fence? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let content = line.dropFirst(indent)
        guard let marker = content.first, marker == "`" || marker == "~" else { return nil }
        let count = content.prefix { $0 == marker }.count
        guard count >= 3 else { return nil }
        let info = content.dropFirst(count).trimmingCharacters(in: .whitespaces)
        guard marker != "`" || !info.contains("`") else { return nil }
        return Fence(marker: marker, count: count, language: info.split(whereSeparator: \.isWhitespace).first.map(String.init))
    }

    private static func closes(_ line: String, fence: Fence) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return false }
        let content = line.dropFirst(indent)
        let count = content.prefix { $0 == fence.marker }.count
        return count >= fence.count && content.dropFirst(count).allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func inlineParts(_ source: String) -> [WorkshopMessagePart] {
        var result: [WorkshopMessagePart] = []
        var prose = ""
        var cursor = source.startIndex
        while cursor < source.endIndex {
            // The native prototype card renders this host control reference.
            // Keep the original transcript intact for artifact discovery, and
            // hide incomplete references while their text is still streaming.
            if source[cursor] == "\u{E200}" {
                let marker = "\u{E200}visualize\u{E202}"
                let remaining = source[cursor...]
                if remaining.hasPrefix(marker) {
                    let payload = source.index(cursor, offsetBy: marker.count)
                    cursor = source[payload...].firstIndex(of: "\u{E201}").map { source.index(after: $0) } ?? source.endIndex
                    continue
                }
                if marker.hasPrefix(remaining) { break }
            }
            if let picture = linkedImage(at: cursor, in: source) ?? image(at: cursor, in: source) {
                if !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.text(prose)) }
                result.append(.image(picture.alt, picture.url))
                prose = ""; cursor = picture.end
                continue
            }
            guard source[cursor] == "`", !escaped(cursor, in: source) else {
                prose.append(source[cursor])
                cursor = source.index(after: cursor)
                continue
            }
            let end = delimiterEnd(cursor, in: source)
            let count = source.distance(from: cursor, to: end)
            var search = end
            var closing: Range<String.Index>?
            while let next = source[search...].firstIndex(of: "`") {
                let nextEnd = delimiterEnd(next, in: source)
                if source.distance(from: next, to: nextEnd) == count { closing = next..<nextEnd; break }
                search = nextEnd
            }
            guard let closing else {
                prose += source[cursor..<end]
                cursor = end
                continue
            }
            // Leave code spans inside the Markdown paragraph. Only fenced code
            // becomes a separate snippet with a copy button.
            prose += source[cursor..<closing.upperBound]
            cursor = closing.upperBound
        }
        if !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.text(prose)) }
        return result
    }

    private static func linkedImage(at start: String.Index, in source: String) -> (alt: String, url: URL, end: String.Index)? {
        // Consume the complete wrapper before splitting out its image, otherwise
        // [![alt](image)](link) leaves "[" and "](link)" in separate text parts.
        guard source[start...].hasPrefix("[!["), !escaped(start, in: source),
              let picture = image(at: source.index(after: start), in: source),
              picture.end < source.endIndex, source[picture.end] == "]",
              let destination = webDestination(at: source.index(after: picture.end), in: source) else { return nil }
        return (picture.alt, picture.url, destination.end)
    }

    private static func image(at start: String.Index, in source: String) -> (alt: String, url: URL, end: String.Index)? {
        guard source[start...].hasPrefix("!["), !escaped(start, in: source) else { return nil }
        let labelStart = source.index(start, offsetBy: 2)
        guard let labelEnd = source[labelStart...].firstIndex(of: "]") else { return nil }
        guard let destination = webDestination(at: source.index(after: labelEnd), in: source, allowsLocalImage: true) else { return nil }
        return (String(source[labelStart..<labelEnd]), destination.url, destination.end)
    }

    private static func webDestination(at opening: String.Index, in source: String, allowsLocalImage: Bool = false) -> (url: URL, end: String.Index)? {
        guard opening < source.endIndex, source[opening] == "(" else { return nil }
        var cursor = source.index(after: opening)
        let urlStart = cursor
        var depth = 1
        while cursor < source.endIndex {
            if source[cursor] == "(" { depth += 1 }
            if source[cursor] == ")" { depth -= 1; if depth == 0 { break } }
            cursor = source.index(after: cursor)
        }
        guard depth == 0 else { return nil }
        let address = String(source[urlStart..<cursor])
        guard !address.contains(where: \.isWhitespace), let url = URL(string: address),
              url.user == nil, url.password == nil else { return nil }
        let web = ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false
        let drive = address.range(of: #"^/?[A-Za-z]:[/\\]"#, options: .regularExpression) != nil
        let local = allowsLocalImage && (url.scheme == nil || url.isFileURL || drive)
        // Project containment is checked by the view and independently by the Agent before any read.
        guard web || local else { return nil }
        return (url, source.index(after: cursor))
    }

    private static func delimiterEnd(_ start: String.Index, in source: String) -> String.Index {
        var end = start
        while end < source.endIndex, source[end] == "`" { end = source.index(after: end) }
        return end
    }

    private static func escaped(_ index: String.Index, in source: String) -> Bool {
        var cursor = index
        var count = 0
        while cursor > source.startIndex {
            cursor = source.index(before: cursor)
            guard source[cursor] == "\\" else { break }
            count += 1
        }
        return count % 2 == 1
    }
}
