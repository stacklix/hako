import Foundation
import Combine

@MainActor final class MihomoStore: ObservableObject {
    static let shared = MihomoStore()
    @Published private(set) var configuration = MihomoConfiguration()
    @Published private(set) var revision = UUID()
    @Published private(set) var data: [String: MihomoJSON] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var updated: [String: Date] = [:]
    @Published private(set) var busy = false
    @Published private(set) var loading = false
    @Published private(set) var configurationError: String?
    @Published private(set) var resetPreferences = MihomoResetPreferences()
    @Published private(set) var resetPreferenceError: String?
    @Published private(set) var devicePreferences = MihomoDevicePreferences()
    @Published private(set) var devicePreferenceError: String?
    private var devicePreferencesLoaded = false
    @Published private(set) var routeTitle = "尚未连接"
    @Published private(set) var message: String?
    @Published var operationError: String?
    private var loaded = false
    private var publicConnectionChanges: AnyCancellable?
    init() {
        publicConnectionChanges = NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave).sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.revision = UUID(); self.refreshState.invalidate(); self.loading = false
            }
        }
    }
    private var resetPreferencesLoaded = false
    private var refreshState = MihomoRefreshState()
    private var messageDismissal: Task<Void, Never>?
    private func clearMessage() {
        messageDismissal?.cancel()
        messageDismissal = nil
        message = nil
    }
    private func showMessage(_ text: String) {
        clearMessage()
        message = text
        messageDismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.message = nil
            self?.messageDismissal = nil
        }
    }
    var connection: MihomoConnection? { configuration.connections.first { $0.id == configuration.selectedID } }
    var profiles: [MihomoProfile] { (data["profiles"]?.array ?? []).map { MihomoProfile(raw: $0) } }
    var proxies: [String: MihomoJSON] { data["proxies"]?["proxies"].object ?? [:] }
    var groups: [String] { proxies.keys.filter { proxies[$0]?["all"].array != nil }.sorted() }
    var connections: [MihomoJSON] { data["connections"]?["connections"].array ?? [] }
    var rules: [MihomoJSON] { data["rules"]?["rules"].array ?? [] }
    var fallbackTarget: String? { MihomoRouting.fallbackTarget(rules) }
    var fallbackGroup: String? { MihomoRouting.defaultGroup(rules: rules, proxies: proxies) }
    var favorites: Set<String> { configuration.favorites[connection?.id ?? ""] ?? [] }
    static func client(_ connection: MihomoConnection) throws -> MihomoClient {
        try MihomoClient(connection: connection, frp: AppServices.frpHTTP(), isLocal: {
            try await Self.trustedNetwork()
        })
    }
    private static func trustedNetwork() async throws -> Bool {
        let service = LocalNetworkService.shared
        await service.refresh()
        try Task.checkCancellation()
        return service.isLocal
    }
    func operation() async throws -> MihomoOperation {
        guard let connection else { throw MihomoFailure(message: "请先添加 Mihomo 连接。") }
        return try await Self.client(connection).operation()
    }
    func withGroupAccess<T>(_ action: (MihomoOperation) async throws -> T) async throws -> T {
        guard !busy else { throw MihomoFailure(message: "请等待当前操作完成。") }
        revision = UUID(); refreshState.invalidate(); loading = false; busy = true; clearMessage()
        defer { busy = false }
        return try await action(try await operation())
    }
    func load() {
        loadResetPreferences()
        loadDevicePreferences()
        guard !loaded else { return }
        do {
            configuration = try MihomoCredentials.load()
            if connection == nil { configuration.selectedID = configuration.connections.first?.id }
            loaded = true; configurationError = nil
        } catch { configurationError = "无法读取钥匙串中的 Mihomo 配置，请解锁后重试。原配置未改动。" }
    }
    func loadDevicePreferences() {
        guard !devicePreferencesLoaded else { return }
        do {
            devicePreferences = try MihomoCredentials.loadDevicePreferences()
            devicePreferencesLoaded = true; devicePreferenceError = nil
        } catch { devicePreferenceError = "无法读取设备备注，请解锁后重试；原备注未改动。" }
    }
    func deviceName(_ ip: String) -> String {
        guard !ip.isEmpty else { return "未提供来源 IP" }
        let name = devicePreferences.alias(connectionID: connection?.id ?? "", ip: ip)
        return name.isEmpty ? ip : name
    }
    func saveDeviceAlias(_ name: String, ip: String, connectionID: String) throws {
        guard loaded, devicePreferencesLoaded, devicePreferenceError == nil, connection?.id == connectionID else {
            throw MihomoFailure(message: "请先成功读取原备注并确认当前实例，避免覆盖其他设置。")
        }
        var next = devicePreferences
        try next.set(name, connectionID: connectionID, ip: ip)
        try MihomoCredentials.saveDevicePreferences(next)
        devicePreferences = next
    }
    func loadResetPreferences() {
        guard !resetPreferencesLoaded else { return }
        do {
            resetPreferences = try MihomoCredentials.loadResetPreferences()
            resetPreferencesLoaded = true; resetPreferenceError = nil
        } catch { resetPreferenceError = "无法读取重置时间设置，请解锁后重试；原设置未改动。" }
    }
    func resetSchedule(profileID: String) -> MihomoResetSchedule? {
        guard let connection else { return nil }
        return resetPreferences.schedule(connectionID: connection.id, profileID: profileID)
    }
    func saveResetSchedule(_ schedule: MihomoResetSchedule?, connectionID: String, profileID: String) throws {
        guard loaded, resetPreferencesLoaded, resetPreferenceError == nil else {
            throw MihomoFailure(message: "请先成功读取原重置时间设置，避免覆盖。")
        }
        guard !busy, configuration.connections.contains(where: { $0.id == connectionID }) else {
            throw MihomoFailure(message: "实例已变化或正在执行操作，请返回后重试。")
        }
        var next = resetPreferences
        try next.set(schedule, connectionID: connectionID, profileID: profileID)
        try MihomoCredentials.saveResetPreferences(next)
        resetPreferences = next
    }
    private func persist(_ next: MihomoConfiguration, reset: Bool) throws {
        guard loaded, configurationError == nil else { throw MihomoFailure(message: "请先成功读取原配置，避免覆盖。") }
        guard !busy else { throw MihomoFailure(message: "请等待当前操作完成。") }
        try MihomoCredentials.save(next)
        configuration = next
        if reset { revision = UUID(); refreshState.invalidate(); loading = false; data = [:]; errors = [:]; updated = [:]; routeTitle = "尚未连接"; clearMessage(); operationError = nil }
    }
    func save(_ value: MihomoConnection) throws {
        let value = try value.normalized()
        var next = configuration
        if let index = next.connections.firstIndex(where: { $0.id == value.id }) { next.connections[index] = value }
        else { next.connections.append(value) }
        next.selectedID = value.id
        try HakoRouteTokens.shared.registerChild(owner: value.routeOwner, applications: value.routeDefinitions()) {
            try persist(next, reset: true)
        }
    }
    func select(_ id: String) throws {
        guard configuration.connections.contains(where: { $0.id == id }) else { return }
        var next = configuration; next.selectedID = id
        try persist(next, reset: true)
    }
    func remove(_ id: String) throws {
        var next = configuration; next.connections.removeAll { $0.id == id }; next.favorites[id] = nil
        if next.selectedID == id { next.selectedID = next.connections.first?.id }
        try HakoRouteTokens.shared.registerChild(owner: "mihomo:" + id, applications: []) {
            try persist(next, reset: true)
        }
    }
    func favorite(_ node: String) {
        guard let id = connection?.id else { return }
        var next = configuration, values = favorites
        if values.contains(node) { values.remove(node) } else { values.insert(node) }
        next.favorites[id] = values
        do { try persist(next, reset: false) } catch { operationError = error.localizedDescription }
    }
    func appearance(_ value: String) {
        guard ["system", "light", "dark"].contains(value) else { return }
        var next = configuration; next.appearance = value
        do { try persist(next, reset: false) } catch { operationError = error.localizedDescription }
    }
    func refresh(_ tab: MihomoTab) async {
        guard !busy, connection != nil, !Task.isCancelled else { return }
        let generation = revision, token = refreshState.begin(); loading = true
        defer { if refreshState.finish(token) { loading = false } }
        do {
            let operation = try await operation()
            guard revision == generation, refreshState.owns(token) else { return }
            routeTitle = operation.displayRouteTitle
            let resources: [(String, MihomoOperation.API, [String])]
            switch tab {
            case .overview: resources = [("version", .core, ["version"]), ("configs", .core, ["configs"]), ("connections", .core, ["connections"]), ("proxies", .core, ["proxies"]), ("rules", .core, ["rules"]), ("profiles", .control, ["profiles"]), ("kernel", .control, ["kernel", "status"])]
            case .nodes: resources = [("proxies", .core, ["proxies"]), ("rules", .core, ["rules"])]
            case .subscriptions: resources = [("profiles", .control, ["profiles"])]
            case .connections: resources = [("connections", .core, ["connections"])]
            case .more: resources = [("kernel", .control, ["kernel", "status"]), ("info", .control, ["info"]), ("profiles", .control, ["profiles"])]
            case .routing: resources = [("configs", .core, ["configs"]), ("rules", .core, ["rules"]), ("proxies", .core, ["proxies"])]
            }
            for (key, api, path) in resources {
                do {
                    let value = try await operation.call(api, path)
                    try Task.checkCancellation()
                    guard revision == generation, refreshState.owns(token) else { return }
                    if key == "profiles", value.array == nil { throw MihomoFailure(message: "配置列表格式错误。") }
                    if key == "connections", MihomoTrendHistory.connections(value) == nil { throw MihomoFailure(message: "连接列表格式错误。") }
                    if key == "rules", value["rules"].array == nil { throw MihomoFailure(message: "规则响应格式错误。") }
                    data[key] = value; errors[key] = nil; updated[key] = .now
                } catch is CancellationError { return }
                catch {
                    guard revision == generation, refreshState.owns(token) else { return }
                    errors[key] = error.localizedDescription
                }
            }
            if revision == generation, refreshState.owns(token) { errors["route"] = nil }
        } catch is CancellationError { }
        catch { if revision == generation, refreshState.owns(token) { errors["route"] = error.localizedDescription } }
    }
    func perform(_ action: MihomoAction, tab: MihomoTab) async -> Bool {
        guard !busy else { return false }
        revision = UUID(); refreshState.invalidate(); loading = false
        busy = true; clearMessage(); operationError = nil
        let generation = revision
        var succeeded = false
        do {
            let operation = try await operation()
            let result = try await operation.execute(action)
            guard revision == generation else { busy = false; return false }
            showMessage(result); succeeded = true
        } catch { if revision == generation { operationError = error.localizedDescription } }
        busy = false
        await refresh(tab)
        return succeeded
    }
}
