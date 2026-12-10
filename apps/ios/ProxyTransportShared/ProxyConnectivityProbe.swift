import Foundation
import Network

// Used only by the manual test page, never by VPN startup or candidate selection.
// All methods and callbacks run on the supplied serial queue.
final class ProxyConnectivityProbe: @unchecked Sendable {
    private let client: ProxyClient
    private let destination: URL
    private let queue: DispatchQueue
    private var transport: ProxyEndpointProbe?
    private var relay: ProxyProtocolRelay?
    private var check: ProxyHTTPSConnectivityCheck?
    private var timeout: DispatchWorkItem?
    private var reply: ((Result<Int, Error>) -> Void)?
    private var cancelled = false
    private let monitor = NWPathMonitor()
    private var interface: NWInterface?
    private let bindPhysicalInterface: Bool

    init(client: ProxyClient, destination: URL, queue: DispatchQueue, bindPhysicalInterface: Bool = true) {
        self.client = client; self.destination = destination; self.queue = queue; self.bindPhysicalInterface = bindPhysicalInterface
    }

    func start(_ completion: @escaping (Result<Int, Error>) -> Void) {
        guard !cancelled else { completion(.failure(CancellationError())); return }
        reply = completion
        let deadline = DispatchWorkItem { [weak self] in
            self?.finish(.failure(ProxyFailure(ProxyConnectivityAddress.failureMessage + "验证超时。")))
        }
        timeout = deadline; queue.asyncAfter(deadline: .now() + 30, execute: deadline)
        if !bindPhysicalInterface { startTransport(interface: nil); return }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, self.reply != nil, self.interface == nil, path.status == .satisfied else { return }
            guard let interface = path.availableInterfaces.first(where: {
                [.wifi, .cellular, .wiredEthernet].contains($0.type) && path.usesInterfaceType($0.type)
            }) else { self.finish(.failure(ProxyFailure("没有可用于测试的 Wi-Fi、蜂窝或有线网络。"))); return }
            self.interface = interface; self.monitor.cancel(); self.startTransport(interface: interface)
        }
        monitor.start(queue: queue)
    }

    private func startTransport(interface: NWInterface?) {
        // Pin the proxy transport to the physical path so another active VPN
        // cannot accidentally turn this into a test through two proxies.
        let transport = ProxyEndpointProbe(endpoint: client.endpoint, addressType: client.addressType, queue: queue,
                                           requiredInterface: interface)
        self.transport = transport
        transport.start { [weak self] result in
            guard let self, self.reply != nil else { return }
            self.transport = nil
            switch result {
            case .failure(let error): self.finish(.failure(error))
            case .success(let resolved): self.verify(resolved: resolved)
            }
        }
    }

    func cancel() { cancelled = true; finish(.failure(CancellationError())) }

    private func verify(resolved: String) {
        // Do not inherit direct exclusions: even a check URL sharing the proxy
        // hostname must go through authentication and the selected proxy.
        let policy = ProxyBypassPolicy(configuration: .init(), proxyHosts: [], localNetwork: false)
        let relay = ProxyProtocolRelay(endpoint: client.endpoint, resolved: resolved, policy: policy, queue: queue,
                                       requiredInterface: interface)
        self.relay = relay
        relay.start { [weak self] result in
            guard let self, self.reply != nil else { return }
            switch result {
            case .failure(let error): self.finish(.failure(error))
            case .success(let endpoint):
                let check = ProxyHTTPSConnectivityCheck(destination: self.destination, queue: self.queue)
                self.check = check
                check.start(via: endpoint) { [weak self] result in self?.finish(result) }
            }
        } onFailure: { [weak self] error in self?.finish(.failure(error)) }
    }

    private func finish(_ result: Result<Int, Error>) {
        guard let reply else { return }; self.reply = nil
        timeout?.cancel(); timeout = nil
        monitor.pathUpdateHandler = nil; monitor.cancel()
        transport?.cancel(); transport = nil
        check?.cancel(); check = nil
        relay?.stop(); relay = nil
        reply(result)
    }
}
