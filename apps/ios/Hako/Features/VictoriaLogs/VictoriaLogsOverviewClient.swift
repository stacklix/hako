import Foundation

struct VLogsSearchResult: Sendable {
    let snapshot: VLogsSearchSnapshot
    let rows: [[String: String]]
    let timeline: VLogsTimeline?
    let timelineError: String?
}

extension VLogsOperation {
    func search(query: VLogsQuery, window: VLogsWindow, limit: Int, step: Int) async throws -> VLogsSearchResult {
        let expression = try query.validatedExpression()
        let values = try await rows(query: expression, window: window, limit: limit)
        let snapshot = VLogsSearchSnapshot(query: query, window: window, rows: values)
        guard snapshot.supportsTimeline else { return VLogsSearchResult(snapshot: snapshot, rows: values, timeline: nil, timelineError: nil) }
        do {
            let distribution = try await timeline(query: expression, window: window, step: step)
            try Task.checkCancellation()
            return VLogsSearchResult(snapshot: snapshot, rows: values, timeline: distribution, timelineError: nil)
        } catch {
            if HTTPTransport.isTaskCancellation(error) { throw CancellationError() }
            return VLogsSearchResult(snapshot: snapshot, rows: values, timeline: nil, timelineError: error.localizedDescription)
        }
    }
    func overviewMetrics(query: String, window: VLogsWindow) async throws -> VLogsOverviewMetrics {
        async let current = rows(query: query + " | stats count() as total, count_uniq(_stream_id) as streams", window: window, limit: 1)
        async let previous = rows(query: query + " | stats count() as total", window: window.previous, limit: 1)
        return try await VLogsOverviewMetrics(current: current, previous: previous, window: window)
    }
    func timeline(query: String, window: VLogsWindow, step: Int) async throws -> VLogsTimeline {
        guard step >= 5, window.end.timeIntervalSince(window.start) / Double(step) <= 1000 else { throw VLogsFailure(message: "日志分布粒度无效。") }
        let rows = try await aggregateRows(query: query + "\n| stats by (_time:\(step)s, server, status) count() as hits", window: window)
        return try VLogsTimeline(rows: rows, window: window, step: step)
    }
    func overviewFields(query: String, window: VLogsWindow) async throws -> [VLogsFacet] {
        let rows = try await aggregateRows(query: query + " | field_names", window: window)
        return try rows.map { row in
            guard let name = row["name"], !name.isEmpty else { throw VLogsFailure(message: "字段列表响应格式错误。") }
            return VLogsFacet(value: name, count: try VLogsAggregate.count(row["hits"]))
        }.sorted { $0.value < $1.value }
    }
    func overviewStreams(query: String, window: VLogsWindow) async throws -> [VLogsStream] {
        try await VLogsStream.decode(aggregateRows(query: query + " | stats by (_stream_id, _stream) count() as hits", window: window))
    }
    func overviewValues(field: String, query: String, window: VLogsWindow) async throws -> [VLogsFacet] {
        guard !field.isEmpty else { throw VLogsFailure(message: "字段名称不能为空。") }
        let rows = try await aggregateRows(query: query + " | stats by (" + VLogsQuery.quote(field) + ") count() as hits", window: window)
        return try rows.map { VLogsFacet(value: $0[field] ?? "", count: try VLogsAggregate.count($0["hits"])) }
            .sorted { $0.count == $1.count ? $0.value < $1.value : $0.count > $1.count }
    }
    @concurrent func overviewUserAgents(query: String, window: VLogsWindow) async throws -> VLogsUserAgentInventory {
        try await VLogsUserAgentInventory(agents: overviewValues(field: "user_agent", query: query, window: window))
    }
    private func aggregateRows(query: String, window: VLogsWindow) async throws -> [[String: String]] {
        let rows = try await rows(query: query, window: window, limit: 10_001)
        guard rows.count < 10_001 else { throw VLogsFailure(message: "统计分组超过 10000 项，请缩小时间范围或来源后重试。") }
        return rows
    }
}
