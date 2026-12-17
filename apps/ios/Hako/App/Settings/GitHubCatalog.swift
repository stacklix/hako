import Foundation

struct GitHubProfile: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var settings = GitHubSettings()
    var isPrivate = true

    var option: GitHubRepositoryOption {
        GitHubRepositoryOption(id: id, fullName: settings.fullName, branch: settings.branch, isPrivate: isPrivate)
    }
}

struct GitHubCatalog: Codable, Equatable {
    static let storageKey = "github.repositories"
    private(set) var profiles: [GitHubProfile] = []
    private var selections: [String: String] = [:]

    // A child edits one selection, never a writable copy of the entire catalog.
    struct Options {
        let target: GitHubTarget
        let repositories: [GitHubRepositoryOption]
        let selectedID: String?
    }

    func profile(for target: GitHubTarget, slot: UUID? = nil) -> GitHubProfile? {
        guard HakoApplications.gitHubTargets.contains(target) else { return nil }
        let key = slot.map { target.key + ":" + $0.uuidString } ?? target.key
        return profiles.first { $0.id == selections[key] }
    }

    // One registered app may manage separate bindings for multiple workspaces.
    mutating func bind(_ id: String?, for target: GitHubTarget, slot: UUID) throws {
        guard HakoApplications.gitHubTargets.contains(target),
              id == nil || profiles.contains(where: { $0.id == id }) else {
            throw HakoError(message: "应用或仓库不可用，请重新打开设置。")
        }
        selections[target.key] = nil
        selections[target.key + ":" + slot.uuidString] = id
    }

    @MainActor static func options(for target: GitHubTarget, defaults: UserDefaults = .standard) throws -> Options {
        guard HakoApplications.gitHubTargets.contains(target) else { throw HakoError(message: "应用未注册仓库配置。") }
        let catalog = try load(defaults)
        return Options(target: target, repositories: catalog.profiles.map(\.option),
                       selectedID: catalog.selections[target.key])
    }

    @MainActor static func saveSelection(_ id: String?, for options: Options, defaults: UserDefaults = .standard) throws {
        let target = options.target
        let current = try load(defaults)
        guard HakoApplications.gitHubTargets.contains(target), current.selections[target.key] == options.selectedID else {
            throw HakoError(message: "此应用的仓库选择已变更，请重新打开设置。")
        }
        if let id {
            guard let profile = current.profiles.first(where: { $0.id == id }), options.repositories.contains(profile.option) else {
                throw HakoError(message: "仓库配置已变更或不可用，请重新打开设置。")
            }
        }
        var updated = current
        updated.selections[target.key] = id
        try updated.save(over: current, defaults: defaults)
    }

    mutating func update(_ profile: GitHubProfile) throws {
        try profile.settings.validate()
        let others = profiles.filter { $0.id != profile.id && $0.settings.fullName.lowercased() == profile.settings.fullName.lowercased() }
        guard !others.contains(where: { $0.settings.branch == profile.settings.branch }) else {
            throw HakoError(message: "该仓库和分支已添加。")
        }
        // Visibility belongs to the repository, even if several branches are configured.
        let affected = Set(others.map(\.id) + [profile.id])
        for index in profiles.indices where affected.contains(profiles[index].id) {
            profiles[index].isPrivate = profile.isPrivate
        }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
    }

    mutating func remove(_ id: String) throws {
        guard !selections.values.contains(id) else {
            throw HakoError(message: "仓库仍在使用，请先在对应应用内切换或取消选择。")
        }
        profiles.removeAll { $0.id == id }
    }

    func consumers(of id: String) -> [GitHubTarget] {
        HakoApplications.gitHubTargets.filter { target in
            selections.contains { key, value in
                value == id && (key == target.key || key.hasPrefix(target.key + ":"))
            }
        }
    }

    @MainActor static func load(_ defaults: UserDefaults = .standard) throws -> Self {
        guard let data = defaults.data(forKey: storageKey) else { return Self() }
        var catalog = try JSONDecoder().decode(Self.self, from: data)
        // 0.16.12 linked build sources to this catalog. Detach those bindings only.
        if catalog.selections.keys.contains(where: { $0.hasPrefix("build.") }) {
            catalog.selections = catalog.selections.filter { !$0.key.hasPrefix("build.") }
            defaults.set(try catalog.encoded(), forKey: storageKey)
        }
        return catalog
    }

    @MainActor static func selected(_ target: GitHubTarget, slot: UUID? = nil) -> GitHubProfile? {
        try? load().profile(for: target, slot: slot)
    }

    func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CloudPreferenceState.maximumRecordBytes else {
            throw HakoError(message: "仓库配置超过 iCloud 同步大小限制。")
        }
        return data
    }

    @MainActor func save(over original: Self, defaults: UserDefaults = .standard,
                         beforeSave: () throws -> Void = {}) throws {
        guard try Self.load(defaults) == original else {
            throw HakoError(message: "仓库配置已变更，请重新打开设置。")
        }
        let data = try encoded()
        try beforeSave()
        if self != original { defaults.set(data, forKey: Self.storageKey) }
    }
}
