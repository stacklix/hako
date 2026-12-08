import Foundation

extension MihomoGroupDraft {
    mutating func updateListenerChanges() throws {
        let baseline = MihomoGroupDocument(data: try JSONDecoder().decode(MihomoJSON.self, from: Data(source.utf8)))
        func indexed(_ values: [MihomoJSON]) -> [String: MihomoJSON] {
            values.reduce(into: [:]) { $0[$1["name"].text] = $1 }
        }
        let before = indexed(baseline.listeners), after = indexed(document.listeners)
        changes = Set(before.keys).union(after.keys).sorted().compactMap { name in
            guard before[name] != after[name] else { return nil }
            guard let value = after[name] else { return "删除监听器 " + name }
            let type = MihomoListenerType(rawValue: value["type"].text)?.title ?? value["type"].text
            return (before[name] == nil ? "添加监听器 " : "修改监听器 ") + name + " · " + type
        }
        if changes.isEmpty, baseline.listeners != document.listeners { changes = ["调整监听器顺序"] }
    }
}

struct MihomoListenerFileSnapshot: Sendable {
    var baseRevision: String
    var profileID: String
    var profileName: String
    var file: MihomoJSON?
    var content: String
    var revision: String
    var document: MihomoGroupDocument
    var draft: MihomoGroupDraft {
        get throws {
            .init(profileID: profileID, profileName: profileName, revision: revision,
                  source: try Self.json(document.data), document: document)
        }
    }
    static func json(_ value: MihomoJSON) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
    func exporting(_ source: MihomoGroupDraft) throws -> MihomoGroupDocument {
        guard source.profileID == profileID, source.revision == baseRevision else {
            throw MihomoFailure(message: "当前监听器草稿与远端基础配置版本不同，请先核对原草稿。")
        }
        let before = try MihomoGroupEngine.document(source.source)
        var original = before.data.object, intended = source.document.data.object
        original.removeValue(forKey: "listeners"); intended.removeValue(forKey: "listeners")
        guard original == intended else {
            throw MihomoFailure(message: "当前还有分组或规则草稿，请先处理这些变更，再将监听器写入独立文件。")
        }
        func indexed(_ values: [MihomoJSON]) throws -> [String: MihomoJSON] {
            let names = values.map { $0["name"].text }
            guard !names.contains(""), Set(names).count == names.count else { throw MihomoFailure(message: "监听器名称存在冲突，请先处理。") }
            return Dictionary(uniqueKeysWithValues: zip(names, values))
        }
        let old = try indexed(before.listeners), next = try indexed(source.document.listeners)
        let active = try indexed(document.listeners)
        let changed = Set(old.keys).union(next.keys).filter { old[$0] != next[$0] }
        for name in changed where active[name] != nil && active[name] != old[name] {
            throw MihomoFailure(message: "合并配置中的监听器「\(name)」与原草稿不同，请先核对。")
        }
        var listeners = document.listeners.filter { !changed.contains($0["name"].text) }
        listeners += source.document.listeners.filter { changed.contains($0["name"].text) }
        var root = document.data.object; root["listeners"] = .array(listeners)
        return .init(data: .object(root))
    }
}
