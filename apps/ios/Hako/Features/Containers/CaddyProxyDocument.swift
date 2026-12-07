import Foundation

struct CaddyProxyDocument {
    static let marker = "# hako:caddy version=1"
    static let begin = "# hako:managed-begin"
    static let end = "# hako:managed-end"
    let source: String
    let prefix: String
    let suffix: String
    let configuration: CaddyProxyConfiguration
    private let managedSource: String

    static func optedIn(_ source: String) -> Bool {
        source.components(separatedBy: .newlines).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("# hako:caddy") }
    }

    init(importing source: String, remainder: String) throws {
        let skeleton = Self.marker + "\n" + Self.begin + "\n" + Self.end + "\n" + remainder
        let empty = try Self(source: skeleton)
        self.source = source; prefix = empty.prefix; suffix = empty.suffix; configuration = .init(); managedSource = ""
    }

    init(source: String) throws {
        guard source.utf8.count <= 131_072 else { throw CaddyProxyError("Caddyfile 超过 128 KB，无法在此编辑。") }
        // CRLF is a single Swift grapheme. Split on the LF byte so Windows
        // line endings are recognized without changing unmanaged bytes.
        let lines = source.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let markers = trimmed.indices.filter { trimmed[$0].hasPrefix("# hako:caddy") }
        let begins = trimmed.indices.filter { trimmed[$0].hasPrefix(Self.begin) }
        let ends = trimmed.indices.filter { trimmed[$0].hasPrefix(Self.end) }
        guard markers.count == 1, begins.count == 1, ends.count == 1,
              let b = begins.first, let e = ends.first, b < e,
              trimmed[b] == Self.begin, trimmed[e] == Self.end,
              !(b...e).contains(markers[0]) else { throw CaddyProxyError("Hako 标记重复、不完整或位置无效，未接管文件。") }
        guard trimmed[markers[0]] == Self.marker else { throw CaddyProxyError("不支持此文件识别标记，请使用 # hako:caddy version=1；原文件未修改。") }
        self.source = source
        prefix = lines[...b].joined(separator: "\n") + "\n"
        suffix = lines[e...].joined(separator: "\n")
        guard trimmed[..<b].allSatisfy({ $0.isEmpty || $0.hasPrefix("#") }) else {
            throw CaddyProxyError("管理区域包含全局日志配置，须放在所有手写站点之前；请先核对标记位置。")
        }
        let outside = (Array(trimmed[..<b]) + Array(trimmed[(e+1)...])).filter { !$0.hasPrefix("#") }.joined(separator: "\n")
        // A second global options block or same-name snippet cannot be safely
        // merged. Fail before writing rather than duplicate their ownership.
        guard outside.range(of: #"(?m)^\s*\{"#, options: .regularExpression) == nil,
              !outside.contains("(access_log)") else { throw CaddyProxyError("管理区域外已有全局配置或 access_log snippet。请明确其归属后再编辑。") }
        let body = lines[(b+1)..<e].joined(separator: "\n")
        managedSource = body + (body.isEmpty ? "" : "\n")
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configuration = CaddyProxyConfiguration()
        } else {
            configuration = try CaddyMapParser.configuration(body)
        }
    }

    func generated(_ configuration: CaddyProxyConfiguration) throws -> String {
        let value = prefix + (try Self.managed(configuration)) + suffix
        guard value.utf8.count <= 131_072 else { throw CaddyProxyError("生成配置超过 128 KB，请减少入口或规则。") }
        return value
    }

    enum PreviewScope: String, CaseIterable { case managed = "管理区域", full = "全部配置" }

    func original(scope: PreviewScope) -> String {
        guard scope == .managed else { return source }
        return managedSource
    }

    func preview(_ configuration: CaddyProxyConfiguration, scope: PreviewScope = .managed) throws -> String {
        // UI-only real values, explicitly requested for visual verification.
        // Never log or persist a preview.
        // With no draft changes, display the actual file. Re-rendering it would
        // invent whitespace-only changes that cannot be applied as a rule edit.
        if configuration == self.configuration { return original(scope: scope) }
        let generated = try Self.managed(configuration)
        return scope == .managed ? generated : prefix + generated + suffix
    }

    static func quote(_ value: String) -> String {
        // Caddyfile quoted strings do not use JSON's backslash unescaping.
        // Raw strings retain regex escapes and literal Token backslashes.
        if value.contains("\\") { return "`" + value + "`" }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func validateGlobalOptions(_ text: String) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 32_768 else { throw CaddyProxyError("全局配置超过 32 KB。") }
        let nodes = try CaddyMapParser.tree(value)
        guard nodes.count == 1, nodes[0].words.isEmpty, nodes[0].children != nil,
              nodes[0].start == 0, nodes[0].end == value.utf8.count else {
            throw CaddyProxyError("请只填写一个完整的全局配置块，包含外层 { }，不要放入监听入口或其他配置块。")
        }
        return value
    }

    static func globalOptions(_ config: CaddyProxyConfiguration) throws -> String {
        if let raw = config.globalOptions { return try validateGlobalOptions(raw) }
        var lines = ["# Generated by Hako. Editable supported map configuration.", "{", "    log {", "        level INFO", "    }"]
        for server in config.effectiveTrustedProxyServers {
            lines += ["", "    servers" + (server.listen.isEmpty ? "" : " " + quote(server.listen)) + " {",
                      "        trusted_proxies static " + server.ranges.joined(separator: " ")]
            if server.strict { lines.append("        trusted_proxies_strict") }
            if !server.clientIPHeaders.isEmpty { lines.append("        client_ip_headers " + server.clientIPHeaders.joined(separator: " ")) }
            lines.append("    }")
        }
        lines.append("}")
        return lines.dropFirst().map { line in
            let count = line.prefix(while: { $0 == " " }).count
            return String(repeating: "\t", count: count / 4) + String(line.dropFirst(count))
        }.joined(separator: "\n")
    }

    // caddy fmt may change indentation and quoting, but must retain the same options.
    static func sameConfiguration(_ lhs: CaddyProxyConfiguration, _ rhs: CaddyProxyConfiguration) throws -> Bool {
        var left = lhs, right = rhs
        left.globalOptions = "{}"; right.globalOptions = "{}"
        left.trustedProxyServers = nil; right.trustedProxyServers = nil
        guard try managed(left) == managed(right) else { return false }
        return try CaddyMapParser.same(CaddyMapParser.tree(globalOptions(lhs)), CaddyMapParser.tree(globalOptions(rhs)))
    }

    static func managed(_ proposed: CaddyProxyConfiguration, validate: Bool = true) throws -> String {
        let config = validate ? try proposed.validated() : proposed
        let global = try globalOptions(config)
        var lines = [
            "# Reusable access logger. Shared by every rule and fallback.", "(access_log) {", "    log {args[0]} {", "        no_hostname", "",
            "        output file /data/logs/{args[0]}.log {", "            mode 0644", "            roll_size 20mb", "            roll_keep 5", "            roll_keep_for 168h", "        }", "",
            "        format filter {", "            wrap json", "            fields {"]
        for name in config.protectedRequestHeaders { lines.append("                request>headers>\(name) delete") }
        lines += ["                resp_headers>Set-Cookie delete", "            }", "        }", "    }", "}"]
        for site in config.sites {
            let key = "hako_s" + site.id
            let active = site.rules.filter(\.enabled)
            let schemes = Set(active.map { $0.upstream.scheme })
            let removes = Set(active.map { $0.removeMatchHeaders })
            let hasRewrite = active.contains { $0.stripPrefix }
            var fields = ["backend", "service", "auth", "expected_token"]
            if schemes.count > 1 { fields.append("upstream_scheme") }
            if hasRewrite { fields += ["prefix", "path_mode"] }
            if removes.count > 1 { fields.append("remove") }
            func mapped(_ field: String) -> String { "{" + field + "}" }
            let hasMutation = hasRewrite || removes.contains(true)
            func frozen(_ field: String) -> String { hasMutation ? "{vars." + field + "}" : mapped(field) }
            func values(_ rule: CaddyProxyRule) -> [String] {
                let dial = String(rule.upstream.address.dropFirst(rule.upstream.scheme.count + 3))
                var row = [quote(dial), quote(rule.name), rule.requiresToken ? "token" : "none", quote(rule.requiresToken ? rule.token : "")]
                if schemes.count > 1 { row.append(rule.upstream.scheme) }
                if hasRewrite { row += [quote(rule.stripPrefix ? rule.match.path : ""), rule.stripPrefix ? (rule.match.pathMode == .exact ? "root" : "prefix") : "keep"] }
                if removes.count > 1 { row.append(rule.removeMatchHeaders ? "strip" : "keep") }
                return row
            }
            func table(_ rows: [[String]]) -> [String] {
                guard let count = rows.first?.count else { return [] }
                let widths = (0..<count).map { column in rows.map { $0[column].count }.max() ?? 0 }
                return rows.map { row in "        " + row.enumerated().map { column, value in value + String(repeating: " ", count: column == count - 1 ? 0 : widths[column] - value.count + 2) }.joined() }
            }
            var defaults = [quote(""), quote(""), "deny", quote("")]
            if schemes.count > 1 { defaults.append("http") }
            if hasRewrite { defaults += [quote(""), "keep"] }
            if removes.count > 1 { defaults.append("keep") }
            lines += ["", "\(site.listen) {", "    # Name: " + quote(site.name)]
            lines += ["    import access_log \(key)_access", "", "    # Paths are used only when X-App-Id is empty.", "    map {path} " + fields.map { "{path_" + $0 + "}" }.joined(separator: " ") + " {"]
            // Disabled rules remain literal table rows, commented out for Caddy.
            // Columns: input backend name auth token scheme prefix path_mode remove.
            func disabled(_ rule: CaddyProxyRule, input: String) -> String {
                let dial = String(rule.upstream.address.dropFirst(rule.upstream.scheme.count + 3))
                return "        # disabled " + ([input, quote(dial), quote(rule.name), rule.requiresToken ? "token" : "none", quote(rule.requiresToken ? rule.token : ""), rule.upstream.scheme, quote(rule.stripPrefix ? rule.match.path : ""), rule.stripPrefix ? (rule.match.pathMode == .exact ? "root" : "prefix") : "keep", rule.removeMatchHeaders ? "strip" : "keep"]).joined(separator: " ")
            }
            func routingTable(_ rows: [(CaddyProxyRule, String)], tail: [[String]]) -> [String] {
                let enabled = rows.filter { $0.0.enabled }.map { [$0.1] + values($0.0) }
                let rendered = table(enabled + tail)
                var index = 0
                var output: [String] = []
                for (rule, input) in rows {
                    if rule.enabled { output.append(rendered[index]); index += 1 }
                    else { output.append(disabled(rule, input: input)) }
                }
                return output + Array(rendered.dropFirst(index))
            }
            var paths: [(CaddyProxyRule, String)] = []
            for rule in site.rules where rule.kind == .path {
                let input: String
                switch rule.match.pathMode {
                case .any: input = "~^/"
                case .exact: input = quote(rule.match.path)
                case .prefix:
                    let escaped = rule.match.path.reduce("") { result, character in result + ("\\.+*?()|[]^$".contains(character) ? "\\" : "") + String(character) }
                    input = rule.match.path == "/" ? "~^/" : quote("~^" + escaped + "(/|$)")
                }
                paths.append((rule, input))
            }
            lines += routingTable(paths, tail: [["default"] + defaults]) + ["    }", "", "    # Service first; unknown values never fall back to public paths.", "    map {header.X-App-Id} " + fields.map(mapped).joined(separator: " ") + " {"]
            let services = site.rules.filter { $0.kind == .service }.map { ($0, quote($0.service)) }
            lines += table([[quote("")] + fields.map { "{path_" + $0 + "}" }]) + routingTable(services, tail: [["default"] + defaults]) + ["    }", "", "    @denied expression `{backend} == \"\" || ({auth} != \"none\" && ({auth} != \"token\" || {expected_token} == \"\" || {header.X-App-Token} != {expected_token}))`"]
            if hasRewrite { lines += ["    @strip_path expression `\(frozen("path_mode")) == \"prefix\"`", "    @root_path expression `\(frozen("path_mode")) == \"root\"`"] }
            if removes.count > 1 { lines.append("    @strip_headers expression `\(frozen("remove")) == \"strip\"`") }
            if schemes.count > 1 { lines.append("    @tls_upstream expression `\(frozen("upstream_scheme")) == \"https\"`") }
            let origins = site.allowedBrowserOrigins ?? []
            if !origins.isEmpty {
                let originMatchers = origins.map { "        header Origin " + quote($0) }
                lines += ["", "    @cors_origin {"] + originMatchers + ["    }", "    @cors_preflight {", "        method OPTIONS"]
                    + originMatchers + ["        header Access-Control-Request-Method *", "    }"]
            }
            lines += ["", "    route {", "        log_name \(key)_access", "        log_append <X-App-Id {header.X-App-Id}", "        log_append <service {service}"]
            if !origins.isEmpty {
                lines += ["        header @cors_origin {", "            Access-Control-Allow-Origin {header.Origin}",
                    "            +Vary Origin", "            +Access-Control-Expose-Headers ETag", "            defer", "        }",
                    "        handle @cors_preflight {",
                    "            header Access-Control-Allow-Methods {header.Access-Control-Request-Method}",
                    "            header Access-Control-Allow-Headers {header.Access-Control-Request-Headers}",
                    "            header +Vary Access-Control-Request-Method", "            header +Vary Access-Control-Request-Headers",
                    "            header Access-Control-Max-Age 600", "            respond \"\" 204", "        }"]
            }
            lines.append("        respond @denied \"Unauthorized\" 401")
            if hasMutation {
                lines.append("        vars {")
                // Freeze routing before rewriting; never retain Token in vars.
                for field in fields where !["auth", "expected_token", "service"].contains(field) { lines.append("            \(field) \(mapped(field))") }
                lines.append("        }")
            }
            if hasRewrite { lines += ["        uri @strip_path strip_prefix \(frozen("prefix"))", "        rewrite @root_path /"] }
            if removes != [false] && !removes.isEmpty {
                let matcher = removes.count > 1 ? "@strip_headers " : ""
                lines += ["        request_header \(matcher)-X-App-Id", "        request_header \(matcher)-X-App-Token"]
            }
            if schemes.contains("https") {
                let matcher = schemes.count > 1 ? "@tls_upstream " : ""
                lines += ["        reverse_proxy \(matcher)\(frozen("backend")) {", "            transport http {", "                tls", "            }", "        }"]
            }
            if schemes.contains("http") || schemes.isEmpty { lines.append("        reverse_proxy \(frozen("backend"))") }
            lines.append("    }")
            if !origins.isEmpty {
                lines += ["    handle_errors {", "        header @cors_origin {", "            Access-Control-Allow-Origin {header.Origin}",
                    "            +Vary Origin", "        }", "        respond \"{err.status_text}\" {err.status_code}", "    }"]
            }
            lines.append("}")
        }

        // Format only the region we own. Literal table values (including raw
        // strings containing regex escapes or Tokens) must never be rewritten.
        let formatted = lines.map { line -> String in
            let count = line.prefix(while: { $0 == " " }).count
            return String(repeating: "\t", count: count / 4) + String(line.dropFirst(count))
        }
        return "# Generated by Hako. Editable supported map configuration.\n" + global + "\n\n" + formatted.joined(separator: "\n") + "\n"
    }
}

// An immutable, target-formatted preview. Apply must use proposed verbatim;
// baseline remains the exact server file used for conflict detection.
struct CaddyProxyPreparedPreview {
    let baseline: String
    let configuration: CaddyProxyConfiguration
    let proposed: String
    private let originalFull: String
    private let originalManaged: String
    private let proposedManaged: String
    var hasChanges: Bool { originalFull != proposed }

    init(document: CaddyProxyDocument, configuration: CaddyProxyConfiguration,
         formattedOriginal: String, formattedProposed: String) throws {
        let proposed = document.prefix + formattedProposed + document.suffix
        let parsed = try CaddyProxyDocument(source: proposed)
        guard try CaddyProxyDocument.sameConfiguration(parsed.configuration, configuration) else {
            throw CaddyProxyError("格式化后的配置与当前草稿不一致，请重新生成预览。")
        }
        if let original = try? CaddyProxyDocument(source: document.source) {
            let formatted = try CaddyProxyDocument(source: original.prefix + formattedOriginal + original.suffix)
            guard try CaddyProxyDocument.sameConfiguration(formatted.configuration, original.configuration) else {
                throw CaddyProxyError("格式化后的原配置不一致，请重新读取后重试。")
            }
            originalFull = formatted.source
        } else {
            // Import has no managed baseline. Its handwritten source is shown
            // unchanged, including blocks outside Hako's ownership.
            guard formattedOriginal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CaddyProxyError("导入预览的原配置不一致，请重新读取后重试。")
            }
            originalFull = document.source
        }
        baseline = document.source
        self.configuration = configuration
        self.proposed = proposed
        originalManaged = formattedOriginal
        proposedManaged = formattedProposed
    }

    func content(scope: CaddyProxyDocument.PreviewScope, difference: Bool) -> String {
        let before = scope == .managed ? originalManaged : originalFull
        let after = scope == .managed ? proposedManaged : proposed
        return difference ? CaddyProxyDiff.text(old: before, new: after) : after
    }

    func matches(document: CaddyProxyDocument, configuration: CaddyProxyConfiguration) -> Bool {
        baseline == document.source && self.configuration == configuration
    }
}

enum CaddyProxyDiff {
    struct Line: Identifiable, Equatable {
        enum Kind: Equatable { case context, added, removed }
        let id: Int
        let number: Int?
        let kind: Kind
        let text: String
        var sign: String { kind == .added ? "+" : kind == .removed ? "−" : "" }
    }

    static func displayLines(_ text: String, diff: Bool) -> [Line] {
        var number = 0
        return text.utf8.split(separator: 10, omittingEmptySubsequences: false).enumerated().map { index, bytes in
            var value = String(decoding: bytes, as: UTF8.self)
            if value.hasSuffix("\r") { value.removeLast() }
            let kind: Line.Kind
            let numbered: Bool
            if diff && value.hasPrefix("− ") { kind = .removed; numbered = false; value = String(value.dropFirst(2)) }
            else if diff && value.hasPrefix("+ ") { kind = .added; numbered = true; value = String(value.dropFirst(2)) }
            else if diff && value.hasPrefix("  ") { kind = .context; numbered = true; value = String(value.dropFirst(2)) }
            else { kind = .context; numbered = !diff }
            if numbered { number += 1 }
            return Line(id: index, number: numbered ? number : nil, kind: kind, text: value)
        }
    }

    static func text(old: String, new: String) -> String {
        let before = old.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        let after = new.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        let changes = after.difference(from: before)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in changes {
            switch change { case .remove(let offset, _, _): removed.insert(offset); case .insert(let offset, _, _): inserted.insert(offset) }
        }
        var a = 0, b = 0, output: [String] = []
        while a < before.count || b < after.count {
            if removed.contains(a) { output.append("− " + before[a]); a += 1 }
            else if inserted.contains(b) { output.append("+ " + after[b]); b += 1 }
            else if a < before.count && b < after.count { output.append("  " + after[b]); a += 1; b += 1 }
            else { break }
        }
        return changes.isEmpty ? "此范围内没有配置变化。" : output.joined(separator: "\n")
    }
}
