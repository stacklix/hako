import Foundation

// Passive, bounded SOCKS5 framing observation. Bytes are never changed, persisted or
// emitted. Only numeric durations, a random tunnel ID and fixed status text escape.
struct FRPConnectionTimingSample: Codable, Equatable, Sendable {
    let id: UUID
    let time: Date
    let multiplexed: Bool
    let purpose: String
    let localPort: UInt16?
    let waitedForPrewarm: Bool
    let prewarmed: Bool
    let milliseconds: [String: Double]
    let pendingMilliseconds: [String: Double]
    let outcome: String
    var detail: String {
        let labels = [("channel", "visitor 通道准备"), ("stcp", "STCP 握手"),
                      ("method", "SOCKS5 方法选择"), ("auth", "SOCKS5 密码鉴权"),
                      ("poolWait", "等待预建立完成"), ("connect", "SOCKS5 目标 CONNECT"), ("firstByte", "目标数据发出至首字节")]
        return (["隧道：\(id.uuidString)；用途：\(purpose)", "本机客户端端口：\(localPort.map(String.init) ?? "未报告")", "物理通道：\(multiplexed ? "复用已有 TCP/TLS 会话" : "新建 TCP/TLS")"]
            + ["STCP / 远端 SOCKS5 通道：\(prewarmed ? (waitedForPrewarm ? "等待在途预建立完成；等待时间计入请求" : "命中已就绪通道；本次方法/密码为本机校验") : "按需建立")"]
            + labels.map { key, label in
                "\(label)：" + (milliseconds[key].map { String(format: "%.1f ms", $0) } ?? pendingMilliseconds[key].map { String(format: "未完成，已等待 %.1f ms", $0) } ?? "未开始 / 不适用")
            } + ["状态：\(outcome)", "各项为观测到的区间；流水发送时区间可重叠，不能直接相加。CONNECT 包含远端解析和建连；HTTPS 首字节可能是目标 TLS 握手数据。"])
            .joined(separator: "\n")
    }
}

final class FRPConnectionTimings: @unchecked Sendable {
    typealias Observer = @Sendable (FRPConnectionTimingSample) -> Void
    private let lock = NSLock()
    private let clock: @Sendable () -> Double
    private let observer: Observer
    private let id = UUID()
    private let multiplexed: Bool
    private let purpose: String
    private let localPort: UInt16?
    private var starts: [String: Double] = [:]
    private var values: [String: Double] = [:]
    private var client = Data(), server = Data()
    // greeting -> method -> auth request/reply (optional) -> CONNECT request/reply -> data
    private var step = 0
    private var emitted = false
    private var prewarmed = false
    private var waitedForPrewarm = false
    private var outcome = "未完成"
    init(multiplexed: Bool, localPort: UInt16? = nil, purpose: String = "目标连接", clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
         observer: @escaping Observer) {
        self.multiplexed = multiplexed; self.localPort = localPort; self.purpose = purpose; self.clock = clock; self.observer = observer
    }
    func usedPrewarmedTunnel(waited: Bool = false) { lock.withLock { prewarmed = true; waitedForPrewarm = waited; values["channel"] = 0; values["stcp"] = 0 } }
    func begin(_ phase: String) { lock.withLock { starts[phase] = clock() } }
    func end(_ phase: String) { lock.withLock { complete(phase) } }
    private func complete(_ phase: String) {
        if let start = starts.removeValue(forKey: phase) { values[phase] = max(0, clock() - start) * 1000 }
    }
    func observe(_ data: Data, upstream: Bool) {
        let sample: FRPConnectionTimingSample? = lock.withLock {
            guard !emitted, !data.isEmpty, step >= 0 else { return nil }
            if step == 6 {
                if upstream { if starts["firstByte"] == nil { starts["firstByte"] = clock() } }
                else if starts["firstByte"] != nil { complete("firstByte"); return take("已收到目标数据") }
                return nil
            }
            // Largest RFC1929 packet is 513 bytes, largest domain CONNECT is 262.
            // Extra application data is counted, never retained after parsing.
            if upstream { client.append(data.prefix(max(0, 1024 - client.count))) }
            else { server.append(data.prefix(max(0, 1024 - server.count))) }
            parse()
            if step == 6 {
                let hasClientData = !client.isEmpty, hasServerData = !server.isEmpty
                client.removeAll(); server.removeAll()
                if hasClientData { starts["firstByte"] = clock() }
                if hasServerData, starts["firstByte"] != nil { complete("firstByte"); return take("已收到目标数据") }
            }
            return nil
        }
        if let sample { observer(sample) }
    }
    private func reject(_ reason: String) { outcome = reason; step = -1; client.removeAll(); server.removeAll() }
    private func parse() {
        while true {
            switch step {
            case 0:
                guard client.count >= 2 else { return }
                guard client[0] == 5, client[1] > 0 else { reject("非 SOCKS5 握手，保持透明转发"); return }
                let count = 2 + Int(client[1]); guard client.count >= count else { return }
                client = Data(client.dropFirst(count)); starts["method"] = clock(); step = 1
            case 1:
                guard server.count >= 2 else { return }
                let method = server[1]
                guard server[0] == 5, method == 0 || method == 2 else { reject("SOCKS5 方法被拒绝或不支持计时"); return }
                server = Data(server.dropFirst(2)); complete("method"); step = method == 2 ? 2 : 4
            case 2:
                guard client.count >= 2 else { return }
                guard client[0] == 1 else { reject("SOCKS5 鉴权格式异常"); return }
                let offset = 2 + Int(client[1]); guard client.count > offset else { return }
                let count = offset + 1 + Int(client[offset]); guard client.count >= count else { return }
                client = Data(client.dropFirst(count)); starts["auth"] = clock(); step = 3
            case 3:
                guard server.count >= 2 else { return }
                guard server[0] == 1, server[1] == 0 else { reject("SOCKS5 密码鉴权失败"); return }
                server = Data(server.dropFirst(2)); complete("auth"); step = 4
            case 4, 5:
                let upstream = step == 4
                let bytes = upstream ? client : server
                guard bytes.count >= 4 else { return }
                guard bytes[0] == 5, bytes[1] == (upstream ? 1 : 0), bytes[2] == 0 else { reject("SOCKS5 CONNECT 失败或非 TCP 请求"); return }
                let count: Int
                switch bytes[3] {
                case 1: count = 10
                case 4: count = 22
                case 3: guard bytes.count >= 5 else { return }; count = 7 + Int(bytes[4])
                default: reject("SOCKS5 地址格式异常"); return
                }
                guard bytes.count >= count else { return }
                if upstream { client = Data(client.dropFirst(count)); starts["connect"] = clock(); step = 5 }
                else { server = Data(server.dropFirst(count)); complete("connect"); step = 6; outcome = "目标 CONNECT 已完成"; return }
            default: return
            }
        }
    }
    private func take(_ status: String) -> FRPConnectionTimingSample? {
        guard !emitted else { return nil }
        emitted = true; client.removeAll(); server.removeAll()
        return .init(id: id, time: .now, multiplexed: multiplexed, purpose: purpose, localPort: localPort, waitedForPrewarm: waitedForPrewarm, prewarmed: prewarmed, milliseconds: values, pendingMilliseconds: starts.mapValues { max(0, clock() - $0) * 1000 }, outcome: status)
    }
    func finish(failed: Bool, status: String? = nil) {
        let sample = lock.withLock { take(status ?? (failed ? "转发失败 / 取消；\(outcome)" : outcome)) }
        if let sample { observer(sample) }
    }
}

// A separate bounded cache makes connection-level measurements visible without
// relying on the global log search/filter. This does not contain destinations.
final class FRPConnectionTimingStore: @unchecked Sendable {
    static let shared = FRPConnectionTimingStore(fileURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("frp-connection-timings.json"))
    static let capacity = 200
    private let queue = DispatchQueue(label: "me.stackli.hako.frp.timings", qos: .utility)
    private let fileURL: URL?
    private var samples: [FRPConnectionTimingSample] = []
    private var saveTicket: UUID?
    init(fileURL: URL?) {
        self.fileURL = fileURL
        queue.async {
            guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count <= 1024 * 1024,
                  let saved = try? JSONDecoder().decode([FRPConnectionTimingSample].self, from: data) else { return }
            self.samples = Array(saved.suffix(Self.capacity))
        }
    }
    func record(_ sample: FRPConnectionTimingSample) {
        queue.async {
            self.samples.append(sample)
            if self.samples.count > Self.capacity { self.samples.removeFirst(self.samples.count - Self.capacity) }
            guard self.fileURL != nil, self.saveTicket == nil else { return }
            let ticket = UUID(); self.saveTicket = ticket
            self.queue.asyncAfter(deadline: .now() + 0.3) {
                guard self.saveTicket == ticket else { return }
                self.saveTicket = nil; self.save()
            }
        }
    }
    func snapshot() async -> [FRPConnectionTimingSample] {
        await withCheckedContinuation { c in queue.async { c.resume(returning: Array(self.samples.reversed())) } }
    }
    func clear() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { self.samples.removeAll(); self.saveTicket = nil; self.save(); c.resume() }
        }
    }
    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(samples).write(to: fileURL, options: .atomic)
        } catch {} // Diagnostics must not interrupt a request when cache storage fails.
    }
}
