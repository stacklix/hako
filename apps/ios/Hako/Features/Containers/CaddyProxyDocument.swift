import Foundation

struct CaddyProxyDocument {
    static let marker = "# hako:caddy version=1"
    static let begin = "# hako:managed-begin"
    static let end = "# hako:managed-end"
    static let metadata = "# hako:config "
    let source: String
    let prefix: String
    let suffix: String
    let configuration: CaddyProxyConfiguration

    static func optedIn(_ source: String) -> Bool {
        source.components(separatedBy: .newlines).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("# hako:caddy") }
    }

    init(importing source: String, remainder: String) throws {
        let skeleton = Self.marker + "\n" + Self.begin + "\n" + Self.end + "\n" + remainder
        let empty = try Self(source: skeleton)
        self.source = source; prefix = empty.prefix; suffix = empty.suffix; configuration = .init()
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
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configuration = CaddyProxyConfiguration()
        } else {
            let meta = trimmed[(b+1)..<e].filter { $0.hasPrefix(Self.metadata) }
            guard meta.count == 1, let bytes = Data(base64Encoded: String(meta[0].dropFirst(Self.metadata.count))),
                  let config = try? JSONDecoder().decode(CaddyProxyConfiguration.self, from: bytes) else {
                throw CaddyProxyError("现有管理区域缺少可识别的结构化配置，未覆盖手写内容。")
            }
            configuration = try config.validated()
            let actual = body.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
            guard actual == (try Self.managed(config)).trimmingCharacters(in: .newlines) else {
                throw CaddyProxyError("管理区域内容与结构化配置不一致，可能被手动修改。请先核对文件。")
            }
        }
    }

    func generated(_ configuration: CaddyProxyConfiguration) throws -> String {
        let value = prefix + (try Self.managed(configuration)) + suffix
        guard value.utf8.count <= 131_072 else { throw CaddyProxyError("生成配置超过 128 KB，请减少入口或规则。") }
        return value
    }

    enum PreviewScope: String, CaseIterable { case managed = "管理区域", full = "全部配置" }

    func preview(_ configuration: CaddyProxyConfiguration, scope: PreviewScope = .managed, includeMetadata: Bool = false) throws -> String {
        // UI-only real values, explicitly requested for visual verification.
        // Never log or persist a preview.
        let generated = try Self.managed(configuration)
        let visible = includeMetadata ? generated : generated.components(separatedBy: "\n").filter { !$0.hasPrefix(Self.metadata) }.joined(separator: "\n")
        return scope == .managed ? visible : prefix + visible + suffix
    }

    static func quote(_ value: String) -> String {
        // Caddyfile quoted strings do not use JSON's backslash unescaping.
        // Raw strings retain regex escapes and literal Token backslashes.
        if value.contains("\\") { return "`" + value + "`" }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func managed(_ proposed: CaddyProxyConfiguration, validate: Bool = true) throws -> String {
        let config = validate ? try proposed.validated() : proposed
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var lines = [Self.metadata + (try encoder.encode(config)).base64EncodedString(),
            "# Generated by Hako. Edit through the reverse proxy tab.", "{", "    log {", "        level INFO", "    }", "}", "",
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
            lines += ["", "\(site.listen) {"]
            lines += ["    import access_log \(key)_access", "", "    # Paths are used only when X-Service is empty.", "    map {path} " + fields.map { "{path_" + $0 + "}" }.joined(separator: " ") + " {"]
            var paths: [[String]] = []
            for rule in active where rule.kind == .path {
                let input: String
                switch rule.match.pathMode {
                case .any: input = "~^/"
                case .exact: input = quote(rule.match.path)
                case .prefix:
                    let escaped = rule.match.path.reduce("") { result, character in result + ("\\.+*?()|[]^$".contains(character) ? "\\" : "") + String(character) }
                    input = rule.match.path == "/" ? "~^/" : quote("~^" + escaped + "(/|$)")
                }
                paths.append([input] + values(rule))
            }
            paths.append(["default"] + defaults)
            lines += table(paths) + ["    }", "", "    # Service first; unknown values never fall back to public paths.", "    map {header.X-Service} " + fields.map(mapped).joined(separator: " ") + " {"]
            var services = [[quote("")] + fields.map { "{path_" + $0 + "}" }]
            for rule in active where rule.kind == .service { services.append([quote(rule.service)] + values(rule)) }
            services.append(["default"] + defaults)
            lines += table(services) + ["    }", "", "    @denied expression `{backend} == \"\" || ({auth} != \"none\" && ({auth} != \"token\" || {expected_token} == \"\" || {header.X-App-Token} != {expected_token}))`"]
            if hasRewrite { lines += ["    @strip_path expression `\(frozen("path_mode")) == \"prefix\"`", "    @root_path expression `\(frozen("path_mode")) == \"root\"`"] }
            if removes.count > 1 { lines.append("    @strip_headers expression `\(frozen("remove")) == \"strip\"`") }
            if schemes.count > 1 { lines.append("    @tls_upstream expression `\(frozen("upstream_scheme")) == \"https\"`") }
            lines += ["", "    route {", "        log_name \(key)_access", "        log_append <X-Service {header.X-Service}", "        log_append <service {service}", "        respond @denied \"Unauthorized\" 401"]
            if hasMutation {
                lines.append("        vars {")
                // Freeze routing before rewriting; never retain Token in vars.
                for field in fields where !["auth", "expected_token", "service"].contains(field) { lines.append("            \(field) \(mapped(field))") }
                lines.append("        }")
            }
            if hasRewrite { lines += ["        uri @strip_path strip_prefix \(frozen("prefix"))", "        rewrite @root_path /"] }
            if removes != [false] && !removes.isEmpty {
                let matcher = removes.count > 1 ? "@strip_headers " : ""
                lines += ["        request_header \(matcher)-X-Service", "        request_header \(matcher)-X-App-Token"]
            }
            if schemes.contains("https") {
                let matcher = schemes.count > 1 ? "@tls_upstream " : ""
                lines += ["        reverse_proxy \(matcher)\(frozen("backend")) {", "            transport http {", "                tls", "            }", "        }"]
            }
            if schemes.contains("http") || schemes.isEmpty { lines.append("        reverse_proxy \(frozen("backend"))") }
            lines += ["    }", "}"]
        }

        return lines.joined(separator: "\n") + "\n"
    }
}

enum CaddyProxyDiff {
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
