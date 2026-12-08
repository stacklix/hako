import Foundation

struct MihomoFileDiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case unchanged, removed, added }
    var id: Int
    var kind: Kind
    var text: String
    var prefix: String { kind == .removed ? "− " : kind == .added ? "+ " : "  " }
}

/// One text document rather than one SwiftUI view for every configuration line.
struct MihomoComparisonText: Sendable {
    struct Highlight: Sendable {
        let range: NSRange
        let kind: MihomoFileDiffLine.Kind
    }
    let id = UUID()
    let text: String
    let highlights: [Highlight]
    let maximumLineLength: Int
    init(text: String, highlights: [Highlight] = []) {
        self.text = text; self.highlights = highlights
        maximumLineLength = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.utf16.count }.max() ?? 0
    }
    init(lines: [MihomoFileDiffLine]) {
        var parts: [String] = [], ranges: [Highlight] = [], offset = 0
        for line in lines {
            let text = line.prefix + line.text, length = text.utf16.count
            if line.kind != .unchanged { ranges.append(.init(range: NSRange(location: offset, length: length), kind: line.kind)) }
            parts.append(text); offset += length + 1
        }
        self.init(text: parts.joined(separator: "\n"), highlights: ranges)
    }
}
enum MihomoFileDifference {
    static func lines(before: String, after: String) -> [MihomoFileDiffLine] {
        let old = before.isEmpty ? [] : before.components(separatedBy: "\n")
        let new = after.isEmpty ? [] : after.components(separatedBy: "\n")
        var removed = Set<Int>(), added = Set<Int>()
        for change in new.difference(from: old) {
            switch change { case .remove(let index, _, _): removed.insert(index); case .insert(let index, _, _): added.insert(index) }
        }
        var result: [MihomoFileDiffLine] = [], i = 0, j = 0
        func append(_ kind: MihomoFileDiffLine.Kind, _ text: String) { result.append(.init(id: result.count, kind: kind, text: text)) }
        while i < old.count || j < new.count {
            if i < old.count && removed.contains(i) { append(.removed, old[i]); i += 1 }
            else if j < new.count && added.contains(j) { append(.added, new[j]); j += 1 }
            else if i < old.count && j < new.count { append(.unchanged, new[j]); i += 1; j += 1 }
            else if i < old.count { append(.removed, old[i]); i += 1 }
            else { append(.added, new[j]); j += 1 }
        }
        return result
    }
}
