import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension VictoriaLogsTests {
    private static func analysisExpect(_ value: Bool) { precondition(value) }
    static func analysisModels() throws {
        try multiQueryAnalysisModels()
        let start = VLogsFormat.date("2026-12-04T00:00:00Z")!
        let window = VLogsWindow(start: start, end: start.addingTimeInterval(86400))
        let request = VLogsAnalysisRequest(logsQL: "* | stats by (_time:1h, service) count() as events", fixedWindow: window)
        let rows = [
            ["_time": "2026-12-04T01:00:00Z", "service": "api", "events": "12"],
            ["_time": "2026-12-04T00:00:00Z", "service": "worker", "events": "0"],
            ["_time": "2026-12-04T00:00:00Z", "service": "api", "events": "8"]
        ]
        let result = try VLogsAnalysisResult(current: rows, request: request, window: window)
        var configuration = result.inferredPresentation()
        analysisExpect(configuration.displayTitle == "查询结果" && configuration.x == "_time" && configuration.y == "events")
        analysisExpect(configuration.chart == .line && configuration.groups == ["service"])
        let points = try result.points(configuration)
        analysisExpect(points.count == 3 && points[0].axis <= points[2].axis && Set(points.map(\.series)).count == 2)
        analysisExpect(points.contains { $0.value == 0 })
        let segments = try result.segments(points, presentation: configuration)
        analysisExpect(segments.first { $0.label == "api" }?.value == 20 && segments.count == 1)
        configuration.reduction = .average
        let averages = try result.segments(points, presentation: configuration)
        analysisExpect(averages.first { $0.label == "api" }?.value == 10)
        configuration.title = "服务趋势"; configuration.chart = .pie; configuration.unit = .bytes
        analysisExpect(result.inferredPresentation(preserving: configuration) == configuration)
        let missing = try VLogsAnalysisResult(current: rows + [["_time": "2026-12-04T02:00:00Z", "service": "api"]], request: request, window: window)
        analysisExpect(try missing.points(configuration).count == 3)
        let duplicate = try VLogsAnalysisResult(current: rows + [rows[0]], request: request, window: window)
        requireFailure { _ = try duplicate.points(configuration) }
        let textOnly = try VLogsAnalysisResult(current: [["service": "api", "message": "OK"]], request: request, window: window)
        analysisExpect(textOnly.inferredPresentation().chart == .table)
        requireFailure { _ = try textOnly.points(configuration) }
        let mixed = try VLogsAnalysisResult(current: [["value": "1"], ["value": "NaN"]], request: request, window: window)
        analysisExpect(mixed.numericFields.isEmpty)
        let numeric = try VLogsAnalysisResult(current: [["bucket": "2", "count()": "8"], ["bucket": "1", "count()": "4"]], request: request, window: window)
        let numericMapping = numeric.inferredPresentation()
        analysisExpect(numericMapping.y == "count()" && numericMapping.x == "bucket")
        analysisExpect(try numeric.points(numericMapping).first?.axis == .number(1))
        let negative = try VLogsAnalysisResult(current: [["name": "a", "v": "-1"]], request: request, window: window)
        let negativeMapping = negative.inferredPresentation()
        let negativePoints = try negative.points(negativeMapping)
        requireFailure { _ = try negative.segments(negativePoints, presentation: negativeMapping) }
        let category = try VLogsAnalysisResult(current: [["service": "api", "count()": "9"], ["service": "worker", "count()": "7"]], request: request, window: window)
        let categoryMapping = category.inferredPresentation()
        analysisExpect(categoryMapping.x == "service" && categoryMapping.groups.isEmpty && categoryMapping.chart == .bar)
        analysisExpect(try category.segments(category.points(categoryMapping), presentation: categoryMapping).count == 2)
        let single = try VLogsAnalysisResult(current: [["count()": "5"]], request: request, window: window)
        let singlePoints = try single.points(single.inferredPresentation())
        analysisExpect(single.inferredPresentation().x == nil && singlePoints.count == 1)
        requireFailure { _ = try VLogsAnalysisResult(current: Array(repeating: rows[0], count: 5001), request: request, window: window) }
        requireFailure { _ = try VLogsAnalysisRequest(logsQL: " ").expression() }
        requireFailure { _ = try VLogsAnalysisRequest(fixedWindow: VLogsWindow(start: window.end, end: window.start)).window() }
        requireFailure { _ = try VLogsAnalysisReduction.sum.reduce([Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude]) }
        analysisExpect(VLogsAnalysisUnit.bytes.format(1024).contains("KiB"))
        var comparison = request; comparison.comparison = .previousDay
        let prior = [["_time": "2026-12-03T01:00:00Z", "events": "7"]]
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let comparisonResult = try VLogsAnalysisResult(current: [["_time": "2026-12-04T01:00:00Z", "events": "12"]], previous: prior, request: comparison, window: window, calendar: calendar)
        let comparisonPoints = try comparisonResult.points(comparisonResult.inferredPresentation())
        analysisExpect(comparisonPoints.count == 2 && comparisonPoints[0].axis == comparisonPoints[1].axis)
        analysisExpect(comparisonPoints[0].originalTime != comparisonPoints[1].originalTime)
        analysisExpect(comparisonResult.rows.contains { $0.fields["_time"] == "2026-12-03T01:00:00Z" })
        analysisExpect(Set(comparisonPoints.map(\.series)).count == 2)
        analysisExpect(try VLogsAnalysisComparison.previousPeriod.window(for: window)?.end == window.start)
        // Calendar-day comparisons preserve local wall time across DST.
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let dstStart = VLogsFormat.date("2026-03-09T07:00:00Z")!
        let dstWindow = VLogsWindow(start: dstStart, end: dstStart.addingTimeInterval(3600))
        let dayBefore = try VLogsAnalysisComparison.previousDay.window(for: dstWindow, calendar: calendar)!
        analysisExpect(dstWindow.start.timeIntervalSince(dayBefore.start) == 23 * 3600)
        analysisExpect(calendar.component(.hour, from: dayBefore.start) == calendar.component(.hour, from: dstWindow.start))
        let storage = RouteTokenMemoryStorage()
        analysisExpect(try VLogsAnalysisVault.load(storage: storage).isEmpty)
        let favorites = [VLogsAnalysisFavorite(name: "服务分析", request: comparison, presentation: configuration)]
        try VLogsAnalysisVault.save(favorites, storage: storage)
        analysisExpect(try VLogsAnalysisVault.load(storage: storage) == favorites)
        storage.failSave = true
        requireFailure { try VLogsAnalysisVault.save([], storage: storage) }
        storage.failSave = false; storage.failRead = true
        requireFailure { _ = try VLogsAnalysisVault.load(storage: storage) }
        storage.failRead = false
        analysisExpect(try VLogsAnalysisVault.load(storage: storage) == favorites)
        print("VictoriaLogs analysis: dynamic schemas, missing values, duplicate rejection, aggregation, time alignment, DST and independent favorites passed")
    }

    static func analysisRequests() async throws {
        try await multiQueryAnalysisRequests()
        let query = "service:in(\"api+a&b\", \"worker\")\n| stats by (_time:1h, service) count() as events"
        let window = VLogsWindow(start: VLogsFormat.date("2026-12-04T00:00:00Z")!, end: VLogsFormat.date("2026-12-05T00:00:00Z")!)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var connection = Self.connection(); connection.publicEnabled = false
        let stub = ConnectionFRPStub { request in
            let form = URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!
            let parameters = Dictionary(uniqueKeysWithValues: form.queryItems!.map { ($0.name, $0.value ?? "") })
            analysisExpect(parameters["query"] == query && parameters["limit"] == "5001" && parameters["allow_partial_response"] == "0")
            let previous = parameters["start"] == "2026-12-03T00:00:00.000Z"
            let row = ["_time": previous ? "2026-12-03T01:00:00Z" : "2026-12-04T01:00:00Z", "service": "api+a&b", "events": "3"]
            return (try JSONEncoder().encode(row), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let operation = try await VLogsClient(connection: connection, frp: stub).operation()
        let request = VLogsAnalysisRequest(logsQL: query, fixedWindow: window, comparison: .previousDay)
        let result = try await operation.analysis(request, calendar: calendar)
        let requests = await stub.requests
        let preparations = await stub.preparations
        analysisExpect(requests.count == 2 && preparations == 1 && result.rows.count == 2)
        let points = try result.points(result.inferredPresentation())
        analysisExpect(points[0].axis == points[1].axis && Set(points.map(\.series)).count == 2)
        let starts = requests.map { URLComponents(string: "https://test/?" + String(decoding: $0.httpBody!, as: UTF8.self))!.queryItems!.first { $0.name == "start" }!.value! }
        analysisExpect(Set(starts) == ["2026-12-04T00:00:00.000Z", "2026-12-03T00:00:00.000Z"])
        let oversized = ConnectionFRPStub { request in
            let data = Data(Array(repeating: "{\"n\":\"1\"}", count: 5001).joined(separator: "\n").utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        do {
            let operation = try await VLogsClient(connection: connection, frp: oversized).operation()
            _ = try await operation.analysis(VLogsAnalysisRequest(logsQL: "* | stats count() as n"))
            preconditionFailure("Oversized analysis must not be presented as complete")
        } catch { analysisExpect(error.localizedDescription.contains("5000")) }
        print("VictoriaLogs analysis: unchanged LogsQL, independent windows, pinned route and result limits passed")
    }
    static func multiQueryAnalysisModels() throws {
        let other = VLogsAnalysisQuery(id: "b", name: "错误", logsQL: "status:range[500,600) | stats by (_time:1h) count() as errors")
        let request = VLogsAnalysisRequest(logsQL: "* | stats by (_time:1h) count() as requests", queryName: "访问", additionalQueries: [other], queryTime: true)
        analysisExpect(try request.queryWindow() == nil && request.validatedQueries().count == 2)
        let batches = [
            VLogsAnalysisResult.Batch(query: request.queries[0], current: [["_time": "2026-12-05T00:00:00Z", "requests": "12"], ["_time": "2026-12-05T02:00:00Z", "requests": "18"]]),
            VLogsAnalysisResult.Batch(query: other, current: [["_time": "2026-12-05T00:00:00Z", "errors": "3"]])
        ]
        let result = try VLogsAnalysisResult(batches: batches, request: request, window: nil)
        var mapping = result.inferredPresentation()
        analysisExpect(mapping.x == "_time" && mapping.y == "requests" && mapping.chart == .line)
        let points = try result.points(mapping)
        analysisExpect(points.count == 3 && Set(points.map(\.series)).count == 2)
        analysisExpect(Set(points.map(\.seriesLabel)) == ["访问", "错误"] && result.valueAxisTitle(mapping) == "数值")
        analysisExpect(points.filter { $0.axis == .time(VLogsFormat.date("2026-12-05T00:00:00Z")!) }.count == 2)
        analysisExpect(result.rows[2].fields["errors"] == "3" && result.rows[2].queryID == "b")
        mapping.metrics = ["b": "missing"]
        requireFailure { _ = try result.points(mapping) }
        let incompatible = try VLogsAnalysisResult(batches: [batches[0], .init(query: other, current: [["_time": "category", "errors": "3"]])], request: request, window: nil)
        mapping.metrics = nil
        requireFailure { _ = try incompatible.points(mapping) }
        requireFailure { _ = try incompatible.points(incompatible.inferredPresentation()) }
        let missingAxis = try VLogsAnalysisResult(batches: [batches[0], .init(query: other, current: [["errors": "3"]])], request: request, window: nil)
        requireFailure { _ = try missingAxis.points(mapping) }
        requireFailure { _ = try missingAxis.points(missingAxis.inferredPresentation()) }
        let duplicate = try VLogsAnalysisResult(batches: [batches[0], .init(query: other, current: [batches[1].current[0], batches[1].current[0]])], request: request, window: nil)
        requireFailure { _ = try duplicate.points(mapping) }
        var invalid = request; invalid.comparison = .previousDay
        requireFailure { _ = try invalid.queryWindow() }
        invalid = request; invalid.additionalQueries = [.init(name: "访问", logsQL: "*")]
        requireFailure { _ = try invalid.validatedQueries() }
        invalid = request; invalid.additionalQueries = [.init(logsQL: " ")]
        requireFailure { _ = try invalid.validatedQueries() }
        invalid = request; invalid.additionalQueries = (0..<6).map { .init(name: "\($0)", logsQL: "*") }
        requireFailure { _ = try invalid.validatedQueries() }
        let favorite = VLogsAnalysisFavorite(name: "多查询", request: request, presentation: mapping)
        analysisExpect(try JSONDecoder().decode(VLogsAnalysisFavorite.self, from: JSONEncoder().encode(favorite)) == favorite)
        var editing = request
        let added = editing.addQuery(copying: "b")!
        analysisExpect(editing.queries.last?.logsQL == other.logsQL)
        editing.removeQuery(added)
        analysisExpect(editing.queries.count == 2 && editing.queries[1] == other)
        editing.removeQuery("primary")
        analysisExpect(editing.queries.count == 1 && editing.queries[0].name == other.name && editing.logsQL == other.logsQL)
        editing.removeQuery("primary")
        analysisExpect(editing.queries.count == 1)
        editing.queryName = "查询 2"
        analysisExpect(editing.addQuery(copying: "primary") != nil)
        analysisExpect(try editing.validatedQueries().map(\.name) == ["查询 2", "查询 3"])
        while editing.queries.count < VLogsAnalysisRequest.queryLimit { _ = editing.addQuery(copying: "primary") }
        analysisExpect(editing.addQuery(copying: "primary") == nil)
    }
    static func multiQueryAnalysisRequests() async throws {
        var connection = Self.connection(); connection.publicEnabled = false
        let first = "_time:24h | stats by (_time:1h) count() as count"
        let second = "_time:24h status:=\"500\" | stats by (_time:1h) count() as errors"
        let stub = ConnectionFRPStub { request in
            let form = Dictionary(uniqueKeysWithValues: URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!.queryItems!.map { ($0.name, $0.value!) })
            analysisExpect(form["start"] == nil && form["end"] == nil && [first, second].contains(form["query"]!))
            let row = ["_time": "2026-12-05T01:00:00Z", form["query"] == first ? "count" : "errors": "4"]
            return (try JSONEncoder().encode(row), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let operation = try await VLogsClient(connection: connection, frp: stub).operation()
        let request = VLogsAnalysisRequest(logsQL: first, additionalQueries: [.init(name: "错误", logsQL: second)], queryTime: true)
        let result = try await operation.analysis(request)
        let requests = await stub.requests, preparations = await stub.preparations
        analysisExpect(requests.count == 2 && preparations == 1 && result.rows.count == 2 && result.window == nil)
        analysisExpect(try result.points(result.inferredPresentation()).count == 2)
        let failing = ConnectionFRPStub { request in
            let form = URLComponents(string: "https://test/?" + String(decoding: request.httpBody!, as: UTF8.self))!
            if form.queryItems!.contains(where: { $0.name == "query" && $0.value == second }) { throw VLogsFailure(message: "query failed") }
            return (Data("{\"count\":\"4\"}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        do { _ = try await VLogsClient(connection: connection, frp: failing).operation().analysis(request); preconditionFailure("Partial multi-query results must not be published") }
        catch { analysisExpect(error.localizedDescription.contains("错误")) }
    }
}
