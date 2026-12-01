import Foundation

enum MihomoTrafficChecks {
    static func run() throws {
        func connection(_ ip: String, _ host: String, _ target: String, _ down: Double, _ up: Double, _ chains: [String]) -> MihomoJSON {
            .object(["metadata": .fields(["sourceIP": ip, "host": host, "destinationIP": target, "process": "browser"]),
                "download": .number(down), "upload": .number(up), "chains": .array(chains.map(MihomoJSON.string)),
                "rule": .string("Match"), "rulePayload": .string("")])
        }
        let a = connection("192.168.0.10", "API.Example.COM", "1.2.3.4", 100, 20, ["DIRECT", "Default"])
        let b = connection("192.168.0.10", "api.example.com", "1.2.3.5", 50, 10, ["Singapore", "Proxy"])
        let c = connection("192.168.0.19", "", "2001:db8::1", 200, 30, [])
        let unknown = connection("", "", "2001:db8::1", -1, .infinity, [])
        let rows = [a, b, c, unknown]
        let devices = MihomoTraffic.summaries(rows, kind: .devices)
        precondition(devices.first?.id == "192.168.0.19")
        let computer = devices.first { $0.id == "192.168.0.10" }!
        precondition(computer.count == 2 && computer.upload == 30 && computer.download == 150)
        precondition(devices.first { $0.id.isEmpty }?.total == 0)
        let domains = MihomoTraffic.summaries(rows, kind: .domains)
        precondition(domains.count == 2)
        precondition(domains.first?.title == "未识别域名 · 2001:db8::1")
        precondition(domains.first?.count == 2 && domains.first?.sourceIPs.count == 1)
        precondition(domains.last?.id == "host:api.example.com" && domains.last?.count == 2)
        precondition(MihomoTraffic.summaries([], kind: .devices).isEmpty)
        precondition(MihomoTraffic.summaries([c], kind: .devices).count == 1) // Ended connections are not retained as history.
        var filter = MihomoConnectionFilter(sourceIP: "192.168.0.10", domainID: "host:api.example.com", route: .direct)
        precondition(filter.matches(a) && !filter.matches(b) && !filter.matches(c))
        filter.route = .proxy; filter.search = "工作电脑"
        precondition(filter.matches(b, alias: "工作电脑") && !filter.matches(a, alias: "工作电脑"))
        filter.search = "no-match"; precondition(!filter.matches(b, alias: "工作电脑"))
        precondition(MihomoConnectionRoute.route(c) == .unknown)
        precondition(MihomoConnectionFilter(sourceIP: "").matches(unknown))
        precondition(MihomoTraffic.domain(connection("", "", "", 0, 0, [])).title == "未提供目标")
        precondition(MihomoConnectionDisplay.target(a) == "API.Example.COM")
        precondition(MihomoConnectionDisplay.target(a, includesPort: true) == "API.Example.COM")
        let ipv6: MihomoJSON = .object(["metadata": .fields(["destinationIP": "2001:db8::1", "destinationPort": "443", "network": "udp"]),
            "upload": .number(128), "download": .number(256), "chains": .array([.string("Secret-Long-Chain")])])
        precondition(MihomoConnectionDisplay.target(ipv6) == "2001:db8::1")
        precondition(MihomoConnectionDisplay.target(ipv6, includesPort: true) == "[2001:db8::1]:443")
        let subtitle = MihomoConnectionDisplay.summary(ipv6, sourceName: "工作电脑")
        precondition(subtitle.contains("工作电脑 · UDP") && subtitle.contains("↓") && subtitle.contains("↑") && !subtitle.contains("Secret-Long-Chain"))
        precondition(MihomoConnectionDisplay.target(.null) == "未提供目标")
        try aliases()
        fallback()
        print("Mihomo traffic: active-only aggregation, missing metadata, IPv6, filters, isolated alias storage and MATCH/default-group semantics passed")
    }
    private static func aliases() throws {
        let storage = TrafficStorage()
        var preferences = try MihomoCredentials.loadDevicePreferences(storage: storage)
        try preferences.set("工作电脑", connectionID: "one", ip: "192.168.0.10")
        try MihomoCredentials.saveDevicePreferences(preferences, storage: storage)
        let saved = try MihomoCredentials.loadDevicePreferences(storage: storage)
        precondition(saved.alias(connectionID: "one", ip: "192.168.0.10") == "工作电脑")
        precondition(saved.alias(connectionID: "two", ip: "192.168.0.10").isEmpty && storage.locked)
        storage.fail = true
        do { try MihomoCredentials.saveDevicePreferences(.init(), storage: storage); preconditionFailure("save must fail") } catch { }
        do { _ = try MihomoCredentials.loadDevicePreferences(storage: storage); preconditionFailure("read must fail") } catch { }
        storage.fail = false
        let retained = try MihomoCredentials.loadDevicePreferences(storage: storage)
        precondition(retained == saved)
        try preferences.set("", connectionID: "one", ip: "192.168.0.10")
        precondition(preferences.alias(connectionID: "one", ip: "192.168.0.10").isEmpty)
        do { try preferences.set("name", connectionID: "one", ip: ""); preconditionFailure("unknown IP must not have an alias") } catch { }
        storage.value = Data("broken".utf8)
        do { _ = try MihomoCredentials.loadDevicePreferences(storage: storage); preconditionFailure("corrupt record must fail") } catch { }
    }
    private static func fallback() {
        let rules: [MihomoJSON] = [.fields(["type": "DomainSuffix", "proxy": "Other"]), .fields(["type": "Match", "proxy": "兜底"]), .fields(["type": "MATCH", "proxy": "Unreachable"])]
        let proxies: [String: MihomoJSON] = ["兜底": .object(["all": .array([.string("Auto")]), "now": .string("Auto")]),
            "Auto": .object(["all": .array([.string("Singapore")]), "now": .string("Singapore")]), "Singapore": .fields(["type": "Shadowsocks"])]
        precondition(MihomoRouting.fallbackTarget(rules) == "兜底")
        precondition(MihomoRouting.defaultGroup(rules: rules, proxies: proxies) == "兜底")
        precondition(MihomoRouting.selectionPath("兜底", proxies: proxies) == ["兜底", "Auto", "Singapore"])
        precondition(MihomoRouting.defaultGroup(rules: [.fields(["type": "Match", "proxy": "DIRECT"])], proxies: proxies) == nil)
        precondition(MihomoRouting.fallbackTarget([.fields(["type": "RuleSet", "proxy": "Default"])]) == nil)
        precondition(MihomoRouting.selectionPath("Cycle", proxies: ["Cycle": .object(["all": .array([]), "now": .string("Cycle")])]) == ["Cycle"])
        precondition(MihomoRouting.selectionPath("LoadBalance", proxies: ["LoadBalance": .object(["all": .array([.string("one"), .string("two")])])]) == ["LoadBalance"])
    }
}

private final class TrafficStorage: SecretStorage {
    var value: Data?
    var fail = false
    var locked = false
    func read(account: String) throws -> Data? {
        precondition(account == "device-aliases")
        if fail { throw URLError(.cannotOpenFile) }; return value
    }
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws {
        precondition(account == "device-aliases")
        if fail { throw URLError(.cannotWriteToFile) }
        value = data; locked = accessibility == .whenUnlocked
    }
    func delete(account: String) throws { value = nil }
    func accounts() throws -> [String] { value == nil ? [] : ["device-aliases"] }
}
