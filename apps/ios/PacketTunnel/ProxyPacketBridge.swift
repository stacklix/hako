import Foundation
import NetworkExtension
import Darwin
import HakoProxyCore
import OSLog

// A bounded datagram socket pair adapts Apple's public packetFlow API to hev's
// Darwin tunnel framing. No utun descriptor discovery or private KVC is used.
final class ProxyPacketBridge {
    private static let lease = ProxyCoreLease()
    private static let log = Logger(subsystem: ProxySharedStore.providerID, category: "ProxyCoreLifecycle")
    private let leaseID = UUID()
    private let flow: NEPacketTunnelFlow
    private let configuration: Data
    private let callbackQueue: DispatchQueue
    private let io = DispatchQueue(label: "me.stackli.hako.proxy.packets")
    private let quitQueue = DispatchQueue(label: "me.stackli.hako.proxy.core-stop")
    private let lock = NSLock()
    private var counts = ProxyByteCount()
    private var accepting = true
    private var exited = false
    private var stopping = false
    private var ready = false
    private var started = false
    private var quitPending = false
    private var exitCode: Int32?
    private var startReply: ((Error?) -> Void)?
    private var reader: DispatchSourceRead?
    private var stopTimer: DispatchSourceTimer?
    private lazy var stopState = ProxyCoreStop(schedule: { [weak self] work in
        self?.callbackQueue.asyncAfter(deadline: .now() + ProxyCoreStop.timeout, execute: work)
    }, onTimeout: { [weak self] in
        guard let self else { return }
        Self.log.error("Proxy core stop timed out; retaining worker lease")
        self.stopTimer?.cancel(); self.stopTimer = nil
        self.reader?.cancel(); self.reader = nil
    })
    private var failure: ((Error) -> Void)?
    private var descriptors: [Int32] = [-1, -1]
    var bytes: ProxyByteCount { lock.lock(); defer { lock.unlock() }; return counts }

    init(flow: NEPacketTunnelFlow, configuration: String, callbackQueue: DispatchQueue) throws {
        self.flow = flow; self.configuration = Data(configuration.utf8); self.callbackQueue = callbackQueue
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else { throw ProxyFailure("无法创建 VPN 数据通道。") }
        for fd in descriptors {
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            var size: Int32 = 256 * 1024, noSignal: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        }
    }
    func start(completion: @escaping (Error?) -> Void, onFailure: @escaping (Error) -> Void) {
        guard !started else { completion(ProxyFailure("转发内核不能重复启动。")); return }
        started = true
        guard Self.lease.acquire(leaseID) else {
            exited = true; pause(); close(descriptors[0]); close(descriptors[1])
            stopState.workerExited()
            completion(ProxyFailure("旧代理内核尚未退出，无法启动新的转发内核。"))
            return
        }
        failure = onFailure
        startReply = completion
        let peer = descriptors[0], core = descriptors[1]
        let reader = DispatchSource.makeReadSource(fileDescriptor: peer, queue: io)
        reader.setEventHandler { [weak self] in self?.drain() }
        reader.setCancelHandler { close(peer) }
        self.reader = reader; reader.resume()
        DispatchQueue.global(qos: .userInitiated).async {
            let code = self.configuration.withUnsafeBytes { bytes in
                hako_proxy_core_run(bytes.bindMemory(to: UInt8.self).baseAddress!, UInt32(bytes.count), core)
            }
            close(core)
            self.callbackQueue.async {
                self.exited = true; self.exitCode = code
                self.lock.lock(); self.accepting = false; self.lock.unlock()
                self.reader?.cancel(); self.reader = nil
                self.stopTimer?.cancel(); self.stopTimer = nil
                Self.log.info("Proxy core worker exited; code=\(code)")
                self.completeExit()
            }
        }
        callbackQueue.asyncAfter(deadline: .now() + 0.15) {
            guard !self.exited, !self.stopping else { return }
            self.ready = true
            let reply = self.startReply; self.startReply = nil; reply?(nil)
        }
    }

    private func completeExit() {
        // A slow quit() must not block the provider queue or hit a successor.
        // Release HEV only after both run() and the last quit() have returned.
        guard !quitPending, let code = exitCode else { return }
        exitCode = nil
        Self.lease.release(leaseID)
        stopState.workerExited()
        let reply = startReply; startReply = nil
        if !stopping {
            let error = ProxyFailure("代理转发内核已停止（\(code)）。")
            if ready { failure?(error) } else { reply?(error) }
        }
    }
    // Called on the provider queue. EAGAIN drops a packet instead of allocating
    // an unbounded backlog; TCP retransmission supplies normal back pressure.
    func send(_ packets: [Data], protocols: [NSNumber]) {
        lock.lock(); defer { lock.unlock() }
        guard accepting, !stopping else { return }
        for (packet, family) in zip(packets, protocols) {
            var header = UInt32(family.uint32Value).bigEndian
            var framed = withUnsafeBytes(of: &header) { Data($0) }; framed.append(packet)
            let result = framed.withUnsafeBytes { Darwin.send(descriptors[0], $0.baseAddress!, $0.count, 0) }
            if result == framed.count { counts.upload += Int64(packet.count) }
        }
    }
    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 65540)
        for _ in 0..<128 {
            let count = recv(descriptors[0], &buffer, buffer.count, 0)
            if count <= 0 { break }
            guard count > 4 else { continue }
            let family = UInt32(buffer[0]) << 24 | UInt32(buffer[1]) << 16 | UInt32(buffer[2]) << 8 | UInt32(buffer[3])
            guard family == UInt32(AF_INET) || family == UInt32(AF_INET6) else { continue }
            lock.lock()
            if accepting, flow.writePackets([Data(buffer[4..<count])], withProtocols: [NSNumber(value: family)]) { counts.download += Int64(count - 4) }
            lock.unlock()
        }
    }
    func stop(completion: @escaping (Result<Void, Error>) -> Void) {
        lock.lock(); stopping = true; accepting = false; lock.unlock()
        stopState.stop(completion: completion)
        guard stopState.shouldRequestStop, stopTimer == nil else { return }
        // Quit may race initialisation; repeat until the worker really exits.
        // A successor is never started while hev's process-global state is live.
        let timer = DispatchSource.makeTimerSource(queue: callbackQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self, self.stopState.shouldRequestStop, !self.exited, !self.quitPending else { return }
            self.quitPending = true
            self.quitQueue.async {
                hako_proxy_core_stop()
                self.callbackQueue.async {
                    self.quitPending = false
                    self.completeExit()
                }
            }
        }
        stopTimer = timer; timer.resume()
    }
    func pause() { lock.lock(); accepting = false; lock.unlock() }

    deinit {
        if !started { for fd in descriptors where fd >= 0 { close(fd) } }
    }
}
