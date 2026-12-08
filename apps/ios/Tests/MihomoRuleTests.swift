import Foundation

@main struct MihomoRuleTests {
    static func decode(_ text: String) throws -> MihomoJSON { try JSONDecoder().decode(MihomoJSON.self, from: Data(text.utf8)) }
    static func fails(_ action: () throws -> Void) { do { try action(); preconditionFailure("Expected rejection") } catch { } }
    static func runtime(_ type: String, _ payload: String, _ target: String) -> MihomoJSON { .fields(["type": type, "payload": payload, "proxy": target]) }
    static func main() throws {
        let searchable = (0..<10000).map { "DOMAIN,node-\($0).example,\($0.isMultiple(of: 2) ? "Proxy" : "DIRECT")" } + ["MATCH,DIRECT"]
        let index = MihomoRuleSearchIndex(values: searchable)
        precondition(index.entries.count == 10001 && index.matching("").count == 10001)
        precondition(index.matching("NODE-9999.EXAMPLE").map(\.id) == [9999])
        precondition(index.matching("direct").count == 5001)
        precondition(index.matching("不存在的规则").isEmpty)
        precondition(index.entries.last?.isMatch == true && index.entries.last?.title == "未匹配流量")
        let duplicateIndex = MihomoRuleSearchIndex(values: ["DOMAIN,相同.example,Proxy", "DOMAIN,相同.example,Proxy"])
        precondition(duplicateIndex.matching("相同").map(\.id) == [0, 1])
        precondition(duplicateIndex.entries[0].detail == "DOMAIN → Proxy")
        let data = try decode(#"{"proxies":[{"name":"node","type":"ss","password":"fixture-preserved"}],"proxy-groups":[{"name":"Proxy","type":"select","proxies":["DIRECT"]}],"rule-providers":{"direct":{"type":"file","path":"fixture.yaml"}},"rules":["DOMAIN,keep.example,DIRECT","AND,((DOMAIN,a.example),(NETWORK,tcp)),Proxy,no-resolve","MATCH,Proxy"],"unknown":{"keep":true}}"#)
        var doc = MihomoGroupDocument(data: data)
        var form = MihomoRuleForm(document: doc); form.payload = "new.example"; form.position = 0
        try doc.saveRule(form)
        precondition(doc.ruleValues[0] == "DOMAIN-SUFFIX,new.example,Proxy")
        precondition(doc.ruleValues[2] == MihomoGroupDocument(data: data).ruleValues[1])
        precondition(doc.data["proxies"] == data["proxies"] && doc.data["unknown"] == data["unknown"])
        let saved = doc
        fails { try doc.saveRule(form) }; precondition(doc == saved)
        var edited = try MihomoRuleForm(rule: doc.ruleValues[0], index: 0); edited.target = "DIRECT"
        try doc.saveRule(edited); precondition(doc.ruleValues[0].hasSuffix(",DIRECT"))
        fails { try doc.saveRule(edited) }; precondition(doc.ruleValues[0].hasSuffix(",DIRECT"))
        try doc.moveRules(from: IndexSet(integer: 0), to: 3)
        precondition(doc.ruleValues[2].contains("new.example") && doc.ruleValues.last == "MATCH,Proxy")
        let ordered = doc
        fails { try doc.moveRules(from: IndexSet(integer: 0), to: 4) }
        fails { try doc.moveRules(from: IndexSet(integer: 3), to: 0) }; precondition(doc == ordered)
        try doc.removeRule(at: 1, expected: doc.ruleValues[1])
        precondition(!doc.ruleValues.contains(where: { $0.hasPrefix("AND,") }))
        fails { try doc.removeRule(at: 2, expected: "MATCH,Proxy") }
        fails { try doc.removeRule(at: 0, expected: "stale") }
        var fallback = try MihomoRuleForm(rule: doc.ruleValues.last!, index: doc.ruleValues.count - 1)
        fallback.target = "REJECT"; try doc.saveRule(fallback); precondition(doc.ruleValues.last == "MATCH,REJECT")
        var duplicate = MihomoRuleForm(document: doc); duplicate.type = .match
        fails { try doc.saveRule(duplicate) }
        for type in MihomoRuleType.allCases {
            var candidate = MihomoRuleForm(document: doc); candidate.type = type
            candidate.payload = [.destinationPort,.sourcePort].contains(type) ? "8000-9000" : type == .network ? "UDP" : type == .ruleSet ? "direct" : type == .sourceIP ? "192.168.0.1/32" : type.placeholder
            if type == .geoSite { candidate.payload = "cn" }; if type == .geoIP { candidate.payload = "CN" }
            let raw = try candidate.value(document: doc)
            let parsed = try MihomoRuleForm(rule: raw, index: 0)
            precondition(parsed.type == type && parsed.target == candidate.target)
        }
        for value in ["0","65536","9-8","8-","-8","1,2","bad"] {
            var invalid = MihomoRuleForm(document: doc); invalid.type = .destinationPort; invalid.payload = value
            fails { _ = try invalid.value(document: doc) }
        }
        var paddedPort = MihomoRuleForm(document: doc); paddedPort.type = .destinationPort; paddedPort.payload = "0080-0443"
        let portRule = try paddedPort.value(document: doc); precondition(portRule == "DST-PORT,80-443,Proxy")
        let lowerNetwork = try MihomoRuleForm(rule: "NETWORK,tcp,DIRECT", index: 0)
        precondition(lowerNetwork.payload == "TCP")
        let ipv4 = try MihomoRuleEntry.cidr("192.168.1.123/24", ipv6: false)
        let ipv6 = try MihomoRuleEntry.cidr("2001:DB8::123/32", ipv6: true)
        precondition(ipv4 == "192.168.1.0/24" && ipv6 == "2001:db8::/32")
        for value in ["999.0.0.1/24","1.1.1.1/33","1.1.1.1/-1","1.1.1.1"] { fails { _ = try MihomoRuleEntry.cidr(value, ipv6: false) } }
        var missing = MihomoRuleForm(document: doc); missing.type = .ruleSet; missing.payload = "missing"
        fails { _ = try missing.value(document: doc) }
        missing.type = .domain; missing.payload = "https://example.com"; fails { _ = try missing.value(document: doc) }
        fails { _ = try MihomoRuleForm(rule: "DOMAIN,a.example,Proxy,unexpected-option", index: 0) }
        fails { _ = try MihomoRuleForm(rule: "AND,((DOMAIN,a.example)),Proxy", index: 0) }
        let logical = "AND,((DOMAIN,a.example),(NETWORK,tcp)),Proxy,no-resolve"
        let before = [runtime("Domain","a.example","DIRECT"),runtime("AND","compiled predicate","Proxy"),runtime("Match","","Proxy")]
        let original = ["DOMAIN,a.example,DIRECT",logical,"MATCH,Proxy"]
        let intended = ["IP-CIDR,192.168.1.123/24,DIRECT,no-resolve",logical.replacingOccurrences(of: ",Proxy,", with: ",DIRECT,"),"DOMAIN,a.example,DIRECT","MATCH,Proxy"]
        let verification = try MihomoRuleVerification(original: original, intended: intended, runtime: before)
        var after = [runtime("IPCIDR","192.168.1.0/24","DIRECT"),runtime("AND","compiled predicate","DIRECT"),before[0],before[2]]
        precondition(verification.matches(after))
        after.swapAt(0,2); precondition(!verification.matches(after))
        fails { _ = try MihomoRuleVerification(original: original, intended: intended, runtime: []) }
        var renamed = MihomoGroupDocument(data: data)
        var group = try MihomoGroupForm(renamed.groups[0]); group.name = "Renamed"
        try renamed.save(group); precondition(renamed.ruleValues.last == "MATCH,Renamed")
        let encoded = try JSONEncoder().encode(MihomoGroupDraft(profileID: "p", profileName: "fixture", revision: "r", source: "fixture", document: doc, changes: ["rules"]))
        let restored = try JSONDecoder().decode(MihomoGroupDraft.self, from: encoded)
        precondition(restored.document == doc)
        print("Mihomo rules: transactional CRUD, stale edits, duplicate/catch-all protection, insertion/reorder, references, CIDR/port validation, unknown-rule preservation, draft round-trip and ordered runtime verification passed")
    }
}
