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
    private var currentClient: ProxyClient?
    private var manualTests: [UUID: ProxyConnectivityProbe] = [:]
    private lazy var candidates = ProxyCandidateSequence { [weak self] work in self?.queue.async(execute: work) }
    private var startContext: ProxyTunnelStartContext?
    private var activityID: String?
    private let activityPublisher = ProxyActivityPublisher(update: ProxyActivityUpdates.update, remove: ProxyActivityUpdates.end)
    private var activityPhase = ProxyActivityState.Phase.connecting
    private lazy var startupWait = ProxyNetworkStartupWait { [weak self] work in
        self?.queue.asyncAfter(deadline: .now() + ProxyNetworkStartupWait.timeout, execute: work)
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        queue.async { [self] in
            self.activityID = options?[ProxyActivityAttributes.startOption] as? String
            do {
                self.configuration = try ProxySharedStore.loadConfiguration()
                self.bypass = try ProxySharedStore.loadBypass()
                self.startContext = ProxyTunnelStartContext(options: options)
                self.ledger = try ProxySharedStore.loadTraffic()
                self.ledger.beginSession(); try ProxySharedStore.saveTraffic(self.ledger)
                self.startReply = completionHandler
                self.publishActivity()
                self.waitForInitialNetwork()
                self.monitor.pathUpdateHandler = { [weak self] path in self?.pathChanged(path) }
                self.monitor.start(queue: self.queue)
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 1, repeating: 1)
                timer.setEventHandler { [weak self] in self?.tick() }
                timer.resume(); self.timer = timer
            } catch { self.activityPublisher.end(self.activityID) { completionHandler(error) } }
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
            self.cancelManualTests()
            self.candidates.cancel(); self.probe?.cancel(); self.probe = nil; self.bridge?.pause(); self.tick(); self.ledger.connected = false
            self.relay?.stop(); self.relay = nil
            self.persist(); self.startReply?(ProxyFailure("连接已取消。")); self.startReply = nil
            if let bridge = self.bridge {
                bridge.stop { self.queue.async { self.bridge = nil; self.activityPublisher.end(self.activityID, completion: completionHandler) } }
            } else { self.activityPublisher.end(self.activityID, completion: completionHandler) }
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
        queue.async {
            if let request = try? JSONDecoder().decode(ProxyConnectivityRequest.self, from: messageData) {
                self.handleConnectivity(request, completion: completionHandler); return
            }
            if let message = String(data: messageData, encoding: .utf8), message.hasPrefix("liveActivity:") {
                self.activityID = String(message.dropFirst("liveActivity:".count))
                self.publishActivity()
            }
            if messageData == Data("reload".utf8) {
                do {
                    let next = try ProxySharedStore.loadConfiguration()
                    let bypass = try ProxySharedStore.loadBypass()
                    let bypassChanged = bypass != self.bypass || Set(next.clients.map { $0.endpoint.host }) != Set(self.configuration.clients.map { $0.endpoint.host })
                    guard next != self.configuration || bypassChanged else { completionHandler?(Data()); return }
                    let reconnect = next.changesConnection(comparedTo: self.configuration)
                    self.configuration = next; self.bypass = bypass
                    if let id = self.currentClient?.id { self.currentClient = next.clients.first { $0.id == id } }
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
                let next = "\(path.status)|\(interfaces)|\(ssid ?? "")|\(wifi)|\(path.isExpensive)|\(path.supportsIPv4)|\(path.supportsIPv6)"
                guard force || next != self.signature else { return }
                self.activityPhase = path.status == .satisfied ? .connecting : .waiting
                self.publishActivity()
                self.generation = request
                self.cancelManualTests()
                self.signature = next
                self.bridge?.pause(); self.tick(); self.reasserting = true; self.ledger.connected = false; self.persist()
                self.candidates.cancel(); self.probe?.cancel(); self.probe = nil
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
            localNetwork = configuration.isTrustedNetwork(ssid: ssid, wifi: path.usesInterfaceType(.wifi), startContext: startContext)
            startContext = nil
            let clients = try configuration.connectionCandidates()
            candidates.start(clients, attempt: { [weak self] client, index, completion in
                guard let self, self.generation == request, !self.stopping else { return }
                self.currentClient = client
                self.ledger.clientID = client.id; self.ledger.scope = client.scope; self.ledger.address = client.endpoint.address
                self.ledger.attempt = index + 1; self.ledger.attemptCount = clients.count; self.ledger.error = nil; self.persist()
                guard !self.stopping else { return }
                self.publishActivity()
                do {
                    if client.addressType == .ipv6, try !ProxyIPv6Availability.hasAddress(on: path) {
                        throw ProxyFailure(ProxyIPv6Availability.unavailableMessage)
                    }
                    let probe = ProxyEndpointProbe(endpoint: client.endpoint, addressType: client.addressType, queue: self.queue)
                    self.probe = probe
                    probe.start { [weak self] result in
                        guard let self, self.generation == request, !self.stopping else { return }
                        self.probe = nil; completion(result)
                    }
                } catch { completion(.failure(error)) }
            }, completion: { [weak self] result in
                guard let self, self.generation == request, !self.stopping else { return }
                switch result {
                case .failure(let error): self.fail(error)
                case .success(let (client, address)): self.prepareForwarding(endpoint: client.endpoint, resolved: address, request: request)
                }
            })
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
                        self.ledger.connected = true; self.reasserting = false; self.lastTick = Date()
                        self.activityPhase = .connected; self.publishActivity(); self.persist()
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
        if !stopping { publishActivity() }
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
        let reply = startReply; startReply = nil
        activityPublisher.end(activityID) { [self] in
            if let reply { reply(ProxyFailure("无法保存 VPN 流量记录：" + error.localizedDescription)) }
            else { cancelTunnelWithError(ProxyFailure("无法保存 VPN 流量记录，请解锁设备并重试。")) }
        }
    }
    private func fail(_ error: Error) {
        stopping = true; startupWait.cancel(); generation = UUID(); pathGeneration = UUID()
        cancelManualTests()
        candidates.cancel(); probe?.cancel(); probe = nil
        relay?.stop(); relay = nil
        bridge?.pause(); tick(); ledger.connected = false; ledger.error = error.localizedDescription; persist()
        let reply = startReply; startReply = nil
        activityPublisher.end(activityID) { [self] in
            if let reply { reply(error) }
            else { cancelTunnelWithError(error) }
        }
    }

    private func cancelManualTests() {
        let tests = Array(manualTests.values); manualTests.removeAll()
        for test in tests { test.cancel() }
    }

    private func handleConnectivity(_ request: ProxyConnectivityRequest, completion: ((Data?) -> Void)?) {
        if request.action == .cancel {
            manualTests.removeValue(forKey: request.id)?.cancel()
            completion?(try? JSONEncoder().encode(ProxyConnectivityReply())); return
        }
        do {
            guard !stopping, ledger.connected else { throw ProxyFailure("代理连接已变化，请等待连接就绪后重新测试。") }
            guard manualTests.count < ProxyConnectivityBatch.concurrencyLimit else { throw ProxyFailure("同时测试数量已达上限，请稍后重试。") }
            guard let client = configuration.clients.first(where: { $0.id == request.clientID }),
                  let address = request.address else { throw ProxyFailure("测试客户端或检测地址无效。") }
            let destination = try ProxyConnectivityAddress(address: address).destination()
            // Provider connections already use the underlying network. Binding
            // the app's physical interface here would conflict with VPN DNS.
            let probe = ProxyConnectivityProbe(client: client, destination: destination, queue: queue, bindPhysicalInterface: false)
            manualTests[request.id] = probe
            probe.start { [weak self] result in
                self?.manualTests.removeValue(forKey: request.id)
                let reply: ProxyConnectivityReply
                switch result {
                case .success(let status): reply = .init(status: status)
                case .failure(let error): reply = .init(error: error.localizedDescription)
                }
                completion?(try? JSONEncoder().encode(reply))
            }
        } catch { completion?(try? JSONEncoder().encode(ProxyConnectivityReply(error: error.localizedDescription))) }
    }

    private func publishActivity() {
        guard !stopping else { return }
        let client = currentClient
        let state = ProxyActivityState(phase: activityPhase,
            client: client?.name ?? "全局代理", address: client?.endpoint.address ?? "",
            scope: client?.scope.title ?? configuration.mode.title, protocolName: client?.endpoint.protocolKind.title ?? "")
        ledger.activityState = state
        activityPublisher.publish(activityID, state: state)
    }
}
