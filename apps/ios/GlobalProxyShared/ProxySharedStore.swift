import Foundation

enum ProxySharedStore {
    static let group = "group.me.stackli.hako"
    static let providerID = "me.stackli.hako.PacketTunnel"
    private static func url(_ name: String) throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw ProxyFailure("无法访问代理共享容器，请检查主应用和隧道扩展的 App Group 签名。")
        }
        var directory = container.appendingPathComponent("GlobalProxy", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var resources = URLResourceValues(); resources.isExcludedFromBackup = true
            try directory.setResourceValues(resources)
        }
        return directory.appendingPathComponent(name)
    }
    static func loadConfiguration() throws -> ProxyConfiguration {
        let path = try url("configuration.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return ProxyConfiguration() }
        return try JSONDecoder().decode(ProxyConfiguration.self, from: Data(contentsOf: path))
    }
    static func saveConfiguration(_ value: ProxyConfiguration) throws { try write(value, name: "configuration.json") }
    static func loadTraffic() throws -> ProxyTrafficLedger {
        let path = try url("traffic.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return ProxyTrafficLedger() }
        return try JSONDecoder().decode(ProxyTrafficLedger.self, from: Data(contentsOf: path))
    }
    // Only the extension writes this file; the app takes atomic read snapshots.
    static func saveTraffic(_ value: ProxyTrafficLedger) throws { try write(value, name: "traffic.json") }
    private static func write<T: Encodable>(_ value: T, name: String) throws {
        var path = try url(name)
        try JSONEncoder().encode(value).write(to: path, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var resources = URLResourceValues(); resources.isExcludedFromBackup = true
        try path.setResourceValues(resources)
    }
}
