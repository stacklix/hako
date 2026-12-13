import Foundation

struct MihomoFileDiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case unchanged, removed, added }
    var id: Int
    var kind: Kind
    var text: String
    var prefix: String { kind == .removed ? "− " : kind == .added ? "+ " : "  " }
}

struct MihomoComparisonText: Sendable {
    let id = UUID()
    private let contents: String

    init(text: String) {
        contents = Self.escape(text)
    }

    init(lines: [MihomoFileDiffLine]) {
        contents = lines.map { line in
            let text = line.prefix + Self.escape(line.text)
            switch line.kind {
            case .unchanged: return text
            case .removed: return "<span class=\"removed\">\(text)</span>"
            case .added: return "<span class=\"added\">\(text)</span>"
            }
        }.joined(separator: "\n")
    }

    func html(fontSize: Double) -> String {
        """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1, shrink-to-fit=no">
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
          <title>配置内容</title>
          <style>
            html { color-scheme: light dark; -webkit-text-size-adjust: none; }
            body { margin: 0; background: transparent; }
            pre { margin: 0; padding: 8px 4px; width: max-content; white-space: pre;
                  font: \(fontSize)px/1.3 ui-monospace, Menlo, monospace; }
            code { font: inherit; }
            .removed { color: light-dark(#af2020, #ff9e9e); background: rgba(230, 45, 45, .10); }
            .added { color: light-dark(#18663a, #87e7a9); background: rgba(41, 166, 78, .12); }
          </style>
        </head>
        <body><pre><code>\(contents)</code></pre></body>
        </html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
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
