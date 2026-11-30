import Foundation

enum WorkshopSidechatConclusion {
    // Only an explicit handoff section identifies the text intended for the parent.
    // Ordinary explanations, quotes and code must never become instructions by guesswork.
    static func draft(from reply: String) -> String {
        let lines = reply.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var fence: (Character, Int)?
        var markers: [Int] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix(while: { $0 == first }).count
                if count >= 3 {
                    if let active = fence {
                        if active.0 == first && count >= active.1 && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                            fence = nil
                        }
                    } else { fence = (first, count) }
                    continue
                }
            }
            guard fence == nil, !line.hasPrefix("    "), !line.hasPrefix("\t") else { continue }
            var heading = trimmed
            if heading.hasPrefix("#") {
                heading = String(heading.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            }
            heading = heading.trimmingCharacters(in: CharacterSet(charactersIn: "*:： "))
            if ["可发回主会话", "可发送到主会话", "发回主会话", "发送到主会话", "给主会话的指令"].contains(heading) {
                markers.append(index)
            }
        }
        guard markers.count == 1, let marker = markers.first else { return reply }
        let body = Array(lines.dropFirst(marker + 1).drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty }))
        guard let first = body.first else { return reply }
        let result: String
        if first.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
            var quoted: [String] = []
            for line in body {
                let value = line.trimmingCharacters(in: .whitespaces)
                if value.isEmpty { quoted.append(""); continue }
                guard value.hasPrefix(">") else { break }
                var content = String(value.dropFirst())
                if content.hasPrefix(" ") { content.removeFirst() }
                quoted.append(content)
            }
            result = quoted.joined(separator: "\n")
        } else { result = body.joined(separator: "\n") }
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? reply : text
    }
}
