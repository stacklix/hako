import Foundation

@main struct CaddyProxyDraftTests {
    static func main() async throws {
        let skeleton = "# hako:caddy version=1\n# hako:managed-begin\n# hako:managed-end\n"
        var originalRule = CaddyProxyRule(id: "api", name: "API")
        originalRule.service = "api"; originalRule.match.pathMode = .any; originalRule.match.path = ""; originalRule.requiresToken = true; originalRule.token = "test-original"
        originalRule.upstream = .init(scheme: "http", host: "127.0.0.1", port: 8080)
        let fixture = CaddyProxyConfiguration(sites: [.init(id: "site", name: "入口", listen: ":8000", rules: [originalRule])], trustedProxyServers: [.init(listen: ":8000", ranges: ["192.0.2.3/32"], strict: true, clientIPHeaders: ["X-Forwarded-For"])])
        let source = try CaddyProxyDocument(source: skeleton).generated(fixture)
        let original = try CaddyProxyDocument(source: source).configuration
        originalRule = original.sites[0].rules[0]
        let siteID = original.sites[0].id
        var changed = original
        changed.sites[0].rules[0].token = "test-draft"
        let scope = "connection-a|server-a|agent-a|container-a|project-a"
        let draft = CaddyProxySavedDraft(scope: scope, baseline: source, configuration: changed, uncertain: false, savedAt: Date(timeIntervalSince1970: 123))
        let encoded = try draft.encoded()
        let restored = try CaddyProxySavedDraft.decoded(encoded, scope: scope)
        precondition(restored == draft && restored.configuration.sites[0].rules[0].token == "test-draft")
        precondition(!restored.conflicts(with: source))
        precondition(restored.conflicts(with: source + "# changed elsewhere\n"), "External edits must not be silently overwritten")
        let restoredOriginal = try CaddyProxyDocument(source: restored.baseline).configuration
        precondition(restoredOriginal == original)
        precondition(restored.configuration.trustedProxyServers == original.trustedProxyServers)
        precondition(restored.configuration.globalOptions == original.globalOptions, "Saved drafts retain the raw global block")
        let restoredFile = try CaddyProxyDocument(source: source).generated(restored.configuration)
        let checkedTrust26 = try CaddyProxyDocument(source: restoredFile).configuration.trustedProxyServers
        precondition(checkedTrust26 == original.trustedProxyServers, "Applying a restored rule draft retains trusted proxy settings")
        precondition(CaddyProxySavedDraft.ruleHasChanges(changed.sites[0].rules[0], siteID: siteID, baseline: original, current: changed))
        precondition(!CaddyProxySavedDraft.ruleHasChanges(originalRule, siteID: siteID, baseline: original, current: original))
        var added = original
        var newRule = originalRule; newRule.id = "other"; newRule.service = "other"; newRule.name = "新增"
        added.sites[0].rules.append(newRule)
        precondition(CaddyProxySavedDraft.ruleHasChanges(newRule, siteID: siteID, baseline: original, current: added))
        precondition(!CaddyProxySavedDraft.ruleHasChanges(originalRule, siteID: siteID, baseline: original, current: added), "Adding a rule must not mark unchanged rules as drafts")
        var disabled = original; disabled.sites[0].rules[0].enabled = false
        precondition(CaddyProxySavedDraft.ruleHasChanges(disabled.sites[0].rules[0], siteID: siteID, baseline: original, current: disabled))
        var moved = original
        var pathA = CaddyProxyRule(id: "path-a", name: "A"); pathA.match.path = "/a"; pathA.upstream = originalRule.upstream
        var pathB = pathA; pathB.id = "path-b"; pathB.match.path = "/b"
        moved.sites[0].rules += [pathA, pathB]
        var reordered = moved; reordered.sites[0].rules.swapAt(1, 2)
        precondition(CaddyProxySavedDraft.ruleHasChanges(pathA, siteID: siteID, baseline: moved, current: reordered))
        precondition(!CaddyProxySavedDraft.ruleHasChanges(originalRule, siteID: siteID, baseline: moved, current: reordered))
        do { _ = try CaddyProxySavedDraft.decoded(encoded, scope: "different-agent"); preconditionFailure("Draft crossed scopes") } catch { }
        let unknown = CaddyProxySavedDraft(scope: scope, baseline: source, configuration: changed, uncertain: true, savedAt: .now)
        let unknownRestored = try CaddyProxySavedDraft.decoded(unknown.encoded(), scope: scope)
        precondition(unknownRestored.uncertain, "An uncertain apply must remain uncertain across restart")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyA = String(repeating: "a", count: 64), keyB = String(repeating: "b", count: 64)
        let disk = CaddyProxyDraftDisk(directory: folder)
        let missing = try await disk.read(keyA)
        precondition(missing == nil)
        try await disk.write(encoded, key: keyA)
        let restarted = CaddyProxyDraftDisk(directory: folder)
        let reopened = try await restarted.read(keyA)
        let other = try await restarted.read(keyB)
        precondition(reopened == encoded && other == nil)
        try await restarted.write(encoded, key: keyB)
        try await restarted.write(nil, key: keyA)
        let retired = try await disk.read(keyA)
        let retained = try await disk.read(keyB)
        precondition(retired == nil && retained == encoded, "Apply/discard must retire only the target draft")
        let corrupt = Data("corrupt".utf8)
        try await disk.write(corrupt, key: keyB)
        do { _ = try CaddyProxySavedDraft.decoded(corrupt, scope: scope); preconditionFailure("Corrupt draft accepted") } catch { }
        let untouched = try await disk.read(keyB)
        precondition(untouched == corrupt, "Failed decoding must not discard local data")
        print("PASS: Caddy drafts survive reopen, preserve baseline/Token/uncertain state, isolate scopes, flag only changed rules and clear after apply/discard without touching other drafts")
    }
}
