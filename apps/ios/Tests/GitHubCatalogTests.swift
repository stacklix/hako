import Foundation

@main enum GitHubCatalogTests {
    static func rejects(_ operation: () throws -> Void) {
        do { try operation(); fatalError("Unexpectedly accepted invalid configuration") }
        catch {}
    }

    @MainActor static func main() async throws {
        let suite = "GitHubCatalogTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = try GitHubCatalog.load(defaults)
        precondition(initial.profiles.isEmpty)
        let shared = GitHubSettings.named("example/logs", branch: "data/main")
        let restricted = GitHubSettings.named("example/archive", branch: "master")
        let logs = GitHubProfile(settings: shared, isPrivate: false)
        let archive = GitHubProfile(settings: restricted, isPrivate: true)
        let standalone = GitHubProfile(settings: .named("example/standalone", branch: "main"), isPrivate: true)
        var saved = initial
        for profile in [logs, archive, standalone] { try saved.update(profile) }
        try saved.save(over: initial, defaults: defaults)
        @MainActor func options(_ target: GitHubTarget) throws -> GitHubCatalog.Options {
            try GitHubCatalog.options(for: target, defaults: defaults)
        }
        let byBranch = GitHubSelection(target: HakoApplications.example) { $0.filter { $0.branch == "main" } }
        let policies: [GitHubSelection] = [.usage, .sports, .crypto, .notebook, byBranch]
        @MainActor func commit(_ id: String?, _ snapshot: GitHubCatalog.Options) throws {
            let selection = policies.first { $0.target == snapshot.target }!
            try selection.save(id, for: snapshot, defaults: defaults)
        }
        let usage = try options(.usage)
        let sports = try options(.sports)
        let crypto = try options(.crypto)
        let notebook = try options(.notebook)
        precondition(GitHubSelection.notebook.selectableRepositories(notebook.repositories) == [archive.option, standalone.option])
        rejects { try commit(logs.id, notebook) }
        try commit(archive.id, notebook)
        let chosen = try options(.notebook)
        precondition(chosen.selectedID == archive.id)
        try commit(nil, chosen)
        let all = saved.profiles.map(\.option)
        let extra = try options(HakoApplications.example)
        precondition([usage, sports, crypto, extra].allSatisfy { $0.repositories == all })
        precondition(GitHubSelection.usage.selectableRepositories(all) == all)
        precondition(GitHubSelection.sports.selectableRepositories(all) == all)
        precondition(GitHubSelection.crypto.selectableRepositories(all) == [archive.option, standalone.option])
        precondition(GitHubSelection.crypto.selectableRepositories([logs.option]).isEmpty)
        rejects { try GitHubSelection.usage.save(logs.id, for: crypto, defaults: defaults) }
        precondition(byBranch.selectableRepositories(all) == [standalone.option])
        rejects { try commit(archive.id, extra) }
        rejects { try commit(logs.id, extra) }
        try commit(standalone.id, extra)
        let linked = try GitHubCatalog.load(defaults)
        precondition(linked.consumers(of: standalone.id) == [HakoApplications.example])
        var changing = linked
        var changedBranch = standalone
        changedBranch.settings.branch = "feature"
        try changing.update(changedBranch)
        precondition(changing.profile(for: HakoApplications.example) == changedBranch)
        precondition(!byBranch.accepts(changedBranch.option))
        try commit(nil, options(HakoApplications.example))
        let beforeSave = try GitHubCatalog.load(defaults)
        precondition(beforeSave == saved && usage.selectedID == nil)
        try commit(logs.id, usage)
        try commit(logs.id, sports)
        try commit(archive.id, crypto)
        rejects { try commit(standalone.id, usage) }
        rejects { _ = try options(GitHubTarget(key: "crypto", title: "加密资产")) }
        let bound = try GitHubCatalog.load(defaults)
        let wrongPolicy = GitHubTarget(key: "usage", title: "使用时间")
        precondition(bound.profile(for: wrongPolicy) == nil)
        let unregistered = GitHubTarget(key: "crypto", title: "加密资产")
        precondition(bound.profile(for: unregistered) == nil)
        precondition(bound.profile(for: .crypto) == archive && bound.profile(for: .usage) == logs)
        precondition(Set(bound.consumers(of: logs.id)) == [.usage, .sports])
        struct Previous: Encodable {
            let profiles: [GitHubProfile]
            let selections: [String: String]
        }
        let previous = Previous(profiles: saved.profiles, selections: [
            "usage": logs.id, "sports": logs.id, "crypto": archive.id,
            "build.hako": logs.id, "build.custom": standalone.id
        ])
        defaults.set(try JSONEncoder().encode(previous), forKey: GitHubCatalog.storageKey)
        let migrated = try GitHubCatalog.load(defaults)
        precondition(migrated == bound)
        let persisted = try JSONDecoder().decode(GitHubCatalog.self, from: defaults.data(forKey: GitHubCatalog.storageKey)!)
        precondition(persisted == bound && persisted.consumers(of: standalone.id).isEmpty)
        var catalog = migrated
        rejects { try catalog.remove(logs.id) }
        rejects { try commit(logs.id, options(.crypto)) }
        rejects { try commit("missing", options(.sports)) }
        var edited = archive
        edited.isPrivate = false
        try catalog.update(edited)
        precondition(catalog.profile(for: .crypto) == edited)
        precondition(!GitHubSelection.crypto.accepts(edited.option))
        try catalog.update(archive)
        rejects { try catalog.update(GitHubProfile(settings: .named("EXAMPLE/logs.git", branch: shared.branch), isPrivate: false)) }
        var otherBranch = GitHubProfile(settings: .named("example/archive", branch: "other"), isPrivate: true)
        try catalog.update(otherBranch)
        otherBranch.isPrivate = false
        try catalog.update(otherBranch)
        precondition(catalog.profile(for: .crypto) == edited)
        try catalog.update(archive)
        let stale = try options(.sports)
        var renamed = standalone
        renamed.settings.branch = "changed"
        try catalog.update(renamed)
        try catalog.save(over: migrated, defaults: defaults)
        rejects { try commit(standalone.id, stale) }
        try commit(archive.id, options(.sports))
        try commit(archive.id, options(.usage))
        try commit(nil, options(.crypto))
        let unbound = try GitHubCatalog.load(defaults)
        precondition(unbound.profile(for: .sports) == archive && unbound.profile(for: .usage) == archive)
        precondition(unbound.profile(for: .crypto) == nil && unbound.profiles == catalog.profiles)
        catalog = unbound
        try catalog.remove(logs.id)
        try catalog.update(edited)
        precondition(catalog.profiles.contains(otherBranch))
        precondition(catalog.profile(for: .sports) == edited && catalog.profile(for: .crypto) == nil)
        try catalog.save(over: unbound, defaults: defaults)
        let reopened = try GitHubCatalog.load(defaults)
        precondition(reopened == catalog)
        rejects { try migrated.save(over: migrated, defaults: defaults) }
        defaults.set(Data([0xff]), forKey: GitHubCatalog.storageKey)
        rejects { _ = try GitHubCatalog.load(defaults) }
        precondition(defaults.data(forKey: GitHubCatalog.storageKey) == Data([0xff]))
        try await verifyAssetAccess(archive: archive.option, publicRepo: logs.option)
        print("GitHub catalog, per-module filtering, binding and visibility tests passed")
    }

    private static func verifyAssetAccess(archive: GitHubRepositoryOption, publicRepo: GitHubRepositoryOption) async throws {
        let remote = RepositoryProbe(option: archive)
        let assets = CryptoGitHubRepository(base: remote)
        precondition(assets.isConfigured && assets.storageScope == "private|scope")
        _ = try await assets.listFiles(in: "data")
        _ = try await assets.readFile(at: "data/a", revision: nil)
        _ = try await assets.commit(files: [:], expectedHead: "head", message: .init(headline: "test"))
        precondition(remote.checks == 3 && remote.accesses == 3)

        remote.visibility = false
        do { _ = try await assets.listFiles(in: "data"); fatalError("Listed a public archive") } catch {}
        do { _ = try await assets.readFile(at: "data/a", revision: nil); fatalError("Read a public archive") } catch {}
        do { _ = try await assets.commit(files: [:], expectedHead: "head", message: .init(headline: "test"))
            fatalError("Committed to a public archive")
        } catch {}
        remote.visibility = nil
        do { _ = try await assets.commit(files: [:], expectedHead: "head", message: .init(headline: "test"))
            fatalError("Committed without verifying visibility")
        } catch {}
        precondition(remote.checks == 7 && remote.accesses == 3)

        for option in [publicRepo, nil] {
            let invalid = RepositoryProbe(option: option)
            let repository = CryptoGitHubRepository(base: invalid)
            precondition(!repository.isConfigured)
            do { _ = try await repository.listFiles(in: "data"); fatalError("Accepted invalid binding") } catch {}
            precondition(invalid.checks == 0 && invalid.accesses == 0)
        }
    }
}

private final class RepositoryProbe: GitHubRemoteRepository {
    func readData(at path: String, revision: String) async throws -> Data { fatalError("unexpected binary read") }
    func commit(data: [String: Data], deleting: Set<String>, expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        fatalError("unexpected binary commit")
    }
    let configuredOption: GitHubRepositoryOption?
    let storageScope = "scope"
    var visibility: Bool? = true
    var checks = 0
    var accesses = 0
    init(option: GitHubRepositoryOption?) { configuredOption = option }
    func remoteIsPrivate() async throws -> Bool {
        checks += 1
        guard let visibility else { throw HakoError(message: "offline") }
        return visibility
    }
    func listFiles(in directory: String) async throws -> GitHubDirectorySnapshot {
        accesses += 1
        return .init(head: "head", entries: [])
    }
    func readFile(at path: String, revision: String?) async throws -> GitHubFileSnapshot {
        accesses += 1
        return .init(head: "head", text: nil, lastCommitAt: nil)
    }
    func commit(files: [String: String], expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        accesses += 1
        return .unchanged
    }
}
