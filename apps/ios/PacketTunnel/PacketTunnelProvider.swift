import Foundation
import Network
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let queue = DispatchQueue(label: "me.stackli.hako.proxy.provider")
    private let monitor = NWPathMonitor()
    private var configuration = ProxyConfiguration()
    private var bypass = ProxyBypassConfiguration()
    private var localNetwork = false
    private var ledger = ProxyTrafficLedger()
    private var bridge: ProxyPacketBridge?
    private var relay: ProxyProtocolRelay?
    private var timer: DispatchSourceTimer?
    private var generation = UUID()
    private var pathGeneration = UUID()
    private var stopping = false
    private var signature: String?
    private var currentPath: Network.NWPath?
    private var lastTick = Date()
    private var lastBytes = ProxyByteCount()
    private var lastPersist = Date.distantPast
    private var readingPackets = false
    private var startReply: ((Error?) -> Void)?
    private var probe: ProxyEndpointProbe?
    private var startContext: ProxyTunnelStartContext?
    private lazy var startupWait = ProxyNetworkStartupWait { [weak self] work in
        self?.queue.asyncAfter(deadline: .now() + ProxyNetworkStartupWait.timeout, execute: work)
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        queue.async { [self] in
            do {
                self.configuration = try ProxySharedStore.loadConfiguration()
                self.bypass = try ProxySharedStore.loadBypass()
                self.startContext = ProxyTunnelStartContext(options: options)
                self.ledger = try ProxySharedStore.loadTraffic()
                self.ledger.beginSession(); try ProxySharedStore.saveTraffic(self.ledger)
                self.startReply = completionHandler
                self.waitForInitialNetwork()
                self.monitor.pathUpdateHandler = { [weak self] path in self?.pathChanged(path) }
                self.monitor.start(queue: self.queue)
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 1, repeating: 1)
                timer.setEventHandler { [weak self] in self?.tick() }
                timer.resume(); self.timer = timer
            } catch { completionHandler(error) }
        }
    }

    private func readPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async { [self] in
                guard !self.stopping else { return }
                self.bridge?.send(packets, protocols: protocols)
                self.readPackets()
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async {
            self.stopping = true; self.generation = UUID(); self.monitor.cancel(); self.timer?.cancel(); self.timer = nil
            self.startupWait.cancel()
            self.probe?.cancel(); self.probe = nil; self.bridge?.pause(); self.tick(); self.ledger.connected = false
            self.relay?.stop(); self.relay = nil
            self.persist(); self.startReply?(ProxyFailure("连接已取消。")); self.startReply = nil
            if let bridge = self.bridge {
                bridge.stop { self.queue.async { self.bridge = nil; completionHandler() } }
            } else { completionHandler() }
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
        queue.async {
            if messageData == Data("reload".utf8) {
                do {
                    let next = try ProxySharedStore.loadConfiguration()
                    let bypass = try ProxySharedStore.loadBypass()
                    let bypassChanged = bypass != self.bypass || next.clients.map { $0.endpoint.host } != self.configuration.clients.map { $0.endpoint.host }
                    guard next != self.configuration || bypassChanged else { completionHandler?(Data()); return }
                    let reconnect = self.ledger.scope.map { next.changesConnection(comparedTo: self.configuration, activeScope: $0) } ?? true
                    self.configuration = next; self.bypass = bypass
                    if reconnect || bypassChanged, let path = self.currentPath { self.pathChanged(path, force: true) }
                } catch { self.fail(error) }
            }
            completionHandler?(try? JSONEncoder().encode(self.ledger))
        }
    }

    private func pathChanged(_ path: Network.NWPath, force: Bool = false) {
        guard !stopping else { return }
        currentPath = path
        if path.status == .satisfied { startupWait.cancel() }
        else { waitForInitialNetwork() }
        let request = UUID(); pathGeneration = request
        NEHotspotNetwork.fetchCurrent { [weak self] hotspot in
            guard let self else { return }
            self.queue.async {
                guard self.pathGeneration == request, !self.stopping else { return }
                let wifi = path.usesInterfaceType(.wifi)
                let ssid = wifi ? hotspot?.ssid : nil
                let interfaces = path.availableInterfaces.filter { $0.type == .wifi || $0.type == .cellular || $0.type == .wiredEthernet }.map(\.name).sorted().joined(separator: ",")
                let next = "\(path.status)|\(interfaces)|\(ssid ?? "")|\(wifi)|\(path.isExpensive)"
                guard force || next != self.signature else { return }
                self.generation = request
                self.signature = next
                self.bridge?.pause(); self.tick(); self.reasserting = true; self.ledger.connected = false; self.persist()
                self.probe?.cancel(); self.probe = nil
                self.relay?.stop(); self.relay = nil
                let old = self.bridge; self.bridge = nil
                let resume = { self.queue.async {
                    guard self.generation == request, !self.stopping else { return }
                    guard path.status == .satisfied else {
                        // Keep the tunnel installed while offline; packets cannot bypass it.
                        self.waitForInitialNetwork()
                        return
                    }
                    self.connect(path: path, ssid: ssid, request: request)
                } }
                if let old { old.stop(completion: resume) } else { resume() }
            }
        }
    }

    private func waitForInitialNetwork() {
        guard startReply != nil else { return }
        startupWait.begin { [weak self] in
            guard let self, self.startReply != nil, !self.stopping else { return }
            self.fail(ProxyFailure("网络尚未就绪，连接等待超时，请联网后重试。"))
        }
    }

    private func connect(path: Network.NWPath, ssid: String?, request: UUID) {
        do {
            guard try ProxyIPv6Availability.hasAddress(on: path) else {
                throw ProxyFailure(ProxyIPv6Availability.unavailableMessage)
            }
            let scope = configuration.scope(ssid: ssid, wifi: path.usesInterfaceType(.wifi), startContext: startContext)
            localNetwork = configuration.isTrustedNetwork(ssid: ssid, wifi: path.usesInterfaceType(.wifi), startContext: startContext)
            startContext = nil
            let endpoint = try configuration.validatedEndpoint(for: scope)
            ledger.scope = scope; ledger.address = endpoint.address; ledger.error = nil; persist()
            let probe = ProxyEndpointProbe(endpoint: endpoint, queue: queue)
            self.probe = probe
            probe.start { [weak self] result in
                guard let self, self.generation == request, !self.stopping else { return }
                self.probe = nil
                switch result {
                case .failure(let error): self.fail(error)
                case .success(let address): self.prepareForwarding(endpoint: endpoint, resolved: address, request: request)
                }
            }
        } catch { fail(error) }
    }

    private func prepareForwarding(endpoint: ProxyEndpoint, resolved: String, request: UUID) {
        let policy = ProxyBypassPolicy(configuration: bypass, proxyHosts: configuration.clients.map { $0.endpoint.host } + [resolved], localNetwork: localNetwork)
        let relay = ProxyProtocolRelay(endpoint: endpoint, resolved: resolved, policy: policy, queue: queue)
        self.relay = relay
        relay.start { [weak self, weak relay] result in
            guard let self, self.generation == request, self.relay === relay, !self.stopping else { return }
            switch result {
            case .success(let forwarding): self.install(endpoint: endpoint, resolved: resolved, request: request, forwarding: forwarding)
            case .failure(let error): self.fail(error)
            }
        } onFailure: { [weak self, weak relay] error in
            guard let self, self.generation == request, self.relay === relay, !self.stopping else { return }
            self.fail(error)
        }
    }

    private func install(endpoint: ProxyEndpoint, resolved: String, request: UUID, forwarding: ProxyEndpoint? = nil) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: resolved)
        settings.mtu = 1500
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [.default()]
        if !resolved.contains(":") { ipv4.excludedRoutes = [NEIPv4Route(destinationAddress: resolved, subnetMask: "255.255.255.255")] }
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd00:6861:6b6f::1"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [.default()]
        if resolved.contains(":") { ipv6.excludedRoutes = [NEIPv6Route(destinationAddress: resolved, networkPrefixLength: 128)] }
        settings.ipv6Settings = ipv6
        let dns = NEDNSSettings(servers: [ProxyDNSConfiguration.address])
        dns.matchDomains = [""]; settings.dnsSettings = dns
        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self else { return }
            self.queue.async { [self] in
                guard self.generation == request, !self.stopping else { return }
                if let error { self.fail(error); return }
                do {
                    let coreConfiguration = try forwarding.map { try $0.tunnelConfiguration(resolvedHost: $0.host) }
                        ?? endpoint.tunnelConfiguration(resolvedHost: resolved)
                    let bridge = try ProxyPacketBridge(flow: self.packetFlow, configuration: coreConfiguration, callbackQueue: self.queue)
                    self.bridge = bridge; self.lastBytes = ProxyByteCount(); self.lastTick = Date()
                    bridge.start { [weak self, weak bridge] error in
                        guard let self, self.generation == request, self.bridge === bridge, !self.stopping else { return }
                        if let error { self.fail(error); return }
                        if !self.readingPackets { self.readingPackets = true; self.readPackets() }
                        self.ledger.connected = true; self.reasserting = false; self.lastTick = Date(); self.persist()
                        self.startReply?(nil); self.startReply = nil
                    } onFailure: { [weak self] error in
                        guard let self, self.generation == request, !self.stopping else { return }
                        self.fail(error)
                    }
                } catch { self.fail(error) }
            }
        }
    }

    private func tick() {
        guard ledger.connected, let scope = ledger.scope, let bridge else { return }
        let now = Date(), bytes = bridge.bytes
        let delta = ProxyByteCount(upload: max(0, bytes.upload - lastBytes.upload), download: max(0, bytes.download - lastBytes.download))
        ledger.record(delta, from: lastTick, to: now, scope: scope)
        lastBytes = bytes; lastTick = now
        if now.timeIntervalSince(lastPersist) >= 15 { persist() }
    }
    private func persist() {
        do { try ProxySharedStore.saveTraffic(ledger); lastPersist = Date() }
        catch { failStorage(error) }
    }
    private func failStorage(_ error: Error) {
        stopping = true; startupWait.cancel()
        startReply?(ProxyFailure("无法保存 VPN 流量记录：" + error.localizedDescription)); startReply = nil
        cancelTunnelWithError(ProxyFailure("无法保存 VPN 流量记录，请解锁设备并重试。"))
    }
    private func fail(_ error: Error) {
        stopping = true; startupWait.cancel(); generation = UUID(); pathGeneration = UUID()
        probe?.cancel(); probe = nil
        relay?.stop(); relay = nil
        bridge?.pause(); tick(); ledger.connected = false; ledger.error = error.localizedDescription; persist()
        if let reply = startReply { startReply = nil; reply(error) }
        else { cancelTunnelWithError(error) }
    }
}
