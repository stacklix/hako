import Combine
import Foundation

@MainActor final class BuildCenterStore: ObservableObject {
    static let shared = BuildCenterStore()
    @Published private(set) var configuration = BuildCenterConfiguration()
    @Published private(set) var states: [BuildCenterKey: BuildCenterSourceState] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var configurationError: String?
    private let defaults: UserDefaults
    private var observation: AnyCancellable?
    var applications: [BuildCenterApplication] { [.hako] + configuration.applications }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
        observation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.reload() }
    }

    private func reload() {
        do {
            let data = defaults.data(forKey: BuildCenterConfiguration.storageKey)
            let config = try data.map { try JSONDecoder().decode(BuildCenterConfiguration.self, from: $0) } ?? BuildCenterConfiguration()
            if let message = config.validationMessage { throw HakoError(message: message) }
            configurationError = nil
            guard config != configuration else { return }
            let unchanged = Set(([BuildCenterApplication.hako] + config.applications)
                .filter { applications.contains($0) }.map(\.id))
            states = config.connection == configuration.connection ? states.filter { unchanged.contains($0.key.applicationID) } : [:]
            configuration = config
        } catch { configurationError = "应用配置读取失败，已保留原始配置。" }
    }

    func save(_ app: BuildCenterApplication) throws {
        guard !app.isBuiltin else { throw HakoError(message: "Hako 为内置应用，无需配置。") }
        var config = configuration
        if let index = config.applications.firstIndex(where: { $0.id == app.id }) { config.applications[index] = app }
        else { config.applications.append(app) }
        try persist(config)
    }

    func saveConnection(_ connection: BuildServiceConnection) throws {
        var config = configuration; config.connection = connection
        try persist(config)
    }

    func remove(_ id: String) throws {
        var config = configuration
        config.applications.removeAll { $0.id == id }
        try persist(config)
    }

    func reorder(from: IndexSet, to: Int) throws {
        // Keep the native reorder operation out of the persistence model.
        var config = configuration
        let moving = from.sorted().map { config.applications[$0] }
        let destination = to - from.filter { $0 < to }.count
        for index in from.sorted().reversed() { config.applications.remove(at: index) }
        config.applications.insert(contentsOf: moving, at: destination)
        try persist(config)
    }

    private func persist(_ config: BuildCenterConfiguration) throws {
        if let message = config.validationMessage { throw HakoError(message: message) }
        guard configurationError == nil else { throw HakoError(message: "请先恢复有效的应用配置，避免覆盖无法读取的数据。") }
        let data = try JSONEncoder().encode(config)
        guard data.count <= CloudPreferenceState.maximumRecordBytes else { throw HakoError(message: "应用配置超过 iCloud 同步大小限制。") }
        defaults.set(data, forKey: BuildCenterConfiguration.storageKey)
        reload()
    }

    func state(_ app: BuildCenterApplication, _ source: BuildCenterSource) -> BuildCenterSourceState {
        states[BuildCenterKey(applicationID: app.id, source: source)] ?? BuildCenterSourceState()
    }

    func refresh(extra: BuildCenterApplication? = nil) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let config = configuration
        let apps = applications + (extra.map { item in applications.contains(where: { $0.id == item.id }) ? [] : [item] } ?? [])
        let preferLocal = AppNetworkService.shared.isLocal
        let token: String
        do { token = try TokenStore.read() }
        catch { token = "" }
        await withTaskGroup(of: (BuildCenterApplication, BuildCenterSource, BuildCenterSourceState).self) { group in
            for app in apps {
                for source in app.sources {
                    let previous = state(app, source)
                    group.addTask {
                        let state = await BuildCenterClient(token: token).fetch(app, source: source, previous: previous,
                            connection: config.connection, preferLocal: preferLocal)
                        return (app, source, state)
                    }
                }
            }
            for await (app, source, state) in group {
                guard !Task.isCancelled, configuration == config else { group.cancelAll(); return }
                guard applications.contains(app) || extra == app else { continue }
                states[BuildCenterKey(applicationID: app.id, source: source)] = state
            }
        }
    }
}
