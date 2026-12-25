import Foundation

enum VLogsUserAgentGrouping: String, CaseIterable, Identifiable {
    case raw = "原始 UA", system = "按操作系统", browser = "按浏览器"
    var id: Self { self }
    var note: String {
        switch self {
        case .raw: "按访问次数排序；缺失或空值归为未上报。"
        case .system: "同一系统的不同版本合并统计；无法识别与未上报分别保留。"
        case .browser: "同一浏览器的不同版本合并统计；其他客户端与未上报分别保留。"
        }
    }
}

struct VLogsUserAgentGroup: Identifiable, Equatable, Sendable {
    let name: String
    let count: Int64
    let agents: [VLogsFacet]
    var id: String { name }
    var systemImage: String {
        switch name {
        case "iOS", "Android", "HarmonyOS", "Windows Phone": "iphone"
        case "未识别", "未上报", "其他客户端": "questionmark.circle"
        default: "desktopcomputer"
        }
    }
}

/// Aggregate the complete server-side UA counts, never the paged log sample.
struct VLogsUserAgentInventory: Equatable, Sendable {
    let agents: [VLogsFacet]
    let systems: [VLogsUserAgentGroup]
    let browsers: [VLogsUserAgentGroup]
    let total: Int64

    init(agents: [VLogsFacet]) throws {
        var values: [String: Int64] = [:]
        for agent in agents {
            guard agent.count >= 0 else { throw VLogsFailure(message: "日志统计数量格式错误。") }
            values[agent.value] = try VLogsAggregate.sum([values[agent.value] ?? 0, agent.count])
        }
        self.agents = values.map { VLogsFacet(value: $0.key, count: $0.value) }.sorted(by: Self.ordered)
        total = try VLogsAggregate.sum(self.agents.map(\.count))
        var systemValues: [String: [VLogsFacet]] = [:], browserValues: [String: [VLogsFacet]] = [:]
        for agent in self.agents {
            let identity = VLogsUserAgentIdentity(agent.value)
            systemValues[identity.system, default: []].append(agent)
            browserValues[identity.browser, default: []].append(agent)
        }
        systems = try Self.groups(systemValues)
        browsers = try Self.groups(browserValues)
    }

    func groups(for grouping: VLogsUserAgentGrouping) -> [VLogsUserAgentGroup] {
        switch grouping { case .raw: []; case .system: systems; case .browser: browsers }
    }

    private static func ordered(_ lhs: VLogsFacet, _ rhs: VLogsFacet) -> Bool {
        lhs.count == rhs.count ? lhs.value < rhs.value : lhs.count > rhs.count
    }

    private static func groups(_ values: [String: [VLogsFacet]]) throws -> [VLogsUserAgentGroup] {
        try values.map { name, agents in
            VLogsUserAgentGroup(name: name, count: try VLogsAggregate.sum(agents.map(\.count)), agents: agents)
        }.sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }
}

/// UA identity is self-reported; preserve the original value for exact log queries.
struct VLogsUserAgentIdentity {
    let system: String
    let browser: String

    init(_ value: String) {
        guard !value.isEmpty else { system = "未上报"; browser = "未上报"; return }
        let ua = value.lowercased()
        let systems: [(String, [String])] = [
            ("Windows Phone", ["windows phone"]),
            ("iOS", ["iphone", "ipad", "ipod"]),
            ("HarmonyOS", ["harmonyos"]),
            ("Android", ["android"]),
            ("ChromeOS", ["cros "]),
            ("Windows", ["windows nt", "windows "]),
            ("macOS", ["macintosh", "mac os x"]),
            ("Linux", ["linux"])
        ]
        system = systems.first { $0.1.contains(where: ua.contains) }?.0 ?? "未识别"
        // Specific product tokens precede the Chrome/Safari tokens they also include.
        let browsers: [(String, [String])] = [
            ("微信", ["micromessenger/"]),
            ("QQ 浏览器", ["qqbrowser/", "mqqbrowser/"]),
            ("Edge", ["edg/", "edga/", "edgios/", "edge/"]),
            ("Opera", ["opr/", "opt/", "opera/"]),
            ("Samsung Internet", ["samsungbrowser/"]),
            ("UC 浏览器", ["ucbrowser/", "ucweb/"]),
            ("Firefox", ["firefox/", "fxios/"]),
            ("Chrome", ["chrome/", "crios/"]),
            ("Chromium", ["chromium/"])
        ]
        if let match = browsers.first(where: { $0.1.contains(where: ua.contains) }) { browser = match.0 }
        else if ua.contains("safari/") && ua.contains("version/") { browser = "Safari" }
        else { browser = "其他客户端" }
    }
}
