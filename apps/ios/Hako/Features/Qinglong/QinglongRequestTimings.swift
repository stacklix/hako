import Foundation

// Only allowlisted endpoint categories; never persist IDs, paths or query values.
struct QinglongRequestInterface: Codable, Equatable, Sendable {
    let id: String
    let title: String
    static func classify(_ path: [String], method: String) -> Self {
        if path == ["auth", "token"] { return Self(id: "auth.token", title: "应用鉴权") }
        let verb = ["GET", "POST", "PUT", "DELETE"].contains(method) ? method : "OTHER"
        guard let first = path.first, let resource = QinglongResource(rawValue: first) else {
            return Self(id: verb + ".other", title: verb + " · 其他接口")
        }
        let actions: [String: String] = ["files": "文件列表", "detail": "详情", "save": "保存",
            "run": "运行", "stop": "停止", "enable": "启用", "disable": "禁用", "rename": "重命名",
            "log": "日志", "instances": "执行记录"]
        let action: String
        if path.count == 1 { action = "collection" }
        else if path.count == 2, actions[path[1]] != nil { action = path[1] }
        else if path.count == 3, ["log", "instances"].contains(path[2]) { action = path[2] }
        else { action = "other" }
        let operation = action == "collection" ? ["GET": "列表", "POST": "新增", "PUT": "修改", "DELETE": "删除"][verb] ?? verb
            : actions[action] ?? "其他操作"
        return Self(id: verb + "." + first + "." + action, title: resource.title + " · " + operation)
    }
}

// Contains only fixed interface metadata, transport, timings and numeric status.
// Never retain a URL/stok, request/response body, device identity or credentials.
struct QinglongRequestSample: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let time: Date
    let interface: QinglongRequestInterface
    let route: QinglongRoute
    let milliseconds: Double
    let httpStatus: Int?
    let replyCode: Int?
    let outcome: String
}

struct QinglongRequestSummary: Sendable {
    let count: Int
    let responses: Int
    let average: Double
    let minimum: Double
    let maximum: Double
    let latest: Double
}

struct QinglongRequestGroup: Identifiable, Sendable {
    let interface: QinglongRequestInterface
    let samples: [QinglongRequestSample]
    var id: String { interface.id }
    func summary(for route: QinglongRoute) -> QinglongRequestSummary? {
        let matching = samples.filter { $0.route == route }
        guard let latest = matching.first else { return nil }
        let times = matching.map(\.milliseconds)
        return QinglongRequestSummary(count: times.count, responses: matching.filter { $0.httpStatus != nil }.count,
            average: times.reduce(0, +) / Double(times.count), minimum: times.min()!, maximum: times.max()!, latest: latest.milliseconds)
    }
    static func grouped(_ samples: [QinglongRequestSample]) -> [Self] {
        let valid = samples.filter { $0.milliseconds.isFinite && $0.milliseconds >= 0 }
        return Dictionary(grouping: valid, by: { $0.interface.id }).values.map { values in
            Self(interface: values[0].interface, samples: values.sorted { $0.time > $1.time })
        }.sorted { $0.interface.title.localizedStandardCompare($1.interface.title) == .orderedAscending }
    }
}

final class QinglongRequestTimingStore: @unchecked Sendable {
    static let shared = QinglongRequestTimingStore(fileURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("qinglong-request-timings.json"))
    static let capacity = 1_000
    private let queue = DispatchQueue(label: "me.stackli.hako.qinglong.timings", qos: .utility)
    private let fileURL: URL?
    private var samples: [QinglongRequestSample] = []
    private var saveTicket: UUID?
    init(fileURL: URL?) {
        self.fileURL = fileURL
        queue.async { self.load() }
    }
    func record(_ sample: QinglongRequestSample) {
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
    func snapshot() async -> [QinglongRequestSample] {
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
            samples = Array(try JSONDecoder().decode([QinglongRequestSample].self, from: data)
                .filter { $0.milliseconds.isFinite && $0.milliseconds >= 0 }.suffix(Self.capacity))
        } catch { HakoLog.record(.hako, .warning, "无法读取青龙历史耗时", detail: "本轮请求仍会记录；历史对比缓存可能已损坏。") }
    }
    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(samples).write(to: fileURL, options: .atomic)
        } catch { HakoLog.record(.hako, .warning, "无法保存青龙耗时对比缓存", detail: "当前内存中的记录仍可查看。") }
    }
}
