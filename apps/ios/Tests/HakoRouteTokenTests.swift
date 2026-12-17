import Foundation

@main struct HakoRouteTokenTests {
    static func rejects(_ body: () throws -> Void) {
        do { try body(); fatalError("Expected rejection") } catch { }
    }
    static func removals() throws {
        let storage = RouteTokenMemoryStorage()
        let vault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
            save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) })
        let identity = HakoRouteIdentity(application: .init(id: "cerno", name: "Cerno"), service: .init(id: "api", name: "Cerno API"))
        let child = try identity.definition()
        try vault.registerChild(owner: "cerno", applications: [child])
        let pending = try vault.prepare(scope: "gateway", baseline: "old", proposed: "new", tokens: ["cerno": "cerno-token", "router": "router-token"])
        rejects { try vault.removeApplications(["cerno"]) }
        try vault.mark(pending.id, phase: .reloaded); try vault.commit(pending.id)
        let shared = try vault.prepare(scope: "second-gateway", baseline: "old", proposed: "new", tokens: ["cerno": "cerno-token"])
        try vault.mark(shared.id, phase: .reloaded); try vault.commit(shared.id)
        let before = storage.items
        storage.failSave = true
        rejects { try vault.removeApplications(["cerno"]) }
        storage.failSave = false
        precondition(storage.items == before, "Failed deletion must preserve all registrations and tokens")
        rejects { try vault.removeApplications(["bad/id"]) }
        precondition(storage.items == before)
        try vault.removeApplications(["cerno"])
        precondition(try! vault.read("cerno") == nil && !vault.definitions().contains { $0.id == "cerno" })
        precondition(try! vault.token("router") == "router-token" && vault.definitions().map(\.id) == ["router"])
        let reopened = HakoRouteTokenVault(read: { try storage.read(account: "routes") }, save: { _ in })
        precondition(try! reopened.snapshot() == vault.snapshot(), "Deletion must survive reopening")
        let writes = storage.writes
        try vault.removeApplications(["cerno"])
        precondition(storage.writes == writes, "Repeated deletion must be idempotent")
        try vault.registerChild(owner: "cerno", applications: [child])
        precondition(try! vault.definitions().contains { $0.id == "cerno" } && vault.read("cerno") == nil)
    }
    static func main() throws {
        try identities()
        try registrations()
        try removals()
        let storage = RouteTokenMemoryStorage()
        let vault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
            save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) })
        _ = try vault.definitions()
        precondition(storage.writes == 0)
        rejects { _ = try HakoRouteTokenVault.validate([.init(id: "x", title: "X"), .init(id: "x", title: "Y")]) }
        for id in ["", "bad.id", "bad id", "router\n", String(repeating: "a", count: 129)] {
            rejects { _ = try HakoRouteTokenVault.validate([.init(id: id, title: "Test")]) }
            rejects { _ = try vault.read(id) }
        }
        precondition(try! vault.read("unregistered") == nil)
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
            save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) })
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
        let custom = try vault.prepare(scope: "gateway-custom", baseline: "old", proposed: "custom", tokens: ["custom-app_2": "custom-token"])
        precondition(try! !vault.definitions().contains { $0.id == "custom-app_2" }, "A draft must not register an active custom credential")
        try vault.mark(custom.id, phase: .dispatched)
        try vault.mark(custom.id, phase: .reloaded)
        try vault.commit(custom.id)
        precondition(try! vault.token("custom-app_2") == "custom-token")
        precondition(try! vault.definitions().contains { $0.id == "custom-app_2" && $0.title == "custom-app_2" })
        precondition(try! vault.token("router") == "first", "Custom IDs must not overwrite default IDs")
        storage.failRead = true; rejects { _ = try vault.snapshot() }; storage.failRead = false
        storage.items["routes"] = Data("broken".utf8)
        rejects { _ = try vault.snapshot() }
        precondition(storage.items["routes"] == Data("broken".utf8))

        try caddy()
        print("PASS: route registration, atomic batches, read failures, restart recovery, Caddy source authority and rotation isolation")
    }
    static func identities() throws {
        let application = HakoRouteName(id: "mihomo", name: "Mihomo 管理")
        let service = HakoRouteName(id: "core", name: "内核 API")
        let instance = HakoRouteName(id: "home", name: "家里的 Mihomo")
        let assigned = HakoRouteIdentity(application: .init(id: "device", name: "设备管理"),
                                         service: service, instance: .init(id: "4Ab2X", name: "Desktop"),
                                         usesAssignedInstanceID: true)
        precondition((try? assigned.validated().appID) == "device-4Ab2X")
        var invalid = assigned
        invalid.usesAssignedInstanceID = nil
        precondition((try? invalid.validated()) == nil)
        invalid = assigned
        invalid.instance = .init(id: "A/B", name: "Invalid")
        precondition((try? invalid.validated()) == nil)
        let single = HakoRouteIdentity(application: application, service: service)
        let serviceOnly = HakoRouteIdentity(application: application, service: service, includesServiceID: true)
        let instanceOnly = HakoRouteIdentity(application: application, service: service, instance: instance)
        let multiple = HakoRouteIdentity(application: application, service: service, instance: instance, includesServiceID: true)
        precondition(try! single.validated().appID == "mihomo")
        precondition(try! serviceOnly.validated().appID == "mihomo-core")
        precondition(try! instanceOnly.validated().appID == "mihomo-home")
        precondition(try! multiple.validated().appID == "mihomo-core-home")
        var renamed = multiple
        renamed.instance = .init(id: "home", name: "新的显示名称")
        precondition(renamed.appID == multiple.appID, "Display names never change the routing identity")
        for id in ["", "家里", "Home", "a b", "a.b", "1home", String(repeating: "a", count: 65)] {
            var invalid = multiple; invalid.instance = .init(id: id, name: "实例")
            rejects { _ = try invalid.validated() }
        }
        let definitions = [try multiple.definition(iconAsset: "MihomoIcon"),
            try HakoRouteIdentity(application: application, service: .init(id: "control", name: "配置管理 API"),
                                  instance: instance, includesServiceID: true).definition(),
            HakoRouteApplication(id: "minio", title: "MinIO")]
        let groups = HakoRouteApplicationGroup.groups(definitions)
        precondition(groups.map(\.id) == ["mihomo", "caddy"])
        precondition(groups[0].title == "Mihomo 管理" && groups[0].definitions.count == 2)
        precondition(groups[1].title == "Caddy" && groups[1].definitions[0].id == "minio")
        precondition(try! JSONDecoder().decode(HakoRouteIdentity.self, from: JSONEncoder().encode(multiple)) == multiple)
    }
    static func registrations() throws {
        let storage = RouteTokenMemoryStorage()
        let vault = HakoRouteTokenVault(read: { try storage.read(account: "routes") },
            save: { try storage.save($0, account: "routes", accessibility: .afterFirstUnlock) })
        let identity = HakoRouteIdentity(application: .init(id: "mihomo", name: "Mihomo 管理"),
            service: .init(id: "core", name: "内核 API"), instance: .init(id: "home", name: "家里的 Mihomo"), includesServiceID: true)
        let child = try identity.definition(iconAsset: "MihomoIcon")
        let control = try HakoRouteIdentity(application: identity.application, service: .init(id: "control", name: "配置管理 API"),
            instance: identity.instance, includesServiceID: true).definition(iconAsset: "MihomoIcon")
        try vault.registerChild(owner: "mihomo:local-uuid", applications: [child, control])
        precondition(try! vault.definitions().count == 2 && vault.read(child.id) == nil, "Registration never requires a token")
        let before = try vault.snapshot()
        var saved = false
        rejects { try vault.registerChild(owner: "mihomo:other-uuid", applications: [child]) { saved = true } }
        precondition(!saved && (try! vault.snapshot()) == before)
        var publicRoute = HakoRouteApplication(id: "public-service", title: "Public service")
        publicRoute.requiresToken = false
        let caddy = HakoRouteApplication(id: child.id, title: "A different Caddy name")
        let pending = try vault.prepare(scope: "gateway", baseline: "old", proposed: "candidate",
            tokens: [child.id: "caddy-token"], applications: [caddy, publicRoute])
        precondition(try! !vault.definitions().contains { $0.id == publicRoute.id }, "Drafts do not register Caddy origins")
        rejects { try vault.registerChild(owner: "mihomo:local-uuid", applications: []) }
        try vault.mark(pending.id, phase: .dispatched); try vault.mark(pending.id, phase: .reloaded); try vault.commit(pending.id)
        let merged = try vault.definitions().first { $0.id == child.id }!
        precondition(merged.child == identity && merged.title == "内核 API", "Child metadata takes precedence over Caddy")
        precondition(try! vault.token(child.id) == "caddy-token")
        precondition(try! vault.definitions().first { $0.id == publicRoute.id }?.requiresToken == false)
        precondition(try! vault.snapshot().registrations?.count == 2, "Both origins are retained")
        var renamedIdentity = identity
        renamedIdentity.instance = .init(id: "office", name: "公司的 Mihomo")
        let office = try renamedIdentity.definition(iconAsset: "MihomoIcon")
        try vault.registerChild(owner: "mihomo:local-uuid", applications: [office])
        precondition(try! vault.definitions().first { $0.id == child.id }?.child == nil, "An ID edit removes the old child association but retains Caddy")
        precondition(try! vault.definitions().contains { $0.id == office.id && $0.child == renamedIdentity })
        precondition(try! vault.read(office.id) == nil && vault.token(child.id) == "caddy-token", "An ID edit never copies another route's token")
        try vault.registerChild(owner: "mihomo:local-uuid", applications: [child, control])
        let reopened = HakoRouteTokenVault(read: { try storage.read(account: "routes") }, save: { _ in })
        precondition(try! reopened.definitions() == vault.definitions(), "Origins survive a restart without startup registration")
        try vault.registerChild(owner: "mihomo:local-uuid", applications: [])
        precondition(try! vault.definitions().first { $0.id == child.id }?.child == nil)
        precondition(try! !vault.definitions().contains { $0.id == control.id })
        precondition(try! vault.token(child.id) == "caddy-token", "Removing a child retains its Caddy registration and token")
        let unchanged = try vault.snapshot()
        rejects { try vault.registerChild(owner: "mihomo:local-uuid", applications: [child]) { throw URLError(.cannotWriteToFile) } }
        precondition(try! vault.snapshot() == unchanged, "A failed configuration save restores the registry")
        storage.failSave = true
        rejects { try vault.registerChild(owner: "mihomo:local-uuid", applications: [child]) { saved = true } }
        storage.failSave = false; precondition(!saved)
        let removal = try vault.prepare(scope: "gateway", baseline: "old", proposed: "empty", tokens: [:], applications: [])
        try vault.mark(removal.id, phase: .reloaded); try vault.commit(removal.id)
        precondition(try! vault.definitions().isEmpty && vault.read(child.id) == nil)
        let onlyPublic = try vault.prepare(scope: "public-gateway", baseline: "old", proposed: "public", tokens: [:], applications: [publicRoute])
        try vault.mark(onlyPublic.id, phase: .reloaded); try vault.commit(onlyPublic.id)
        precondition(try! vault.definitions() == [publicRoute], "Public Caddy routes register without any token")
        storage.items["routes"] = try JSONEncoder().encode(HakoRouteTokenVault.State(entries: ["old-route": .init(token: "old-token", updatedAt: .distantPast)]))
        let stored = storage.items
        precondition(try! vault.definitions().isEmpty && vault.token("old-route") == "old-token")
        precondition(storage.items == stored, "Reading old tokens neither migrates nor infers registration origins")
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
            .init(id: "second", name: "Second", listen: ":8081", rules: [disabled])], trustedProxyServers: [.init(listen: ":8080", ranges: ["192.168.0.3/32"], strict: true, clientIPHeaders: ["X-Forwarded-For"])])
        var count = 0
        let next = try CaddyRouteTokenPlan.rotated(baseline) { count += 1; return "new-\(count)" }
        precondition(count == 2)
        precondition(next.trustedProxyServers == baseline.trustedProxyServers, "Token rotation preserves trusted proxy settings")
        let tokens = try CaddyRouteTokenPlan.tokens(next)
        precondition(Set(tokens.keys) == ["router", "qinglong"])
        precondition(next.sites[1].rules[0].token == tokens["router"])
        precondition(next.sites[0].rules[2] == publicRule && next.sites[0].rules[3] == path)
        precondition(try! HakoRouteTokens.read("router") == "host-router", "Draft generation must not publish credentials")
        let planned = try CaddyRouteTokenPlan.prepared(configuration: next, vault: HakoRouteTokens.shared)
        precondition(planned == tokens)
        let savedDraft = try JSONDecoder().decode(CaddyProxyConfiguration.self, from: JSONEncoder().encode(baseline))
        precondition(savedDraft.sites[0].rules[0].routeTokenConfirmed == nil)
        let draftTokens = try CaddyRouteTokenPlan.prepared(configuration: savedDraft, vault: HakoRouteTokens.shared)
        precondition(draftTokens == ["router": "old-router", "qinglong": "old-ql"], "Existing draft values override different host values without retyping or regeneration")
        precondition(try! HakoRouteTokens.read("router") == "host-router", "Reading or planning a draft must not publish it")
        let failedApply = try HakoRouteTokens.shared.prepare(scope: "draft-gateway", baseline: "before", proposed: "candidate", tokens: draftTokens)
        rejects { _ = try CaddyRouteTokenPlan.prepared(configuration: savedDraft, vault: HakoRouteTokens.shared) }
        try HakoRouteTokens.shared.mark(failedApply.id, phase: .dispatched)
        rejects { try HakoRouteTokens.shared.commit(failedApply.id) }
        precondition(try! HakoRouteTokens.read("router") == "host-router", "A failed or unconfirmed reload must not publish draft credentials")
        try HakoRouteTokens.shared.discardUnwritten(failedApply.id)
        let pendingManual = try HakoRouteTokens.shared.prepare(scope: "draft-gateway", baseline: "before", proposed: "candidate", tokens: draftTokens)
        precondition(try! HakoRouteTokens.read("router") == "host-router", "Saving or preparing a draft must not publish it")
        try HakoRouteTokens.shared.mark(pendingManual.id, phase: .dispatched)
        try HakoRouteTokens.shared.mark(pendingManual.id, phase: .reloaded)
        try HakoRouteTokens.shared.commit(pendingManual.id)
        precondition(try! HakoRouteTokens.read("router") == "old-router" && HakoRouteTokens.read("qinglong") == "old-ql")
        precondition(try! HakoRouteTokens.read("victoria-logs") == "host-victoria-logs", "Manual application must not update unrelated applications")
        var conflicting = next; conflicting.sites[1].rules[0].token = "conflict"
        rejects { _ = try CaddyRouteTokenPlan.tokens(conflicting) }
        var unknown = baseline; unknown.sites[0].rules[0].service = "custom-unregistered"
        let customRotation = try CaddyRouteTokenPlan.rotated(unknown) { "custom-rotation" }
        precondition(try! CaddyRouteTokenPlan.prepared(configuration: customRotation, vault: HakoRouteTokens.shared)["custom-unregistered"] == "custom-rotation")
        precondition(try! CaddyRouteTokenPlan.prepared(configuration: unknown, vault: HakoRouteTokens.shared)["custom-unregistered"] == "old-router", "An App ID missing from the host also uses the existing Caddy draft value")
        precondition(try! HakoRouteTokens.shared.read("custom-unregistered") == nil, "Planning does not register or publish a missing host token")
        for id in ["", "bad.id", "bad id", "bad\n", String(repeating: "a", count: 129)] {
            var invalid = unknown; invalid.sites[0].rules[0].service = id
            rejects { _ = try CaddyRouteTokenPlan.rotated(invalid) }
        }
        var edited = baseline; edited.sites[0].rules[0].token = "selected-host-token"
        let merged = try CaddyRouteTokenPlan.mergingEdit(previous: baseline, next: edited)
        precondition(merged.sites[1].rules[0].token == "selected-host-token")
        precondition(merged.sites[0].rules[3].token == "path-token")
        let real = CaddyProxyToken.generate()
        precondition(real.count == 64 && real.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
    }
}
