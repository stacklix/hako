import Foundation

enum WorkshopLegacyMigration {
    struct Source: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }
    static func sources(root: URL, computerID: String) -> [Source] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            let suffix = "-lists.json"
            guard file.lastPathComponent.hasSuffix(suffix) else { return nil }
            let id = String(file.lastPathComponent.dropLast(suffix.count))
            guard id.count == 64, id.allSatisfy(\.isHexDigit),
                  let bytes = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let agents = object["agents"] as? [[String: Any]],
                  let agent = agents.first(where: { $0["id"] as? String == computerID }) else { return nil }
            return Source(id: id, title: (agent["name"] as? String ?? "执行电脑") + " · " + id.prefix(6))
        }.sorted { $0.id < $1.id }
    }
    // Never edits the source. A marker is committed only after all copies succeed.
    static func importData(_ source: Source, root: URL) throws -> Int {
        guard source.id.count == 64, source.id.allSatisfy(\.isHexDigit) else { throw CocoaError(.fileReadInvalidFileName) }
        let manager = FileManager.default
        let marker = root.appendingPathComponent("global-import-" + source.id + ".done")
        if manager.fileExists(atPath: marker.path) { return 0 }
        var conflicts = 0
        func copy(_ from: URL, _ to: URL) throws {
            let values = try from.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                try manager.createDirectory(at: to, withIntermediateDirectories: true)
                for file in try manager.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isDirectoryKey]) {
                    try copy(file, to.appendingPathComponent(file.lastPathComponent))
                }
                return
            }
            let old = try Data(contentsOf: from)
            if manager.fileExists(atPath: to.path) {
                let current = try Data(contentsOf: to)
                if old == current { return }
                if from.lastPathComponent.hasSuffix(".draft.json") {
                    let draft = (try? JSONSerialization.jsonObject(with: current)) as? [String: Any]
                    let input = draft?["input"] as? [String: Any]
                    if !(input?["text"] as? String ?? "").isEmpty || !(input?["imageIds"] as? [String] ?? []).isEmpty {
                        conflicts += 1; return
                    }
                } else if from.pathExtension == "json",
                          let existing = try? JSONSerialization.jsonObject(with: current),
                          let incoming = try? JSONSerialization.jsonObject(with: old) {
                    // The active transcript owns its ordering; an older account
                    // cache must not append historical entries after live replies.
                    if let object = existing as? [String: Any], object["key"] != nil, object["entries"] != nil { return }
                    try save(try JSONSerialization.data(withJSONObject: merge(existing, incoming), options: [.sortedKeys]), to: to)
                    return
                } else { return }
            }
            try save(old, to: to)
        }
        for file in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) where
            file.lastPathComponent.hasPrefix(source.id + ".") || file.lastPathComponent.hasPrefix(source.id + "-") || file.lastPathComponent == "messages-" + source.id {
            let target = file.lastPathComponent.replacingOccurrences(of: source.id, with: "global")
            try copy(file, root.appendingPathComponent(target))
        }
        if conflicts == 0 { try save(Data(), to: marker) }
        return conflicts
    }
    private static func merge(_ current: Any, _ incoming: Any) -> Any {
        if var current = current as? [String: Any], let incoming = incoming as? [String: Any] {
            for (key, value) in incoming { current[key] = current[key].map { merge($0, value) } ?? value }
            return current
        }
        if var current = current as? [Any], let incoming = incoming as? [Any] {
            func key(_ value: Any) -> String {
                if let object = value as? [String: Any], let id = object["id"] as? String { return id }
                return String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])) ?? Data(), as: UTF8.self)
            }
            var seen = Set(current.map(key))
            for value in incoming where seen.insert(key(value)).inserted { current.append(value) }
            return current
        }
        if let text = current as? String, text.isEmpty { return incoming }
        return current
    }
    private static func save(_ bytes: Data, to file: URL) throws {
        #if os(iOS)
        try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to: file, options: .atomic)
        #endif
    }
}
