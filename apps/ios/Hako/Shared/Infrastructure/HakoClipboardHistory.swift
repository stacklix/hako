import Foundation

struct HakoClipboardEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var text: String
    var source: String
    var sensitive: Bool
    var localOnly: Bool
    var copiedAt: Date
}

struct HakoClipboardHistory: Codable, Equatable, Sendable {
    static let maximumCount = 100
    static let maximumTextBytes = 256 * 1024
    static let maximumSourceCharacters = 256
    static let maximumBytes = 2 * 1024 * 1024
    // JSON may escape each source byte as six bytes. A payload budget keeps
    // encoding bounded without repeatedly encoding a large clipboard on UI.
    static let maximumPayloadBytes = 300 * 1024
    private(set) var entries: [HakoClipboardEntry] = []

    mutating func record(_ text: String, source: String, sensitive: Bool, localOnly: Bool = false, at date: Date = .now) throws {
        guard !text.isEmpty else { return }
        guard text.utf8.count <= Self.maximumTextBytes else { throw ClipboardError.tooLarge }
        let previous = entries.first { $0.text == text }
        entries.removeAll { $0.text == text }
        entries.insert(.init(id: previous?.id ?? UUID(), text: text, source: String(source.prefix(Self.maximumSourceCharacters)),
                             sensitive: sensitive || previous?.sensitive == true,
                             localOnly: localOnly || previous?.localOnly == true, copiedAt: date), at: 0)
        entries = Array(entries.prefix(Self.maximumCount))
        var payloadBytes = entries.reduce(0) { $0 + $1.text.utf8.count + $1.source.utf8.count }
        while payloadBytes > Self.maximumPayloadBytes {
            let last = entries.removeLast()
            payloadBytes -= last.text.utf8.count + last.source.utf8.count
        }
    }

    mutating func remove(_ id: UUID) { entries.removeAll { $0.id == id } }

    static func decoded(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw ClipboardError.invalid }
        let history = try JSONDecoder().decode(Self.self, from: data)
        guard history.entries.count <= maximumCount,
              Set(history.entries.map(\.id)).count == history.entries.count,
              Set(history.entries.map(\.text)).count == history.entries.count,
              history.entries.allSatisfy({ !$0.text.isEmpty && $0.text.utf8.count <= maximumTextBytes && $0.source.count <= maximumSourceCharacters })
        else { throw ClipboardError.invalid }
        return history
    }

    enum ClipboardError: Error { case tooLarge, invalid }
}

actor HakoClipboardDisk {
    let file: URL
    init(file: URL) { self.file = file }

    func load() throws -> HakoClipboardHistory {
        do { return try HakoClipboardHistory.decoded(Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init() }
    }

    func save(_ history: HakoClipboardHistory) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues(); flags.isExcludedFromBackup = true
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
        try directory.setResourceValues(flags)
        try JSONEncoder().encode(history).write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(history).write(to: file, options: .atomic)
        #endif
        #if os(iOS)
        var saved = file
        try saved.setResourceValues(flags)
        #endif
    }
}
