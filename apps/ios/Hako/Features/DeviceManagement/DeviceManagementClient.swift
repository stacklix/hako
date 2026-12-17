import Foundation
import Combine
import CryptoKit

@MainActor final class DeviceManagementClient: ObservableObject {
    static let shared = DeviceManagementClient(usePairing: true)
    static let serverOnly = DeviceManagementClient()
    @Published private(set) var connections = KageConnections()
    private(set) var activeEndpoint: DeviceEndpoint?
    private var networkSubscription: AnyCancellable?
    private var routeSubscriptions = Set<AnyCancellable>()
    var profile: KageProfile? { activeProfile }
    func connection(_ id: String) -> KageProfile? { connections.profiles.first { $0.id == id } }
    @Published private var profileReadFailed = false
    private var pairedSession: UUID?
    private var generation = UUID()
    private var activeProfile: KageProfile? { connections.selectedID.flatMap { connection($0) } }
    var isPairedMode: Bool { activeProfile != nil }
    private let authentication: any AuthenticatedServerAccess
    private let socket: AgentRequestSocket
    private let usesSharedCatalog: Bool
    private let defaults: UserDefaults
    private let lan = AgentLanTransport()
    private var subscription: AnyCancellable?
    private struct State {
        var context = ""
        var inventory = DeviceManagementInventory()
        var deviceData: [String: ConsoleDeviceData] = [:]
        var message: String?
    }
    @Published private var state = State()
    @Published private var working = false
    init(authentication: (any AuthenticatedServerAccess)? = nil, defaults: UserDefaults = .standard, usePairing: Bool = false) {
        let sharedCatalog = authentication == nil
        usesSharedCatalog = sharedCatalog
        let authentication = authentication ?? AuthenticatedServerService.shared
        self.authentication = authentication
        self.defaults = defaults
        self.socket = sharedCatalog ? HakoAgents.controlSocket : AgentRequestSocket(authentication: authentication, logSource: .devices)
        if usePairing {
            do { connections = try KageConnections.load() }
            catch { profileReadFailed = true }
            networkSubscription = LocalNetworkService.shared.changes.sink { [weak self] in
                Task { @MainActor in self?.checkNetwork() }
            }
            for notification in [HakoRouteTokenVault.didSave, HakoPublicConnectionVault.didSave] {
                NotificationCenter.default.publisher(for: notification).sink { [weak self] _ in
                    Task { @MainActor in self?.checkNetwork() }
                }.store(in: &routeSubscriptions)
            }
        }
        subscription = authentication.changes.sink { [weak self] _ in
            guard self?.isPairedMode == false else { return }
            self?.objectWillChange.send()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.socket.resetIfContextChanged()
            }
        }
    }
    var serverURL: String { isPairedMode ? "kage-local" : authentication.serverURL }
    var username: String { activeProfile?.id ?? authentication.username }
    var authenticated: Bool { !profileReadFailed && (isPairedMode || authentication.authenticated) }
    var hasSavedSession: Bool { !profileReadFailed && (isPairedMode || authentication.hasSavedSession) }
    var logoutPending: Bool { !isPairedMode && authentication.logoutPending }
    var busy: Bool { working || (!isPairedMode && authentication.busy) }
    var requestContext: String { generation.uuidString + (activeProfile?.id ?? authentication.requestContext) }

    func openTerminal(agentID: String) async throws -> (DeviceTerminalChannel, Data) {
        guard authenticated, !logoutPending else { throw HakoError(message: "请先连接设备。") }
        if let local = activeProfile {
            guard local.id == agentID, let endpoint = activeEndpoint, let agent = agents.first(where: { $0.id == agentID }),
                  agent.capabilities?.contains(where: { $0.name == PairedTerminalTicket.command && $0.version == 1 }) == true
            else { throw HakoError(message: "请刷新设备并确认 Kage 支持直连终端。") }
            let ticket = try await invokeAgent(agent, method: PairedTerminalTicket.command, version: 1, as: PairedTerminalTicket.self)
            return try await lan.terminal(profile: local, endpoint: endpoint, ticket: ticket)
        }
        let (socket, hello) = try await authentication.openWebSocket("/ws/console/agents/terminal/" + agentID, logSource: .devices)
        return (DeviceTerminalChannel(socket), hello)
    }

    /// A network or credential change invalidates the session. A request that
    /// already started keeps its original endpoint and is never replayed.
    private func checkNetwork() {
        guard let local = activeProfile, activeEndpoint != nil || !working else { return }
        let next = try? local.selectedEndpoint(trusted: LocalNetworkService.shared.isLocal)
        guard next?.base.url != activeEndpoint?.base.url || next?.local != activeEndpoint?.local ||
              next?.base.allHTTPHeaderFields != activeEndpoint?.base.allHTTPHeaderFields else { return }
        invalidateConnection()
    }

    func testDirect(_ value: KageProfile, local: Bool, code: String) async throws -> KageProfile {
        var next = value
        let material: Data
        if !code.isEmpty {
            guard let bytes = KagePairingCode.decode(code) else { throw HakoError(message: "请输入 8 位大写字母和数字组成的设备管理配对码，如 ABCD-1234。") }
            material = Data(SHA512.hash(data: bytes))
        } else {
            guard value.paired else { throw HakoError(message: "请先填写设备管理配对码。") }
            material = value.grant
        }
        let endpoint = try value.endpoint(local: local)
        let hello = try await lan.greet(endpoint: endpoint, deviceID: value.id, grant: material, pair: !code.isEmpty)
        next.id = hello.deviceId
        if next.name.isEmpty { next.name = hello.name }
        _ = try next.identity.validated()
        if !code.isEmpty {
            guard let grant = hello.grant, grant.count == 64 else { throw URLError(.badServerResponse) }
            next.grant = grant
        }
        return next
    }

    func registerRoute(_ value: KageProfile) throws {
        try HakoRouteTokens.shared.registerChild(owner: value.owner, applications: [try value.identity.definition(iconAsset: "DevicesIcon")])
    }

    func configure(_ value: KageProfile, select: Bool) throws {
        guard !profileReadFailed else { throw HakoError(message: "请解锁手机后重新进入设备管理。") }
        var next = connections
        next.profiles.removeAll { $0.id == value.id }
        if value.paired {
            if !value.localAddress.isEmpty { _ = try value.endpoint(local: true) }
            if value.direct && value.localAddress.isEmpty && !value.publicEnabled { throw HakoError(message: "请配置直连地址。") }
            next.profiles.append(value)
        } else if value.direct { throw HakoError(message: "请先完成直连配对。") }
        if select || next.selectedID == value.id { next.selectedID = value.direct ? value.id : nil }
        let applications = value.paired ? [try value.identity.definition(iconAsset: "DevicesIcon")] : []
        try HakoRouteTokens.shared.registerChild(owner: value.owner, applications: applications) { try next.save() }
        let changedSelection = next.selectedID != connections.selectedID
        connections = next
        if select || changedSelection || next.selectedID == value.id { invalidateConnection() }
    }

    func selectDevice(_ id: String) throws {
        guard !profileReadFailed else { throw HakoError(message: "请解锁后重试。") }
        var next = connections
        next.selectedID = connection(id)?.direct == true ? id : nil
        guard next.selectedID != connections.selectedID else { return }
        try next.save()
        connections = next
        invalidateConnection()
    }

    private func invalidateConnection() {
        activeEndpoint = nil
        pairedSession = nil
        generation = UUID()
        working = false
        state = State()
    }
    private var inventoryStorage: DeviceManagementInventory.Storage {
        .init(server: serverURL, account: username, defaults: defaults)
    }
    private var current: State {
        state.context == requestContext ? state : State(context: requestContext, inventory: inventoryStorage.load())
    }
    private func prepareContext() { if state.context != requestContext { state = current } }
    var agents: [ConsoleAgent] {
        get { current.inventory.agents }
        set { prepareContext(); state.inventory.agents = newValue; inventoryStorage.save(state.inventory) }
    }
    var hasFetchedAgents: Bool { current.inventory.hasFetched }
    func connectionState(for id: String) -> DeviceManagementInventory.ConnectionState {
        current.inventory.connectionState(for: id)
    }
    func transportLabel(_ agent: ConsoleAgent) -> String {
        if isPairedMode {
            guard let endpoint = activeEndpoint else { return "直连未连接" }
            return endpoint.local ? "内网直连" : "公网直连"
        }
        return agent.online ? "服务器转发" : "设备未连接"
    }
    func selectedAgent(id: String?) -> ConsoleAgent? { current.inventory.selectedAgent(id: id) }
    private func markOffline(agentID: String? = nil) {
        prepareContext()
        state.inventory.markOffline(agentID: agentID)
    }
    private func markUnknown() {
        prepareContext()
        state.inventory.markUnknown()
    }
    var deviceData: [String: ConsoleDeviceData] {
        get { current.deviceData }
        set { prepareContext(); state.deviceData = newValue }
    }
    var message: String? {
        get {
            if profileReadFailed { return "无法读取手机配对，请解锁后重新进入设备管理。" }
            if isPairedMode { return current.message }
            return current.message ?? (hasSavedSession && !authenticated
                ? "暂时无法验证服务器连接，请检查网络后重试。" : authentication.message)
        }
        set { prepareContext(); state.message = newValue }
    }
    func restore() async {
        if profileReadFailed {
            do {
                connections = try KageConnections.load()
                profileReadFailed = false
            } catch { return }
        }
        if !isPairedMode { await authentication.restore() }
    }
    private func authorized(_ type: String, agentID: String? = nil, body: [String: Any]? = nil) async throws -> Data {
        guard !isPairedMode, !profileReadFailed else { throw CancellationError() }
        let context = requestContext
        do {
            let data = try await socket.send(type, agentID: agentID, body: body)
            guard context == requestContext else { throw CancellationError() }
            return data
        } catch let error as ServerHTTPError {
            guard context == requestContext else { throw CancellationError() }
            let text: String?
            switch error.code {
            case "agent_offline", "agent_disconnected":
                markOffline(agentID: agentID)
                text = "设备当前离线，等待设备重新连接。"
            case "agent_timeout": text = "设备响应超时，动作可能仍在执行，请先确认结果。"
            case "unsupported_method": text = "设备不支持此动作，请刷新设备列表。"
            case "duplicate_agent": text = "此公钥已登记，请刷新设备列表查看对应设备。"
            case "agent_not_found": text = "此设备已被移除，请关闭编辑页并刷新设备列表。"
            case "agent_changed": text = "设备信息已在其他位置修改，请关闭编辑页后重新打开。"
            case "device_id_unavailable": text = "服务器暂时无法分配设备 ID，请稍后重试。"
            case "invalid_public_key_or_device": text = "设备名称或 RSA 公钥无效，请使用 Agent 导出的 RSA 2048–8192 位公钥，并确认服务端已更新。"
            case "agent_busy": text = "设备繁忙，请稍后重试。"
            case "socket_unavailable": text = "服务端尚不支持设备 WebSocket，请先更新服务端。"
            default: text = nil
            }
            if let text { throw HakoError(message: text) }
            throw error
        } catch {
            guard context == requestContext else { throw CancellationError() }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if error is URLError { markUnknown() }
            throw error
        }
    }
    private func execute(_ action: () async throws -> Void) async {
        guard !busy else { return }
        let context = requestContext
        working = true; message = nil
        let operation = generation
        defer { if operation == generation { working = false } }
        do { try await action() }
        catch is CancellationError { }
        catch {
            guard context == requestContext else { return }
            markUnknown()
            message = DeviceManagementFailure.message(for: error)
        }
    }
    @discardableResult func fetchAgents() async -> Bool {
        var fetched = false
        await execute {
            try await self.fetchAgentsInternal()
            fetched = true
        }
        return fetched
    }

    @discardableResult func addAgent(name: String, publicKeyPEM: String) async throws -> String? {
        guard !busy else { throw HakoError(message: "正在处理其他请求，请稍后重试。") }
        guard authenticated, !logoutPending else { throw HakoError(message: "请先登录 Hako 服务器。") }
        let registration = try ConsoleAgentRegistration(name: name, publicKeyPEM: publicKeyPEM)
        working = true; message = nil
        defer { working = false }
        let response: Data
        do {
            response = try await authorized("register", body: registration.body)
        } catch is URLError {
            throw HakoError(message: "网络请求失败，登记结果尚未确认。请先刷新设备列表，确认后再重试。")
        }
        // Registration has succeeded. Keep it visible even if the follow-up GET fails;
        // presenting another submit would encourage duplicate registration.
        let registered = try? JSONDecoder().decode(ConsoleAgentRegistrationReply.self, from: response)
        if let registered, !registered.id.isEmpty, !agents.contains(where: { $0.id == registered.id }) {
            agents.append(ConsoleAgent(id: registered.id, name: registration.name, online: false, lastSeen: "", capabilities: nil))
        }
        do {
            try await fetchAgentsInternal()
            message = "Agent 已添加，公钥即时生效。请在对应设备的 Agent 中重新连接服务器。"
        } catch {
            message = "Agent 已添加，但设备列表刷新失败：\(error.localizedDescription) 请刷新列表查看最新状态。"
        }
        return registered?.id
    }

    func agentDetails(agentID: String) async throws -> ConsoleAgentDetails {
        let details = try JSONDecoder().decode(ConsoleAgentDetails.self,
            from: await authorized("detail", agentID: agentID))
        guard details.id == agentID else { throw CocoaError(.coderReadCorrupt) }
        return details
    }

    func updateAgent(_ original: ConsoleAgentDetails, name: String, publicKeyPEM: String) async throws {
        guard !busy else { throw HakoError(message: "正在处理其他请求，请稍后重试。") }
        guard authenticated, !logoutPending else { throw HakoError(message: "请先登录 Hako 服务器。") }
        let body = try original.updateBody(name: name, publicKeyPEM: publicKeyPEM)
        let context = requestContext
        working = true; message = nil
        defer { working = false }
        let response: Data
        do {
            response = try await authorized("update", agentID: original.id, body: body)
        } catch is URLError {
            throw HakoError(message: "网络请求失败，保存结果尚未确认。请关闭并重新打开编辑页，核对信息后再操作。")
        }
        let saved = try JSONDecoder().decode(ConsoleAgentDetails.self, from: response)
        guard context == requestContext, saved.id == original.id else { throw CancellationError() }
        let keyChanged = saved.publicKeyPEM != original.publicKeyPEM
        if let index = agents.firstIndex(where: { $0.id == saved.id }) {
            let previous = agents[index]
            agents[index] = ConsoleAgent(modules: previous.modules, id: previous.id, name: saved.name, online: keyChanged ? false : previous.online,
                lastSeen: previous.lastSeen, capabilities: keyChanged ? nil : previous.capabilities)
        }
        if keyChanged {
            deviceData[original.id] = nil
        }
        do {
            try await fetchAgentsInternal()
            message = keyChanged ? "设备信息已保存，请使用对应私钥重新连接 Agent。" : "设备信息已保存。"
        } catch is CancellationError { throw CancellationError() }
        catch {
            message = "设备信息已保存，列表刷新失败，请稍后刷新。"
        }
    }

    private func fetchAgentsInternal() async throws {
        struct List: Decodable { let agents: [ConsoleAgent] }
        let agents: [ConsoleAgent]
        guard !profileReadFailed else { throw CancellationError() }
        let scope = requestContext
        if let local = activeProfile {
            let greeting: KageGreeting
            do {
                await LocalNetworkService.shared.refresh()
                guard scope == requestContext else { throw CancellationError() }
                let endpoint = try local.selectedEndpoint(trusted: LocalNetworkService.shared.isLocal)
                greeting = try await lan.greet(endpoint: endpoint, deviceID: local.id, grant: local.grant, pair: false)
                guard scope == requestContext else { throw CancellationError() }
                activeEndpoint = endpoint
                checkNetwork()
            } catch {
                if scope == requestContext { pairedSession = nil; activeEndpoint = nil }
                throw error
            }
            guard scope == requestContext else { throw CancellationError() }
            pairedSession = greeting.session
            agents = [ConsoleAgent(id: local.id, name: local.name.isEmpty ? greeting.name : local.name, online: true,
                                   lastSeen: "", capabilities: greeting.capabilities)]
        } else if usesSharedCatalog { agents = try await HakoAgents.list(refresh: true) }
        else {
            let context = requestContext
            let data = try await authentication.send("/api/v1/agents", method: "GET", body: nil, logSource: .devices)
            guard context == requestContext else { throw CancellationError() }
            agents = try JSONDecoder().decode(List.self, from: data).agents
        }
        guard scope == requestContext else { throw CancellationError() }
        prepareContext()
        state.inventory.receive(agents)
        inventoryStorage.save(state.inventory)
    }
    func query(_ agent: ConsoleAgent) async {
        guard authenticated, !logoutPending, deviceData[agent.id]?.loading != true else { return }
        if let capabilities = agent.capabilities, !capabilities.contains(where: {
            $0.name.hasPrefix("query.") || $0.name == DeviceServiceCommand.status
        }) { return }
        let context = requestContext
        deviceData[agent.id, default: ConsoleDeviceData()].loading = true
        let liveUpdates = deviceData[agent.id]?.liveUpdates ?? [:]
        deviceData[agent.id]?.error = nil
        defer { if context == requestContext { deviceData[agent.id]?.loading = false } }
        let androidState: Set<String> = ["query.device.status", "query.device.storage", "query.device.battery",
                                         "query.network.wifi", "query.device.screen", "query.telephony.sims"]
        await withTaskGroup(of: Void.self) { group in
            if agent.capabilities?.contains(where: { $0.name == DeviceServiceCommand.status }) != false {
                group.addTask { _ = await self.refreshServices(agent) }
            }
            if let capabilities = agent.capabilities,
               !capabilities.contains(where: { androidState.contains($0.name) }) {
                // Fetch only the monitoring pages shown in device management.
                let initial = Set(["query.system.metrics", DeviceProcessCommand.status,
                                   "query.network.listeners"])
                for capability in capabilities where initial.contains(capability.name) {
                    group.addTask {
                        await self.refreshQuery(agent, capability: capability, context: context, revisions: liveUpdates)
                    }
                }
            } else {
                // Android state providers share one request, with individual results
                // and errors. History remains on demand and outside query.all.
                group.addTask { await self.refreshAggregate(agent, context: context, liveUpdates: liveUpdates) }
            }
        }
    }

    private func refreshQuery(_ agent: ConsoleAgent, capability: ConsoleAgentCapability,
                              context: String, revisions: [String: UUID]) async {
        guard context == requestContext, !Task.isCancelled else { return }
        let item: ConsoleCapabilityData
        do {
            let result = try await invokeAgent(agent, method: capability.name, version: capability.version, as: ConsoleJSON.self)
            item = ConsoleCapabilityData(version: capability.version, result: result)
        } catch is CancellationError { return }
        catch {
            item = ConsoleCapabilityData(version: capability.version,
                error: ConsoleAgentError(code: "query_failed", message: DeviceManagementFailure.message(for: error)))
        }
        guard context == requestContext, !Task.isCancelled else { return }
        var value = deviceData[agent.id] ?? ConsoleDeviceData()
        value.mergeQuery(item, method: capability.name, since: revisions)
        deviceData[agent.id] = value
    }
    func refreshCapability(_ agent: ConsoleAgent, capability: ConsoleAgentCapability) async {
        guard capability.name.hasPrefix("query."), authenticated, !logoutPending else { return }
        await refreshQuery(agent, capability: capability, context: requestContext,
                           revisions: deviceData[agent.id]?.liveUpdates ?? [:])
    }

    private func refreshAggregate(_ agent: ConsoleAgent, context: String, liveUpdates: [String: UUID]) async {
        guard context == requestContext, !Task.isCancelled else { return }
        do {
            let result = try await invokeAgent(agent, method: "query.all", version: 1, as: ConsoleQueryResult.self)
            guard context == requestContext else { return }
            if let index = agents.firstIndex(where: { $0.id == agent.id }) {
                let old = agents[index]
                agents[index] = ConsoleAgent(modules: old.modules, id: old.id, name: old.name, online: true,
                                            lastSeen: old.lastSeen, capabilities: old.capabilities)
            }
            if var state = deviceData[agent.id] {
                for (method, item) in result.data {
                    state.mergeQuery(item, method: method, since: liveUpdates)
                }
                deviceData[agent.id] = state
            }
            deviceData[agent.id]?.loaded = true
        } catch is CancellationError { }
        catch { if context == requestContext { deviceData[agent.id]?.error = DeviceManagementFailure.message(for: error) } }
    }

    func watchLive(_ agent: ConsoleAgent, onSubscribed: @MainActor () -> Void) async throws {
        struct Update: Decodable {
            let method: String
        }
        let context = requestContext
        if let local = activeProfile {
            guard agent.id == local.id else { throw CancellationError() }
            onSubscribed()
            while context == requestContext {
                try Task.checkCancellation()
                await query(agent)
                try await Task.sleep(for: .seconds(2))
            }
            throw CancellationError()
        }
        guard context == requestContext, !isPairedMode else { throw CancellationError() }
        let (socket, hello) = try await authentication.openWebSocket(AgentRequestSocket.path + "/live/" + agent.id, logSource: .devices)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try AgentSocketFrame.requireReady(hello)
        let decoder = JSONDecoder()
        try await withTaskCancellationHandler {
            var subscribed = false
            while true {
                let data = try await socket.receiveData()
                try Task.checkCancellation()
                guard context == requestContext else { throw CancellationError() }
                let frame = try decoder.decode(AgentSocketFrame.self, from: data)
                switch frame.type {
                case "subscribed":
                    subscribed = true
                    onSubscribed()
                case "update" where subscribed:
                    let update = try decoder.decode(Update.self, from: data)
                    let value = try decoder.decode(ConsoleCapabilityData.self, from: data)
                    guard (update.method.hasPrefix("query.") || update.method == DeviceServiceCommand.status), value.version > 0 else { continue }
                    var state = deviceData[agent.id] ?? ConsoleDeviceData()
                    state.entries[update.method] = value
                    state.liveUpdates[update.method] = UUID()
                    state.loaded = true
                    deviceData[agent.id] = state
                case "error":
                    _ = try frame.replyData()
                    throw CocoaError(.coderReadCorrupt)
                default:
                    throw CocoaError(.coderReadCorrupt)
                }
            }
        } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
    }
    @discardableResult func refreshServices(_ agent: ConsoleAgent) async -> Bool {
        let context = requestContext
        let revision = deviceData[agent.id]?.liveUpdates[DeviceServiceCommand.status]
        do {
            let result = try await invokeAgent(agent, method: DeviceServiceCommand.status, version: 1, as: ConsoleJSON.self)
            guard context == requestContext, !Task.isCancelled else { return false }
            guard deviceData[agent.id]?.liveUpdates[DeviceServiceCommand.status] == revision else { return true }
            deviceData[agent.id, default: ConsoleDeviceData()].entries[DeviceServiceCommand.status] =
                ConsoleCapabilityData(version: 1, result: result)
            deviceData[agent.id]?.liveUpdates[DeviceServiceCommand.status] = UUID()
            deviceData[agent.id]?.loaded = true
            return true
        } catch {
            guard context == requestContext, !Task.isCancelled else { return false }
            guard deviceData[agent.id]?.liveUpdates[DeviceServiceCommand.status] == revision else { return false }
            deviceData[agent.id, default: ConsoleDeviceData()].entries[DeviceServiceCommand.status] =
                ConsoleCapabilityData(version: 1, error: ConsoleAgentError(code: "query_failed", message: error.localizedDescription))
            deviceData[agent.id]?.liveUpdates[DeviceServiceCommand.status] = UUID()
            return false
        }
    }
    func invokeAgent<Result: Decodable>(_ agent: ConsoleAgent, method: String, version: Int, params: [String: Any] = [:], as type: Result.Type) async throws -> Result {
        guard authenticated, !logoutPending else { throw HakoError(message: "请先登录 Hako 服务器。") }
        let context = requestContext
        let data: Data
        if let local = activeProfile {
            guard agent.id == local.id, let endpoint = activeEndpoint, let pairedSession else { throw HakoError(message: "请先刷新直连设备。") }
            data = try await lan.pairedRequest(endpoint: endpoint, grant: local.grant,
                                               sessionID: pairedSession, method: method, version: version, params: params)
        }
        else { data = try await authorized("request", agentID: agent.id, body: ["method": method, "version": version, "params": params]) }
        guard context == requestContext else { throw CancellationError() }
        try Task.checkCancellation()
        let reply = try JSONDecoder().decode(ConsoleAgentReply<Result>.self, from: data)
        switch reply {
        case .failure(let error): throw error
        case .result(let result): return result
        }
    }
}
