import Foundation

struct CaddyProxyConfiguration: Codable, Equatable {
    var version = 2
    var sites: [CaddyProxySite] = []

    func validated() throws -> Self {
        guard version == 2 else { throw CaddyProxyError("管理区域的结构化配置不是当前 Service 优先 map 格式，请手动更新；原文件未修改。") }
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
            let services = site.rules.filter { $0.kind == .service }.map(\.service)
            let paths = site.rules.filter { $0.kind == .path }.map { $0.match.pathMode == .any || ($0.match.pathMode == .prefix && $0.match.path == "/") ? "all" : "\($0.match.pathMode.rawValue):\($0.match.path)" }
            guard Set(services).count == services.count, Set(paths).count == paths.count else {
                throw CaddyProxyError("同一入口内的 Service 值或路径条件重复。")
            }
        }
        return self
    }

    // Include disabled rules and all sites. Removing a header from the upstream
    // request does not replace deleting it from every access logger.
    var protectedRequestHeaders: [String] {
        let defaults = ["Authorization", "Proxy-Authorization", "Cookie", "X-App-Token"]
        let names = defaults + sites.flatMap { $0.rules.flatMap { $0.match.headers.map(\.name) } }.filter { $0.caseInsensitiveCompare("X-Service") != .orderedSame }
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

    func selectedRule(path: String, headers: [String: String]) -> CaddyProxyRule? {
        let service = headers.first { $0.key.caseInsensitiveCompare("X-Service") == .orderedSame }?.value ?? ""
        if !service.isEmpty { return rules.first { $0.enabled && $0.kind == .service && $0.service == service } }
        return rules.first { rule in
            guard rule.enabled, rule.kind == .path else { return false }
            switch rule.match.pathMode {
            case .any: return true
            case .exact: return path == rule.match.path
            case .prefix: return rule.match.path == "/" || path == rule.match.path || path.hasPrefix(rule.match.path + "/")
            }
        }
    }
}

struct CaddyProxyFallback: Codable, Equatable {
    var status = 401
    var body = "Unauthorized"
}

struct CaddyProxyRule: Codable, Equatable, Identifiable {
    enum Kind: String, CaseIterable { case service, path
        var title: String { self == .service ? "Service 规则" : "路径规则" }
    }
    var id = UUID().uuidString.lowercased()
    var name = "新规则"
    var enabled = true
    var match = CaddyProxyMatch()
    var upstream = CaddyProxyUpstream()
    var stripPrefix = false
    var removeMatchHeaders = true

    func authorizes(headers: [String: String]) -> Bool {
        !requiresToken || (!token.isEmpty && headers.contains { $0.key.caseInsensitiveCompare("X-App-Token") == .orderedSame && $0.value == token })
    }
    func forwardedPath(_ path: String) -> String {
        guard stripPrefix, path.hasPrefix(match.path) else { return path }
        let remaining = String(path.dropFirst(match.path.count))
        return remaining.isEmpty ? "/" : remaining
    }

    var kind: Kind { match.headers.contains { $0.name.caseInsensitiveCompare("X-Service") == .orderedSame } ? .service : .path }
    var service: String {
        get { match.headers.first { $0.name.caseInsensitiveCompare("X-Service") == .orderedSame }?.value ?? "" }
        set { setHeader("X-Service", value: newValue) }
    }
    var requiresToken: Bool {
        get { match.headers.contains { $0.name.caseInsensitiveCompare("X-App-Token") == .orderedSame } }
        set { if newValue { if !requiresToken { setHeader("X-App-Token", value: "") } } else { match.headers.removeAll { $0.name.caseInsensitiveCompare("X-App-Token") == .orderedSame } } }
    }
    var token: String {
        get { match.headers.first { $0.name.caseInsensitiveCompare("X-App-Token") == .orderedSame }?.value ?? "" }
        set { setHeader("X-App-Token", value: newValue) }
    }
    private mutating func setHeader(_ name: String, value: String) {
        if let i = match.headers.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { match.headers[i].value = value }
        else { match.headers.append(.init(name: name, value: value)) }
    }
    static func new(_ kind: Kind) -> Self {
        var rule = Self()
        if kind == .service { rule.service = ""; rule.match.pathMode = .any; rule.match.path = "" }
        rule.requiresToken = true
        return rule
    }

    func validate() throws {
        try CaddyProxyValidation.identifier(id)
        try CaddyProxyValidation.label(name)
        if match.pathMode != .any {
            guard match.path.hasPrefix("/"), match.path.utf8.count <= 2048,
                  !match.path.contains(where: { $0.isWhitespace || "*{}\\\"`?#".contains($0) }),
                  !match.path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
                  match.pathMode == .exact || match.path == "/" || !match.path.hasSuffix("/") else {
                throw CaddyProxyError("匹配路径须以 / 开头，不含通配符、查询参数或末尾斜杠。")
            }
        }
        guard !stripPrefix || (kind == .path && match.pathMode != .any && match.path != "/") else { throw CaddyProxyError("移除前缀需要具体的路径条件，不能用于 Service 或根路径。") }
        guard match.headers.allSatisfy({ ["x-service", "x-app-token"].contains($0.name.lowercased()) }),
              kind != .service || (match.pathMode == .any && CaddyProxyValidation.matches(service, "^[A-Za-z0-9_-]{1,128}$")) else {
            throw CaddyProxyError("map 模式仅支持 X-Service 选择服务及 X-App-Token 认证；Service 规则不再叠加路径条件。")
        }
        guard match.headers.count <= 20,
              Set(match.headers.map { $0.name.lowercased() }).count == match.headers.count else {
            throw CaddyProxyError("同一规则的 Header 名称不可重复，最多 20 个条件。")
        }
        for header in match.headers {
            guard CaddyProxyValidation.matches(header.name, #"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$"#),
                  !header.value.isEmpty, header.value.utf8.count <= 4096,
                  !header.value.contains(where: { $0 == "{" || $0 == "}" || $0 == "`" }),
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
              !(value.contains("\\") && value.contains("`")),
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
