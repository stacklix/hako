import Combine
import Foundation

@MainActor enum BuildServiceCredentials {
    private static let storage = SecureStorage.namespace("me.stackli.hako.build-service")
    static func read(for endpoint: URL) throws -> String {
        guard let data = try storage.read(account: endpoint.absoluteString) else { return "" }
        guard let value = String(data: data, encoding: .utf8) else { throw HakoError(message: "构建服务 Token 格式无效。") }
        return value
    }
    static func save(_ token: String, for endpoint: URL) throws {
        let token = BuildServiceToken.normalized(token)
        if let message = BuildServiceToken.validationMessage(token) { throw HakoError(message: message) }
        if token.isEmpty { try storage.delete(account: endpoint.absoluteString) }
        else { try storage.save(Data(token.utf8), account: endpoint.absoluteString, accessibility: .afterFirstUnlock) }
    }
}

@MainActor final class BuildCenterStore: ObservableObject {
    static let shared = BuildCenterStore()
    @Published private(set) var configuration = BuildCenterConfiguration()
    @Published private(set) var states: [BuildCenterKey: BuildCenterSourceState] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var submitting: Set<String> = []
    @Published private(set) var configurationError: String?
    private let defaults: UserDefaults
    private var observation: AnyCancellable?
    private var publicObservation: AnyCancellable?
    private var publicRevision = UUID()
    var applications: [BuildCenterApplication] { [.hako] + configuration.applications }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
        observation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.reload() }
        publicObservation = NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                self.publicRevision = UUID()
                self.states = self.states.filter { $0.key.source != .service }
                Task {
                    await self.refresh()
                    await BuildPushSubscription.shared.syncBuildService()
                }
            }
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

    func submit(_ app: BuildCenterApplication, summary: String, requestID: UUID) async throws -> ServiceBuildTask {
        guard submitting.insert(app.bundleID).inserted else {
            throw BuildServiceSubmissionFailure(message: "正在提交此应用的构建，请稍候。")
        }
        defer { submitting.remove(app.bundleID) }
        let connection = configuration.connection
        guard let endpoint = connection.buildTriggerURL else { throw BuildServiceSubmissionFailure(message: "请先选择公网入口并填写构建触发路径。") }
        let token = try BuildServiceCredentials.read(for: endpoint)
        let result = try await BuildCenterClient().submit(app, summary: summary, requestID: requestID, connection: connection, serviceToken: token, endpoint: endpoint)
        if configuration.connection == connection && connection.buildTriggerURL == endpoint {
            var current = state(app, .service)
            let previous = current.local
            let active = ["queued", "running", "stalled"].contains(result.task.state)
            current.local = ServiceBuildSnapshot(appId: app.serviceAppID, bundleId: app.bundleID, stale: false,
                updatedAt: .now, active: (active ? [result.task] : []) + (previous?.active.filter { $0.id != result.task.id } ?? []),
                history: Array(((active ? [] : [result.task]) + (previous?.history.filter { $0.id != result.task.id } ?? [])).prefix(10)), hostUsage: previous?.hostUsage)
            current.buildError = nil; current.checkedAt = .now; current.buildsCheckedAt = .now
            states[BuildCenterKey(applicationID: app.id, source: .service)] = current
        }
        return result.task
    }

    func refresh(extra: BuildCenterApplication? = nil) async {
        guard !refreshing else { return }
        let revision = publicRevision
        refreshing = true
        defer {
            refreshing = false
            if revision != publicRevision { Task { await self.refresh(extra: extra) } }
        }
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
            for await (app, source, fetched) in group {
                guard !Task.isCancelled, configuration == config else { group.cancelAll(); return }
                if source == .service && revision != publicRevision { continue }
                guard applications.contains(app) || extra == app else { continue }
                var state = fetched
                let current = self.state(app, source)
                if let newer = current.buildsCheckedAt, state.buildsCheckedAt == nil || newer > state.buildsCheckedAt! {
                    state.local = current.local; state.githubBuilds = current.githubBuilds
                    state.buildError = current.buildError; state.buildsCheckedAt = newer
                }
                states[BuildCenterKey(applicationID: app.id, source: source)] = state
            }
        }
    }
}
