import Foundation

@main struct HakoRouteTokenTests {
    static func rejects(_ body: () throws -> Void) {
        do { try body(); fatalError("Expected rejection") } catch { }
    }
    static func main() throws {
        let storage = RouteTokenMemoryStorage()
        let definitions = RouteTokenFixture.applications
        let vault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
            save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) }, declarations: { definitions })
        _ = try vault.definitions()
        precondition(storage.writes == 0)
        rejects { _ = try HakoRouteTokenVault.validate([.init(id: "x", title: "X"), .init(id: "x", title: "Y")]) }
        for id in ["", "bad.id", "bad id", String(repeating: "a", count: 129)] {
            rejects { _ = try HakoRouteTokenVault.validate([.init(id: id, title: "Test")]) }
        }
        rejects { _ = try vault.read("unregistered") }
        rejects { _ = try vault.token("router") }
        for token in ["", "bad\nvalue", "{placeholder}", "bad`value", String(repeating: "x", count: 4097)] {
            rejects { _ = try vault.prepare(scope: "gateway", baseline: "old", proposed: "new", tokens: ["router": token]) }
        }
        precondition(storage.writes == 0)

        let first = try vault.prepare(scope: "gateway-a", baseline: "old", proposed: "new", tokens: ["router": "first", "qinglong": "first-ql"])
        precondition(try! vault.read("router") == nil)
        rejects { _ = try vault.prepare(scope: "gateway-b", baseline: "", proposed: "", tokens: ["router": "second"]) }
        rejects { try vault.commit(first.id) }
        try vault.mark(first.id, phase: .dispatched)
        rejects { try vault.commit(first.id) }
        try vault.mark(first.id, phase: .reloaded)
        storage.failSave = true
        rejects { try vault.commit(first.id) }
        storage.failSave = false
        precondition(try! vault.snapshot().pending?.phase == .reloaded)
        precondition(try! vault.read("router") == nil, "No partial active update on failure")
        let reopened = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
            save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) }, declarations: { definitions })
        precondition(try! reopened.snapshot().pending == vault.snapshot().pending)
        try reopened.commit(first.id, now: Date(timeIntervalSince1970: 123))
        precondition(try! vault.token("router") == "first" && vault.token("qinglong") == "first-ql")
        precondition(try! vault.read("router")?.updatedAt == Date(timeIntervalSince1970: 123))
        precondition(try! vault.snapshot().pending == nil)

        let before = storage.items
        storage.failSave = true
        rejects { _ = try vault.prepare(scope: "gateway-a", baseline: "old", proposed: "new", tokens: ["router": "second"]) }
        storage.failSave = false
        precondition(storage.items == before)
        let pending = try vault.prepare(scope: "gateway-a", baseline: "old", proposed: "new", tokens: ["router": "second"])
        try vault.discardUnwritten(pending.id)
        precondition(try! vault.token("router") == "first")
        storage.failRead = true; rejects { _ = try vault.snapshot() }; storage.failRead = false
        storage.items["routes"] = Data("broken".utf8)
        rejects { _ = try vault.snapshot() }
        precondition(storage.items["routes"] == Data("broken".utf8))

        try caddy()
        print("PASS: route registration, atomic batches, read failures, restart recovery and Caddy rotation isolation")
    }
    static func caddy() throws {
        try RouteTokenFixture.install()
        var one = CaddyProxyRule(name: "Router", match: .init(pathMode: .any, path: ""))
        one.service = "router"; one.token = "old-router"
        var disabled = one; disabled.id = "disabled"; disabled.enabled = false
        var ql = one; ql.id = "ql"; ql.service = "qinglong"; ql.token = "old-ql"
        var publicRule = one; publicRule.id = "public"; publicRule.service = "victoria-logs"; publicRule.requiresToken = false
        var path = CaddyProxyRule(name: "Path"); path.token = "path-token"
        let baseline = CaddyProxyConfiguration(sites: [.init(id: "first", name: "First", listen: ":8080", rules: [one, ql, publicRule, path]),
            .init(id: "second", name: "Second", listen: ":8081", rules: [disabled])])
        var count = 0
        let next = try CaddyRouteTokenPlan.rotated(baseline, registered: RouteTokenFixture.applications) { count += 1; return "new-\(count)" }
        precondition(count == 2)
        let tokens = try CaddyRouteTokenPlan.tokens(next)
        precondition(Set(tokens.keys) == ["router", "qinglong"])
        precondition(next.sites[1].rules[0].token == tokens["router"])
        precondition(next.sites[0].rules[2] == publicRule && next.sites[0].rules[3] == path)
        precondition(try! HakoRouteTokens.read("router") == "host-router", "Draft generation must not publish credentials")
        let planned = try CaddyRouteTokenPlan.prepared(configuration: next, vault: HakoRouteTokens.shared)
        precondition(planned == tokens)
        rejects { _ = try CaddyRouteTokenPlan.prepared(configuration: baseline, vault: HakoRouteTokens.shared) }
        var manual = baseline
        manual.sites[0].rules[0].routeTokenConfirmed = true
        manual.sites[0].rules[1].routeTokenConfirmed = true
        let acknowledged = try CaddyRouteTokenPlan.prepared(configuration: manual, vault: HakoRouteTokens.shared)
        precondition(acknowledged["router"] == "old-router", "Explicit manual confirmation can publish the same token after applying")
        let savedManual = try JSONDecoder().decode(CaddyProxyConfiguration.self, from: JSONEncoder().encode(manual))
        precondition(savedManual != baseline, "Manual confirmation remains an unapplied change after reopening the draft")
        let manualTokens = try CaddyRouteTokenPlan.prepared(configuration: savedManual, vault: HakoRouteTokens.shared)
        let pendingManual = try HakoRouteTokens.shared.prepare(scope: "manual-gateway", baseline: "before", proposed: "candidate", tokens: manualTokens)
        precondition(try! HakoRouteTokens.read("router") == "host-router", "Saving or preparing a manual token must not publish it")
        try HakoRouteTokens.shared.mark(pendingManual.id, phase: .dispatched)
        try HakoRouteTokens.shared.mark(pendingManual.id, phase: .reloaded)
        try HakoRouteTokens.shared.commit(pendingManual.id)
        precondition(try! HakoRouteTokens.read("router") == "old-router" && HakoRouteTokens.read("qinglong") == "old-ql")
        precondition(try! HakoRouteTokens.read("victoria-logs") == "host-victoria-logs", "Manual application must not update unrelated applications")
        var conflicting = next; conflicting.sites[1].rules[0].token = "conflict"
        rejects { _ = try CaddyRouteTokenPlan.tokens(conflicting) }
        var unknown = baseline; unknown.sites[0].rules[0].service = "custom-unregistered"
        rejects { _ = try CaddyRouteTokenPlan.rotated(unknown, registered: RouteTokenFixture.applications) }
        var edited = baseline; edited.sites[0].rules[0].token = "selected-host-token"
        let merged = try CaddyRouteTokenPlan.mergingEdit(previous: baseline, next: edited)
        precondition(merged.sites[1].rules[0].token == "selected-host-token")
        precondition(merged.sites[0].rules[3].token == "path-token")
        let real = CaddyProxyToken.generate()
        precondition(real.count == 64 && real.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
    }
}
