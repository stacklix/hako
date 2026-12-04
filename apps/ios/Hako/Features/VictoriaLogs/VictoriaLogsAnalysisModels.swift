import Foundation

enum VLogsAnalysisComparison: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, previousDay, previousPeriod
    var id: Self { self }
    var title: String { switch self { case .none: "不对比"; case .previousDay: "前一天"; case .previousPeriod: "前一周期" } }
    func window(for current: VLogsWindow, calendar: Calendar = .current) throws -> VLogsWindow? {
        switch self {
        case .none: return nil
        case .previousPeriod: return current.previous
        case .previousDay:
            guard let start = calendar.date(byAdding: .day, value: -1, to: current.start),
                  let end = calendar.date(byAdding: .day, value: -1, to: current.end), start < end else {
                throw VLogsFailure(message: "无法计算前一天的时间窗口。")
            }
            return VLogsWindow(start: start, end: end)
        }
    }
}

struct VLogsAnalysisRequest: Codable, Equatable, Sendable {
    var logsQL = ""
    var range = VLogsRange.day
    var fixedWindow: VLogsWindow?
    var comparison = VLogsAnalysisComparison.none
    func expression() throws -> String { try VLogsQuery(logsQL: logsQL).validatedExpression() }
    func window(now: Date = .now) throws -> VLogsWindow {
        let result = fixedWindow ?? VLogsWindow(range: range, now: now)
        guard result.start < result.end, result.start.timeIntervalSince1970.isFinite, result.end.timeIntervalSince1970.isFinite else {
            throw VLogsFailure(message: "开始时间必须早于结束时间。")
        }
        return result
    }
}

enum VLogsAnalysisChart: String, Codable, CaseIterable, Identifiable, Sendable {
    case line = "折线", bar = "柱状", pie = "环形", table = "表格"
    var id: Self { self }
}

enum VLogsAnalysisUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case number = "数值", bytes = "字节", milliseconds = "毫秒", seconds = "秒", percent = "百分比"
    var id: Self { self }
    func format(_ value: Double) -> String {
        switch self {
        case .bytes:
            let units = ["B", "KiB", "MiB", "GiB", "TiB"]
            var scaled = value, index = 0
            while abs(scaled) >= 1024 && index < units.count - 1 { scaled /= 1024; index += 1 }
            return scaled.formatted(.number.precision(.fractionLength(0...2))) + " " + units[index]
        case .number: return value.formatted(.number.precision(.fractionLength(0...3)))
        case .milliseconds: return value.formatted(.number.precision(.fractionLength(0...2))) + " ms"
        case .seconds: return value.formatted(.number.precision(.fractionLength(0...3))) + " s"
        case .percent: return value.formatted(.number.precision(.fractionLength(0...2))) + "%"
        }
    }
}

enum VLogsAnalysisReduction: String, Codable, CaseIterable, Identifiable, Sendable {
    case sum = "求和", average = "平均值", minimum = "最小值", maximum = "最大值"
    var id: Self { self }
    func reduce(_ values: [Double]) throws -> Double {
        let value: Double
        switch self {
        case .sum: value = values.reduce(0, +)
        case .average: value = values.enumerated().reduce(0) { $0 + ($1.element - $0) / Double($1.offset + 1) }
        case .minimum: value = values.min() ?? 0
        case .maximum: value = values.max() ?? 0
        }
        guard value.isFinite else { throw VLogsFailure(message: "汇总数值超出可显示范围，请在 LogsQL 中缩小或调整聚合。") }
        return value
    }
}

struct VLogsAnalysisPresentation: Codable, Hashable, Sendable {
    var title = ""
    var chart = VLogsAnalysisChart.table
    var x: String?
    var y: String?
    var groups: [String] = []
    var unit = VLogsAnalysisUnit.number
    var reduction = VLogsAnalysisReduction.sum
    var displayTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "查询结果" : title }
}

struct VLogsAnalysisFavorite: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name: String
    var request: VLogsAnalysisRequest
    var presentation: VLogsAnalysisPresentation
}

struct VLogsAnalysisResult: Sendable {
    static let rowLimit = 5_000
    enum Kind: Sendable { case time, number, text }
    struct Column: Identifiable, Sendable {
        let name: String
        let kind: Kind
        var id: String { name }
    }
    struct Row: Identifiable, Sendable {
        let id: Int
        let fields: [String: String]
        let previous: Bool
    }
    enum Axis: Hashable, Comparable, Sendable {
        case time(Date), number(Double), category(String)
        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.time(a), .time(b)): a < b
            case let (.number(a), .number(b)): a < b
            case let (.category(a), .category(b)): a.localizedStandardCompare(b) == .orderedAscending
            default: false
            }
        }
    }
    struct Point: Identifiable, Sendable {
        let id: Int
        let axis: Axis
        let originalTime: Date?
        let value: Double
        let series: String
        let seriesLabel: String
        let category: String
        let previous: Bool
    }
    struct Segment: Identifiable, Sendable {
        let id: String
        let label: String
        let value: Double
    }
    private struct Position: Hashable { let axis: Axis; let series: String }
    let id = UUID()
    let request: VLogsAnalysisRequest
    let window: VLogsWindow
    let comparisonWindow: VLogsWindow?
    let rows: [Row]
    let columns: [Column]
    let duration: TimeInterval
    let updated: Date
    let routeTitle: String
    let calendar: Calendar
    private let dates: [String: [Int: Date]]

    init(current: [[String: String]], previous: [[String: String]] = [], request: VLogsAnalysisRequest,
         window: VLogsWindow, duration: TimeInterval = 0, routeTitle: String = "", calendar: Calendar = .current) throws {
        guard current.count <= Self.rowLimit, previous.count <= Self.rowLimit else {
            throw VLogsFailure(message: "单个时段的查询结果超过 5000 行，请缩小范围或在 LogsQL 中聚合后重试。未展示截断结果。")
        }
        self.request = request; self.window = window; self.duration = duration; self.routeTitle = routeTitle
        self.calendar = calendar; updated = .now
        comparisonWindow = try request.comparison.window(for: window, calendar: calendar)
        guard comparisonWindow != nil || previous.isEmpty else { throw VLogsFailure(message: "未开启时段对比。") }
        rows = current.enumerated().map { Row(id: $0.offset, fields: $0.element, previous: false) }
            + previous.enumerated().map { Row(id: current.count + $0.offset, fields: $0.element, previous: true) }
        let dataRows = rows
        let names = Set(dataRows.flatMap { $0.fields.keys }).sorted()
        guard names.count <= 200 else { throw VLogsFailure(message: "查询结果超过 200 个字段，请使用 fields 或 stats 选择需要的字段。") }
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let seconds = ISO8601DateFormatter()
        var parsedDates: [String: [Int: Date]] = [:]
        columns = names.map { name in
            let values = dataRows.compactMap { row -> (Int, String)? in
                guard let value = row.fields[name], !value.isEmpty else { return nil }
                return (row.id, value)
            }
            if !values.isEmpty && values.allSatisfy({ Double($0.1)?.isFinite == true }) { return Column(name: name, kind: .number) }
            if !values.isEmpty && values.first!.1.contains("T") {
                let found = values.compactMap { id, value -> (Int, Date)? in
                    (fractional.date(from: value) ?? seconds.date(from: value)).map { (id, $0) }
                }
                if found.count == values.count { parsedDates[name] = Dictionary(uniqueKeysWithValues: found); return Column(name: name, kind: .time) }
            }
            return Column(name: name, kind: .text)
        }
        dates = parsedDates
    }
    var numericFields: [String] { columns.filter { $0.kind == .number }.map(\.name) }
    func inferredPresentation(preserving previous: VLogsAnalysisPresentation? = nil) -> VLogsAnalysisPresentation {
        var value = previous ?? VLogsAnalysisPresentation()
        let names = Set(columns.map(\.name))
        if let y = value.y, numericFields.contains(y), value.x == nil || names.contains(value.x!) {
            value.groups = value.groups.filter { names.contains($0) && $0 != value.x && $0 != value.y }
            return value
        }
        value.y = numericFields.first { $0.hasPrefix("count(") || $0.hasPrefix("sum(") } ?? numericFields.first
        value.x = columns.first { $0.kind == .time && $0.name == "_time" }?.name
            ?? columns.first { $0.kind == .time }?.name
            ?? columns.first { $0.kind == .text }?.name
            ?? columns.first { $0.name != value.y }?.name
        value.groups = columns.filter { $0.kind == .text && $0.name != value.x && $0.name != value.y }.map(\.name)
        value.chart = value.y == nil ? .table : columns.first(where: { $0.name == value.x })?.kind == .time ? .line : .bar
        return value
    }
    func aligned(_ date: Date, previous: Bool) throws -> Date {
        guard previous, let comparisonWindow else { return date }
        if request.comparison == .previousDay {
            guard let result = calendar.date(byAdding: .day, value: 1, to: date) else { throw VLogsFailure(message: "无法对齐前一天的时间。") }
            return result
        }
        return date.addingTimeInterval(window.start.timeIntervalSince(comparisonWindow.start))
    }
    func points(_ presentation: VLogsAnalysisPresentation) throws -> [Point] {
        guard let y = presentation.y, numericFields.contains(y) else { throw VLogsFailure(message: "结果中没有可绘制的数值字段，请选择数值字段或查看表格。") }
        if let x = presentation.x, !columns.contains(where: { $0.name == x }) { throw VLogsFailure(message: "横轴字段不在本次查询结果中，请重新配置。") }
        guard presentation.groups.allSatisfy({ field in columns.contains { $0.name == field } && field != y && field != presentation.x }) else {
            throw VLogsFailure(message: "分组字段不在本次结果中，或与横轴、数值字段重复。")
        }
        let x = presentation.x, kind = columns.first { $0.name == x }?.kind
        var positions = Set<Position>()
        var result: [Point] = []
        for row in rows {
            guard let raw = row.fields[y], let number = Double(raw), number.isFinite else { continue }
            let axis: Axis, original: Date?
            switch kind {
            case .time:
                guard let date = x.flatMap({ dates[$0]?[row.id] }) else { continue }
                original = date; axis = .time(try aligned(date, previous: row.previous))
            case .number:
                guard let number = x.flatMap({ row.fields[$0] }).flatMap(Double.init), number.isFinite else { continue }
                original = nil; axis = .number(number)
            default:
                original = nil; axis = .category(x.map { row.fields[$0].flatMap { $0.isEmpty ? nil : $0 } ?? "（空）" } ?? "全部")
            }
            let groupValues = presentation.groups.map { row.fields[$0] ?? "" }
            let period = comparisonWindow == nil ? "" : row.previous ? request.comparison.title : "当前时段"
            let identity = [period] + groupValues
            let series = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
            let groupLabel = zip(presentation.groups, groupValues).map { field, value in
                let label = value.isEmpty ? "（空）" : value
                return presentation.groups.count == 1 ? label : field + "=" + label
            }.joined(separator: " · ")
            let label = [period, groupLabel].filter { !$0.isEmpty }.joined(separator: " · ")
            // Never silently sum duplicate rows: the metric may be an average or quantile.
            guard positions.insert(Position(axis: axis, series: series)).inserted else {
                throw VLogsFailure(message: "同一横轴和系列包含多行，请增加分组字段或在 LogsQL 中完成聚合。原始结果可在表格查看。")
            }
            let category = x.map { row.fields[$0] ?? "（空）" } ?? "全部"
            result.append(Point(id: row.id, axis: axis, originalTime: original, value: number, series: series,
                                seriesLabel: label.isEmpty ? "全部" : label, category: category, previous: row.previous))
        }
        guard Set(result.map(\.series)).count <= 50 else { throw VLogsFailure(message: "图表超过 50 个系列，请减少分组或在 LogsQL 中筛选；完整结果可在表格查看。") }
        return result.sorted { $0.axis == $1.axis ? $0.series < $1.series : $0.axis < $1.axis }
    }
    func segments(_ points: [Point], presentation: VLogsAnalysisPresentation) throws -> [Segment] {
        guard points.allSatisfy({ $0.value >= 0 }) else { throw VLogsFailure(message: "环形图不支持负数，请选择折线、柱状或表格。") }
        let groupBySeries = !presentation.groups.isEmpty || points.contains { if case .time = $0.axis { true } else { false } }
        let groups = Dictionary(grouping: points) { groupBySeries ? $0.series : $0.series + "\u{0}" + $0.category }
        guard groups.count <= 50 else { throw VLogsFailure(message: "环形图超过 50 个分类，请在 LogsQL 中聚合或筛选。") }
        let result = try groups.keys.sorted().compactMap { key -> Segment? in
            let rows = groups[key]!, first = rows[0]
            let value = try presentation.reduction.reduce(rows.map(\.value))
            guard value > 0 else { return nil }
            let label = groupBySeries ? first.seriesLabel : (first.seriesLabel == "全部" ? first.category : first.seriesLabel + " · " + first.category)
            return Segment(id: key, label: label, value: value)
        }
        guard result.reduce(0, { $0 + $1.value }).isFinite else { throw VLogsFailure(message: "环形图总量超出可显示范围。") }
        return result
    }
}
