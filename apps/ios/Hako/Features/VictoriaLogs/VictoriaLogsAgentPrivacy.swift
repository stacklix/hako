import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Redact content without modifying Codable keys, UUIDs, model protocol roles,
/// or numeric/time values that the native chart needs to interpret.
struct VLogsAgentPrivacy {
    /// Only numeric aggregate functions may contribute values to model input.
    /// Quoted strings and comments cannot masquerade as a stats pipe.
    static func isNumericAggregation(_ query: String) -> Bool {
        var plain = "", quote: Character?, escaped = false, comment = false
        for character in query {
            if comment {
                if character == "\n" { comment = false; plain.append(character) }
                continue
            }
            if let current = quote {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == current { quote = nil }
                plain.append(" "); continue
            }
            if character == "\"" || character == "'" || character == "`" { quote = character; plain.append(" ") }
            else if character == "#" { comment = true }
            else { plain.append(character) }
        }
        guard quote == nil, let last = plain.components(separatedBy: "|").last?.trimmingCharacters(in: .whitespacesAndNewlines),
              last.lowercased().hasPrefix("stats ") else { return false }
        let allowed: Set<String> = ["count", "count_empty", "count_uniq", "count_uniq_hash", "sum", "avg", "min", "max", "median", "quantile", "stddev", "stdvar", "rate", "count_rate", "sum_rate"]
        let pattern = try! NSRegularExpression(pattern: "([A-Za-z_][A-Za-z_0-9]*)\\s*\\(")
        let functions = pattern.matches(in: last, range: NSRange(last.startIndex..., in: last)).compactMap { match in
            Range(match.range(at: 1), in: last).map { String(last[$0]).lowercased() }
        }.filter { $0 != "by" }
        return !functions.isEmpty && functions.allSatisfy { allowed.contains($0) }
    }
    static func modelToolOutput(_ output: String) throws -> String {
        if let payload = AssistantToolJSON.decode(output) as? [String: Any], payload["error"] != nil {
            if let code = payload["code"] as? String, let error = VLogsAgentTimeError(rawValue: code) {
                return try VLogsAgentTools.json(error.payload)
            }
            return try VLogsAgentTools.json(["error": "日志查询失败，具体错误仅在本机工具详情展示。"])
        }
        return output
    }
    /// The index must not include native card captions or local-only errors.
    func visibleHistory(_ record: VLogsAgentToolCall, _ value: String) throws -> (title: String, result: String) {
        (record.title, try json(Self.modelToolOutput(value)))
    }
    let secrets: [String]
    init(request: URLRequest, secrets: [String]) {
        let headers = (request.allHTTPHeaderFields ?? [:]).filter { !["content-type", "accept"].contains($0.key.lowercased()) }.values
        var values = secrets + Array(headers)
        for value in headers where value.lowercased().hasPrefix("bearer ") || value.lowercased().hasPrefix("basic ") {
            if let token = value.split(separator: " ").last { values.append(String(token)) }
        }
        self.secrets = Array(Set(values.filter { !$0.isEmpty })).sorted { $0.count > $1.count }
    }
    func text(_ value: String) -> String {
        secrets.reduce(value) { value, secret in
            if secret.count >= 8 { return value.replacingOccurrences(of: secret, with: "[已隐藏连接凭据]") }
            let pattern = "(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: secret) + "(?![\\p{L}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
            return regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "[已隐藏连接凭据]")
        }
    }
    func json(_ value: String, protocolEnvelope: Bool = false) throws -> String {
        guard let object = AssistantToolJSON.decode(value) else { return text(value) }
        func redact(_ object: Any) -> Any {
            if let dictionary = object as? [String: Any] {
                return dictionary.mapValues { value -> Any in redact(value) }
            }
            if let array = object as? [Any] { return array.map(redact) }
            if let string = object as? String { return text(string) }
            return object
        }
        func envelope(_ object: Any) -> Any {
            if let dictionary = object as? [String: Any] {
                return dictionary.reduce(into: [String: Any]()) { result, item in
                    let (key, value) = item
                    if ["role", "type", "id", "call_id", "tool_call_id", "name"].contains(key) { result[key] = value }
                    else if key == "arguments", let arguments = value as? String { result[key] = try? json(arguments) }
                    else { result[key] = envelope(value) }
                }
            }
            if let array = object as? [Any] { return array.map(envelope) }
            return redact(object)
        }
        return try VLogsAgentTools.json(protocolEnvelope ? envelope(object) : redact(object))
    }
    func result(_ original: VLogsAgentResult) -> VLogsAgentResult {
        var value = original
        value.query = VLogsQuery(range: original.query.range, logsQL: text(original.query.expression), fixedWindow: original.query.fixedWindow)
        func query(_ query: VLogsAnalysisQuery) -> VLogsAnalysisQuery { .init(id: query.id, name: text(query.name), logsQL: text(query.logsQL)) }
        func rows(_ rows: [[String: String]], statistics: Bool) -> [[String: String]] {
            rows.map { row in row.mapValues { raw in
                if VLogsFormat.date(raw) != nil || statistics && Double(raw)?.isFinite == true { return raw }
                return text(raw)
            } }
        }
        if var request = value.request {
            request.logsQL = text(request.logsQL); request.queryName = request.queryName.map(text)
            request.additionalQueries = request.additionalQueries?.map(query); value.request = request
        }
        value.rows = rows(value.rows, statistics: false)
        value.batches = value.batches.map { .init(query: query($0.query), current: rows($0.current, statistics: true), previous: rows($0.previous, statistics: true)) }
        value.presentation.title = text(value.presentation.title)
        value.notice = value.notice.map(text); value.routeTitle = text(value.routeTitle)
        return value
    }
}
