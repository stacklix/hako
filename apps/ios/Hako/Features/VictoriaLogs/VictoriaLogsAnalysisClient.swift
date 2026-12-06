import Foundation

extension VLogsOperation {
    func analysis(_ draft: VLogsAnalysisRequest, now: Date = .now, calendar: Calendar = .current) async throws -> VLogsAnalysisResult {
        let queries = try draft.validatedQueries(), window = try draft.queryWindow(now: now)
        let previousWindow = try window.flatMap { try draft.comparison.window(for: $0, calendar: calendar) }
        let started = Date.now
        let batches = try await withThrowingTaskGroup(of: (Int, VLogsAnalysisResult.Batch).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask {
                    do {
                        async let current = analysisRows(query: query.logsQL, window: window)
                        async let previous = analysisPreviousRows(query: query.logsQL, window: previousWindow)
                        let (a, b) = try await (current, previous)
                        return (index, VLogsAnalysisResult.Batch(query: query, current: a, previous: b))
                    } catch {
                        if HTTPTransport.isTaskCancellation(error) { throw CancellationError() }
                        throw VLogsFailure(message: query.name + "：" + error.localizedDescription)
                    }
                }
            }
            var result: [(Int, VLogsAnalysisResult.Batch)] = [], count = 0
            for try await value in group {
                count += value.1.current.count + value.1.previous.count
                guard count <= 10_000 else { group.cancelAll(); throw VLogsFailure(message: "全部查询结果合计超过 10000 行，请在 QL 中聚合或缩小范围。") }
                result.append(value)
            }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        return try VLogsAnalysisResult(batches: batches, request: draft, window: window,
                                       duration: Date.now.timeIntervalSince(started), routeTitle: routeTitle, calendar: calendar)
    }
    private func analysisPreviousRows(query: String, window: VLogsWindow?) async throws -> [[String: String]] {
        guard let window else { return [] }
        return try await analysisRows(query: query, window: window)
    }
    private func analysisRows(query: String, window: VLogsWindow?) async throws -> [[String: String]] {
        let result = try await rows(query: query, window: window, limit: VLogsAnalysisResult.rowLimit + 1)
        guard result.count <= VLogsAnalysisResult.rowLimit else {
            throw VLogsFailure(message: "单个时段的查询结果超过 5000 行，请缩小范围或在 LogsQL 中聚合后重试。未展示截断结果。")
        }
        return result
    }
}
