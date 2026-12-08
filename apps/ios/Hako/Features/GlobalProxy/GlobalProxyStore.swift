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
    @Published var error: String?
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    private var loaded = false
    private var readable = false
    private var networkSubscription: AnyCancellable?
    private var errorReporter = ProxyTrafficErrorReporter()
    private var trafficRequest: UUID?
    private var trafficRequestStarted = Date.distantPast
    var connected: Bool { status == .connected && traffic.connected }
    var active: Bool { [.connected, .connecting, .reasserting].contains(status) }
    var title: String {
        switch status {
        case .connecting: "正在连接"
        case .reasserting: "等待网络"
        case .disconnecting: "正在断开"
        case .connected: traffic.connected ? "已连接" : "正在连接"
        default: "未连接"
        }
    }
    var selectedScope: ProxyScope {
        if active, let scope = traffic.scope { return scope }
        return configuration.mode.scope(trusted: LocalNetworkService.shared.isLocal)
    }
    var selectedClient: ProxyClient? { configuration.selectedClient(in: selectedScope) }

    func load() async {
        guard !loaded else { return }; loaded = true
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        networkSubscription = LocalNetworkService.shared.changes.debounce(for: .milliseconds(400), scheduler: DispatchQueue.main).sink { [weak self] in
            self?.synchronizeTrustedWiFi()
        }
        do {
            configuration = try ProxySharedStore.loadConfiguration(); readable = true
            loadBypass()
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == ProxySharedStore.providerID }
            refresh()
        } catch { self.error = error.localizedDescription }
    }

    func refresh() {
        status = manager?.connection.status ?? .disconnected
        if active, let session = manager?.connection as? NETunnelProviderSession {
            guard trafficRequest == nil || Date().timeIntervalSince(trafficRequestStarted) > 3 else { return }
            let request = UUID(); trafficRequest = request; trafficRequestStarted = Date()
            do {
                try session.sendProviderMessage(Data("statistics".utf8)) { [weak self] data in
                    Task { @MainActor in
                        guard let self, self.trafficRequest == request else { return }; self.trafficRequest = nil
                        guard self.active, let data else { return }
                        do { self.applyTraffic(try JSONDecoder().decode(ProxyTrafficLedger.self, from: data)) }
                        catch { self.error = "无法读取代理实时统计。" }
                    }
                }
                return
            } catch { trafficRequest = nil }
        }
        do { applyTraffic(try ProxySharedStore.loadTraffic()) }
        catch { self.error = "无法读取代理流量记录：" + error.localizedDescription }
    }

    private func applyTraffic(_ value: ProxyTrafficLedger) {
        traffic = value
        if let message = errorReporter.message(from: value, active: active) { error = message }
    }

    func save(_ input: ProxyConfiguration) throws {
        guard readable else { throw ProxyFailure("请先成功读取代理配置后重试，避免覆盖原配置。") }
        var value = try input.validated()
        value.trustedSSIDs = AppNetworkConfigurationStore.load(defaults: .standard).ssids
        try ProxySharedStore.saveConfiguration(value)
        configuration = value
        if let session = manager?.connection as? NETunnelProviderSession, active {
            // Removing the selected client must not silently use another endpoint.
            if value.selectedClient(in: selectedScope) == nil {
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
        var next = configuration; try next.select(client.id, in: client.scope); try save(next)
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
        if active { manager?.connection.stopVPNTunnel(); refresh(); return }
        busy = true; defer { busy = false }
        do {
            guard try await ProxyIPv6Availability.currentHasAddress() else {
                throw ProxyFailure(ProxyIPv6Availability.unavailableMessage)
            }
            await LocalNetworkService.shared.refresh()
            _ = try configuration.validatedEndpoint(for: selectedScope)
            try save(configuration)
            let value = manager ?? NETunnelProviderManager()
            let tunnel = NETunnelProviderProtocol()
            tunnel.providerBundleIdentifier = ProxySharedStore.providerID
            tunnel.serverAddress = "Hako 全局代理"
            tunnel.disconnectOnSleep = false
            tunnel.includeAllNetworks = true
            tunnel.excludeLocalNetworks = false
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
            _ = try configuration.validatedEndpoint(for: configuration.mode.scope(trusted: context.trustedWiFi))
            guard try await ProxyIPv6Availability.currentHasAddress() else {
                throw ProxyFailure(ProxyIPv6Availability.unavailableMessage)
            }
            try value.connection.startVPNTunnel(options: context.options)
            error = nil; refresh()
        } catch { self.error = error.localizedDescription }
    }
}
