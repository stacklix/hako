import Foundation

@main struct LocalNetworkTests {
    static func main() throws {
        try RouteTokenFixture.install(publicAddress: "https://workshop.example.com")
        for status in [401, 403] {
            let local = WorkshopNetworkConfiguration.handshakeFailureMessage(status: status, local: true)!
            precondition(local.contains("HTTP \(status)") && local.contains("内网无需") && local.contains("8005"))
            precondition(!local.contains("外网认证未通过") && !local.contains("Caddy"))
            let remote = WorkshopNetworkConfiguration.handshakeFailureMessage(status: status, local: false)!
            precondition(remote.contains("外网认证未通过") && remote.contains("Caddy"))
        }
        for status in [nil, 101, 404, 500] as [Int?] {
            precondition(WorkshopNetworkConfiguration.handshakeFailureMessage(status: status, local: true) == nil)
            precondition(WorkshopNetworkConfiguration.handshakeFailureMessage(status: status, local: false) == nil)
        }
        let timeout = WorkshopNetworkConfiguration.connectionFailureMessage(URLError(.timedOut))
        precondition(timeout.contains("未收到电脑") && timeout.contains("-1001"))
        precondition(WorkshopNetworkConfiguration.connectionFailureMessage(URLError(.cannotConnectToHost)).contains("此端口"))
        precondition(WorkshopNetworkConfiguration.connectionFailureMessage(URLError(.notConnectedToInternet)).contains("局域网权限"))
        precondition(WorkshopNetworkConfiguration.connectionFailureMessage(WorkshopNetworkConfiguration.ConnectionError.wrongComputer)
            == WorkshopNetworkConfiguration.ConnectionError.wrongComputer.localizedDescription)
        let endpoint = LocalNetworkEndpoint(ip: "192.168.0.10", port: 8005)!
        precondition(endpoint.url(path: "/agents")?.absoluteString == "ws://192.168.0.10:8005/agents")
        precondition(LocalNetworkEndpoint(ip: "fd12::1234", port: 8005)?.url()?.absoluteString == "ws://[fd12::1234]:8005/")
        for ip in ["8.8.8.8", "0.0.0.0", "127.0.0.1", "192.168.0.999", "192.168.0.1/path", "example.com", "2001:4860:4860::8888"] {
            precondition(LocalNetworkEndpoint(ip: ip, port: 8005) == nil, "Only literal local IP addresses can be configured")
        }
        for port in [0, -1, 65536] { precondition(LocalNetworkEndpoint(ip: endpoint.ip, port: port) == nil) }
        var configuration = LocalNetworkConfiguration(ssids: ["Home", "家里 Wi-Fi", "é"], endpoints: ["codeWorkshop": endpoint])
        precondition(configuration.endpoint(for: .codeWorkshop, ssid: "Home", usesWiFi: true) == endpoint)
        for ssid in [nil, "", "home", "Home ", "Public Wi-Fi", "e\u{301}"] as [String?] {
            precondition(configuration.endpoint(for: .codeWorkshop, ssid: ssid, usesWiFi: true) == nil)
        }
        precondition(configuration.endpoint(for: .codeWorkshop, ssid: "Home", usesWiFi: false) == nil)
        configuration.endpoints = [:]
        precondition(configuration.endpoint(for: .codeWorkshop, ssid: "Home", usesWiFi: true) == nil)
        let name = "hako-local-network-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(try JSONEncoder().encode(configuration), forKey: AppNetworkConfigurationStore.storageKey)
        precondition(WorkshopNetworkConfiguration.endpoints(addresses: ["192.168.0.10", "192.168.0.10", "8.8.8.8"], port: 8005) == [endpoint])
        precondition(WorkshopNetworkConfiguration.endpoints(addresses: ["192.168.0.10"], port: 0).isEmpty)
        func require(_ expression: @autoclosure () throws -> Bool) rethrows { let value = try expression(); precondition(value) }
        let localOnly = WorkshopConnectionProfile(localAddress: " http://192.168.0.10:8005/ ", computerID: "PC")
        let savedLocalOnly = try localOnly.normalized()
        precondition(savedLocalOnly.name == "192.168.0.10" && savedLocalOnly.localAddress == "http://192.168.0.10:8005")
        precondition(!savedLocalOnly.publicEnabled && savedLocalOnly.computerID == "PC")
        precondition(savedLocalOnly.id == localOnly.id && localOnly.name.isEmpty)
        var namedLocal = localOnly; namedLocal.name = " Windows "
        try require(try namedLocal.normalized().name == "Windows")
        let remoteOnly = WorkshopConnectionProfile(publicEnabled: true)
        try require(try remoteOnly.normalized().name == "workshop.example.com")
        do { _ = try WorkshopConnectionProfile(localAddress: "  ").normalized(); preconditionFailure("Empty connection accepted") } catch { }
        var profile = WorkshopConnectionProfile(name: "Windows", localAddress: "http://192.168.0.10:8005", publicEnabled: true)
        try require(try profile.selectedLocal(trusted: true))
        try require(try !profile.selectedLocal(trusted: false))
        profile.publicEnabled = false
        do { _ = try profile.selectedLocal(trusted: false); preconditionFailure("Untrusted network used the LAN address") } catch { }
        profile.publicEnabled = true
        try RouteTokenFixture.usePublicAddress("https://workshop.example.com/base/")
        try require(try profile.baseURL(local: false).absoluteString == "https://workshop.example.com/base")
        let route = WorkshopNetworkConfiguration.Route(profiles: [profile], trusted: true)
        for _ in 0..<100 {
            // Decoding the same saved configuration must preserve the live route,
            // regardless of the JSON encoder's object key order.
            let restored = try JSONDecoder().decode([WorkshopConnectionProfile].self, from: JSONEncoder().encode([profile]))
            precondition(route == WorkshopNetworkConfiguration.Route(profiles: restored, trusted: true))
        }
        precondition(route != WorkshopNetworkConfiguration.Route(profiles: [profile], trusted: false))
        var changedAddress = profile; changedAddress.localAddress = "http://192.168.0.11:8005"
        precondition(route != WorkshopNetworkConfiguration.Route(profiles: [changedAddress], trusted: true))
        precondition(route != WorkshopNetworkConfiguration.Route(profiles: [], trusted: true))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceID = String(repeating: "a", count: 64)
        let source = WorkshopLegacyMigration.Source(id: sourceID, title: "old")
        let catalog = root.appendingPathComponent(sourceID + "-lists.json")
        try Data(#"{"agents":[{"id":"PC","name":"Windows"}],"catalogs":{}}"#.utf8).write(to: catalog)
        precondition(WorkshopLegacyMigration.sources(root: root, computerID: "other").isEmpty)
        precondition(WorkshopLegacyMigration.sources(root: root, computerID: "PC").count == 1)
        let oldFolder = root.appendingPathComponent("messages-" + sourceID)
        let newFolder = root.appendingPathComponent("messages-global")
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
        let oldDraft = oldFolder.appendingPathComponent("one.draft.json")
        let currentDraft = newFolder.appendingPathComponent("one.draft.json")
        let oldBytes = Data(#"{"input":{"text":"old unsent question","imageIds":[]}}"#.utf8)
        let currentBytes = Data(#"{"input":{"text":"current unsent question","imageIds":[]}}"#.utf8)
        try oldBytes.write(to: oldDraft); try currentBytes.write(to: currentDraft)
        try require(try WorkshopLegacyMigration.importData(source, root: root) == 1)
        try require(try Data(contentsOf: currentDraft) == currentBytes && Data(contentsOf: oldDraft) == oldBytes)
        try Data(#"{"input":{"text":"","imageIds":[]}}"#.utf8).write(to: currentDraft)
        try require(try WorkshopLegacyMigration.importData(source, root: root) == 0)
        try require(try Data(contentsOf: currentDraft) == oldBytes)
        try require(try WorkshopLegacyMigration.importData(source, root: root) == 0)
        let hello = Data(#"{"computerId":"A"}"#.utf8)
        try WorkshopNetworkConfiguration.requireComputer(hello, agentID: "A")
        do {
            try WorkshopNetworkConfiguration.requireComputer(hello, agentID: "B")
            preconditionFailure("A direct connection must reject the wrong computer before sending requests")
        } catch WorkshopNetworkConfiguration.ConnectionError.wrongComputer { }
        defaults.removeObject(forKey: AppNetworkConfigurationStore.storageKey)
        defaults.set(try JSONEncoder().encode(["Home", "家里 Wi-Fi"]), forKey: "choreUpdateWiFiSSIDs")
        defaults.set("Retired", forKey: "choreUpdateWiFiSSID")
        let migrated = AppNetworkConfigurationStore.load(defaults: defaults)
        precondition(migrated.ssids == ["Home", "家里 Wi-Fi"] && migrated.endpoints.isEmpty)
        precondition(defaults.object(forKey: "choreUpdateWiFiSSIDs") == nil && defaults.object(forKey: "choreUpdateWiFiSSID") == nil)
        precondition(AppNetworkConfigurationStore.load(defaults: defaults) == migrated, "Migration must run once without losing the new configuration")
        defaults.removeObject(forKey: AppNetworkConfigurationStore.storageKey)
        defaults.set("Single Wi-Fi", forKey: "choreUpdateWiFiSSID")
        precondition(AppNetworkConfigurationStore.load(defaults: defaults).ssids == ["Single Wi-Fi"])
        print("PASS: Wi-Fi-only host endpoint resolution, exact SSID matching, local IP/port validation and update Wi-Fi migration")
    }
}
