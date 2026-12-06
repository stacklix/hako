import Foundation

// The Caddyfile itself is the only persisted configuration. Read table values,
// then check the site and logging directive tree so no unknown behavior is overwritten.
// The global block is retained verbatim; Caddy checks its semantics before apply.
enum CaddyMapParser {
    typealias Node = CaddyFileSyntax.Node
    private static var unsupported: CaddyProxyError { CaddyProxyError("无法识别此 Caddyfile 配置，不支持编辑。") }
    private static let required = ["backend", "service", "auth", "expected_token"]
    private static let optional = ["upstream_scheme", "prefix", "path_mode", "remove"]
    private static let disabledFields = required + optional

    static func standaloneSite(_ source: String) throws -> CaddyProxySite {
        let header = try CaddyProxyDocument.managed(.init())
        let config = try configuration(header + "\n" + source)
        guard config.sites.count == 1, let site = config.sites.first else { throw unsupported }
        return site
    }

    static func configuration(_ source: String) throws -> CaddyProxyConfiguration {
        do {
            let nodes = try tree(source)
            guard nodes.count >= 2, nodes[0].words.isEmpty, nodes[1].words == ["(access_log)"] else { throw unsupported }
            let sites = try nodes.dropFirst(2).map { try site($0, source: source) }
            let global = String(decoding: Array(source.utf8)[nodes[0].start..<nodes[0].end], as: UTF8.self)
            let config = try CaddyProxyConfiguration(sites: sites,
                trustedProxyServers: try? trustedProxyServers(nodes[0]), globalOptions: global).validated()
            let expected = try tree(CaddyProxyDocument.managed(config))
            guard same(Array(nodes.dropFirst()), Array(expected.dropFirst())) else { throw unsupported }
            return config
        } catch { throw unsupported }
    }

    static func trustedProxyServers(_ global: CaddyFileSyntax.Node) throws -> [CaddyTrustedProxyServer]? {
        guard global.words.isEmpty, let entries = global.children,
              entries.filter({ $0.words == ["log"] }).count == 1 else { throw unsupported }
        var servers: [CaddyTrustedProxyServer] = []
        for entry in entries {
            if entry.words == ["log"] {
                guard let log = entry.children, log.count == 1,
                      log[0].words == ["level", "INFO"], log[0].children == nil else { throw unsupported }
                continue
            }
            guard entry.words.first == "servers", (1...2).contains(entry.words.count),
                  let directives = entry.children else { throw unsupported }
            var server = CaddyTrustedProxyServer(listen: entry.words.count == 2 ? entry.words[1] : "")
            var seen: Set<String> = []
            for directive in directives {
                guard directive.children == nil, let name = directive.words.first,
                      seen.insert(name).inserted else { throw unsupported }
                switch name {
                case "trusted_proxies":
                    guard directive.words.count >= 3, directive.words[1] == "static" else { throw unsupported }
                    server.ranges = Array(directive.words.dropFirst(2))
                case "trusted_proxies_strict":
                    guard directive.words.count == 1 else { throw unsupported }
                    server.strict = true
                case "client_ip_headers":
                    guard directive.words.count >= 2 else { throw unsupported }
                    server.clientIPHeaders = Array(directive.words.dropFirst())
                default: throw unsupported
                }
            }
            try server.validate()
            servers.append(server)
        }
        guard Set(servers.map(\.listen)).count == servers.count else { throw unsupported }
        return servers.isEmpty ? nil : servers
    }

    static func tree(_ source: String) throws -> [Node] {
        var parser = CaddyFileSyntax.Parser(tokens: try CaddyFileSyntax.lex(source))
        return try parser.nodes(nested: false)
    }

    static func same(_ lhs: [Node], _ rhs: [Node]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { a, b in
            guard a.words == b.words else { return false }
            switch (a.children, b.children) {
            case (nil, nil): return true
            case let (a?, b?): return same(a, b)
            default: return false
            }
        }
    }

    private static func site(_ node: Node, source: String) throws -> CaddyProxySite {
        guard node.words.count == 1, let children = node.children,
              let imported = children.first(where: { $0.words.first == "import" }),
              imported.words.count == 3, imported.words[1] == "access_log",
              imported.words[2].hasPrefix("hako_s"), imported.words[2].hasSuffix("_access"),
              let pathMap = children.first(where: { $0.words.starts(with: ["map", "{path}"]) }),
              let appMap = children.first(where: { $0.words.starts(with: ["map", "{header.X-App-Id}"]) }),
              let route = children.first(where: { $0.words == ["route"] })?.children else { throw unsupported }
        let id = String(imported.words[2].dropFirst(6).dropLast(7))
        let fields = try columns(pathMap, prefix: "path_")
        guard try columns(appMap, prefix: "") == fields else { throw unsupported }
        let proxies = route.filter { $0.words.first == "reverse_proxy" }
        let scheme = proxies.contains(where: { $0.children == nil }) ? "http" : "https"
        let remove = route.contains { $0.words.first == "request_header" }
        var rules: [CaddyProxyRule] = []
        for (map, kind) in [(pathMap, CaddyProxyRule.Kind.path), (appMap, .service)] {
            var index = 0
            for (words, enabled) in try rows(map, source: source) {
                guard let input = words.first else { throw unsupported }
                if enabled && (input == "default" || (kind == .service && input.isEmpty)) { continue }
                let names = enabled ? fields : disabledFields
                guard words.count == names.count + 1 else { throw unsupported }
                let values = Dictionary(uniqueKeysWithValues: zip(names, words.dropFirst()))
                var rule = CaddyProxyRule(id: (kind == .path ? "path-" : "app-") + String(index), name: values["service"] ?? "")
                index += 1
                rule.enabled = enabled
                rule.match.pathMode = .any; rule.match.path = ""
                if kind == .service { rule.service = input }
                else { rule.match = try path(input) }
                guard let auth = values["auth"], ["none", "token"].contains(auth), let token = values["expected_token"],
                      auth == "token" || token.isEmpty else { throw unsupported }
                rule.requiresToken = auth == "token"
                if rule.requiresToken { rule.token = token }
                let mode = values["path_mode"] ?? "keep"
                let prefix = values["prefix"] ?? ""
                guard ["keep", "prefix", "root"].contains(mode),
                      (mode == "keep" ? prefix.isEmpty : (kind == .path && prefix == rule.match.path && mode == (rule.match.pathMode == .exact ? "root" : "prefix"))) else { throw unsupported }
                rule.stripPrefix = mode != "keep"
                let removal = values["remove"] ?? (remove ? "strip" : "keep")
                guard ["keep", "strip"].contains(removal), let backend = values["backend"] else { throw unsupported }
                rule.removeMatchHeaders = removal == "strip"
                rule.upstream = try upstream(backend, scheme: values["upstream_scheme"] ?? scheme)
                try rule.validate()
                rules.append(rule)
            }
        }
        let names = try comments(node, source: source, prefix: "# Name:")
        guard names.count <= 1, names.allSatisfy({ $0.1.count == 1 }) else { throw unsupported }
        let browserMatcher = children.first { $0.words == ["@cors_origin"] }
        let origins = browserMatcher?.children?.compactMap { matcher -> String? in
            guard matcher.words.count == 3, matcher.words.starts(with: ["header", "Origin"]) else { return nil }
            return matcher.words[2]
        }
        return CaddyProxySite(id: id, name: names.first?.1.first ?? node.words[0], listen: node.words[0], rules: rules, allowedBrowserOrigins: origins)
    }

    private static func columns(_ node: Node, prefix: String) throws -> [String] {
        guard node.children != nil else { throw unsupported }
        let words = Array(node.words.dropFirst(2))
        let fields = words.map { String($0.dropFirst(prefix.count + 1).dropLast()) }
        guard words == fields.map({ "{" + prefix + $0 + "}" }),
              Array(fields.prefix(required.count)) == required,
              Set(fields).count == fields.count,
              Array(fields.dropFirst(required.count)) == optional.filter({ fields.contains($0) }),
              fields.contains("prefix") == fields.contains("path_mode") else { throw unsupported }
        return fields
    }

    private static func rows(_ node: Node, source: String) throws -> [([String], Bool)] {
        guard let children = node.children, children.allSatisfy({ $0.children == nil }) else { throw unsupported }
        let active = children.map { ($0.line, $0.words, true) }
        let inactive = try comments(node, source: source, prefix: "# disabled").map { ($0.0, $0.1, false) }
        return (active + inactive).sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
    }

    // Human-readable comments hold only information Caddy cannot execute:
    // a listener's display name and disabled literal routing-table rows.
    private static func comments(_ node: Node, source: String, prefix: String) throws -> [(Int, [String])] {
        let bytes = Array(source.utf8)
        let body = String(decoding: bytes[node.start..<node.end], as: UTF8.self)
        var result: [(Int, [String])] = []
        // CRLF is one Swift grapheme; split on the LF byte, as the lexer does.
        let lines = body.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        for (offset, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix(prefix) else { continue }
            let tail = String(trimmed.dropFirst(prefix.count))
            guard tail.first?.isWhitespace == true else { throw unsupported }
            let tokens = try CaddyFileSyntax.lex(tail)
            guard !tokens.isEmpty, tokens.allSatisfy({ $0.kind == .word }) else { throw unsupported }
            result.append((node.line + offset, tokens.map(\.value)))
        }
        return result
    }

    private static func path(_ input: String) throws -> CaddyProxyMatch {
        if input == "~^/" { return .init(pathMode: .any, path: "") }
        if input.hasPrefix("~^"), input.hasSuffix("(/|$)") {
            let pattern = String(input.dropFirst(2).dropLast(5))
            var literal = "", escaped = false
            for character in pattern {
                if escaped { literal.append(character); escaped = false }
                else if character == "\\" { escaped = true }
                else { literal.append(character) }
            }
            let encoded = literal.reduce("") { $0 + ("\\.+*?()|[]^$".contains($1) ? "\\" : "") + String($1) }
            guard !escaped, encoded == pattern else { throw unsupported }
            return .init(pathMode: .prefix, path: literal)
        }
        guard !input.hasPrefix("~") else { throw unsupported }
        return .init(pathMode: .exact, path: input)
    }

    private static func upstream(_ backend: String, scheme: String) throws -> CaddyProxyUpstream {
        guard ["http", "https"].contains(scheme), !backend.contains("://"),
              let url = URLComponents(string: scheme + "://" + backend), let rawHost = url.host, let port = url.port,
              url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil, url.fragment == nil else { throw unsupported }
        let host = rawHost.hasPrefix("[") ? String(rawHost.dropFirst().dropLast()) : rawHost
        return .init(scheme: scheme, host: host, port: port)
    }
}
