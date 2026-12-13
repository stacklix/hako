import Foundation

struct CaddyImportPlan {
    let document: CaddyProxyDocument
    let configuration: CaddyProxyConfiguration
    let retained: [String]
    let notices: [String]
    var ruleCount: Int { configuration.sites.reduce(0) { $0 + $1.rules.count } }
    var proposed: String { get throws { try document.generated(configuration) } }
    var difference: String { get throws { CaddyProxyDiff.text(old: document.source, new: try proposed) } }
}

// Intentionally a closed, reviewable subset of the Caddyfile grammar. It does
// not execute imports, expand environment variables or guess unsupported rules.
enum CaddyFileImporter {
    typealias Node = CaddyFileSyntax.Node
    typealias Parser = CaddyFileSyntax.Parser
    static func lex(_ source: String) throws -> [CaddyFileSyntax.Token] { try CaddyFileSyntax.lex(source) }

    private struct Unsupported: Error { let reason: String }

    static func plan(source: String) throws -> CaddyImportPlan {
        guard source.utf8.count <= 131_072 else { throw CaddyProxyError("Caddyfile 超过 128 KB，无法导入。") }
        let input = try stripEmptyMarkers(source)
        var parser = Parser(tokens: try lex(input))
        let nodes = try parser.nodes(nested: false)
        var removals: [Range<Int>] = []
        var sites: [CaddyProxySite] = [], retained: [String] = [], notices: [String] = []
        var globals = 0, accessLogs = 0
        var trustedProxyServers: [CaddyTrustedProxyServer]?
        var globalOptions: String?
        for node in nodes {
            if node.words.isEmpty {
                globals += 1
                guard globals == 1 else { throw CaddyProxyError("存在多个全局块，无法安全接管。") }
                globalOptions = try CaddyProxyDocument.validateGlobalOptions(String(decoding: Array(input.utf8)[node.start..<node.end], as: UTF8.self))
                trustedProxyServers = try? CaddyMapParser.trustedProxyServers(node)
                removals.append(node.start..<node.end)
            } else if node.words == ["(access_log)"] {
                accessLogs += 1
                guard accessLogs == 1, isAccessLog(node) else { throw CaddyProxyError("现有 access_log snippet 与受支持的日志模板不同，无法自动合并，尚未修改文件。") }
                removals.append(node.start..<node.end)
            } else if node.words.first?.hasPrefix("(") == true || node.words.first?.hasPrefix("&(") == true {
                retained.append("第 \(node.line) 行：其他 snippet / 命名路由，原样保留。")
            } else if node.children != nil {
                do {
                    let result = try site(node, source: input)
                    sites += result.sites; notices += result.notices
                    removals.append(node.start..<node.end)
                } catch let issue as Unsupported {
                    retained.append("第 \(node.line) 行：\(issue.reason)；整个站点原样保留。")
                } catch {
                    retained.append("第 \(node.line) 行：站点参数超出结构化配置支持范围；整个站点原样保留。")
                }
            } else {
                // A top-level import can expand global options or another
                // access_log definition; retaining it could invalidate ownership.
                throw CaddyProxyError("第 \(node.line) 行存在顶层指令或外部 import，无法可靠确认其配置归属，尚未修改文件。")
            }
        }
        guard !sites.isEmpty else { throw CaddyProxyError((retained.first.map { $0 + "\n" } ?? "") + "没有可完整导入的反向代理站点。支持单个 reverse_proxy、route 中的有序 handle，以及字面路径和 Header 条件；文件未修改。") }
        let imported = CaddyProxyConfiguration(sites: sites, trustedProxyServers: trustedProxyServers, globalOptions: globalOptions)
        let config = try imported.applyingRuleDefaults().validated()
        let rules = sites.flatMap(\.rules)
        if rules.contains(where: { $0.kind == .path && $0.requiresToken }) {
            notices.append("路径规则无需 Token；导入并应用后将移除原路径 Token 条件。")
        }
        if rules.contains(where: { !$0.removeMatchHeaders }) {
            notices.append("导入并应用后，转发请求会移除 X-App-Id 和 X-App-Token。")
        }
        let bytes = Array(input.utf8)
        var remainder: [UInt8] = [], offset = 0
        for range in removals.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            remainder += bytes[offset..<range.lowerBound]; offset = range.upperBound
        }
        remainder += bytes[offset...]
        let remainderText = String(decoding: remainder, as: UTF8.self)
        // Validate the hand-written remainder before it becomes part of a plan.
        let document = try CaddyProxyDocument(importing: source, remainder: remainderText)
        _ = try document.generated(config)
        notices += ["未命中请求统一返回 401 Unauthorized；请核对完整差异。", "导入后改为 App ID 优先：仅无 X-App-Id 时匹配路径；未知 App ID 或认证失败直接 401，不再尝试后续规则。请核对行为变化。", "导入站点的日志改用 Hako 稳定名称，过滤 Token 与默认敏感 Header，允许记录 X-App-Id。", "已导入站点将重新生成，其内部格式和注释不再保留；未导入的块按原始字节保留。"]
        return CaddyImportPlan(document: document, configuration: config, retained: retained, notices: Array(Set(notices)).sorted())
    }

    private static func stripEmptyMarkers(_ source: String) throws -> String {
        let lines = source.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let indexes = trimmed.indices.filter { trimmed[$0].hasPrefix("# hako:") }
        guard !indexes.isEmpty else { return source }
        let flags = indexes.filter { trimmed[$0] == CaddyProxyDocument.marker }
        guard flags.count == 1 else { throw CaddyProxyError("已有 Hako 标记重复或版本不支持，不能通过导入修复或覆盖。") }
        if indexes.count == 1 { return lines.enumerated().filter { $0.offset != flags[0] }.map(\.element).joined(separator: "\n") }
        let begins = indexes.filter { trimmed[$0] == CaddyProxyDocument.begin }, ends = indexes.filter { trimmed[$0] == CaddyProxyDocument.end }
        guard indexes.count == 3, begins.count == 1, ends.count == 1,
              begins[0] < ends[0], !(begins[0]...ends[0]).contains(flags[0]),
              trimmed[(begins[0]+1)..<ends[0]].allSatisfy(\.isEmpty) else {
            throw CaddyProxyError("已有管理区域非空、标记不完整或包含结构化配置。请使用现有反向代理入口，导入不会覆盖该区域。")
        }
        return lines.enumerated().filter { !indexes.contains($0.offset) }.map(\.element).joined(separator: "\n")
    }

    private static func isAccessLog(_ node: Node) -> Bool {
        guard let children = node.children, children.count == 1,
              children[0].words == ["log", "{args[0]}"], let entries = children[0].children, entries.count == 3 else { return false }
        guard entries.filter({ $0.words == ["no_hostname"] && $0.children == nil }).count == 1,
              let output = entries.first(where: { $0.words == ["output", "file", "/data/logs/{args[0]}.log"] })?.children,
              output.count == 4, Set(output.map { $0.words.joined(separator: " ") }) == Set(["mode 0644", "roll_size 20mb", "roll_keep 5", "roll_keep_for 168h"]), output.allSatisfy({ $0.children == nil }),
              let format = entries.first(where: { $0.words == ["format", "filter"] })?.children,
              format.count == 2, format.contains(where: { $0.words == ["wrap", "json"] && $0.children == nil }),
              let filters = format.first(where: { $0.words == ["fields"] })?.children else { return false }
        let defaults = Set(CaddyProxyConfiguration().protectedRequestHeaders.map { "request>headers>" + $0 } + ["resp_headers>Set-Cookie"])
        return filters.allSatisfy {
            $0.children == nil && $0.words.count == 2 && $0.words[1] == "delete" && defaults.contains($0.words[0])
        }
    }

    private static func site(_ node: Node, source: String) throws -> (sites: [CaddyProxySite], notices: [String]) {
        guard let body = node.children else { throw Unsupported(reason: "站点缺少块") }
        if body.contains(where: { $0.words.first == "map" }) {
            let bytes = Array(source.utf8)
            let text = String(decoding: bytes[node.start..<node.end], as: UTF8.self)
            return ([try CaddyMapParser.standaloneSite(text)], [])
        }
        let addresses = node.words.flatMap { $0.split(separator: ",").map(String.init) }
        guard !addresses.isEmpty else { throw Unsupported(reason: "缺少监听地址") }
        for address in addresses { try CaddyProxyValidation.listen(address) }
        var matchers: [String: CaddyProxyMatch] = [:], handlers: [Node] = []
        var route: Node?, notices: [String] = []
        for child in body {
            if let first = child.words.first, first.hasPrefix("@") {
                guard child.words.count == 1, matchers[first] == nil, let contents = child.children else { throw Unsupported(reason: "存在无法识别或重复的命名匹配器") }
                matchers[first] = try match(contents, notices: &notices)
            } else if child.words == ["route"] {
                guard route == nil, let children = child.children else { throw Unsupported(reason: "存在多个 route 或无效 route") }
                route = child; handlers += children
            } else if child.words.first == "import" {
                guard child.children == nil, child.words.count == 3, child.words[1] == "access_log" else { throw Unsupported(reason: "使用自定义 import，无法确认展开内容") }
            } else { handlers.append(child) }
        }
        if route != nil {
            let outside = body.filter { $0.words.first?.hasPrefix("@") != true && $0.words != ["route"] && $0.words.first != "import" }
            guard outside.isEmpty else { throw Unsupported(reason: "route 外还有处理指令，无法可靠保持执行顺序") }
        }
        let conditional = handlers.filter { ["handle", "handle_path"].contains($0.words.first ?? "") && $0.words.count > 1 }
        if route == nil && conditional.count > 1 { throw Unsupported(reason: "多条 handle 未被 route 包裹，无法保证原有自动排序") }
        var rules: [CaddyProxyRule] = [], hasFallback = false
        // Outside route Caddy sorts an unqualified handle after matched handles.
        if route == nil { handlers.sort { ($0.words == ["handle"] ? 1 : 0) < ($1.words == ["handle"] ? 1 : 0) } }
        for handler in handlers {
            if handler.words.first == "reverse_proxy", handler.children == nil {
                guard handlers.count == 1, handler.words.count == 2 else { throw Unsupported(reason: "多个裸 reverse_proxy 或代理参数不受支持") }
                var rule = CaddyProxyRule(name: "转发规则 \(rules.count + 1)")
                rule.match.pathMode = .any; rule.match.path = ""; rule.removeMatchHeaders = false
                rule.upstream = try upstream(handler.words[1]); rules.append(rule)
                continue
            }
            guard ["handle", "handle_path"].contains(handler.words.first ?? ""), handler.words.count <= 2, let children = handler.children else {
                throw Unsupported(reason: "包含结构化规则不支持的处理指令")
            }
            let is401 = children.filter { $0.words == ["respond", "Unauthorized", "401"] && $0.children == nil }.count == 1
            let only401AndLog = children.allSatisfy { $0.children == nil && ($0.words == ["respond", "Unauthorized", "401"] || ($0.words.count == 2 && $0.words.first == "log_name")) }
            if handler.words == ["handle"], is401, only401AndLog {
                guard !hasFallback else { throw Unsupported(reason: "存在重复兜底规则") }; hasFallback = true; continue
            }
            guard !hasFallback else { throw Unsupported(reason: "兜底后仍有处理规则，无法保持语义") }
            var rule = CaddyProxyRule(name: "转发规则 \(rules.count + 1)")
            rule.match.pathMode = .any; rule.match.path = ""; rule.removeMatchHeaders = false
            if handler.words.count == 2 {
                if handler.words[1].hasPrefix("@") {
                    guard handler.words[0] == "handle", let matcher = matchers[handler.words[1]] else { throw Unsupported(reason: "引用未知匹配器或 handle_path 使用命名匹配器") }
                    rule.match = matcher
                } else { rule.match = try path([handler.words[1]], notices: &notices) }
            }
            if handler.words[0] == "handle_path" {
                guard rule.match.pathMode == .prefix else { throw Unsupported(reason: "handle_path 不是目录前缀") }; rule.stripPrefix = true
            }
            var removed: [String] = [], proxy = false, stripped = rule.stripPrefix
            for entry in children {
                guard entry.children == nil else { throw Unsupported(reason: "上游或处理指令包含自定义子配置") }
                switch entry.words.first {
                case "reverse_proxy":
                    guard !proxy, entry.words.count == 2 else { throw Unsupported(reason: "存在多个上游或额外代理参数") }
                    rule.upstream = try upstream(entry.words[1]); proxy = true
                case "uri":
                    guard !stripped, entry.words == ["uri", "strip_prefix", rule.match.path], rule.match.pathMode == .prefix else { throw Unsupported(reason: "存在无法表达的 URI 改写") }
                    rule.stripPrefix = true; stripped = true
                case "request_header":
                    guard entry.words.count == 2, entry.words[1].hasPrefix("-") else { throw Unsupported(reason: "请求 Header 包含非删除操作") }
                    removed.append(String(entry.words[1].dropFirst()).lowercased())
                case "log_name":
                    guard entry.words.count == 2 else { throw Unsupported(reason: "自定义日志选择不受支持") }
                default: throw Unsupported(reason: "规则包含无法表达的处理指令")
                }
            }
            guard proxy else { throw Unsupported(reason: "规则不是反向代理") }
            if !removed.isEmpty {
                guard Set(removed) == Set(rule.match.headers.map { $0.name.lowercased() }) else { throw Unsupported(reason: "只删除部分匹配 Header 或删除了额外 Header") }
                rule.removeMatchHeaders = true
            }
            try rule.validate(); rules.append(rule)
        }
        guard !rules.isEmpty else { throw Unsupported(reason: "没有可导入的反向代理规则") }
        let sites = addresses.map { CaddyProxySite(name: $0, listen: $0, rules: rules) }
        return (sites, notices)
    }

    private static func match(_ nodes: [Node], notices: inout [String]) throws -> CaddyProxyMatch {
        var result = CaddyProxyMatch(pathMode: .any, path: ""), hadPath = false
        for node in nodes {
            guard node.children == nil else { throw Unsupported(reason: "匹配条件含有自定义子块") }
            switch node.words.first {
            case "path":
                guard !hadPath else { throw Unsupported(reason: "重复路径条件无法表达") }; hadPath = true
                let headers = result.headers; result = try path(Array(node.words.dropFirst()), notices: &notices); result.headers = headers
            case "header":
                guard node.words.count == 3, !node.words[2].contains("*") else { throw Unsupported(reason: "Header 通配符或多值匹配不受支持") }
                result.headers.append(.init(name: node.words[1], value: node.words[2]))
            default: throw Unsupported(reason: "包含方法、正则或其他无法表达的匹配条件")
            }
        }
        return result
    }

    private static func path(_ values: [String], notices: inout [String]) throws -> CaddyProxyMatch {
        if values == ["/*"] || values == ["*"] { return .init(pathMode: .any, path: "") }
        if values.count == 2 {
            let paths = values.sorted { $0.count < $1.count }
            if paths[1] == paths[0] + "/*", !paths[0].contains("*") { return .init(pathMode: .prefix, path: paths[0]) }
        }
        guard values.count == 1, let value = values.first else { throw Unsupported(reason: "路径集合无法表达") }
        if value.hasSuffix("/*"), value.count > 2 {
            let prefix = String(value.dropLast(2)); guard !prefix.contains("*") else { throw Unsupported(reason: "路径通配符无法表达") }
            notices.append("部分 /路径/* 条件将转换为目录前缀，并额外匹配路径本身；请逐条核对。")
            return .init(pathMode: .prefix, path: prefix)
        }
        guard !value.contains("*") else { throw Unsupported(reason: "路径通配符无法保持目录边界") }
        return .init(pathMode: .exact, path: value)
    }

    private static func upstream(_ value: String) throws -> CaddyProxyUpstream {
        let address = value.contains("://") ? value : "http://" + value
        guard let url = URLComponents(string: address), let scheme = url.scheme, let rawHost = url.host,
              url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil, url.fragment == nil else { throw Unsupported(reason: "上游地址或协议无法表达") }
        let host = rawHost.hasPrefix("[") ? String(rawHost.dropFirst().dropLast()) : rawHost
        guard ["http", "https"].contains(scheme), let port = url.port else { throw Unsupported(reason: "上游需要显式 http/https 端口") }
        return .init(scheme: scheme, host: host, port: port)
    }

}
