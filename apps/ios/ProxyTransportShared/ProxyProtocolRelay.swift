import Foundation
import Network
import Security
import Darwin

// HEV continues to own IP/TCP/DNS. This authenticated loopback SOCKS endpoint
// routes direct exceptions and translates remaining TCP/UDP to the selected protocol.
final class ProxyProtocolRelay {
    private let endpoint: ProxyEndpoint
    private let resolved: String
    private let policy: ProxyBypassPolicy
    private let queue: DispatchQueue
    private let requiredInterface: NWInterface?
    private let salts = ProxySaltWindow()
    private var listener: NWListener?
    private var sessions: [UUID: ProxyRelaySession] = [:]
    private var started = false
    private var stopped = false
    private var ready: ((Result<ProxyEndpoint, Error>) -> Void)?
    private var failure: ((Error) -> Void)?
    private var timeout: DispatchWorkItem?

    init(endpoint: ProxyEndpoint, resolved: String, policy: ProxyBypassPolicy, queue: DispatchQueue, requiredInterface: NWInterface? = nil) {
        self.endpoint = endpoint; self.resolved = resolved; self.policy = policy; self.queue = queue; self.requiredInterface = requiredInterface
    }
    func start(completion: @escaping (Result<ProxyEndpoint, Error>) -> Void, onFailure: @escaping (Error) -> Void) {
        ready = completion; failure = onFailure
        do {
            let user = try ProxyProtocolCrypto.random(16).base64EncodedString()
            let password = try ProxyProtocolCrypto.random(32).base64EncodedString()
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters, on: .any)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, !self.stopped, self.sessions.count < 64 else { connection.cancel(); return }
                let id = UUID()
                let session = ProxyRelaySession(local: connection, endpoint: self.endpoint, resolved: self.resolved,
                    username: user, password: password, salts: self.salts, policy: self.policy, queue: self.queue,
                    requiredInterface: self.requiredInterface) { [weak self] in self?.sessions.removeValue(forKey: id) }
                self.sessions[id] = session; session.start()
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    guard let port = listener.port, !self.started else { return }
                    self.started = true; self.timeout?.cancel(); self.timeout = nil
                    let reply = self.ready; self.ready = nil
                    reply?(.success(ProxyEndpoint(host: "127.0.0.1", port: String(port.rawValue), authentication: true, username: user, password: password)))
                case .failed:
                    let error = ProxyFailure("本地代理协议转换服务无法运行。")
                    if self.started { self.failure?(error) } else { let reply = self.ready; self.ready = nil; reply?(.failure(error)) }
                    self.stop()
                default: break
                }
            }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, let reply = self.ready else { return }
                self.ready = nil; reply(.failure(ProxyFailure("本地代理协议转换服务启动超时。"))); self.stop()
            }
            self.timeout = timeout; queue.asyncAfter(deadline: .now() + 10, execute: timeout)
            listener.start(queue: queue)
        } catch { ready = nil; completion(.failure(error)); stop() }
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        timeout?.cancel(); timeout = nil; ready = nil; failure = nil
        listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil; listener?.cancel(); listener = nil
        let active = Array(sessions.values); sessions.removeAll()
        for session in active { session.stop() }
    }
}

private final class ProxyRelaySession {
    private let local: NWConnection
    private let endpoint: ProxyEndpoint
    private let resolved: String
    private let username: String
    private let password: String
    private let salts: ProxySaltWindow
    private let policy: ProxyBypassPolicy
    private let queue: DispatchQueue
    private let requiredInterface: NWInterface?
    private let closed: () -> Void
    private var remote: NWConnection?
    private var control: NWConnection?
    private var directDatagrams: [Data: ProxyDirectDatagramFlow] = [:]
    private var encoder: ProxyShadowsocksEncoder?
    private var decoder: ProxyShadowsocksDecoder?
    private let trojanDatagrams = ProxyTrojanDatagramDecoder()
    private var udp: ProxyRelayDatagramSocket?
    private var command: UInt8 = 1
    private var stopped = false
    private var opened = false
    private var upstreamFinished = false
    private var downstreamFinished = false
    private var deadline: DispatchWorkItem?
    private var udpSending = false
    private var pendingDatagrams: [Data] = []
    private var pendingDatagramBytes = 0
    private var associationReady = false
    private var proxyConnecting = false
    private var proxyReady = false
    private var waitingProxyDatagrams: [Data] = []
    private var waitingProxyBytes = 0

    init(local: NWConnection, endpoint: ProxyEndpoint, resolved: String, username: String, password: String,
         salts: ProxySaltWindow, policy: ProxyBypassPolicy, queue: DispatchQueue, requiredInterface: NWInterface?, closed: @escaping () -> Void) {
        self.local = local; self.endpoint = endpoint; self.resolved = resolved
        self.username = username; self.password = password; self.salts = salts; self.policy = policy; self.queue = queue; self.requiredInterface = requiredInterface; self.closed = closed
    }
    func start() {
        armDeadline(15)
        local.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready: self.greeting()
            case .failed, .cancelled: self.stop()
            default: break
            }
        }
        local.start(queue: queue)
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        deadline?.cancel(); deadline = nil; pendingDatagrams.removeAll(); waitingProxyDatagrams.removeAll()
        local.stateUpdateHandler = nil; local.cancel()
        remote?.stateUpdateHandler = nil; remote?.cancel(); remote = nil
        control?.stateUpdateHandler = nil; control?.cancel(); control = nil
        let flows = Array(directDatagrams.values); directDatagrams.removeAll()
        for flow in flows { flow.stop() }
        udp?.stop(); udp = nil; closed()
    }
    private func armDeadline(_ seconds: Double) {
        deadline?.cancel()
        let deadline = DispatchWorkItem { [weak self] in self?.stop() }
        self.deadline = deadline; queue.asyncAfter(deadline: .now() + seconds, execute: deadline)
    }
    private func read(_ size: Int, then: @escaping (Data) -> Void) {
        guard !stopped else { return }
        local.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, data.count == size else { self.stop(); return }
            then(data)
        }
    }
    private func sendLocal(_ data: Data, then: @escaping () -> Void) {
        guard !stopped else { return }
        local.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }; if error != nil { self.stop() } else { then() }
        })
    }
    private func greeting() {
        read(2) { bytes in
            guard bytes[0] == 5, bytes[1] > 0 else { self.stop(); return }
            self.read(Int(bytes[1])) { methods in
                guard methods.contains(2) else { self.sendLocal(Data([5, 255])) { self.stop() }; return }
                self.sendLocal(Data([5, 2])) { self.authenticate() }
            }
        }
    }
    private func authenticate() {
        read(2) { bytes in
            guard bytes[0] == 1, bytes[1] > 0 else { self.stop(); return }
            self.read(Int(bytes[1])) { user in self.read(1) { size in
                guard size[0] > 0 else { self.stop(); return }
                self.read(Int(size[0])) { password in
                    guard user == Data(self.username.utf8), password == Data(self.password.utf8) else {
                        self.sendLocal(Data([1, 1])) { self.stop() }; return
                    }
                    self.sendLocal(Data([1, 0])) { self.request() }
                }
            } }
        }
    }
    private func request() {
        read(4) { bytes in
            guard bytes[0] == 5, bytes[2] == 0, bytes[1] == 1 || bytes[1] == 3 else { self.reject(7); return }
            self.command = bytes[1]
            let type = bytes[3]
            if type == 1 || type == 4 {
                self.read(type == 1 ? 6 : 18) { self.connect(address: Data([type]) + $0) }
            } else if type == 3 {
                self.read(1) { size in
                    guard size[0] > 0 else { self.reject(8); return }
                    self.read(Int(size[0]) + 2) { self.connect(address: Data([3, size[0]]) + $0) }
                }
            } else { self.reject(8) }
        }
    }
    private func reject(_ code: UInt8) {
        guard !associationReady else { stop(); return }
        sendLocal(Data([5, code, 0]) + ProxyProtocolWire.unspecifiedAddress) { self.stop() }
    }
    private func connect(address: Data) {
        do {
            if command == 1, policy.isDirect(try ProxyProtocolWire.target(address).host) {
                try connectDirect(address: address); return
            }
            if command == 3 {
                udp = try ProxyRelayDatagramSocket(queue: queue) { [weak self] bytes in self?.sendDatagram(bytes) }
                guard let udp else { throw ProxyFailure("无法建立 UDP 转发。") }
                associationReady = true
                sendLocal(Data([5, 0, 0]) + ProxyProtocolWire.loopbackAddress(port: udp.port)) {
                    self.armDeadline(300); udp.start(); self.watchAssociation()
                }
                return
            }
            connectProxy(address: address)
        } catch { reject(1) }
    }
    private func connectProxy(address: Data) {
        do {
            let parameters: NWParameters
            if endpoint.protocolKind == .trojan {
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, endpoint.tlsServerName)
                // System trust and hostname verification remain enabled.
                parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            } else if endpoint.protocolKind == .shadowsocks {
                parameters = command == 3 ? .udp : .tcp
                if command == 1 {
                    let encoder = try ProxyShadowsocksEncoder(settings: endpoint.shadowsocks)
                    self.encoder = encoder
                    decoder = ProxyShadowsocksDecoder(settings: endpoint.shadowsocks) { [weak self] in self?.salts.insert($0) ?? false }
                }
            } else { parameters = .tcp }
            parameters.requiredInterface = requiredInterface
            guard let port = UInt16(endpoint.connectionPort).flatMap(NWEndpoint.Port.init(rawValue:)) else { throw ProxyFailure("代理端口无效。") }
            let remote = NWConnection(host: NWEndpoint.Host(resolved), port: port, using: parameters)
            self.remote = remote
            remote.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    if self.endpoint.protocolKind == .socks5 { self.connectSOCKS(address: address); return }
                    guard !self.opened else { return }; self.opened = true
                    do {
                        let header: Data
                        if self.endpoint.protocolKind == .trojan {
                            header = ProxyProtocolCrypto.trojanHeader(password: self.endpoint.trojan.password,
                                command: self.command, address: address)
                        } else if self.command == 1 {
                            header = try self.encoder!.encode(address)
                            guard self.salts.insert(Data(header.prefix(self.endpoint.shadowsocks.cipher.keySize))) else {
                                throw ProxyFailure("Shadowsocks salt 重复。")
                            }
                        }
                        else { header = Data() }
                        let ready = {
                            if self.command == 3 {
                                self.proxyReady = true; self.flushProxyDatagrams()
                                if self.endpoint.protocolKind == .trojan { self.readRemote() } else { self.readRemoteDatagram() }
                                return
                            }
                            self.sendLocal(Data([5, 0, 0]) + ProxyProtocolWire.unspecifiedAddress) {
                                self.armDeadline(300); self.readLocal(); self.readRemote()
                            }
                        }
                        if header.isEmpty { ready() } else { self.sendRemote(header, then: ready) }
                    } catch { self.reject(1) }
                case .failed: if self.opened { self.stop() } else { self.reject(5) }
                case .cancelled: self.stop()
                default: break
                }
            }
            remote.start(queue: queue)
        } catch { reject(1) }
    }
    private func connectDirect(address: Data) throws {
        let target = try ProxyProtocolWire.target(address)
        guard let port = NWEndpoint.Port(rawValue: target.port) else { throw ProxyFailure("直连目标端口无效。") }
        let remote = NWConnection(host: NWEndpoint.Host(target.host), port: port, using: .tcp)
        self.remote = remote
        remote.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready: self.openStream()
            case .failed: if self.opened { self.stop() } else { self.reject(5) }
            case .cancelled: self.stop()
            default: break
            }
        }
        remote.start(queue: queue)
    }
    private func openStream() {
        guard !opened else { return }; opened = true
        sendLocal(Data([5, 0, 0]) + ProxyProtocolWire.unspecifiedAddress) {
            self.armDeadline(300); self.readLocal(); self.readRemote()
        }
    }
    private func readUpstream(_ count: Int, collected: Data = Data(), then: @escaping (Data) -> Void) {
        guard !stopped else { return }
        remote?.receive(minimumIncompleteLength: 1, maximumLength: count - collected.count) { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            let value = collected + (data ?? Data())
            if value.count == count { then(value) }
            else if complete || error != nil { self.reject(5) }
            else { self.readUpstream(count, collected: value, then: then) }
        }
    }
    private func connectSOCKS(address: Data) {
        let method: UInt8 = endpoint.authentication ? 2 : 0
        sendRemote(Data([5, 1, method])) {
            self.readUpstream(2) { reply in
                guard reply == Data([5, method]) else { self.reject(2); return }
                let request = {
                    self.sendRemote(Data([5, self.command, 0]) + (self.command == 3 ? ProxyProtocolWire.unspecifiedAddress : address)) { self.readSOCKSReply() }
                }
                if self.endpoint.authentication {
                    let user = Data(self.endpoint.username.utf8), password = Data(self.endpoint.password.utf8)
                    self.sendRemote(Data([1, UInt8(user.count)]) + user + Data([UInt8(password.count)]) + password) {
                        self.readUpstream(2) { reply in
                            guard reply == Data([1, 0]) else { self.reject(2); return }; request()
                        }
                    }
                } else { request() }
            }
        }
    }
    private func readSOCKSReply() {
        readUpstream(4) { header in
            guard header[0] == 5, header[1] == 0, header[2] == 0 else { self.reject(5); return }
            let finish: (Data) -> Void = { address in
                if self.command == 1 { self.openStream() }
                else { self.openSOCKSDatagrams(address: address) }
            }
            switch header[3] {
            case 1, 4: self.readUpstream(header[3] == 1 ? 6 : 18) { finish(Data([header[3]]) + $0) }
            case 3:
                self.readUpstream(1) { size in
                    guard size[0] > 0 else { self.reject(8); return }
                    self.readUpstream(Int(size[0]) + 2) { finish(Data([3, size[0]]) + $0) }
                }
            default: self.reject(8)
            }
        }
    }
    private func openSOCKSDatagrams(address: Data) {
        do {
            let target = try ProxyProtocolWire.target(address)
            guard let port = NWEndpoint.Port(rawValue: target.port) else { throw ProxyFailure("SOCKS5 UDP 端口无效。") }
            control = remote
            control?.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in self?.stop() }
            let host = target.host == "0.0.0.0" || target.host == "::" ? resolved : target.host
            let remote = NWConnection(host: NWEndpoint.Host(host), port: port, using: .udp)
            self.remote = remote
            remote.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    guard !self.opened else { return }; self.opened = true
                    self.proxyReady = true; self.armDeadline(300)
                    self.flushProxyDatagrams(); self.readRemoteDatagram()
                case .failed, .cancelled: self.stop()
                default: break
                }
            }
            remote.start(queue: queue)
        } catch { reject(1) }
    }
    private func sendRemote(_ data: Data, then: @escaping () -> Void) {
        guard !stopped else { return }
        remote?.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }; if error != nil { self.stop() } else { then() }
        })
    }
    private func readLocal() {
        guard !stopped else { return }
        local.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            guard error == nil else { self.stop(); return }
            do {
                let finish: () -> Void = { [self] in
                    if complete {
                        self.remote?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
                            guard let self, !self.stopped else { return }
                            if error != nil { self.stop(); return }; self.upstreamFinished = true; self.finishIfComplete()
                        })
                    } else { self.readLocal() }
                }
                if let data, !data.isEmpty {
                    self.armDeadline(300)
                    self.sendRemote(try self.encoder?.encode(data) ?? data, then: finish)
                } else { finish() }
            } catch { self.stop() }
        }
    }
    private func readRemote() {
        guard !stopped else { return }
        remote?.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            guard error == nil else { self.stop(); return }
            do {
                if let data, !data.isEmpty {
                    self.armDeadline(300)
                    if self.command == 3 {
                        for packet in try self.trojanDatagrams.decode(data) { self.udp?.send(packet) }
                    } else {
                        let plaintext = try self.decoder?.decode(data) ?? data
                        if !plaintext.isEmpty {
                            self.sendLocal(plaintext) { self.remoteReadCompleted(complete) }; return
                        }
                    }
                }
                self.remoteReadCompleted(complete)
            } catch { self.stop() }
        }
    }
    private func remoteReadCompleted(_ complete: Bool) {
        guard complete else { readRemote(); return }
        do { try decoder?.finish(); if command == 3 { try trojanDatagrams.finish(); stop(); return } }
        catch { stop(); return }
        local.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            if error != nil { self.stop(); return }; self.downstreamFinished = true; self.finishIfComplete()
        })
    }
    private func finishIfComplete() { if upstreamFinished && downstreamFinished { stop() } }
    private func watchAssociation() {
        // RFC1928: the UDP association ends with its TCP control connection.
        local.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in self?.stop() }
    }
    private func sendDatagram(_ data: Data) {
        guard !stopped else { return }
        do {
            let target = try ProxyProtocolWire.target(data)
            if policy.isDirect(target.host) {
                let address = Data(data.prefix(target.length))
                if directDatagrams[address] == nil {
                    guard directDatagrams.count < 32 else { return }
                    directDatagrams[address] = try ProxyDirectDatagramFlow(host: target.host, port: target.port, address: address, queue: queue) { [weak self] payload in
                        self?.udp?.send(payload)
                    } closed: { [weak self] in
                        self?.directDatagrams.removeValue(forKey: address)
                    }
                }
                armDeadline(300); directDatagrams[address]?.send(Data(data.dropFirst(target.length))); return
            }
            if !proxyReady {
                guard waitingProxyDatagrams.count < 32, waitingProxyBytes + data.count <= 131072 else { return }
                waitingProxyDatagrams.append(data); waitingProxyBytes += data.count
                if !proxyConnecting {
                    proxyConnecting = true; armDeadline(15)
                    connectProxy(address: ProxyProtocolWire.unspecifiedAddress)
                }
                return
            }
            guard pendingDatagrams.count < 32 else { return }
            let bytes: Data
            switch endpoint.protocolKind {
            case .trojan: bytes = try ProxyProtocolWire.trojanDatagram(data)
            case .shadowsocks: bytes = try ProxyShadowsocksDatagram.encode(data, settings: endpoint.shadowsocks)
            case .socks5: bytes = Data([0, 0, 0]) + data
            }
            guard endpoint.protocolKind == .trojan || bytes.count <= 65507 else { return }
            guard pendingDatagramBytes + bytes.count <= 131072 else { return }
            if endpoint.protocolKind == .shadowsocks {
                guard salts.insert(Data(bytes.prefix(endpoint.shadowsocks.cipher.keySize))) else { stop(); return }
            }
            pendingDatagramBytes += bytes.count; pendingDatagrams.append(bytes); pumpDatagrams()
        } catch { stop() }
    }
    private func flushProxyDatagrams() {
        let packets = waitingProxyDatagrams
        waitingProxyDatagrams.removeAll(); waitingProxyBytes = 0
        for packet in packets { sendDatagram(packet) }
    }
    private func pumpDatagrams() {
        guard !stopped, !udpSending, !pendingDatagrams.isEmpty else { return }
        udpSending = true; armDeadline(300)
        let bytes = pendingDatagrams.removeFirst()
        sendRemote(bytes) { self.pendingDatagramBytes -= bytes.count; self.udpSending = false; self.pumpDatagrams() }
    }
    private func readRemoteDatagram() {
        guard !stopped else { return }
        remote?.receiveMessage { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            if error != nil { self.stop(); return }
            if let data {
                if self.endpoint.protocolKind == .socks5 {
                    if data.count > 3, data.prefix(3) == Data([0, 0, 0]),
                       (try? ProxyProtocolWire.target(Data(data.dropFirst(3)))) != nil {
                        self.armDeadline(300); self.udp?.send(Data(data.dropFirst(3)))
                    }
                    self.readRemoteDatagram(); return
                }
                // Invalid unauthenticated UDP packets are dropped, never forwarded.
                if let plain = try? ProxyShadowsocksDatagram.decode(data, settings: self.endpoint.shadowsocks, acceptSalt: self.salts.insert),
                   (try? ProxyProtocolWire.addressLength(plain)) != nil {
                    self.armDeadline(300); self.udp?.send(plain)
                }
            }
            self.readRemoteDatagram()
        }
    }
}

private final class ProxyDirectDatagramFlow {
    private let connection: NWConnection
    private let address: Data
    private let queue: DispatchQueue
    private let receive: (Data) -> Void
    private let closed: () -> Void
    private var pending: [Data] = []
    private var pendingBytes = 0
    private var ready = false
    private var sending = false
    private var stopped = false
    private var timeout: DispatchWorkItem?

    init(host: String, port: UInt16, address: Data, queue: DispatchQueue, receive: @escaping (Data) -> Void, closed: @escaping () -> Void) throws {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw ProxyFailure("直连 UDP 目标端口无效。") }
        self.address = address; self.queue = queue; self.receive = receive; self.closed = closed
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .udp)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready: self.ready = true; self.armDeadline(60); self.pump(); self.read()
            case .failed, .cancelled: self.stop()
            default: break
            }
        }
        armDeadline(15)
        connection.start(queue: queue)
    }
    private func armDeadline(_ seconds: Double) {
        timeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in self?.stop() }
        self.timeout = timeout; queue.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }
    func send(_ data: Data) {
        guard !stopped, pending.count < 16, pendingBytes + data.count <= 131072, data.count + address.count <= 65504 else { return }
        if ready { armDeadline(60) }
        pending.append(data); pendingBytes += data.count; pump()
    }
    private func pump() {
        guard !stopped, ready, !sending, !pending.isEmpty else { return }
        sending = true; let data = pending.removeFirst()
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            self.pendingBytes -= data.count; self.sending = false
            if error != nil { self.stop() } else { self.pump() }
        })
    }
    private func read() {
        guard !stopped else { return }
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            if error != nil { self.stop(); return }
            if let data, self.address.count + data.count <= 65504 { self.armDeadline(60); self.receive(self.address + data) }
            self.read()
        }
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        timeout?.cancel(); timeout = nil; pending.removeAll()
        connection.stateUpdateHandler = nil; connection.cancel(); closed()
    }
}

private final class ProxyRelayDatagramSocket {
    let port: UInt16
    private let fd: Int32
    private let reader: DispatchSourceRead
    private let receive: (Data) -> Void
    private var peer: sockaddr_in?
    private var stopped = false
    private var running = false
    init(queue: DispatchQueue, receive: @escaping (Data) -> Void) throws {
        self.receive = receive
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw ProxyFailure("无法创建代理 UDP 通道。") }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard bound == 0, named == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { close(fd); throw ProxyFailure("无法绑定代理 UDP 回环通道。") }
        self.fd = fd; port = UInt16(bigEndian: address.sin_port)
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.drain() }
        reader.setCancelHandler { close(fd) }
    }
    func start() { guard !running, !stopped else { return }; running = true; reader.resume() }
    func stop() {
        guard !stopped else { return }; stopped = true
        reader.cancel(); if !running { running = true; reader.resume() }
    }
    private func drain() {
        var bytes = [UInt8](repeating: 0, count: 65535)
        for _ in 0..<32 {
            var source = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &source) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &bytes, bytes.count, 0, $0, &length) } }
            guard count > 0 else { break }
            guard count > 3, source.sin_family == AF_INET, source.sin_addr.s_addr == inet_addr("127.0.0.1"),
                  bytes[0] == 0, bytes[1] == 0, bytes[2] == 0 else { continue }
            if let peer { guard peer.sin_port == source.sin_port else { continue } } else { peer = source }
            receive(Data(bytes[3..<count]))
        }
    }
    func send(_ payload: Data) {
        guard !stopped, var peer, payload.count + 3 <= 65507 else { return }
        let bytes = Data([0, 0, 0]) + payload
        _ = withUnsafePointer(to: &peer) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { destination in
            bytes.withUnsafeBytes { sendto(fd, $0.baseAddress, bytes.count, 0, destination, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } }
    }
}
