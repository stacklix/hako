import Foundation

extension VLogsOperation {
    func analysis(_ draft: VLogsAnalysisRequest, now: Date = .now, calendar: Calendar = .current) async throws -> VLogsAnalysisResult {
        let query = try draft.expression(), window = try draft.window(now: now)
        let previousWindow = try draft.comparison.window(for: window, calendar: calendar)
        let started = Date.now
        async let current = analysisRows(query: query, window: window)
        async let previous = analysisRows(query: query, window: previousWindow)
        let (a, b) = try await (current, previous)
        try Task.checkCancellation()
        return try VLogsAnalysisResult(current: a, previous: b, request: draft, window: window,
                                       duration: Date.now.timeIntervalSince(started), routeTitle: routeTitle, calendar: calendar)
    }
    private func analysisRows(query: String, window: VLogsWindow?) async throws -> [[String: String]] {
        guard let window else { return [] }
        let result = try await rows(query: query, window: window, limit: VLogsAnalysisResult.rowLimit + 1)
        guard result.count <= VLogsAnalysisResult.rowLimit else {
            throw VLogsFailure(message: "单个时段的查询结果超过 5000 行，请缩小范围或在 LogsQL 中聚合后重试。未展示截断结果。")
        }
        return result
    }
}
