import Foundation

struct ServiceBuildSnapshot: Decodable, Sendable {
    struct HostUsage: Decodable, Sendable {
        let cpuPercent: Double
        let memoryPercent: Double

        var description: String? {
            guard (0...100).contains(cpuPercent), (0...100).contains(memoryPercent) else { return nil }
            let cpu = (cpuPercent / 100).formatted(.percent.precision(.fractionLength(1)))
            let memory = (memoryPercent / 100).formatted(.percent.precision(.fractionLength(1)))
            return "CPU \(cpu) · 内存 \(memory)"
        }
    }

    let appId: String
    let bundleId: String
    let stale: Bool?
    let updatedAt: Date
    let active: [ServiceBuildTask]
    let history: [ServiceBuildTask]
    let hostUsage: HostUsage?

    var isStale: Bool { stale == true || Date.now.timeIntervalSince(updatedAt) > 90 }
    var shouldPoll: Bool { active.contains { ($0.state == "queued" || $0.state == "running") && (!isStale || $0.isPendingSubmission) } }
    var lastCompletedAt: Date? { history.filter { $0.state == "succeeded" }.compactMap(\.finishedAt).max() }
}

struct ServiceBuildTask: Decodable, Identifiable, Sendable {
    enum Phase: String, Decodable, CaseIterable, Identifiable, Sendable {
        case prepare, preflight, build, sign, package, install, launch, publish

        var id: Self { self }
        var title: String {
            switch self {
            case .prepare: "准备"
            case .preflight: "预检"
            case .build: "编译"
            case .sign: "签名"
            case .package: "打包"
            case .install: "安装"
            case .launch: "启动"
            case .publish: "发布"
            }
        }
    }

    let id: String
    let target: String
    let project: String?
    let createdAt: Date
    let finishedAt: Date?
    let build: String?
    let summary: String?
    let state: String
    let currentStage: String?
    let failedStage: String?
    let replacedBy: String?
    let cancellationRequested: Bool?
    let elapsedSeconds: Double?
    let stageDurations: [String: Double]?
    let stages: [String: String]
    let submissionId: String?
    let statusDetail: String?

    var isPendingSubmission: Bool { submissionId.flatMap(UUID.init(uuidString:))?.uuidString.replacingOccurrences(of: "-", with: "").lowercased() == id }
    func representsSameBuild(as other: Self) -> Bool {
        id == other.id || (submissionId != nil && submissionId == other.submissionId)
    }

    var title: String { build.map { "\(target) \($0)" } ?? "\(target) · \(id.prefix(8))" }
    var submitted: String { createdAt.formatted(date: .abbreviated, time: .shortened) }

    var statusText: String {
        if state == "running", cancellationRequested == true { return "取消中" }
        switch state {
        case "queued": return isPendingSubmission ? "已受理" : "排队中"
        case "running": return currentStage.map { phaseTitle($0) + "中" } ?? "运行中"
        case "succeeded": return "已完成"
        case "failed": return "失败"
        case "stalled": return "已停滞"
        case "cancelled": return replacedBy == nil ? "已取消" : "已被替换"
        case "interrupted": return "已中断"
        default: return "状态未知"
        }
    }

    func phaseTitle(_ value: String) -> String { Phase(rawValue: value)?.title ?? value }
    var orderedPhases: [String] {
        Phase.allCases.map(\.rawValue).filter { stages[$0] != nil }
            + stages.keys.filter { Phase(rawValue: $0) == nil }.sorted()
    }

    func stageDetail(_ phase: String) -> String {
        let label = switch stages[phase] {
        case "running": state == "stalled" ? "已停滞" : "运行中"
        case "succeeded": phase == "publish" ? "已发布" : "已完成"
        case "failed": "失败"
        case "cancelled": "已取消"
        case "skipped": "未执行"
        default: "等待"
        }
        guard let duration = buildDuration(stageDurations?[phase]) else { return label }
        return "\(label) · \(duration)"
    }
}


func buildDuration(_ elapsedSeconds: Double?) -> String? {
    guard let seconds = elapsedSeconds, seconds >= 0, seconds <= Double(Int32.max) else { return nil }
    if seconds > 0 && seconds < 1 { return "不足 1 秒" }
    return Duration.seconds(seconds.rounded(.down)).formatted(.units(allowed: [.hours, .minutes, .seconds]))
}
