import Foundation

@main struct MihomoListenerTests {
    static func decode(_ text: String) throws -> MihomoJSON { try JSONDecoder().decode(MihomoJSON.self, from: Data(text.utf8)) }
    static func rejects(_ action: () throws -> Void) { do { try action(); preconditionFailure("Expected rejection") } catch { } }
    static func main() throws {
        var document = MihomoGroupDocument(data: try decode(#"{"proxies":[{"name":"node","type":"ss","password":"fixture-node"}],"proxy-groups":[{"name":"Auto","type":"select","proxies":["node"]}],"sub-rules":{"media":["MATCH,Auto"]},"rules":["MATCH,Auto"],"authentication":["global:fixture-global"],"dns":{"listen":"127.0.0.1:1053"},"socks-port":7890}"#))
        let original = document.data
        var socks = MihomoListenerForm(); socks.name = "local"; socks.port = "7891"
        try document.saveListener(socks)
        precondition(document.listeners.count == 1 && document.listeners[0]["users"] == .null)
        var pending = MihomoGroupDraft(profileID: "p", profileName: "fixture", revision: "revision",
            source: try MihomoListenerFileSnapshot.json(document.data), document: document)
        var repeated = try MihomoListenerForm(pending.document.listeners[0])
        for port in ["9001", "9002"] {
            repeated.port = port; try pending.document.saveListener(repeated)
            repeated = try .init(pending.document.listeners[0])
            try pending.updateListenerChanges()
            precondition(pending.changes == ["修改监听器 local · SOCKS5"])
            precondition(pending.document.listeners.count == 1)
        }
        repeated.port = "7891"; try pending.document.saveListener(repeated); try pending.updateListenerChanges()
        precondition(pending.changes.isEmpty)
        var added = MihomoListenerForm(); added.name = "temporary"; added.port = "9003"
        try pending.document.saveListener(added); try pending.updateListenerChanges()
        added = try .init(pending.document.listeners.last!); added.port = "9004"
        try pending.document.saveListener(added); try pending.updateListenerChanges()
        precondition(pending.changes == ["添加监听器 temporary · SOCKS5"])
        let temporary = pending.document.listeners.last!
        try pending.document.removeListener("temporary", expected: temporary); try pending.updateListenerChanges()
        precondition(pending.changes.isEmpty)
        repeated = try .init(pending.document.listeners[0]); repeated.port = "9005"
        try pending.document.saveListener(repeated)
        try pending.document.removeListener("local", expected: pending.document.listeners[0]); try pending.updateListenerChanges()
        precondition(pending.changes == ["删除监听器 local"])
        for key in ["proxies", "proxy-groups", "rules", "sub-rules", "authentication", "dns"] { precondition(document.data[key] == original[key]) }
        socks = try .init(document.listeners[0]); socks.authentication = .none
        try document.saveListener(socks)
        precondition(document.listeners[0]["users"] == .array([]))
        socks = try .init(document.listeners[0]); socks.authentication = .custom
        socks.users = [.init(username: "alice", password: "fixture-password")]
        try document.saveListener(socks)
        precondition(document.listeners[0]["users"].array?.first?["username"].text == "alice")
        socks = try .init(document.listeners[0]); socks.routing = .proxy; socks.proxy = "Auto"
        try document.saveListener(socks)
        precondition(document.listeners[0]["proxy"].text == "Auto" && document.listeners[0]["rule"] == .null)
        socks = try .init(document.listeners[0]); socks.routing = .rule; socks.rule = "media"
        try document.saveListener(socks)
        precondition(document.listeners[0]["rule"].text == "media" && document.listeners[0]["proxy"] == .null)
        socks = try .init(document.listeners[0]); socks.rule = "missing"
        rejects { try document.saveListener(socks) }
        var trojan = MihomoListenerForm(); trojan.name = "secure"; trojan.type = .trojan; trojan.port = "8443"
        trojan.users = [.init(username: "phone", password: "fixture-trojan")]
        rejects { try document.saveListener(trojan) }
        trojan.certificate = "/cert.pem"; trojan.privateKey = "/key.pem"
        try document.saveListener(trojan)
        precondition(document.listeners[1]["udp"] == .null && document.listeners[1]["allow-insecure"] == .bool(false))
        trojan = try .init(document.listeners[1]); trojan.frontTLS = true
        try document.saveListener(trojan)
        precondition(document.listeners[1]["certificate"] == .null && document.listeners[1]["private-key"] == .null && document.listeners[1]["allow-insecure"] == .bool(true))
        trojan = try .init(document.listeners[1]); trojan.users[0].username = ""
        try document.saveListener(trojan) // Trojan username is optional, password is required.
        trojan = try .init(document.listeners[1]); trojan.users.append(.init(password: "fixture-trojan"))
        rejects { try document.saveListener(trojan) }
        var ss = MihomoListenerForm(); ss.name = "encrypted"; ss.type = .shadowsocks; ss.port = "8388"
        rejects { try document.saveListener(ss) }; ss.password = "fixture-ss"
        for cipher in MihomoListenerForm.ciphers { ss.cipher = cipher; _ = try ss.value() }
        try document.saveListener(ss)
        precondition(document.listeners[2]["cipher"].text == "aes-256-gcm" && document.listeners[2]["users"] == .null)
        var http = MihomoListenerForm(); http.name = "http"; http.type = .http; http.port = "8080"; http.tls = true
        rejects { try document.saveListener(http) }; http.certificate = "/cert.pem"; http.privateKey = "/key.pem"
        try document.saveListener(http)
        precondition(document.listeners[3]["udp"] == .null)
        var mixed = MihomoListenerForm(); mixed.name = "mixed"; mixed.type = .mixed; mixed.port = "7892"
        try document.saveListener(mixed)
        precondition(document.listeners.count == 5)
        // Duplicate names, wildcard binds, standard ports, DNS and invalid values reject atomically.
        let unchanged = document
        var bad = MihomoListenerForm(); bad.name = "local"; bad.port = "9999"
        rejects { try document.saveListener(bad) }
        bad.name = "conflict"; bad.port = "7891"; bad.listen = "0.0.0.0"
        rejects { try document.saveListener(bad) }
        for port in ["0", "65536", "1-2", "8080,8081", "7890", "1053"] { bad.port = port; rejects { try document.saveListener(bad) } }
        bad.port = "9000"; bad.listen = "not-an-ip"; rejects { try document.saveListener(bad) }
        precondition(document == unchanged)
        // Canonical IPv6 bind comparisons and same-port distinct addresses.
        bad.listen = "::1"; bad.port = "9000"; try document.saveListener(bad)
        bad.name = "conflict-v6"; bad.listen = "0:0:0:0:0:0:0:1"; rejects { try document.saveListener(bad) }
        bad.listen = "192.0.2.5"; try document.saveListener(bad)
        bad.name = "mapped-conflict"; bad.listen = "::ffff:192.0.2.5"; rejects { try document.saveListener(bad) }
        // Existing unmodeled options survive basic edits; type switch drops old protocol options.
        let existing = try decode(#"{"name":"advanced","type":"socks","listen":"127.0.0.1","port":9990,"inbound-tfo":true,"custom-option":{"keep":true},"users":[{"username":"u","password":"fixture-u","extra":"keep"}]}"#)
        var editing = try MihomoListenerForm(existing); editing.port = "9991"
        let preserved = try editing.value()
        precondition(preserved["custom-option"] == existing["custom-option"] && preserved["users"].array?.first?["extra"].text == "keep")
        editing.type = .shadowsocks; editing.password = "fixture-switch"
        let switched = try editing.value()
        precondition(switched["users"] == .null && switched["inbound-tfo"] == .bool(true))
        // Existing unsupported listener can be removed without touching others.
        let unsupported = try decode(#"{"name":"other","type":"vless","port":"10000-10010","unknown":"keep"}"#)
        rejects { _ = try MihomoListenerForm(unsupported) }
        var root = document.data.object; root["listeners"] = .array(document.listeners + [unsupported]); document.data = .object(root)
        bad.name = "range-conflict"; bad.port = "10005"; bad.listen = "127.0.0.1"; rejects { try document.saveListener(bad) }
        try document.removeListener("other", expected: unsupported)
        let target = document.listeners[0]
        root = document.data.object; root["rules"] = .array([.string("AND,((IN-NAME, local ),(NETWORK,tcp)),Auto"), .string("MATCH,Auto")]); document.data = .object(root)
        rejects { try document.removeListener("local", expected: target) }
        var renamed = try MihomoListenerForm(target); renamed.name = "renamed"
        rejects { try document.saveListener(renamed) }
        root["rules"] = .array([.string("MATCH,Auto")]); document.data = .object(root)
        try document.removeListener("local", expected: target)
        rejects { try document.saveListener(renamed) } // Stale editor cannot recreate a deleted row.
        precondition(document.data["authentication"] == original["authentication"] && document.data["proxies"] == original["proxies"])
        let diff = MihomoFileDifference.lines(before: "listeners:\n  password: old\n  port: 1", after: "listeners:\n  password: new\n  port: 1")
        precondition(diff.filter { $0.kind == .removed }.map(\.text) == ["  password: old"])
        precondition(diff.filter { $0.kind == .added }.map(\.text) == ["  password: new"])
        precondition(diff.filter { $0.kind != .added }.map(\.text).joined(separator: "\n") == "listeners:\n  password: old\n  port: 1")
        precondition(diff.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n") == "listeners:\n  password: new\n  port: 1")
        precondition(MihomoFileDifference.lines(before: "", after: "listeners: []").allSatisfy { $0.kind == .added })
        precondition(MihomoFileDifference.lines(before: "a\na\nb", after: "a\nb\na").filter { $0.kind != .removed }.map(\.text) == ["a", "b", "a"])
        let unicodeDiff = MihomoComparisonText(lines: MihomoFileDifference.lines(
            before: "密码: 🔑<old>\n名称: 家庭", after: "密码: 🔐&new\n名称: 家庭"
        )).html(fontSize: 13)
        precondition(unicodeDiff.contains("<span class=\"removed\">− 密码: 🔑&lt;old&gt;</span>"))
        precondition(unicodeDiff.contains("<span class=\"added\">+ 密码: 🔐&amp;new</span>"))
        precondition(unicodeDiff.contains("\n  名称: 家庭"))
        let plainComparison = MihomoComparisonText(text: "\n  password: </code><script>alert(1)</script>&").html(fontSize: 13)
        precondition(plainComparison.contains("<code>\n  password: &lt;/code&gt;&lt;script&gt;alert(1)&lt;/script&gt;&amp;</code>"))
        let largeBefore = (0..<10000).map { "节点-\($0): value" }.joined(separator: "\n")
        let largeAfter = largeBefore.replacingOccurrences(of: "节点-5000: value", with: "节点-5000: updated")
        let largeLines = MihomoFileDifference.lines(before: largeBefore, after: largeAfter)
        let largeText = MihomoComparisonText(lines: largeLines).html(fontSize: 13)
        precondition(largeLines.filter { $0.kind != .added }.map(\.text).joined(separator: "\n") == largeBefore)
        precondition(largeLines.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n") == largeAfter)
        precondition(largeText.contains("<span class=\"added\">+ 节点-5000: updated</span>"))
        precondition(largeText.contains("  节点-9999: value</code>"))
        let exportBefore = try decode(#"{"listeners":[{"name":"old","type":"socks","port":7891}]}"#)
        let exportAfter = try decode(#"{"listeners":[{"name":"new","type":"trojan","port":8443}]}"#)
        let effective = try decode(#"{"listeners":[{"name":"old","type":"socks","port":7891},{"name":"from-other-layer","type":"http","port":8080}]}"#)
        let snapshot = MihomoListenerFileSnapshot(baseRevision: "base", profileID: "p", profileName: "fixture", file: nil, content: "", revision: "snapshot", document: .init(data: effective))
        let source = MihomoGroupDraft(profileID: "p", profileName: "fixture", revision: "base", source: try MihomoListenerFileSnapshot.json(exportBefore), document: .init(data: exportAfter), changes: ["listeners"])
        let exported = try snapshot.exporting(source)
        precondition(exported.listeners.map { $0["name"].text } == ["from-other-layer", "new"])
        var mixedDraft = source
        var mixedRoot = mixedDraft.document.data.object; mixedRoot["rules"] = .array([.string("MATCH,DIRECT")]); mixedDraft.document.data = .object(mixedRoot)
        rejects { _ = try snapshot.exporting(mixedDraft) }
        print("Mihomo listeners: five protocols, routing, users, TLS, bind conflicts, references, stale drafts and unrelated configuration preservation passed")
    }
}
