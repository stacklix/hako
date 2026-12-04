import Foundation

@main struct HakoStorageInspectionTests {
    static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("hako-storage-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let support = temp.appendingPathComponent("support"), caches = temp.appendingPathComponent("caches")
        let documents = temp.appendingPathComponent("documents")
        for root in [support, caches, documents] { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
        func file(_ root: URL, _ path: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            return url
        }
        let active = try file(support, "CaddyDrafts/draft.json", "draft")
        let retired = try file(support, "Clipboard/history.json", "old-data")
        let unrelated = try file(support, "Clipboard-old/keep.json", "keep")
        let unknown = try file(caches, "old-cache/keep.dat", "unknown")
        let image = try file(caches, "CodeWorkshop/session-images/one.jpg", "image")
        let document = try file(documents, "notes.txt", "note")
        for url in [active, unknown] { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: url.path) }
        let outside = try file(temp, "outside/secret.dat", String(repeating: "x", count: 1_000))
        try fm.createSymbolicLink(at: caches.appendingPathComponent("external-link"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: caches.appendingPathComponent("loop"), withDestinationURL: caches)
        let roots: [HakoStorageRoot] = [.init(area: .support, url: support), .init(area: .caches, url: caches), .init(area: .documents, url: documents)]
        let report = try HakoStorageInspection.scan(roots: roots)
        precondition(report.totalBytes == 33, "Only files within inspected directories count; links must not be followed: \(report)")
        precondition(report.entries.first { $0.path == "CaddyDrafts" }?.usage == .active, "Old modification dates do not mean unused")
        precondition(report.entries.first { $0.path == "Clipboard" }?.usage == .retired)
        precondition(report.entries.first { $0.path == "Clipboard" }?.bytes == 8)
        precondition(report.entries.first { $0.path == "Clipboard-old" }?.usage == .unknown, "Path prefixes require a component boundary")
        precondition(report.entries.first { $0.path == "old-cache" }?.usage == .unknown, "Unknown old caches are not declared obsolete")
        precondition(report.entries.first { $0.path == "old-cache" }?.bytes == 7, "Links must not skip ordinary sibling directories")
        precondition(report.entries.first { $0.path == "CodeWorkshop/session-images" }?.files == 1)
        precondition(report.entries.filter(\.incomplete).count == 2)
        for (url, value) in [(active, "draft"), (retired, "old-data"), (unrelated, "keep"), (unknown, "unknown"), (image, "image"), (document, "note")] {
            precondition(try! Data(contentsOf: url) == Data(value.utf8), "Inspection must not modify or remove data")
        }
        let missing = temp.appendingPathComponent("not-created")
        let absent = try HakoStorageInspection.scan(roots: [.init(area: .support, url: missing)])
        precondition(absent.entries.isEmpty && !fm.fileExists(atPath: missing.path), "Inspection does not create missing cache directories")
        let invalid = try HakoStorageInspection.scan(roots: [.init(area: .support, url: active), .init(area: .caches, url: nil)])
        precondition(invalid.entries.isEmpty && invalid.issues.count == 2)
        print("PASS: read-only storage inventory, known/retired/unknown ownership, path boundaries, symlink isolation, missing roots and no date-based deletion guesses")
    }
}
