import Foundation

struct MihomoGroupApplyVerification: Sendable {
    let beforeKernel: MihomoJSON
    let rules: MihomoRuleVerification?
}

/// /rules reports compiled rule names/payloads rather than YAML expressions.
/// Reuse the verified pre-write runtime representation for retained predicates;
/// derive new simple predicates, then verify the full ordered runtime snapshot.
struct MihomoRuleVerification: Sendable {
    struct Signature: Equatable, Sendable {
        var type: String
        var payload: String
        var target: String
        init(_ value: MihomoJSON) throws {
            guard !value["type"].text.isEmpty, case .string = value["payload"], case .string = value["proxy"] else {
                throw MihomoFailure(message: "运行规则响应格式无效，尚未提交修改。")
            }
            type = Self.normalize(value["type"].text); payload = value["payload"].text; target = value["proxy"].text
            payload = Self.normalizedPayload(payload, type: type)
        }
        init(type: String, payload: String, target: String) {
            self.type = Self.normalize(type); self.payload = Self.normalizedPayload(payload, type: self.type); self.target = target
        }
        private static func normalize(_ type: String) -> String {
            let value = type.lowercased().replacingOccurrences(of: "-", with: "")
            return value == "ipcidr6" ? "ipcidr" : value == "subrule" ? "subrules" : value
        }
        private static func normalizedPayload(_ payload: String, type: String) -> String {
            if ["domain", "domainsuffix", "domainkeyword", "geosite", "geoip", "network"].contains(type) { return payload.lowercased() }
            if ["ipcidr", "srcipcidr"].contains(type), let cidr = try? MihomoRuleEntry.cidr(payload, ipv6: payload.contains(":")) { return cidr }
            return payload
        }
    }
    let expected: [Signature]
    init(original: [String], intended: [String], runtime: [MihomoJSON]) throws {
        guard original.count == runtime.count else { throw MihomoFailure(message: "配置编辑内容与运行规则数量不一致，请核对当前配置后重试；未提交修改。") }
        let previous = try runtime.map(Signature.init)
        func predicate(_ raw: String) -> String {
            var parts = MihomoGroupDocument.ruleFields(raw)
            if let index = MihomoGroupDocument.policyIndex(parts) { parts[index] = "" }
            return parts.joined(separator: ",")
        }
        var known: [String: Signature] = [:]
        for (index, raw) in original.enumerated() {
            let key = predicate(raw), value = previous[index]
            let parts = MihomoGroupDocument.ruleFields(raw)
            let source: Signature
            if let form = try? MihomoRuleForm(rule: raw, index: index) {
                source = Signature(type: form.type.rawValue, payload: form.type == .match ? "" : form.payload, target: form.target)
            } else {
                source = Signature(type: parts.first ?? "", payload: value.payload,
                    target: MihomoGroupDocument.policyIndex(parts).map { parts[$0] } ?? value.target)
            }
            guard source == value else { throw MihomoFailure(message: "配置编辑内容与当前运行规则不一致，请核对后重试；未提交修改。") }
            if let existing = known[key], (existing.type != value.type || existing.payload != value.payload) {
                throw MihomoFailure(message: "相同规则条件的运行表示不一致，请核对配置；未提交修改。")
            }
            known[key] = value
        }
        expected = try intended.map { raw in
            let parts = MihomoGroupDocument.ruleFields(raw)
            if var inherited = known[predicate(raw)] {
                if let index = MihomoGroupDocument.policyIndex(parts) { inherited.target = parts[index] }
                return inherited
            }
            let form = try MihomoRuleForm(rule: raw, index: 0)
            return Signature(type: form.type.rawValue, payload: form.type == .match ? "" : form.payload, target: form.target)
        }
    }
    func matches(_ runtime: [MihomoJSON]) -> Bool { (try? runtime.map(Signature.init)) == expected }
}
