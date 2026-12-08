import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum MihomoRuleType: String, CaseIterable, Identifiable, Sendable {
    case domain = "DOMAIN", suffix = "DOMAIN-SUFFIX", keyword = "DOMAIN-KEYWORD"
    case ipv4 = "IP-CIDR", ipv6 = "IP-CIDR6", sourceIP = "SRC-IP-CIDR"
    case destinationPort = "DST-PORT", sourcePort = "SRC-PORT", network = "NETWORK"
    case process = "PROCESS-NAME", ruleSet = "RULE-SET", geoIP = "GEOIP", geoSite = "GEOSITE", match = "MATCH"
    var id: Self { self }
    var title: String {
        switch self {
        case .domain: return "完整域名"
        case .suffix: return "域名后缀"
        case .keyword: return "域名关键词"
        case .ipv4: return "目标 IPv4 网段"
        case .ipv6: return "目标 IPv6 网段"
        case .sourceIP: return "来源 IP 网段"
        case .destinationPort: return "目标端口"
        case .sourcePort: return "来源端口"
        case .network: return "网络协议"
        case .process: return "进程名称"
        case .ruleSet: return "规则集引用"
        case .geoIP: return "IP 地区"
        case .geoSite: return "域名分类"
        case .match: return "兜底规则"
        }
    }
    var placeholder: String {
        switch self {
        case .domain, .suffix: return "example.com"
        case .keyword: return "example"
        case .ipv4, .sourceIP: return "192.168.0.0/16"
        case .ipv6: return "2001:db8::/32"
        case .destinationPort, .sourcePort: return "443 或 8000-9000"
        case .network: return "TCP"
        case .process: return "Safari"
        case .ruleSet: return "已配置规则集的名称"
        case .geoIP: return "CN"
        case .geoSite: return "cn"
        case .match: return ""
        }
    }
    var allowsNoResolve: Bool { [.ipv4, .ipv6, .geoIP].contains(self) }
}

struct MihomoRuleForm: Equatable, Sendable {
    var originalIndex: Int?
    var originalRule: String?
    var type = MihomoRuleType.suffix
    var payload = ""
    var target = ""
    var noResolve = false
    var position = 0

    init(document: MihomoGroupDocument) {
        target = document.names.first ?? "DIRECT"
        position = document.ruleValues.firstIndex(where: MihomoRuleEntry.isMatch) ?? document.ruleValues.count
    }
    init(rule: String, index: Int) throws {
        let parts = MihomoGroupDocument.ruleFields(rule)
        guard let first = parts.first, let type = MihomoRuleType(rawValue: first.uppercased()) else {
            throw MihomoFailure(message: "此复杂规则暂不支持表单编辑，原文会保留。可查看详情或删除草稿中的规则。")
        }
        let count = type == .match ? 2 : 3
        guard parts.count == count || (type.allowsNoResolve && parts.count == count + 1 && parts.last == "no-resolve") else {
            throw MihomoFailure(message: "此规则包含额外参数，暂不支持表单编辑；原文未改动。")
        }
        self.type = type; originalIndex = index; originalRule = rule; position = index
        payload = type == .match ? "" : type == .network ? parts[1].uppercased() : parts[1]
        target = parts[count - 1]; noResolve = parts.count > count
    }
    var preview: String {
        ([type.rawValue] + (type == .match ? [] : [payload]) + [target] + (noResolve && type.allowsNoResolve ? ["no-resolve"] : [])).joined(separator: ",")
    }
    func value(document: MihomoGroupDocument) throws -> String {
        guard document.ruleTargets.contains(target) else { throw MihomoFailure(message: "目标策略已不存在，请重新选择。") }
        let clean = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if type != .match {
            guard !clean.isEmpty, !clean.contains(","), !clean.contains("\n"), !clean.contains("\r") else {
                throw MihomoFailure(message: "匹配内容不能为空，不能包含逗号或换行。")
            }
        }
        switch type {
        case .domain, .suffix, .keyword:
            guard clean.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, !clean.contains(":"), !clean.contains("/") else {
                throw MihomoFailure(message: "请输入域名或关键词，不含协议、端口或空格。")
            }
        case .ipv4: _ = try MihomoRuleEntry.cidr(clean, ipv6: false)
        case .sourceIP: _ = try MihomoRuleEntry.cidr(clean, ipv6: clean.contains(":"))
        case .ipv6: _ = try MihomoRuleEntry.cidr(clean, ipv6: true)
        case .destinationPort, .sourcePort:
            let parts = clean.split(separator: "-", omittingEmptySubsequences: false)
            let ports = parts.compactMap { value -> Int? in
                guard value.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(value), (1...65535).contains(number) else { return nil }
                return number
            }
            guard (1...2).contains(parts.count), ports.count == parts.count, ports.first! <= ports.last! else {
                throw MihomoFailure(message: "端口填写 1–65535，范围例如 8000-9000。")
            }
        case .network:
            guard ["TCP", "UDP"].contains(clean.uppercased()) else { throw MihomoFailure(message: "网络协议须为 TCP 或 UDP。") }
        case .ruleSet:
            guard document.data["rule-providers"].object[clean] != nil else { throw MihomoFailure(message: "规则集未在当前配置中定义，请填写已有规则集名称。") }
        default: break
        }
        var normalized = self
        normalized.payload = type == .match ? "" : type == .network ? clean.uppercased() : clean
        if [.destinationPort, .sourcePort].contains(type) { normalized.payload = clean.split(separator: "-").compactMap { Int($0).map(String.init) }.joined(separator: "-") }
        return normalized.preview
    }
}

enum MihomoRuleEntry {
    static func isMatch(_ raw: String) -> Bool { MihomoGroupDocument.ruleFields(raw).first?.uppercased() == "MATCH" }
    static func title(_ raw: String) -> String {
        let parts = MihomoGroupDocument.ruleFields(raw)
        return isMatch(raw) ? "未匹配流量" : parts.count > 1 ? parts[1] : raw
    }
    static func detail(_ raw: String) -> String {
        let parts = MihomoGroupDocument.ruleFields(raw)
        let policy = MihomoGroupDocument.policyIndex(parts).map { parts[$0] } ?? "子规则"
        return (parts.first ?? "未知类型") + " → " + policy
    }
    static func cidr(_ text: String, ipv6: Bool) throws -> String {
        let pieces = text.split(separator: "/", omittingEmptySubsequences: false)
        let size = ipv6 ? 16 : 4, maxBits = size * 8
        guard pieces.count == 2, !pieces[1].isEmpty, pieces[1].utf8.allSatisfy({ (48...57).contains($0) }),
              let prefix = Int(pieces[1]), (0...maxBits).contains(prefix) else {
            throw MihomoFailure(message: "请填写有效的 IP 网段和掩码。")
        }
        var bytes = [UInt8](repeating: 0, count: size)
        let family = ipv6 ? AF_INET6 : AF_INET
        guard String(pieces[0]).withCString({ input in bytes.withUnsafeMutableBytes { inet_pton(family, input, $0.baseAddress) } }) == 1 else {
            throw MihomoFailure(message: "IP 地址无效，请检查每一段及地址类型。")
        }
        for i in bytes.indices {
            let bits = max(0, min(8, prefix - i * 8))
            bytes[i] &= bits == 0 ? 0 : UInt8(255 << (8 - bits) & 255)
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let written = bytes.withUnsafeBytes { inet_ntop(family, $0.baseAddress, &buffer, socklen_t(buffer.count)) }
        guard written != nil else { throw MihomoFailure(message: "无法解析 IP 网段。") }
        let address = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return address + "/" + String(prefix)
    }
}

struct MihomoRuleListEntry: Identifiable, Equatable, Sendable {
    let id: Int
    let raw: String
    let title: String
    let detail: String
    let isMatch: Bool
    let searchText: String
}

/// Parse each rule once per document change, never once per row per keystroke.
struct MihomoRuleSearchIndex: Sendable {
    let entries: [MihomoRuleListEntry]
    init(values: [String]) {
        let locale = Locale.current
        entries = values.enumerated().map { index, raw in
            let parts = MihomoGroupDocument.ruleFields(raw)
            let match = parts.first?.uppercased() == "MATCH"
            let title = match ? "未匹配流量" : parts.count > 1 ? parts[1] : raw
            let policy = MihomoGroupDocument.policyIndex(parts).map { parts[$0] } ?? "子规则"
            let detail = (parts.first ?? "未知类型") + " → " + policy
            return .init(id: index, raw: raw, title: title, detail: detail, isMatch: match,
                         searchText: (raw + "\n" + title + "\n" + detail).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale))
        }
    }
    func matching(_ query: String) -> [MihomoRuleListEntry] {
        let text = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return text.isEmpty ? entries : entries.filter { $0.searchText.contains(text) }
    }
}

extension MihomoGroupDocument {
    var ruleValues: [String] { data["rules"].array?.map(\.text) ?? [] }
    var ruleTargets: [String] { Array(Set(Array(Self.builtins) + names + nodes.map { $0["name"].text })).sorted() }
    private mutating func setRules(_ values: [String]) {
        var fields = data.object; fields["rules"] = .array(values.map(MihomoJSON.string)); data = .object(fields)
    }
    mutating func saveRule(_ form: MihomoRuleForm) throws {
        var values = ruleValues
        if let index = form.originalIndex {
            guard values.indices.contains(index), values[index] == form.originalRule else { throw MihomoFailure(message: "原规则已变化，请重新打开编辑。") }
            values.remove(at: index)
        }
        let value = try form.value(document: self)
        guard !values.contains(value) else { throw MihomoFailure(message: "存在相同规则，请检查匹配内容与目标策略。") }
        if form.type == .match {
            guard !values.contains(where: MihomoRuleEntry.isMatch) else { throw MihomoFailure(message: "已有兜底规则，请修改已有规则的目标策略。") }
            values.append(value)
        } else {
            let limit = values.firstIndex(where: MihomoRuleEntry.isMatch) ?? values.count
            guard (0...limit).contains(form.position) else { throw MihomoFailure(message: "插入位置无效；普通规则应位于兜底规则之前。") }
            values.insert(value, at: form.position)
        }
        setRules(values)
    }
    mutating func removeRule(at index: Int, expected: String) throws {
        var values = ruleValues
        guard values.indices.contains(index), values[index] == expected else { throw MihomoFailure(message: "规则已变化，请重新打开。") }
        guard !MihomoRuleEntry.isMatch(expected) || values.filter(MihomoRuleEntry.isMatch).count > 1 else {
            throw MihomoFailure(message: "保留唯一的兜底规则，可编辑它的目标策略。")
        }
        values.remove(at: index); setRules(values)
    }
    mutating func moveRules(from offsets: IndexSet, to destination: Int) throws {
        let values = ruleValues
        guard !offsets.isEmpty, offsets.allSatisfy({ values.indices.contains($0) }), (0...values.count).contains(destination),
              offsets.allSatisfy({ !MihomoRuleEntry.isMatch(values[$0]) }) else { throw MihomoFailure(message: "兜底规则固定末尾，不能移动。") }
        let moved = offsets.sorted().map { values[$0] }
        var remaining = values.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let insertion = destination - offsets.filter { $0 < destination }.count
        let limit = remaining.firstIndex(where: MihomoRuleEntry.isMatch) ?? remaining.count
        guard (0...limit).contains(insertion) else { throw MihomoFailure(message: "普通规则不能移到兜底规则之后。") }
        remaining.insert(contentsOf: moved, at: insertion); setRules(remaining)
    }
}
