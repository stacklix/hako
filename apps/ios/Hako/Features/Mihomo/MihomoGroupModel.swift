import Foundation

enum MihomoGroupType: String, CaseIterable, Identifiable, Sendable {
    case select, urlTest = "url-test", fallback, loadBalance = "load-balance"
    var id: String { rawValue }
    var title: String {
        switch self { case .select: return "手动选择"; case .urlTest: return "自动测速"; case .fallback: return "故障转移"; case .loadBalance: return "负载均衡" }
    }
    var detail: String {
        switch self {
        case .select: return "手动选择一个成员作为出口。"
        case .urlTest: return "定时检测延迟，自动选择可用的低延迟节点。"
        case .fallback: return "按成员顺序选择首个可用节点；固定成员可调整回退顺序。"
        case .loadBalance: return "按选定策略，将连接分配到多个可用节点。"
        }
    }
}

struct MihomoGroupForm: Equatable, Sendable {
    var originalName: String?
    var original: MihomoJSON = .object([:])
    var name = ""
    var type = MihomoGroupType.urlTest
    // Existing sources (including use/include-all) are preserved unless explicitly changed.
    var source = "all"
    var keywordMode = true
    var include = ""
    var exclude = ""
    var excludeTypes = ""
    var members: [String] = []
    var filtersFixedMembers = false
    var url = "https://www.gstatic.com/generate_204"
    var interval = "300"
    var timeout = "5000"
    var tolerance = "50"
    var lazy = true
    var strategy = "consistent-hashing"

    init() { }
    init(_ raw: MihomoJSON) throws {
        guard let type = MihomoGroupType(rawValue: raw["type"].text) else {
            throw MihomoFailure(message: "此分组类型暂不支持表单编辑，原配置未改动。")
        }
        original = raw; originalName = raw["name"].text; name = raw["name"].text; self.type = type
        keywordMode = false
        source = "existing"
        include = raw["filter"].text; exclude = raw["exclude-filter"].text; excludeTypes = raw["exclude-type"].text
        members = raw["proxies"].array?.map(\.text) ?? []
        if !raw["url"].text.isEmpty { url = raw["url"].text }
        if raw["interval"].int != nil { interval = raw["interval"].text }
        if raw["timeout"].int != nil { timeout = raw["timeout"].text }
        if raw["tolerance"].int != nil { tolerance = raw["tolerance"].text }
        lazy = raw["lazy"] != .bool(false)
        if !raw["strategy"].text.isEmpty { strategy = raw["strategy"].text }
    }
    private func pattern(_ value: String) -> String {
        guard keywordMode, !value.isEmpty else { return value }
        let parts = value.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "`", with: "\\x60") }
        return parts.isEmpty ? "" : "(?i)" + parts.joined(separator: "|")
    }
    // Change the representation together with the mode, so a saved regex never becomes
    // literal keyword text (for example, matching the characters "(?i)美国").
    mutating func setKeywordMode(_ enabled: Bool) throws {
        guard enabled != keywordMode else { return }
        let nextInclude = try enabled ? Self.keywords(from: include) : pattern(include)
        let nextExclude = try enabled ? Self.keywords(from: exclude) : pattern(exclude)
        include = nextInclude; exclude = nextExclude; keywordMode = enabled
    }
    private static func keywords(from pattern: String) throws -> String {
        guard !pattern.isEmpty else { return "" }
        let text = pattern.hasPrefix("(?i)") ? String(pattern.dropFirst(4)) : pattern
        var parts: [String] = [], current = ""
        var index = text.startIndex
        func unsupported() -> MihomoFailure {
            MihomoFailure(message: "当前正则无法转换为关键词。请继续使用正则，或先清空名称规则再切换；原规则已保留。")
        }
        func appendPart() throws {
            guard !current.isEmpty, current == current.trimmingCharacters(in: .whitespacesAndNewlines),
                  !current.contains(","), !current.contains("，"), !current.contains("\n") else { throw unsupported() }
            parts.append(current); current = ""
        }
        while index < text.endIndex {
            let char = text[index]; index = text.index(after: index)
            if char == "\\" {
                guard index < text.endIndex else { throw unsupported() }
                if text[index...].hasPrefix("x60") {
                    current.append("`"); index = text.index(index, offsetBy: 3)
                } else {
                    let escaped = text[index]
                    guard "\\.*+?()[]{}^$|/-# ".contains(escaped) else { throw unsupported() }
                    current.append(escaped); index = text.index(after: index)
                }
            } else if char == "|" || char == "`" {
                try appendPart()
            } else {
                guard !".*+?()[]{}^$".contains(char) else { throw unsupported() }
                current.append(char)
            }
        }
        try appendPart()
        return parts.joined(separator: ",")
    }
    func selectedFixedMembers() throws -> [String] {
        guard filtersFixedMembers else { return members }
        let include = try Self.regex(pattern(include))
        guard let include else { return members }
        return members.filter { name in
            include.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
    }
    func value() throws -> MihomoJSON {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.contains(","), !cleanName.contains("\n") else {
            throw MihomoFailure(message: "分组名称不能为空，且不能包含逗号或换行。")
        }
        var fields = original.object
        fields["name"] = .string(cleanName); fields["type"] = .string(type.rawValue)
        fields["proxies"] = .array(try selectedFixedMembers().map(MihomoJSON.string))
        if source != "existing" {
            for key in ["include-all", "include-all-proxies", "include-all-providers", "use"] { fields[key] = nil }
            if source == "all" { fields["include-all-proxies"] = .bool(true) }
        }
        for (key, value) in [("filter", pattern(include)), ("exclude-filter", pattern(exclude)), ("exclude-type", excludeTypes)] {
            if value.isEmpty { fields[key] = nil } else { fields[key] = .string(value) }
        }
        _ = try Self.regex(fields["filter"]?.text ?? "")
        _ = try Self.regex(fields["exclude-filter"]?.text ?? "")
        if original["type"].text != type.rawValue {
            for key in ["url", "interval", "timeout", "tolerance", "lazy", "strategy"] { fields[key] = nil }
        }
        if type != .select {
            guard let parsed = URLComponents(string: url), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
                  parsed.host?.isEmpty == false, parsed.user == nil, parsed.password == nil else {
                throw MihomoFailure(message: "请填写有效的 HTTP(S) 健康检查 URL，不含账号密码。")
            }
            func integer(_ text: String, _ label: String, zero: Bool = false) throws -> MihomoJSON {
                guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text),
                      value >= (zero ? 0 : 1), value <= 86_400_000 else { throw MihomoFailure(message: label + "须为有效整数。") }
                return .number(Double(value))
            }
            fields["url"] = .string(url)
            fields["interval"] = try integer(interval, "检测间隔", zero: true)
            fields["timeout"] = try integer(timeout, "超时时间")
            fields["lazy"] = .bool(lazy)
            if type == .urlTest { fields["tolerance"] = try integer(tolerance, "切换容差", zero: true) }
            if type == .loadBalance {
                guard ["consistent-hashing", "round-robin", "sticky-sessions"].contains(strategy) else { throw MihomoFailure(message: "负载均衡策略无效。") }
                fields["strategy"] = .string(strategy)
            }
        }
        return .object(fields)
    }
    static func regex(_ text: String) throws -> NSRegularExpression? {
        guard !text.isEmpty else { return nil }
        let alternatives = text.components(separatedBy: "`")
        let pattern = alternatives.count == 1 ? text : alternatives.map { "(?:" + $0 + ")" }.joined(separator: "|")
        guard text.utf16.count <= 1024, let value = try? NSRegularExpression(pattern: pattern) else {
            throw MihomoFailure(message: "筛选正则无效或当前本机预览不支持，请检查表达式。服务端校验为最终依据。")
        }
        return value
    }
}

struct MihomoGroupReference: Identifiable, Equatable, Sendable {
    let section: String
    let location: String
    var id: String { section + ":" + location }
}

struct MihomoGroupDocument: Codable, Equatable, Sendable {
    var data: MihomoJSON
    static let builtins: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL"]
    var groups: [MihomoJSON] { data["proxy-groups"].array ?? [] }
    var nodes: [MihomoJSON] { data["proxies"].array ?? [] }
    var names: [String] { groups.map { $0["name"].text } }
    var memberNames: [String] { ["DIRECT", "REJECT"] + names + nodes.map { $0["name"].text } }
    func hasProviders(_ group: MihomoJSON) -> Bool {
        group["include-all"].flag || group["include-all-providers"].flag || !(group["use"].array ?? []).isEmpty
    }
    func preview(_ group: MihomoJSON) throws -> [String] {
        let include = try MihomoGroupForm.regex(group["filter"].text), exclude = try MihomoGroupForm.regex(group["exclude-filter"].text)
        let types = Set(group["exclude-type"].text.lowercased().split(separator: "|").map(String.init))
        func matches(_ regex: NSRegularExpression?, _ name: String) -> Bool { regex?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil }
        var values = group["proxies"].array?.map(\.text) ?? []
        if group["include-all"].flag || group["include-all-proxies"].flag {
            values += nodes.filter { node in
                let name = node["name"].text
                return (include == nil || matches(include, name)) && !matches(exclude, name)
                    && !types.contains(Self.adapterType(node["type"].text))
            }.map { $0["name"].text }.sorted()
        }
        var seen = Set<String>()
        return values.filter { name in
            let nodeType = nodes.first(where: { $0["name"].text == name })?["type"].text
            let groupType = groups.first(where: { $0["name"].text == name })?["type"].text
            let type = nodeType.map(Self.adapterType) ?? groupType.map {
                ["select": "selector", "url-test": "urltest", "fallback": "fallback", "load-balance": "loadbalance"][$0] ?? $0.lowercased()
            } ?? name.lowercased()
            return !matches(exclude, name) && !types.contains(type) && seen.insert(name).inserted
        }
    }
    static func adapterType(_ configType: String) -> String {
        ["ss": "shadowsocks", "ssr": "shadowsocksr", "http": "http", "socks5": "socks5" ][configType.lowercased()] ?? configType.lowercased()
    }
    mutating func save(_ form: MihomoGroupForm) throws {
        let value = try form.value(), name = value["name"].text
        guard !Self.builtins.contains(name), !nodes.contains(where: { $0["name"].text == name }),
              !groups.contains(where: { $0["name"].text == name && name != form.originalName }) else {
            throw MihomoFailure(message: "名称已被节点、分组或内置策略使用。")
        }
        if let old = form.originalName, !names.contains(old) { throw MihomoFailure(message: "原分组已不存在，请重新打开。") }
        var next = self
        if let old = form.originalName, old != name { next.replaceReferences(old, with: name) }
        var values = next.groups
        if let index = values.firstIndex(where: { $0["name"].text == form.originalName }) { values[index] = value }
        else { values.append(value) }
        var fields = next.data.object; fields["proxy-groups"] = .array(values); next.data = .object(fields)
        let candidates = try next.preview(value)
        guard next.hasProviders(value) || !candidates.isEmpty else { throw MihomoFailure(message: "分组没有成员，请调整筛选规则或添加固定成员。") }
        try next.validateCycles()
        self = next
    }
    mutating func remove(_ name: String, replacement: String?) throws {
        guard names.contains(name) else { throw MihomoFailure(message: "分组已不存在。") }
        let references = references(to: name)
        if !references.isEmpty {
            guard let replacement, replacement != name, memberNames.contains(replacement) else { throw MihomoFailure(message: "分组仍被引用，请选择替代分组或策略。") }
        }
        var next = self
        if let replacement { next.replaceReferences(name, with: replacement) }
        var fields = next.data.object; fields["proxy-groups"] = .array(next.groups.filter { $0["name"].text != name }); next.data = .object(fields)
        try next.validateCycles()
        self = next
    }
    func validateCycles() throws {
        let map = Dictionary(groups.map { ($0["name"].text, $0["proxies"].array?.map(\.text) ?? []) }, uniquingKeysWith: { first, _ in first })
        var stack = Set<String>(), done = Set<String>()
        func visit(_ name: String) throws {
            guard let members = map[name], !done.contains(name) else { return }
            guard stack.insert(name).inserted else { throw MihomoFailure(message: "分组引用形成循环，请调整固定成员或替代分组。") }
            for member in members { try visit(member) }
            stack.remove(name); done.insert(name)
        }
        for name in names { try visit(name) }
    }
    // Split only top-level commas: logical rules contain nested expressions.
    static func ruleFields(_ rule: String) -> [String] {
        var fields: [String] = [], current = "", depth = 0, quote: Character?, escaped = false
        for char in rule {
            if escaped { current.append(char); escaped = false; continue }
            if char == "\\" { current.append(char); escaped = true; continue }
            if let q = quote { current.append(char); if q == char { quote = nil }; continue }
            if char == "\"" || char == "'" { quote = char }
            if "([{".contains(char) { depth += 1 }
            if ")]}".contains(char) { depth = max(0, depth - 1) }
            if char == ",", depth == 0 { fields.append(current.trimmingCharacters(in: .whitespaces)); current = "" }
            else { current.append(char) }
        }
        fields.append(current.trimmingCharacters(in: .whitespaces)); return fields
    }
    static func policyIndex(_ fields: [String]) -> Int? {
        guard let type = fields.first?.uppercased(), type != "SUB-RULE" else { return nil }
        let index = type == "MATCH" ? 1 : 2
        return fields.indices.contains(index) ? index : nil
    }
    func references(to name: String) -> [MihomoGroupReference] {
        var found: [MihomoGroupReference] = []
        _ = transformReferences(data, path: [], name: name, replacement: nil, found: &found)
        return found
    }
    private mutating func replaceReferences(_ name: String, with replacement: String) {
        var found: [MihomoGroupReference] = []
        data = transformReferences(data, path: [], name: name, replacement: replacement, found: &found)
    }
    private func transformReferences(_ value: MihomoJSON, path: [String], name: String, replacement: String?, found: inout [MihomoGroupReference]) -> MihomoJSON {
        func reference(_ location: [String]) { found.append(.init(section: location.first ?? "配置", location: location.joined(separator: " / "))) }
        if let array = value.array {
            return .array(array.enumerated().map { index, item in
                let location = path + [String(index)]
                if path.first == "proxy-groups", path.last == "proxies", item == .string(name) {
                    reference(location); return replacement.map(MihomoJSON.string) ?? item
                }
                if path.first == "rules" || (path.first == "sub-rules" && path.count == 2) {
                    var parts = Self.ruleFields(item.text)
                    if let i = Self.policyIndex(parts), parts[i] == name {
                        reference(location); if let replacement { parts[i] = replacement; return .string(parts.joined(separator: ",")) }
                    }
                    return item
                }
                return transformReferences(item, path: location, name: name, replacement: replacement, found: &found)
            })
        }
        if case .object(let fields) = value {
            var next = fields
            for (key, child) in fields {
                let location = path + [key]
                let proxySection = ["proxy-providers", "rule-providers", "listeners", "tunnels"].contains(path.first ?? "")
                if (key == "dialer-proxy" || (key == "proxy" && proxySection)), child == .string(name) {
                    reference(location); if let replacement { next[key] = .string(replacement) }
                } else { next[key] = transformReferences(child, path: location, name: name, replacement: replacement, found: &found) }
            }
            return .object(next)
        }
        return value
    }
}

struct MihomoGroupDraft: Codable, Equatable, Sendable {
    var profileID: String
    var profileName: String
    var revision: String
    var source: String
    var document: MihomoGroupDocument
    var changes: [String] = []
}
