import Foundation

// Views and running tasks own stores. Reopening a workspace can join either owner
// without keeping an inactive notebook (including its conversation) in memory.
@MainActor final class NotebookSessions<Scope: Equatable, Store: AnyObject> {
    private struct Entry {
        let scope: Scope
        weak var store: Store?
    }
    private var entries: [Entry] = []
    private var latest: (scope: Scope, thread: UUID)?

    func open(_ scope: Scope, create: () -> Store) -> Store {
        entries.removeAll { $0.store == nil }
        if let store = entries.first(where: { $0.scope == scope })?.store { return store }
        let store = create()
        entries.append(Entry(scope: scope, store: store))
        return store
    }

    func remember(_ thread: UUID, in scope: Scope) {
        latest = (scope, thread)
    }

    func thread(in scope: Scope, messages: [NotebookMessage], working: UUID?, draft: UUID?) -> UUID? {
        if let working, let message = messages.last(where: { $0.id == working }) { return message.thread }
        if let draft { return draft }
        // Retrying a message in an older conversation doesn't reorder the message array.
        if let latest, latest.scope == scope, messages.contains(where: { $0.thread == latest.thread }) {
            return latest.thread
        }
        return messages.last?.thread
    }
}

struct NotebookConfiguration: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var directory = "/"
    var automatic = true
    var confirm = false

    func location(_ repository: GitHubRepositoryOption?) -> String {
        guard let repository else { return "仅保存在本机" }
        return repository.label + (directory == "/" ? " · 根目录 /" : " / " + directory)
            + (repository.isPrivate ? "" : " · 已暂停同步")
    }
}

struct NotebookLibrary: Codable, Equatable {
    static let key = "notebook.library"
    private(set) var items: [NotebookConfiguration] = []
    private(set) var activeID: UUID?
    var active: NotebookConfiguration? { items.first { $0.id == activeID } }

    static func load(_ defaults: UserDefaults = .standard) throws -> Self {
        guard let data = defaults.data(forKey: key) else { return Self() }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.active != nil else { throw HakoError(message: "无法读取当前笔记本。") }
        return value
    }

    func excludedFolders(for item: NotebookConfiguration, catalog: GitHubCatalog) -> Set<String> {
        guard let repo = catalog.profile(for: .notebook, slot: item.id)?.option else { return [] }
        let prefix = item.directory == "/" ? "" : item.directory + "/"
        return Set(items.compactMap { other in
            guard other.id != item.id, other.directory != "/", other.directory.hasPrefix(prefix),
                  let target = catalog.profile(for: .notebook, slot: other.id)?.option,
                  target.fullName.lowercased() == repo.fullName.lowercased(), target.branch == repo.branch
            else { return nil }
            return String(other.directory.dropFirst(prefix.count))
        })
    }

    func validated(_ item: NotebookConfiguration, repository: String?, catalog: GitHubCatalog) throws -> NotebookConfiguration {
        var value = item
        value.name = item.name.notebookTrimmed
        guard !value.name.isEmpty, !value.name.contains(where: \.isNewline) else { throw HakoError(message: "请填写笔记本名称。") }
        guard let repository else {
            value.directory = "/"
            return value
        }
        guard let profile = catalog.profiles.first(where: { $0.id == repository }),
              GitHubSelection.notebook.accepts(profile.option) else { throw HakoError(message: "请选择可用的私有仓库。") }
        guard let directory = NotebookSync.normalizedDirectory(item.directory) else {
            throw HakoError(message: "请填写 / 或有效目录，例如 /daily。目录中不能包含空路径或上级目录。")
        }
        if let other = items.first(where: {
            $0.id != item.id && $0.directory == directory && catalog.profile(for: .notebook, slot: $0.id)?.id == repository
        }) {
            throw HakoError(message: "此仓库的该目录已由「\(other.name)」使用，请更换目录。")
        }
        value.directory = directory
        return value
    }

    @MainActor func save(_ item: NotebookConfiguration, repository: String?, catalog: GitHubCatalog,
                         defaults: UserDefaults = .standard) throws {
        guard try Self.load(defaults) == self else { throw HakoError(message: "笔记本已变更，请重新打开设置。") }
        let value = try validated(item, repository: repository, catalog: catalog)
        var next = self
        if let index = items.firstIndex(where: { $0.id == value.id }) { next.items[index] = value }
        else { next.items.append(value) }
        next.activeID = value.id
        let data = try JSONEncoder().encode(next)
        var updated = catalog
        try updated.bind(repository, for: .notebook, slot: value.id)
        try updated.save(over: catalog, defaults: defaults) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
