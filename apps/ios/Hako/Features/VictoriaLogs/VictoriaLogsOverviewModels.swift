import Foundation

enum VLogsOverviewInventory: String, CaseIterable, Identifiable {
    case domains = "域名", services = "服务", streams = "日志流", userAgents = "UA"
    var id: Self { self }
}

struct VLogsOverviewDrill: Identifiable {
    let id = UUID()
    let title: String
    let query: VLogsQuery
}

// The histogram and paged rows share one successful query and absolute window.
// A fresh identity also distinguishes repeated searches in a fixed window.
struct VLogsSearchSnapshot: Hashable, Sendable {
    let id = UUID()
    let query: VLogsQuery
    let window: VLogsWindow
    let supportsTimeline: Bool
    init(query: VLogsQuery, window: VLogsWindow, rows: [[String: String]]) {
        self.query = query; self.window = window
        supportsTimeline = !query.usesLogsQL || rows.allSatisfy { VLogsFormat.date($0["_time"] ?? "") != nil }
    }
    func narrowing(to selected: VLogsWindow) -> VLogsQuery? {
        let clipped = VLogsWindow(start: max(window.start, selected.start), end: min(window.end, selected.end))
        guard clipped.start < clipped.end else { return nil }
        var next = query
        next.fixedWindow = clipped
        return next
    }
}

enum VLogsTimelineGrouping: String, CaseIterable, Identifiable, Sendable {
    case none = "不分组", source = "按来源", status = "按状态"
    var id: Self { self }
    func series(source: String, status: String) -> String {
        switch self {
        case .none: return "全部日志"
        case .source: return source.isEmpty ? "未标注来源" : source
        case .status:
            if status == "101" { return "101 升级" }
            guard let code = Int(status), (100..<600).contains(code) else { return "其他" }
            if code == VLogsStatusCode.clientClosedRequest { return "499 客户端断开" }
            return "\(code / 100)xx"
        }
    }
}

extension VLogsRange {
    var timelineSteps: [Int] {
        switch self {
        case .fiveMinutes: [5, 10, 30, 60]
        case .quarterHour: [15, 30, 60, 300]
        case .hour: [60, 300, 900]
        case .day: [1800, 3600, 7200]
        case .threeDays: [7200, 10800, 21600]
        case .week: [14400, 21600, 43200]
        }
    }
    var timelineDefaultStep: Int { self == .day ? 3600 : timelineSteps[0] }
    static func stepTitle(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) 秒" : seconds < 3600 ? "\(seconds / 60) 分钟" : "\(seconds / 3600) 小时"
    }
}

enum VLogsAggregate {
    static func count(_ value: String?) throws -> Int64 {
        guard let value, let count = Int64(value), count >= 0 else { throw VLogsFailure(message: "日志统计数量格式错误。") }
        return count
    }
    static func sum(_ values: [Int64]) throws -> Int64 {
        try values.reduce(0) { sum, value in
            let (next, overflow) = sum.addingReportingOverflow(value)
            guard !overflow else { throw VLogsFailure(message: "日志统计数量超出可显示范围。") }
            return next
        }
    }
}

struct VLogsOverviewMetrics: Equatable, Sendable {
    let total: Int64
    let streams: Int64
    let previousTotal: Int64
    let window: VLogsWindow
    var rate: Double { Double(total) / window.end.timeIntervalSince(window.start) }
    var change: Double? { previousTotal > 0 ? (Double(total) - Double(previousTotal)) / Double(previousTotal) : nil }
    init(current: [[String: String]], previous: [[String: String]], window: VLogsWindow) throws {
        guard current.count == 1, previous.count == 1, window.end > window.start else { throw VLogsFailure(message: "日志统计时间范围或响应格式错误。") }
        total = try VLogsAggregate.count(current[0]["total"])
        streams = try VLogsAggregate.count(current[0]["streams"])
        previousTotal = try VLogsAggregate.count(previous[0]["total"])
        guard streams <= total else { throw VLogsFailure(message: "日志流统计数量无效。") }
        self.window = window
    }
}

struct VLogsStream: Identifiable, Equatable, Sendable {
    let id: String
    let labels: String
    let source: String
    let count: Int64
    var title: String { source.isEmpty ? "日志流 " + String(id.prefix(12)) : source }
    static func decode(_ rows: [[String: String]]) throws -> [Self] {
        try rows.map { row in
            guard let id = row["_stream_id"], !id.isEmpty, let labels = row["_stream"] else { throw VLogsFailure(message: "日志流统计响应格式错误。") }
            return Self(id: id, labels: labels, source: row["server"] ?? "", count: try VLogsAggregate.count(row["hits"]))
        }.sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
    }
}

struct VLogsTimeline: Equatable, Sendable {
    struct Cell: Equatable, Sendable { let start: Date; let source: String; let status: String; let count: Int64 }
    struct Point: Identifiable, Equatable, Sendable {
        let bucket: Int
        let start: Date
        let end: Date
        let series: String
        let count: Int64
        var id: String { "\(bucket):\(series)" }
    }
    struct Bar: Identifiable, Equatable, Sendable {
        let point: Point
        let lower: Int64
        let upper: Int64
        var id: String { point.id }
        var start: Date { point.start.addingTimeInterval(point.end.timeIntervalSince(point.start) * 0.10) }
        var end: Date { point.end.addingTimeInterval(-point.end.timeIntervalSince(point.start) * 0.10) }
    }
    static func bars(_ points: [Point]) throws -> [Bar] {
        var totals: [Int: Int64] = [:]
        return try points.map { point in
            let lower = totals[point.bucket] ?? 0
            let upper = try VLogsAggregate.sum([lower, point.count])
            totals[point.bucket] = upper
            return Bar(point: point, lower: lower, upper: upper)
        }
    }
    let window: VLogsWindow
    let step: Int
    let cells: [Cell]
    var total: Int64 { cells.reduce(0) { $0 + $1.count } }
    init(rows: [[String: String]], window: VLogsWindow, step: Int) throws {
        guard step >= 5, window.end > window.start, window.end.timeIntervalSince(window.start) / Double(step) <= 1000 else { throw VLogsFailure(message: "日志分布粒度无效。") }
        self.window = window; self.step = step
        cells = try rows.map { row in
            guard let time = VLogsFormat.date(row["_time"] ?? ""), time < window.end, time.addingTimeInterval(Double(step)) > window.start,
                  abs(time.timeIntervalSince1970 / Double(step) - (time.timeIntervalSince1970 / Double(step)).rounded()) < 0.001 else { throw VLogsFailure(message: "日志分布时间桶格式错误。") }
            return Cell(start: time, source: row["server"] ?? "", status: row["status"] ?? "", count: try VLogsAggregate.count(row["hits"]))
        }
        _ = try VLogsAggregate.sum(cells.map(\.count))
    }
    func points(grouping: VLogsTimelineGrouping) throws -> [Point] {
        let first = floor(window.start.timeIntervalSince1970 / Double(step)) * Double(step)
        let buckets = Int(ceil((window.end.timeIntervalSince1970 - first) / Double(step)))
        var values: [Int: [String: Int64]] = [:]
        for cell in cells {
            let bucket = Int((cell.start.timeIntervalSince1970 - first) / Double(step))
            let series = grouping.series(source: cell.source, status: cell.status)
            let total = try VLogsAggregate.sum([values[bucket]?[series] ?? 0, cell.count])
            values[bucket, default: [:]][series] = total
        }
        return (0..<buckets).flatMap { index -> [Point] in
            let raw = Date(timeIntervalSince1970: first + Double(index * step))
            let start = max(raw, window.start), end = min(raw.addingTimeInterval(Double(step)), window.end)
            let parts = values[index] ?? ["全部日志": 0]
            return parts.keys.sorted().map { Point(bucket: index, start: start, end: end, series: $0, count: parts[$0]!) }
        }
    }
}
