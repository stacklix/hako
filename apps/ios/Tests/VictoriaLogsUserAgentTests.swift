import Foundation

extension VictoriaLogsTests {
    static func userAgentGroups() throws {
        let chrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36"
        let edge = chrome + " Edg/120.0.0.0"
        let fixtures: [(String, String, String)] = [
            (chrome, "Windows", "Chrome"),
            (edge, "Windows", "Edge"),
            (chrome + " OPR/105.0", "Windows", "Opera"),
            (chrome + " MicroMessenger/8.0", "Windows", "微信"),
            (chrome + " QQBrowser/12.0", "Windows", "QQ 浏览器"),
            ("Mozilla/5.0 (Linux; Android 14) Chrome/120.0 Safari/537.36 SamsungBrowser/23.0", "Android", "Samsung Internet"),
            ("Mozilla/5.0 (Linux; Android 9) Chrome/59.0 Safari/537.36 UCBrowser/13.0", "Android", "UC 浏览器"),
            ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) CriOS/120.0 Mobile Safari/604.1", "iOS", "Chrome"),
            ("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) FxiOS/120.0 Mobile Safari/604.1", "iOS", "Firefox"),
            ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) EdgiOS/120.0 Mobile Safari/604.1", "iOS", "Edge"),
            ("Mozilla/5.0 (Linux; Android 14) Chrome/120.0 EdgA/120.0", "Android", "Edge"),
            ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Version/17.0 Safari/605.1.15", "macOS", "Safari"),
            ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Firefox/126.0", "macOS", "Firefox"),
            ("Mozilla/5.0 (X11; CrOS x86_64) Chrome/120.0", "ChromeOS", "Chrome"),
            ("Mozilla/5.0 (X11; Linux x86_64)", "Linux", "其他客户端"),
            ("Mozilla/5.0 (Linux; HarmonyOS 5) Chrome/120.0", "HarmonyOS", "Chrome"),
            ("Mozilla/5.0 (Windows Phone 10; Android 6) Edge/15.0", "Windows Phone", "Edge"),
            ("Chromium/120.0", "未识别", "Chromium"),
            ("ExampleCrawler/1.0", "未识别", "其他客户端"),
            (" ", "未识别", "其他客户端"),
            ("", "未上报", "未上报")
        ]
        for (ua, system, browser) in fixtures {
            for value in [ua, ua.uppercased()] {
                let identity = VLogsUserAgentIdentity(value)
                precondition(identity.system == system && identity.browser == browser)
            }
        }
        let values: [VLogsFacet] = [
            .init(value: chrome, count: 12), .init(value: chrome, count: 3), .init(value: edge, count: 7),
            .init(value: "Mozilla/5.0 (Linux; Android 14) Chrome/120.0 Safari/537.36", count: 8),
            .init(value: "Mozilla/5.0 (Linux; Android 9) Chrome/59.0 Safari/537.36", count: 4),
            .init(value: "Custom client \"quoted\" \\ | stats count()", count: 2), .init(value: "", count: 1)
        ]
        let inventory = try VLogsUserAgentInventory(agents: values)
        precondition(inventory.total == 37 && inventory.agents.count == 6)
        precondition(inventory.agents.first?.value == chrome && inventory.agents.first?.count == 15)
        precondition(inventory.systems.first?.name == "Windows" && inventory.systems.first?.count == 22)
        precondition(inventory.systems.first?.agents.count == 2)
        precondition(inventory.browsers.first?.name == "Chrome" && inventory.browsers.first?.count == 27)
        precondition(inventory.browsers.first?.agents.count == 3)
        for grouping in [VLogsUserAgentGrouping.system, .browser] {
            let groups = inventory.groups(for: grouping)
            let total = try VLogsAggregate.sum(groups.map(\.count))
            precondition(total == inventory.total)
            precondition(groups.flatMap(\.agents).sorted { $0.value < $1.value } == inventory.agents.sorted { $0.value < $1.value })
            precondition(Set(groups.map(\.id)).count == groups.count)
            for group in groups {
                let count = try VLogsAggregate.sum(group.agents.map(\.count))
                precondition(count == group.count)
            }
        }
        precondition(inventory.agents.contains { $0.value == values[5].value })
        precondition(inventory.systems.contains { $0.name == "未识别" && $0.count == 2 })
        precondition(inventory.systems.contains { $0.name == "未上报" && $0.count == 1 })
        let reversed = try VLogsUserAgentInventory(agents: Array(values.reversed()))
        precondition(reversed == inventory)
        let tie = try VLogsUserAgentInventory(agents: [.init(value: "Linux", count: 5), .init(value: "Android", count: 5)])
        precondition(tie.systems.map(\.name) == ["Android", "Linux"])
        let empty = try VLogsUserAgentInventory(agents: [])
        precondition(empty.total == 0 && empty.systems.isEmpty && empty.browsers.isEmpty)
        requireFailure { _ = try VLogsUserAgentInventory(agents: [.init(value: "x", count: -1)]) }
        requireFailure { _ = try VLogsUserAgentInventory(agents: [.init(value: "x", count: .max), .init(value: "y", count: 1)]) }
        requireFailure { _ = try VLogsUserAgentInventory(agents: [.init(value: "x", count: .max), .init(value: "x", count: 1)]) }
        print("VictoriaLogs UA: precedence, identity, version aggregation, exact raw values, totals, sorting, empty values and overflow passed")
    }
}
