import Foundation

struct CaddyProxyConfiguration: Codable, Equatable {
    var version = 1
    var sites: [CaddyProxySite] = []

    func validated() throws -> Self {
        guard version == 1 else { throw CaddyProxyError("不支持此配置版本，未修改 Caddyfile。") }
        guard sites.count <= 20, Set(sites.map(\.id)).count == sites.count,
              Set(sites.map { $0.listen.lowercased() }).count == sites.count else {
            throw CaddyProxyError("监听入口过多、ID 重复或监听地址重复。")
        }
        for site in sites {
            try CaddyProxyValidation.identifier(site.id)
            try CaddyProxyValidation.label(site.name)
            try CaddyProxyValidation.listen(site.listen)
            guard site.fallback == .init(), site.rules.count <= 100,
                  Set(site.rules.map(\.id)).count == site.rules.count else {
                throw CaddyProxyError("规则 ID 重复、数量过多或默认行为不是 401 Unauthorized。")
            }
            for rule in site.rules { try rule.validate() }
        }
        return self
    }

    // Include disabled rules and all sites. Removing a header from the upstream
    // request does not replace deleting it from every access logger.
    var protectedRequestHeaders: [String] {
        let defaults = ["Authorization", "Proxy-Authorization", "Cookie", "X-App-Token"]
        let names = defaults + sites.flatMap { $0.rules.flatMap { $0.match.headers.map(\.name) } }
        return Array(Set(names.map(CaddyProxyValidation.canonicalHeader))).sorted()
    }

    func redacted() -> Self {
        var value = self
        for s in value.sites.indices {
            for r in value.sites[s].rules.indices {
                for h in value.sites[s].rules[r].match.headers.indices {
                    value.sites[s].rules[r].match.headers[h].value = "[已隐藏]"
                }
            }
        }
        return value
    }
}

struct CaddyProxySite: Codable, Equatable, Identifiable {
    var id = UUID().uuidString.lowercased()
    var name = "新入口"
    var listen = ""
    var rules: [CaddyProxyRule] = []
    var fallback = CaddyProxyFallback()
}

struct CaddyProxyFallback: Codable, Equatable {
    var status = 401
    var body = "Unauthorized"
}

struct CaddyProxyRule: Codable, Equatable, Identifiable {
    var id = UUID().uuidString.lowercased()
    var name = "新规则"
    var enabled = true
    var match = CaddyProxyMatch()
    var upstream = CaddyProxyUpstream()
    var stripPrefix = false
    var removeMatchHeaders = true

    func validate() throws {
        try CaddyProxyValidation.identifier(id)
        try CaddyProxyValidation.label(name)
        if match.pathMode != .any {
            guard match.path.hasPrefix("/"), match.path.utf8.count <= 2048,
                  !match.path.contains(where: { $0.isWhitespace || "*{}\\\"?#".contains($0) }),
                  !match.path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
                  match.path == "/" || !match.path.hasSuffix("/") else {
                throw CaddyProxyError("匹配路径须以 / 开头，不含通配符、查询参数或末尾斜杠。")
            }
        }
        guard !stripPrefix || match.pathMode == .prefix else { throw CaddyProxyError("仅目录前缀匹配可移除路径前缀。") }
        guard match.headers.count <= 20,
              Set(match.headers.map { $0.name.lowercased() }).count == match.headers.count else {
            throw CaddyProxyError("同一规则的 Header 名称不可重复，最多 20 个条件。")
        }
        for header in match.headers {
            guard CaddyProxyValidation.matches(header.name, #"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$"#),
                  !header.value.isEmpty, header.value.utf8.count <= 4096,
                  !header.value.contains(where: { $0 == "{" || $0 == "}" }),
                  !header.value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                throw CaddyProxyError("Header 名称或值无效；值不可含控制字符或 Caddy 占位符。")
            }
        }
        guard ["http", "https"].contains(upstream.scheme), (1...65535).contains(upstream.port),
              CaddyProxyValidation.host(upstream.host) else { throw CaddyProxyError("请填写有效的上游协议、IP/主机名和端口。") }
    }

    func matches(path: String, headers: [String: String]) -> Bool {
        guard enabled else { return false }
        let pathMatches: Bool
        switch match.pathMode {
        case .any: pathMatches = true
        case .exact: pathMatches = path == match.path
        case .prefix: pathMatches = match.path == "/" || path == match.path || path.hasPrefix(match.path + "/")
        }
        return pathMatches && match.headers.allSatisfy { condition in
            headers.contains { $0.key.caseInsensitiveCompare(condition.name) == .orderedSame && $0.value == condition.value }
        }
    }
}

struct CaddyProxyMatch: Codable, Equatable {
    enum PathMode: String, Codable, CaseIterable { case any, exact, prefix
        var title: String { switch self { case .any: "所有路径"; case .exact: "精确路径"; case .prefix: "目录前缀" } }
    }
    var pathMode: PathMode = .prefix
    var path = "/"
    var headers: [CaddyProxyHeader] = []
}

struct CaddyProxyHeader: Codable, Equatable {
    var name = ""
    var value = ""
}

struct CaddyProxyUpstream: Codable, Equatable {
    var scheme = "http"
    var host = "127.0.0.1"
    var port = 8080
    var address: String { "\(scheme)://\(host.contains(":") ? "[\(host)]" : host):\(port)" }
}

struct CaddyProxyError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum CaddyProxyValidation {
    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
    }
    static func identifier(_ value: String) throws {
        guard matches(value, "^[a-z0-9-]{1,48}$") else { throw CaddyProxyError("配置 ID 无效，无法可靠识别规则。") }
    }
    static func label(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 80,
              !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw CaddyProxyError("名称不可为空、过长或包含换行。") }
    }
    static func host(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 253 else { return false }
        if value.contains(":") {
            return matches(value, "^[0-9a-fA-F:]+$") && URLComponents(string: "http://[\(value)]")?.host != nil
        }
        return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            matches(String($0), "^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$")
        }
    }
    static func listen(_ value: String) throws {
        var address = value
        for prefix in ["https://", "http://"] where address.hasPrefix(prefix) { address.removeFirst(prefix.count) }
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, !parts.isEmpty, host(String(parts[0])) || (parts[0].isEmpty && parts.count == 2),
              parts.count == 1 || (Int(parts[1]).map { (1...65535).contains($0) } == true && parts[1].allSatisfy(\.isNumber)) else {
            throw CaddyProxyError("监听地址应为域名或 :端口，例如 api.example.com、:8080。")
        }
    }
    static func canonicalHeader(_ value: String) -> String {
        value.lowercased().split(separator: "-", omittingEmptySubsequences: false).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
    }
}
