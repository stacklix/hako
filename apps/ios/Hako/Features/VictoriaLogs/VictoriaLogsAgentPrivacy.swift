import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Redact content without modifying Codable keys, UUIDs, model protocol roles,
/// or numeric/time values that the native chart needs to interpret.
struct VLogsAgentPrivacy {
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
