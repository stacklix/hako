import Foundation

@main struct HakoClipboardHistoryTests {
    static func main() async throws {
        var history = HakoClipboardHistory()
        let date = Date(timeIntervalSince1970: 100)
        let fullAppID = String(repeating: "a", count: 128)
        let appSource = "反向代理 Token · " + fullAppID
        var named = HakoClipboardHistory()
        try named.record("test-context-token", source: appSource, sensitive: true)
        let namedRestored = try HakoClipboardHistory.decoded(JSONEncoder().encode(named))
        precondition(namedRestored.entries[0].source == appSource, "The full allowed App ID must survive clipboard persistence")
        try history.record("line 1\n中文 🐱", source: "消息", sensitive: false, at: date)
        let id = history.entries[0].id
        try history.record("test-token", source: "Token", sensitive: true, localOnly: true, at: date)
        try history.record("line 1\n中文 🐱", source: "再次复制", sensitive: false, at: date.addingTimeInterval(1))
        precondition(history.entries.count == 2 && history.entries[0].id == id)
        precondition(history.entries[0].copiedAt == date.addingTimeInterval(1))
        try history.record("test-token", source: "消息", sensitive: false)
        precondition(history.entries[0].sensitive, "Re-copying must not expose an existing sensitive entry")
        precondition(history.entries[0].localOnly, "Re-copying must preserve the local-only restriction")
        let secretID = history.entries[0].id
        history.remove(secretID)
        precondition(history.entries.count == 1 && history.entries[0].id == id)
        history.remove(secretID)
        try history.record("", source: "空", sensitive: false)
        precondition(history.entries.count == 1)
        let before = history
        do {
            try history.record(String(repeating: "x", count: HakoClipboardHistory.maximumTextBytes + 1), source: "large", sensitive: false)
            preconditionFailure("Oversized input must not be retained")
        } catch HakoClipboardHistory.ClipboardError.tooLarge { }
        precondition(history == before)
        for index in 0..<110 { try history.record("item-\(index)", source: "测试", sensitive: false) }
        precondition(history.entries.count == 100 && history.entries.first?.text == "item-109" && history.entries.last?.text == "item-10")
        for index in 0..<3 {
            try history.record(String(repeating: "\u{0001}", count: 200_000) + "\(index)", source: "字节限制", sensitive: false)
        }
        precondition(history.entries.count == 1, "Oldest entries must yield to the byte budget")
        let encoded = try JSONEncoder().encode(history)
        precondition(encoded.count < HakoClipboardHistory.maximumBytes)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json")
        let disk = HakoClipboardDisk(file: file)
        let empty = try await disk.load()
        precondition(empty.entries.isEmpty, "A new installation has no clipboard history")
        try await disk.save(history)
        let restarted = HakoClipboardDisk(file: file)
        let restored = try await restarted.load()
        precondition(restored == history, "Restart must preserve full Unicode text, identity and sensitivity")
        history.remove(history.entries[0].id)
        try await restarted.save(history)
        let deleted = try await HakoClipboardDisk(file: file).load()
        precondition(deleted.entries.isEmpty, "Deleted history must not reappear after restart")
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: file)
        do { _ = try await disk.load(); preconditionFailure("Corrupt history must not be treated as an empty new file") } catch { }
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == corrupt, "Failed reads must leave the original data untouched")
        print("PASS: clipboard order, deduplication, sensitive re-copy, immediate deletion, Unicode, count/byte limits, persistence, missing files and corruption preservation")
    }
}
