import Foundation

struct RouterRequestInterface: Codable, Equatable, Sendable {
    let id: String
    let title: String
    static let login = Self(id: "login", title: "管理员登录")
    static let snapshot = Self(id: "read.snapshot", title: "设备与绑定状态")
    static let bindingAdd = Self(id: "binding.add", title: "新增 IP/MAC 绑定")
    static let bindingSet = Self(id: "binding.set", title: "修改 IP/MAC 绑定")
    static let bindingDelete = Self(id: "binding.delete", title: "删除 IP/MAC 绑定")
    static let acceleration = Self(id: "read.acceleration", title: "硬件加速状态")
    static let wake = Self(id: "action.wake", title: "网络唤醒")
    static let reboot = Self(id: "action.reboot", title: "重启路由器")
    static func read(_ resource: RouterResource) -> Self {
        Self(id: "read." + resource.rawValue, title: resource.title + " · 读取")
    }
    static func device(_ action: String) -> Self {
        Self(id: "device." + action, title: ["set_name": "设备重命名", "set_block_flag": "设备上网权限", "set_flux_limit": "设备限速"][action] ?? "设备操作")
    }
    static func write(_ change: RouterConfigurationChange) -> Self {
        let verb: String, title: String
        switch change.kind {
        case .set: verb = "set"; title = "设置"
        case .add: verb = "add"; title = "新增"
        case .delete: verb = "delete"; title = "删除"
        }
        return Self(id: verb + "." + change.resource.rawValue, title: change.resource.title + " · " + title)
    }
}

// Contains only fixed interface metadata, transport, timings and numeric status.
// Never retain a URL/stok, request/response body, device identity or credentials.
struct RouterRequestSample: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let time: Date
    let interface: RouterRequestInterface
    let route: RouterRoute
    let milliseconds: Double
    let httpStatus: Int?
    let replyCode: Int?
    let outcome: String
}

struct RouterRequestSummary: Sendable {
    let count: Int
    let responses: Int
    let average: Double
    let minimum: Double
    let maximum: Double
    let latest: Double
}

struct RouterRequestGroup: Identifiable, Sendable {
    let interface: RouterRequestInterface
    let samples: [RouterRequestSample]
    var id: String { interface.id }
    func summary(for route: RouterRoute) -> RouterRequestSummary? {
        let matching = samples.filter { $0.route == route }
        guard let latest = matching.first else { return nil }
        let times = matching.map(\.milliseconds)
        return RouterRequestSummary(count: times.count, responses: matching.filter { $0.httpStatus != nil }.count,
            average: times.reduce(0, +) / Double(times.count), minimum: times.min()!, maximum: times.max()!, latest: latest.milliseconds)
    }
    static func grouped(_ samples: [RouterRequestSample]) -> [Self] {
        let valid = samples.filter { $0.milliseconds.isFinite && $0.milliseconds >= 0 }
        return Dictionary(grouping: valid, by: { $0.interface.id }).values.map { values in
            Self(interface: values[0].interface, samples: values.sorted { $0.time > $1.time })
        }.sorted { $0.interface.title.localizedStandardCompare($1.interface.title) == .orderedAscending }
    }
}

final class RouterRequestTimingStore: @unchecked Sendable {
    static let shared = RouterRequestTimingStore(fileURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("router-request-timings.json"))
    static let capacity = 1_000
    private let queue = DispatchQueue(label: "me.stackli.hako.router.timings", qos: .utility)
    private let fileURL: URL?
    private var samples: [RouterRequestSample] = []
    private var saveTicket: UUID?
    init(fileURL: URL?) {
        self.fileURL = fileURL
        queue.async { self.load() }
    }
    func record(_ sample: RouterRequestSample) {
        guard sample.milliseconds.isFinite, sample.milliseconds >= 0 else { return }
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
    func snapshot() async -> [RouterRequestSample] {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: Array(self.samples.reversed())) } }
    }
    func clear() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.samples.removeAll(); self.saveTicket = nil; self.save()
                continuation.resume()
            }
        }
    }
    private func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= 2 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            samples = Array(try JSONDecoder().decode([RouterRequestSample].self, from: data)
                .filter { $0.milliseconds.isFinite && $0.milliseconds >= 0 }.suffix(Self.capacity))
        } catch { HakoLog.record(.hako, .warning, "无法读取路由器历史耗时", detail: "本轮请求仍会记录；历史对比缓存可能已损坏。") }
    }
    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(samples).write(to: fileURL, options: .atomic)
        } catch { HakoLog.record(.hako, .warning, "无法保存路由器耗时对比缓存", detail: "当前内存中的记录仍可查看。") }
    }
}
