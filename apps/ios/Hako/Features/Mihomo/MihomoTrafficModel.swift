import Foundation

enum MihomoTrafficKind: String, CaseIterable, Identifiable {
    case devices = "设备", domains = "域名流量"
    var id: Self { self }
}

enum MihomoConnectionRoute: String, CaseIterable, Identifiable {
    case all = "全部线路", proxy = "代理", direct = "直连", unknown = "未提供线路"
    var id: Self { self }
    static func route(_ value: MihomoJSON) -> Self {
        let chains = value["chains"].array?.map(\.text) ?? []
        if chains.contains("DIRECT") { return .direct }
        return chains.isEmpty ? .unknown : .proxy
    }
}

struct MihomoTrafficSummary: Identifiable, Equatable {
    let id: String
    let title: String
    var upload = 0.0
    var download = 0.0
    var count = 0
    var sourceIPs: Set<String> = []
    var total: Double { upload + download }
}

struct MihomoConnectionFilter: Equatable {
    var sourceIP: String?
    var domainID: String?
    var route = MihomoConnectionRoute.all
    var search = ""

    func matches(_ value: MihomoJSON, alias: String = "") -> Bool {
        let meta = value["metadata"]
        guard sourceIP == nil || sourceIP == meta["sourceIP"].text,
              domainID == nil || domainID == MihomoTraffic.domain(value).id,
              route == .all || route == MihomoConnectionRoute.route(value) else { return false }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [meta["host"].text, meta["destinationIP"].text, meta["sourceIP"].text,
            meta["process"].text, value["rule"].text, value["rulePayload"].text, alias,
            (value["chains"].array ?? []).map(\.text).joined(separator: " ")]
            .joined(separator: " ").localizedCaseInsensitiveContains(query)
    }
}

enum MihomoTraffic {
    static let scope = "仅汇总当前活跃连接的累计流量，不含已结束连接，也不是设备的历史总量。"
    static func sourceIP(_ value: MihomoJSON) -> String { value["metadata"]["sourceIP"].text }
    static func domain(_ value: MihomoJSON) -> (id: String, title: String) {
        let meta = value["metadata"], host = meta["host"].text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !host.isEmpty { return ("host:" + host, host) }
        let ip = meta["destinationIP"].text
        return ("ip:" + ip, ip.isEmpty ? "未提供目标" : "未识别域名 · " + ip)
    }
    static func bytes(_ value: MihomoJSON) -> Double {
        guard let n = value.number, n.isFinite, n >= 0 else { return 0 }
        return min(n, Double(Int64.max / 4))
    }
    static func summaries(_ connections: [MihomoJSON], kind: MihomoTrafficKind) -> [MihomoTrafficSummary] {
        var result: [String: MihomoTrafficSummary] = [:]
        for value in connections {
            let source = sourceIP(value)
            let key = kind == .devices ? (id: source, title: source.isEmpty ? "未提供来源 IP" : source) : domain(value)
            var summary = result[key.id] ?? MihomoTrafficSummary(id: key.id, title: key.title)
            summary.upload += bytes(value["upload"]); summary.download += bytes(value["download"])
            summary.count += 1
            if !source.isEmpty { summary.sourceIPs.insert(source) }
            result[key.id] = summary
        }
        return result.values.sorted { $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total }
    }
}

enum MihomoConnectionDisplay {
    static func target(_ value: MihomoJSON, includesPort: Bool = false) -> String {
        let meta = value["metadata"]
        let name = meta["host"].text.isEmpty ? meta["destinationIP"].text : meta["host"].text
        guard !name.isEmpty else { return "未提供目标" }
        let port = meta["destinationPort"].text
        guard includesPort, !port.isEmpty else { return name }
        return (name.contains(":") && !name.hasPrefix("[") ? "[" + name + "]" : name) + ":" + port
    }
    static func summary(_ value: MihomoJSON, sourceName: String) -> String {
        [sourceName, value["metadata"]["network"].text.uppercased(),
         "↓ " + MihomoFormat.bytes(value["download"].number ?? 0) + " / ↑ " + MihomoFormat.bytes(value["upload"].number ?? 0)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct MihomoDevicePreferences: Codable, Equatable {
    var aliases: [String: [String: String]] = [:]
    func alias(connectionID: String, ip: String) -> String { aliases[connectionID]?[ip] ?? "" }
    mutating func set(_ name: String, connectionID: String, ip: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !connectionID.isEmpty, !ip.isEmpty, trimmed.count <= 80,
              !trimmed.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw MihomoFailure(message: "设备备注最多 80 个字符，不能包含控制字符；来源 IP 必须已提供。")
        }
        aliases[connectionID, default: [:]][ip] = trimmed.isEmpty ? nil : trimmed
    }
}

enum MihomoRouting {
    static func fallbackTarget(_ rules: [MihomoJSON]) -> String? {
        let target = rules.first { $0["type"].text.caseInsensitiveCompare("MATCH") == .orderedSame }?["proxy"].text ?? ""
        return target.isEmpty ? nil : target
    }
    static func defaultGroup(rules: [MihomoJSON], proxies: [String: MihomoJSON]) -> String? {
        guard let target = fallbackTarget(rules), proxies[target]?["all"].array != nil else { return nil }
        return target
    }
    static func selectionPath(_ target: String, proxies: [String: MihomoJSON]) -> [String] {
        var path = [target], seen: Set<String> = [target], current = target
        while path.count < 32, let value = proxies[current], value["all"].array != nil {
            let next = value["now"].text
            guard !next.isEmpty, seen.insert(next).inserted else { break }
            path.append(next); current = next
        }
        return path
    }
}
