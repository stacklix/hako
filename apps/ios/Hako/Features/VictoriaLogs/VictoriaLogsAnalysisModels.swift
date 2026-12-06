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

struct VLogsAnalysisQuery: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name = ""
    var logsQL = ""
}

struct VLogsAnalysisRequest: Codable, Equatable, Sendable {
    static let queryLimit = 6
    var logsQL = ""
    var range = VLogsRange.day
    var fixedWindow: VLogsWindow?
    var comparison = VLogsAnalysisComparison.none
    var queryName: String?
    var additionalQueries: [VLogsAnalysisQuery]?
    var queryTime: Bool?
    var usesQueryTime: Bool { queryTime == true }
    var queries: [VLogsAnalysisQuery] {
        ([VLogsAnalysisQuery(id: "primary", name: queryName ?? "", logsQL: logsQL)] + (additionalQueries ?? [])).enumerated().map { index, query in
            var value = query
            value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.name.isEmpty { value.name = "查询 \(index + 1)" }
            return value
        }
    }
    mutating func addQuery(copying id: String) -> String? {
        guard queries.count < Self.queryLimit else { return nil }
        let names = Set(queries.map(\.name))
        var number = queries.count + 1
        while names.contains("查询 \(number)") { number += 1 }
        let value = VLogsAnalysisQuery(name: "查询 \(number)", logsQL: queries.first { $0.id == id }?.logsQL ?? logsQL)
        additionalQueries = (additionalQueries ?? []) + [value]
        return value.id
    }
    mutating func removeQuery(_ id: String) {
        guard queries.count > 1 else { return }
        if id == "primary", let next = additionalQueries?.first {
            queryName = next.name; logsQL = next.logsQL
            additionalQueries?.removeFirst()
        } else { additionalQueries?.removeAll { $0.id == id } }
    }
    func validatedQueries() throws -> [VLogsAnalysisQuery] {
        let values = queries
        guard values.count <= Self.queryLimit else { throw VLogsFailure(message: "最多对比 6 组查询。") }
        guard Set(values.map(\.id)).count == values.count, values.allSatisfy({ !$0.id.isEmpty && $0.name.count <= 100 }), Set(values.map(\.name)).count == values.count else {
            throw VLogsFailure(message: "查询名称不能重复，且须在 100 字以内。")
        }
        return try values.map { query in
            var value = query
            do { value.logsQL = try VLogsQuery(logsQL: query.logsQL).validatedExpression() }
            catch { throw VLogsFailure(message: query.name + "：" + error.localizedDescription) }
            return value
        }
    }
    func expression() throws -> String { try validatedQueries()[0].logsQL }
    func queryWindow(now: Date = .now) throws -> VLogsWindow? {
        if usesQueryTime {
            guard comparison == .none else { throw VLogsFailure(message: "由 QL 指定时间时，请在各组 QL 中编写时间条件，不叠加时段对比。") }
            return nil
        }
        return try window(now: now)
    }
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
    var metrics: [String: String]?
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
    enum Kind: Hashable, Sendable { case time, number, text }
    struct Batch: Sendable {
        let query: VLogsAnalysisQuery
        let current: [[String: String]]
        var previous: [[String: String]] = []
    }
    struct Column: Identifiable, Sendable {
        let name: String
        let kind: Kind
        var id: String { name }
    }
    struct Row: Identifiable, Sendable {
        let id: Int
        let fields: [String: String]
        let previous: Bool
        let queryID: String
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
    let window: VLogsWindow?
    let comparisonWindow: VLogsWindow?
    let rows: [Row]
    let columns: [Column]
    let duration: TimeInterval
    let updated: Date
    let routeTitle: String
    let calendar: Calendar
    let queries: [VLogsAnalysisQuery]
    private let schemas: [String: [Column]]
    private let dates: [String: [Int: Date]]

    init(current: [[String: String]], previous: [[String: String]] = [], request: VLogsAnalysisRequest,
         window: VLogsWindow?, duration: TimeInterval = 0, routeTitle: String = "", calendar: Calendar = .current) throws {
        try self.init(batches: [Batch(query: request.queries[0], current: current, previous: previous)], request: request, window: window, duration: duration, routeTitle: routeTitle, calendar: calendar)
    }
    init(batches: [Batch], request: VLogsAnalysisRequest, window: VLogsWindow?, duration: TimeInterval = 0, routeTitle: String = "", calendar: Calendar = .current) throws {
        guard !batches.isEmpty, batches.count <= VLogsAnalysisRequest.queryLimit, Set(batches.map { $0.query.id }).count == batches.count else { throw VLogsFailure(message: "查询组无效。") }
        guard batches.allSatisfy({ $0.current.count <= Self.rowLimit && $0.previous.count <= Self.rowLimit }) else {
            throw VLogsFailure(message: "单个时段的查询结果超过 5000 行，请缩小范围或在 LogsQL 中聚合后重试。未展示截断结果。")
        }
        guard batches.reduce(0, { $0 + $1.current.count + $1.previous.count }) <= 10_000 else { throw VLogsFailure(message: "全部查询结果合计超过 10000 行，请在 QL 中聚合或缩小范围。") }
        self.request = request; self.window = window; self.duration = duration; self.routeTitle = routeTitle
        self.calendar = calendar; updated = .now
        if let window { comparisonWindow = try request.comparison.window(for: window, calendar: calendar) }
        else {
            guard request.comparison == .none else { throw VLogsFailure(message: "时段对比需要页面时间范围。") }
            comparisonWindow = nil
        }
        guard comparisonWindow != nil || batches.allSatisfy({ $0.previous.isEmpty }) else { throw VLogsFailure(message: "未开启时段对比。") }
        queries = batches.map(\.query)
        var collected: [Row] = []
        for batch in batches {
            for fields in batch.current { collected.append(Row(id: collected.count, fields: fields, previous: false, queryID: batch.query.id)) }
            for fields in batch.previous { collected.append(Row(id: collected.count, fields: fields, previous: true, queryID: batch.query.id)) }
        }
        rows = collected
        let schema = try Self.schema(rows)
        columns = schema.columns; dates = schema.dates
        schemas = try Dictionary(uniqueKeysWithValues: queries.map { query in (query.id, try Self.schema(collected.filter { $0.queryID == query.id }).columns) })
    }
    private static func schema(_ dataRows: [Row]) throws -> (columns: [Column], dates: [String: [Int: Date]]) {
        let names = Set(dataRows.flatMap { $0.fields.keys }).sorted()
        guard names.count <= 200 else { throw VLogsFailure(message: "查询结果超过 200 个字段，请使用 fields 或 stats 选择需要的字段。") }
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let seconds = ISO8601DateFormatter()
        var parsedDates: [String: [Int: Date]] = [:]
        let columns = names.map { name in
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
        return (columns, parsedDates)
    }
    var numericFields: [String] { columns.filter { $0.kind == .number }.map(\.name) }
    func numericFields(queryID: String) -> [String] { (schemas[queryID] ?? []).filter { $0.kind == .number }.map(\.name) }
    var commonColumns: [Column] {
        let populated = queries.filter { !(schemas[$0.id] ?? []).isEmpty }
        return columns.filter { column in populated.allSatisfy { query in schemas[query.id]?.contains { $0.name == column.name && $0.kind == column.kind } == true } }
    }
    func metric(queryID: String, presentation: VLogsAnalysisPresentation) -> String? {
        if let field = presentation.metrics?[queryID] { return field }
        if queries.count == 1 { return presentation.y }
        let fields = numericFields(queryID: queryID)
        if let y = presentation.y, fields.contains(y) { return y }
        return fields.first { $0.hasPrefix("count(") || $0.hasPrefix("sum(") } ?? fields.first
    }
    func valueAxisTitle(_ presentation: VLogsAnalysisPresentation) -> String {
        let names = Set(queries.compactMap { metric(queryID: $0.id, presentation: presentation) })
        return names.count == 1 ? names.first! : "数值"
    }
    func queryLabel(_ id: String) -> String { queries.first { $0.id == id }?.name ?? "查询" }
    func inferredPresentation(preserving previous: VLogsAnalysisPresentation? = nil) -> VLogsAnalysisPresentation {
        var value = previous ?? VLogsAnalysisPresentation()
        let names = Set(commonColumns.map(\.name))
        let primaryFields = queries.first(where: { !numericFields(queryID: $0.id).isEmpty }).map { numericFields(queryID: $0.id) } ?? numericFields
        if let metrics = value.metrics { value.metrics = metrics.filter { numericFields(queryID: $0.key).contains($0.value) } }
        if let y = value.y, primaryFields.contains(y), value.x == nil || names.contains(value.x!) {
            value.groups = value.groups.filter { names.contains($0) && $0 != value.x && $0 != value.y }
            return value
        }
        value.y = primaryFields.first { $0.hasPrefix("count(") || $0.hasPrefix("sum(") } ?? primaryFields.first
        value.x = commonColumns.first { $0.kind == .time && $0.name == "_time" }?.name
            ?? commonColumns.first { $0.kind == .time }?.name
            ?? commonColumns.first { $0.kind == .text }?.name
            ?? commonColumns.first { $0.name != value.y }?.name
        value.groups = commonColumns.filter { $0.kind == .text && $0.name != value.x && $0.name != value.y }.map(\.name)
        value.chart = value.y == nil ? .table : columns.first(where: { $0.name == value.x })?.kind == .time ? .line : .bar
        return value
    }
    func aligned(_ date: Date, previous: Bool) throws -> Date {
        guard previous, let comparisonWindow, let window else { return date }
        if request.comparison == .previousDay {
            guard let result = calendar.date(byAdding: .day, value: 1, to: date) else { throw VLogsFailure(message: "无法对齐前一天的时间。") }
            return result
        }
        return date.addingTimeInterval(window.start.timeIntervalSince(comparisonWindow.start))
    }
    func points(_ presentation: VLogsAnalysisPresentation) throws -> [Point] {
        if presentation.x == nil, queries.count > 1, columns.contains(where: { $0.kind == .time || $0.kind == .text }) {
            throw VLogsFailure(message: "各组查询必须返回同名且类型相同的横轴字段；请在 QL 中统一字段或重新配置。")
        }
        if let x = presentation.x, !commonColumns.contains(where: { $0.name == x }) { throw VLogsFailure(message: "各组查询必须返回同名且类型相同的横轴字段；请在 QL 中统一字段或重新配置。") }
        var metrics: [String: String] = [:]
        for query in queries where rows.contains(where: { $0.queryID == query.id }) {
            guard let y = metric(queryID: query.id, presentation: presentation), numericFields(queryID: query.id).contains(y) else { throw VLogsFailure(message: query.name + " 没有可绘制的数值字段，请配置或查看表格。") }
            metrics[query.id] = y
        }
        guard !metrics.isEmpty else { throw VLogsFailure(message: "结果中没有可绘制的数值字段。") }
        guard presentation.groups.allSatisfy({ field in columns.contains { $0.name == field } && !metrics.values.contains(field) && field != presentation.x }) else {
            throw VLogsFailure(message: "分组字段不在本次结果中，或与横轴、数值字段重复。")
        }
        let x = presentation.x, kind = columns.first { $0.name == x }?.kind
        var positions = Set<Position>()
        var result: [Point] = []
        for row in rows {
            guard let y = metrics[row.queryID], let raw = row.fields[y], let number = Double(raw), number.isFinite else { continue }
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
            let identity = (queries.count > 1 ? [row.queryID] : []) + [period] + groupValues
            let series = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
            let groupLabel = zip(presentation.groups, groupValues).map { field, value in
                let label = value.isEmpty ? "（空）" : value
                return presentation.groups.count == 1 ? label : field + "=" + label
            }.joined(separator: " · ")
            let label = [queries.count > 1 ? queryLabel(row.queryID) : "", period, groupLabel].filter { !$0.isEmpty }.joined(separator: " · ")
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
