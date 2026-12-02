import Foundation
import NetworkExtension
import Darwin
import HakoProxyCore

// A bounded datagram socket pair adapts Apple's public packetFlow API to hev's
// Darwin tunnel framing. No utun descriptor discovery or private KVC is used.
final class ProxyPacketBridge {
    private let flow: NEPacketTunnelFlow
    private let configuration: Data
    private let callbackQueue: DispatchQueue
    private let io = DispatchQueue(label: "me.stackli.hako.proxy.packets")
    private let lock = NSLock()
    private var counts = ProxyByteCount()
    private var accepting = true
    private var exited = false
    private var stopping = false
    private var ready = false
    private var reader: DispatchSourceRead?
    private var stopTimer: DispatchSourceTimer?
    private var stopReply: (() -> Void)?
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
        failure = onFailure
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
                self.exited = true
                self.lock.lock(); self.accepting = false; self.lock.unlock()
                self.reader?.cancel(); self.reader = nil
                self.stopTimer?.cancel(); self.stopTimer = nil
                if self.stopping { let reply = self.stopReply; self.stopReply = nil; reply?() }
                else {
                    let error = ProxyFailure("SOCKS5 转发内核已停止（\(code)）。")
                    if self.ready { self.failure?(error) } else { completion(error) }
                }
            }
        }
        callbackQueue.asyncAfter(deadline: .now() + 0.15) {
            guard !self.exited, !self.stopping else { return }
            self.ready = true; completion(nil)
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
    func stop(completion: @escaping () -> Void) {
        guard !stopping else { return }
        lock.lock(); stopping = true; accepting = false; lock.unlock()
        if exited { completion(); return }
        stopReply = completion
        // Quit may race initialisation; repeat until the worker really exits.
        // A successor is never started while hev's process-global state is live.
        let timer = DispatchSource.makeTimerSource(queue: callbackQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { hako_proxy_core_stop() }
        stopTimer = timer; timer.resume()
    }
    func pause() { lock.lock(); accepting = false; lock.unlock() }
}
