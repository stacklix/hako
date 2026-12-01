import Foundation

@main struct MihomoGroupTests {
    static func decode(_ text: String) throws -> MihomoJSON { try JSONDecoder().decode(MihomoJSON.self, from: Data(text.utf8)) }
    static func fails(_ action: () throws -> Void) { do { try action(); preconditionFailure("Expected rejection") } catch { } }
    static func main() throws {
        let data = try decode(#"{"proxies":[{"name":"香港01","type":"ss","password":"fixture-only"},{"name":"香港02 到期","type":"trojan"},{"name":"新加坡01","type":"ss"}],"proxy-groups":[{"name":"Proxy","type":"select","proxies":["Auto","DIRECT"],"icon":"keep-icon"},{"name":"Auto","type":"url-test","include-all-proxies":true,"filter":"香港","exclude-filter":"到期","url":"https://example.com/204","interval":300,"unknown-field":{"keep":true}},{"name":"AI","type":"select","proxies":["Auto"]}],"rules":["AND,((DOMAIN,a.example),(NETWORK,tcp)),Auto,no-resolve","MATCH,Proxy","SUB-RULE,(NETWORK,tcp),Auto"],"sub-rules":{"other":["DOMAIN,a.example,Auto"]},"proxy-providers":{"p":{"type":"http","proxy":"Auto","url":"https://private.invalid/fixture"}},"listeners":[{"name":"test","proxy":"Auto"}],"ntp":{"dialer-proxy":"Auto"},"authentication":["fixture-preserved"]}"#)
        var document = MihomoGroupDocument(data: data)
        let matched = try document.preview(document.groups[1])
        precondition(matched == ["香港01"])
        let fixedExcluded = try decode(#"{"name":"fixture","type":"select","proxies":["香港01","DIRECT"],"exclude-type":"Shadowsocks"}"#)
        let filteredFixed = try document.preview(fixedExcluded)
        precondition(filteredFixed == ["DIRECT"])
        let refs = document.references(to: "Auto")
        precondition(refs.count == 7)
        var form = try MihomoGroupForm(document.groups[1]); form.name = "Asia"; form.include = "香港,新加坡"; form.keywordMode = true
        try document.save(form)
        precondition(document.names == ["Proxy", "Asia", "AI"])
        precondition(document.references(to: "Auto").isEmpty)
        precondition(document.references(to: "Asia").count == 7)
        precondition(document.data["rules"].array?.last?.text == "SUB-RULE,(NETWORK,tcp),Auto")
        precondition(document.groups[1]["unknown-field"]["keep"].flag)
        precondition(document.data["authentication"] == data["authentication"])
        precondition(document.nodes == MihomoGroupDocument(data: data).nodes)
        let before = document
        fails { try document.remove("Asia", replacement: nil) }
        fails { try document.remove("Asia", replacement: "Proxy") }
        precondition(document == before)
        try document.remove("Asia", replacement: "DIRECT")
        precondition(!document.names.contains("Asia") && document.references(to: "Asia").isEmpty)
        var duplicate = MihomoGroupForm(); duplicate.name = "Proxy"; duplicate.members = ["DIRECT"]
        fails { try document.save(duplicate) }
        duplicate.name = "DIRECT"; fails { try document.save(duplicate) }
        duplicate.name = "New"; duplicate.source = "manual"; duplicate.members = []
        fails { try document.save(duplicate) }
        duplicate.members = ["DIRECT"]; duplicate.keywordMode = false; duplicate.include = "["
        fails { try document.save(duplicate) }
        duplicate.include = "(?=bad)"; _ = try duplicate.value()
        duplicate.include = ""; duplicate.name = "New"; duplicate.type = .loadBalance; duplicate.strategy = "round-robin"
        try document.save(duplicate)
        precondition(document.groups.last?["strategy"].text == "round-robin")
        var selected = try MihomoGroupForm(document.groups.last!); selected.type = .select
        try document.save(selected)
        precondition(document.groups.last?["url"] == .null && document.groups.last?["strategy"] == .null)
        var cycle = try MihomoGroupForm(document.groups[0]); cycle.members = ["AI"]
        var ai = try MihomoGroupForm(document.groups[1]); ai.members = ["Proxy"]
        try document.save(cycle)
        let stable = document
        fails { try document.save(ai) }
        precondition(document == stable)
        let complex = "AND,((DOMAIN,a.example),(DOMAIN-REGEX,\"a,b\")),Proxy,no-resolve"
        precondition(MihomoGroupDocument.ruleFields(complex).count == 4)
        let encoded = try JSONEncoder().encode(MihomoGroupDraft(profileID: "a", profileName: "test", revision: "abc", source: "{}", document: document))
        let draft = try JSONDecoder().decode(MihomoGroupDraft.self, from: encoded)
        precondition(draft.document == document)
        print("Mihomo groups: transactional CRUD, unknown-field preservation, dynamic filters, references, logical/sub-rules, cycles, type changes and draft round-trip passed")
    }
}
