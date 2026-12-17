import Foundation

enum WorkshopSidechatConclusion {
    // Only an explicit handoff section identifies the text intended for the parent.
    // Ordinary explanations, quotes and code must never become instructions by guesswork.
    static func draft(from reply: String) -> String {
        let lines = reply.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var fence: (Character, Int)?
        var markers: [(index: Int, requiresQuote: Bool)] = []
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
            guard fence == nil, !line.hasPrefix("    "), !line.hasPrefix("\t"), !trimmed.hasPrefix(">") else { continue }
            var heading = trimmed
            if heading.hasPrefix("#") {
                heading = String(heading.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            }
            heading = heading.trimmingCharacters(in: CharacterSet(charactersIn: "*:： "))
            if ["可发回主会话", "可发送到主会话", "发回主会话", "发送到主会话", "给主会话的指令"].contains(heading) {
                markers.append((index, false))
            } else if heading.contains("主会话"), heading.range(
                of: #"(?:^|[，。！？；,!?;]\s*)可(?:以)?(?:将|把)?(?:以下|下面的?)(?:需求|指令|内容|建议|方案|这段话)?(?:发回|发送到|发给)主会话(?:执行)?[。.]?$"#,
                options: .regularExpression
            ) != nil {
                // A sentence can introduce a handoff, but only its explicit quote is the draft.
                markers.append((index, true))
            }
        }
        guard markers.count == 1, let marker = markers.first else { return reply }
        let body = lines.dropFirst(marker.index + 1).drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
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
        } else {
            guard !marker.requiresQuote else { return reply }
            result = body.joined(separator: "\n")
        }
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? reply : text
    }
}
