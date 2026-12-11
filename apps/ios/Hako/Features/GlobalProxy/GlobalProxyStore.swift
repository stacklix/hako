import Foundation
import Combine
import NetworkExtension

@MainActor final class GlobalProxyStore: ObservableObject {
    static let shared = GlobalProxyStore()
    @Published private(set) var configuration = ProxyConfiguration()
    @Published private(set) var bypass = ProxyBypassConfiguration()
    @Published private(set) var bypassError: String?
    @Published private(set) var traffic = ProxyTrafficLedger()
    @Published private(set) var status = NEVPNStatus.disconnected
    @Published private(set) var busy = false
    @Published private(set) var handoff = ProxyConnectionHandoff()
    @Published var error: String?
    @Published private(set) var activityWarning: String?
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    private var loaded = false
    private var preferencesLoaded = false
    private var readable = false
    private var networkSubscription: AnyCancellable?
    private var errorReporter = ProxyTrafficErrorReporter()
    private var trafficRequest: UUID?
    private var trafficRequestStarted = Date.distantPast
    private var confirmedSessionID: UUID?
    private var connectionGeneration = UUID()
    private var handoffWatch: Task<Void, Never>?
    var starting: Bool { handoff.pending }
    var connected: Bool { status == .connected && traffic.connected && confirmedSessionID == traffic.sessionID }
    var active: Bool { [.connected, .connecting, .reasserting].contains(status) }
    var preparing: Bool { handoff.isPreparing(systemActive: active, confirmedConnected: connected) }
    var title: String {
        if starting, !active, status != .disconnecting { return "正在连接" }
        return switch status {
        case .connecting: "正在连接"
        case .reasserting: "等待网络"
        case .disconnecting: "正在断开"
        case .connected: connected ? "已连接" : "正在连接"
        default: "未连接"
        }
    }
    var candidates: [ProxyClient] { (try? configuration.connectionCandidates()) ?? [] }
    var selectedClient: ProxyClient? {
        if active, let id = traffic.clientID { return configuration.clients.first { $0.id == id } }
        return candidates.first
    }
    var selectedScope: ProxyScope { selectedClient?.scope ?? .publicServer }
    var canConnect: Bool { !candidates.isEmpty }
    var connectivitySession: NETunnelProviderSession? { connected ? manager?.connection as? NETunnelProviderSession : nil }
    var connectionDetail: String {
        if active, !traffic.connected, let attempt = traffic.attempt, let count = traffic.attemptCount {
            return "正在尝试 \(attempt)/\(count)：" + (selectedClient?.name ?? "代理")
        }
        return configuration.mode.detail
    }

    func load() async {
        guard !loaded else { return }; loaded = true
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.synchronizeLiveActivity() }
        }
        networkSubscription = LocalNetworkService.shared.changes.debounce(for: .milliseconds(400), scheduler: DispatchQueue.main).sink { [weak self] in
            self?.synchronizeTrustedWiFi()
        }
        do {
            configuration = try ProxySharedStore.loadConfiguration(); readable = true
            loadBypass()
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == ProxySharedStore.providerID }
            preferencesLoaded = true
            refresh()
            await attachLiveActivity()
        } catch { self.error = error.localizedDescription }
    }

    func refresh() {
        status = manager?.connection.status ?? .disconnected
        handoff.observe(connected: status == .connected, disconnecting: status == .disconnecting)
        if let request = handoff.id, handoff.expire(request, systemActive: active), error == nil {
            error = "系统尚未确认代理连接已启动，请重试。"
        }
        if !starting { handoffWatch?.cancel(); handoffWatch = nil }
        if preferencesLoaded, !active, status != .disconnecting, !busy, !starting { GlobalProxyLiveActivity.endExisting() }
        if active, let session = manager?.connection as? NETunnelProviderSession {
            guard trafficRequest == nil || Date().timeIntervalSince(trafficRequestStarted) > 3 else { return }
            let request = UUID(); trafficRequest = request; trafficRequestStarted = Date()
            do {
                try session.sendProviderMessage(Data("statistics".utf8)) { [weak self] data in
                    Task { @MainActor in
                        guard let self, self.trafficRequest == request else { return }; self.trafficRequest = nil
                        guard self.active, let data else { return }
                        do { self.applyTraffic(try JSONDecoder().decode(ProxyTrafficLedger.self, from: data), confirmed: true) }
                        catch { self.error = "无法读取代理实时统计。" }
                    }
                }
                return
            } catch { trafficRequest = nil }
        }
        do { applyTraffic(try ProxySharedStore.loadTraffic()) }
        catch { self.error = "无法读取代理流量记录：" + error.localizedDescription }
    }

    private func applyTraffic(_ value: ProxyTrafficLedger, confirmed: Bool = false, forceActivityUpdate: Bool = false) {
        traffic = value
        if confirmed, active, let snapshot = value.activityState {
            confirmedSessionID = value.sessionID
            GlobalProxyLiveActivity.update(state: snapshot, force: forceActivityUpdate)
        }
        if let message = errorReporter.message(from: value, active: active) {
            error = message
            if let request = handoff.id { handoff.finish(request) }
        }
    }

    func save(_ input: ProxyConfiguration) throws {
        guard readable else { throw ProxyFailure("请先成功读取代理配置后重试，避免覆盖原配置。") }
        var value = try input.validated()
        value.trustedSSIDs = AppNetworkConfigurationStore.load(defaults: .standard).ssids
        try ProxySharedStore.saveConfiguration(value)
        configuration = value
        if let session = manager?.connection as? NETunnelProviderSession, active {
            // Specified mode never silently switches to another endpoint.
            if (try? value.connectionCandidates())?.isEmpty != false {
                manager?.connection.stopVPNTunnel(); refresh(); return
            }
            try session.sendProviderMessage(Data("reload".utf8)) { _ in }
        }
    }

    func saveClient(_ client: ProxyClient, editing: Bool) throws {
        var next = configuration
        if editing { try next.update(client) } else { try next.add(client) }
        try save(next)
    }
    func loadBypass() {
        do { bypass = try ProxySharedStore.loadBypass(); bypassError = nil }
        catch { bypassError = "无法读取直连规则：" + error.localizedDescription }
    }
    func saveBypass(_ input: ProxyBypassConfiguration) throws {
        guard readable, bypassError == nil else { throw ProxyFailure("请先成功读取直连规则，避免覆盖原规则。") }
        let next = try input.validated()
        try ProxySharedStore.saveBypass(next); bypass = next
        if let session = manager?.connection as? NETunnelProviderSession, active {
            do { try session.sendProviderMessage(Data("reload".utf8)) { _ in } }
            catch { self.error = "直连规则已保存，但未能通知隧道。请断开后重新连接以应用规则。" }
        }
    }
    func selectClient(_ client: ProxyClient) throws {
        var next = configuration; try next.select(client.id); next.mode = .specified; try save(next)
    }
    func reorderClients(_ ids: [UUID]) throws {
        var next = configuration; try next.reorder(ids); try save(next)
    }
    func deleteClient(_ client: ProxyClient) throws {
        var next = configuration; next.remove(client.id); try save(next)
    }

    func setMode(_ mode: ProxyConnectionMode) {
        do { var value = configuration; value.mode = mode; try save(value) }
        catch { self.error = error.localizedDescription }
    }

    func synchronizeTrustedWiFi() {
        guard readable else { return }
        let ssids = AppNetworkConfigurationStore.load(defaults: .standard).ssids
        guard ssids != configuration.trustedSSIDs else { return }
        do { try save(configuration) } catch { self.error = error.localizedDescription }
    }

    func toggle() async {
        guard !busy else { return }
        if active {
            if let request = handoff.id { handoff.finish(request) }
            connectionGeneration = UUID(); trafficRequest = nil
            manager?.connection.stopVPNTunnel(); refresh(); return
        }
        guard !starting else { return }
        busy = true; defer { busy = false }
        connectionGeneration = UUID()
        let request = connectionGeneration
        handoffWatch?.cancel(); handoffWatch = nil; handoff.begin(request)
        confirmedSessionID = nil; trafficRequest = nil
        var activityID: String?
        do {
            await LocalNetworkService.shared.refresh()
            _ = try configuration.connectionCandidates()
            try save(configuration)
            let value = manager ?? NETunnelProviderManager()
            let tunnel = NETunnelProviderProtocol()
            tunnel.providerBundleIdentifier = ProxySharedStore.providerID
            tunnel.serverAddress = "Hako 全局代理"
            tunnel.disconnectOnSleep = false
            tunnel.includeAllNetworks = true
            // Keep on-link services, including paired-device control, outside
            // the tunnel. The relay cannot preserve incoming LAN connections.
            tunnel.excludeLocalNetworks = true
            tunnel.excludeAPNs = false
            tunnel.excludeCellularServices = false
            value.protocolConfiguration = tunnel
            value.localizedDescription = "Hako 全局代理"
            value.isEnabled = true
            try await value.saveToPreferences()
            try await value.loadFromPreferences()
            manager = value
            // Saving the VPN profile may show a system permission dialog. Take
            // the host's current observation again after that asynchronous step.
            await LocalNetworkService.shared.refresh()
            let context = ProxyTunnelStartContext(trustedWiFi: LocalNetworkService.shared.isLocal)
            _ = try configuration.connectionCandidates()
            await GlobalProxyLiveActivity.finishExisting()
            // Create the local snapshot before starting this connection.
            // Activity authorization never blocks the VPN itself.
            do { activityID = try GlobalProxyLiveActivity.start(state: activityState); activityWarning = nil }
            catch { activityWarning = error.localizedDescription }
            try value.connection.startVPNTunnel(options: context.options)
            handoff.submitted(request)
            error = nil; refresh()
            watchHandoff(request)
        } catch {
            handoff.finish(request)
            if let activityID { await ProxyActivityUpdates.end(activityID) }
            self.error = error.localizedDescription
        }
    }

    private func watchHandoff(_ request: UUID) {
        guard handoff.id == request else { return }
        handoffWatch = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(ProxyConnectionHandoff.confirmationTimeout)) }
            catch { return }
            guard let self, self.handoff.id == request else { return }
            self.refresh()
        }
    }

    private var activityState: ProxyActivityState {
        if active, confirmedSessionID == traffic.sessionID, let snapshot = traffic.activityState { return snapshot }
        return .init(phase: .connecting, client: selectedClient?.name ?? "全局代理",
              address: selectedClient?.endpoint.address ?? "", scope: selectedScope.title,
              protocolName: selectedClient?.endpoint.protocolKind.title ?? "")
    }

    func synchronizeLiveActivity() async {
        if !loaded { await load(); return }
        refresh()
        await attachLiveActivity()
    }

    private func attachLiveActivity() async {
        guard preferencesLoaded, active, !busy, let session = manager?.connection as? NETunnelProviderSession else { return }
        let generation = connectionGeneration
        do {
            _ = try GlobalProxyLiveActivity.start(state: activityState)
            try session.sendProviderMessage(Data("statistics".utf8)) { [weak self] data in
                Task { @MainActor in
                    guard let self, self.active, self.connectionGeneration == generation, let data else { return }
                    do { self.applyTraffic(try JSONDecoder().decode(ProxyTrafficLedger.self, from: data), confirmed: true, forceActivityUpdate: true) }
                    catch { self.activityWarning = "无法同步锁屏卡片的当前连接状态。" }
                }
            }
            activityWarning = nil
        } catch { activityWarning = error.localizedDescription }
    }
}
