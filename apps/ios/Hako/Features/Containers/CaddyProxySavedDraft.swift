import Foundation

/// A local edit is tied to the exact source it was based on. Never rebase a
/// saved draft silently onto a file changed by another client.
struct CaddyProxySavedDraft: Codable, Equatable {
    let scope: String
    let baseline: String
    let configuration: CaddyProxyConfiguration
    let uncertain: Bool
    let savedAt: Date
    static let maximumBytes = 2 * 1024 * 1024

    func validated(scope expected: String) throws -> Self {
        guard scope == expected, !scope.isEmpty, baseline.utf8.count <= 131_072 else {
            throw CaddyProxyError("本地草稿所属连接或配置无效，原草稿未改动。")
        }
        _ = try CaddyProxyDocument(source: baseline)
        _ = try configuration.validated()
        _ = try CaddyProxyDocument.globalOptions(configuration)
        return self
    }
    func encoded() throws -> Data {
        _ = try validated(scope: scope)
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumBytes else { throw CaddyProxyError("本地草稿过大，尚未保存。") }
        return data
    }
    static func decoded(_ data: Data, scope: String) throws -> Self {
        guard data.count <= maximumBytes else { throw CaddyProxyError("本地草稿过大，原草稿未改动。") }
        return try JSONDecoder().decode(Self.self, from: data).validated(scope: scope)
    }
    func conflicts(with source: String) -> Bool { baseline != source }

    static func ruleHasChanges(_ rule: CaddyProxyRule, siteID: String,
                               baseline: CaddyProxyConfiguration, current: CaddyProxyConfiguration) -> Bool {
        guard let original = baseline.sites.first(where: { $0.id == siteID }),
              let site = current.sites.first(where: { $0.id == siteID }) else { return true }
        let common = Set(original.rules.filter { $0.kind == .path }.map(\.id))
            .intersection(site.rules.filter { $0.kind == .path }.map(\.id))
        let reordered = rule.kind == .path && original.rules.filter { common.contains($0.id) }.map(\.id) !=
            site.rules.filter { common.contains($0.id) }.map(\.id)
        return original.listen != site.listen || original.rules.first(where: { $0.id == rule.id }) != rule || reordered
    }
}

actor CaddyProxyDraftDisk {
    let directory: URL
    init(directory: URL) { self.directory = directory }
    private func file(_ key: String) throws -> URL {
        guard key.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CaddyProxyError("本地草稿标识无效。")
        }
        return directory.appendingPathComponent(key + ".json")
    }
    func read(_ key: String) throws -> Data? {
        do {
            let url = try file(key)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= CaddyProxySavedDraft.maximumBytes else { throw CaddyProxyError("本地草稿过大。") }
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    func write(_ data: Data?, key: String) throws {
        let url = try file(key)
        guard let data else {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
            return
        }
        guard data.count <= CaddyProxySavedDraft.maximumBytes else { throw CaddyProxyError("本地草稿过大。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var directory = directory
        var flags = URLResourceValues(); flags.isExcludedFromBackup = true
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
        try directory.setResourceValues(flags)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        var saved = url; try saved.setResourceValues(flags)
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
