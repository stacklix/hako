import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

indirect enum ReferenceValue: Codable, Equatable, Sendable {
    case text(String), number(Double), boolean(Bool), object([String: ReferenceValue]), array([ReferenceValue]), null
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null }
        else if let value = try? box.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .text(value) }
        else if let value = try? box.decode([String: ReferenceValue].self) { self = .object(value) }
        else { self = .array(try box.decode([ReferenceValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .text(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .boolean(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .null: try box.encodeNil()
        }
    }
    var text: String? {
        switch self {
        case .text(let value): value.isEmpty ? nil : value
        case .number(let value): value.isFinite ? String(value) : nil
        default: nil
        }
    }
    var number: Double? { text.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
    var object: [String: ReferenceValue]? { if case .object(let value) = self { value } else { nil } }
    var array: [ReferenceValue]? { if case .array(let value) = self { value } else { nil } }
}

typealias ReferenceRow = [String: ReferenceValue]

enum ReferenceVendor: String, Codable, Sendable {
    case tushare, twelve, chinaBond
    var credentialKey: String? { switch self { case .tushare: "tushare.token"; case .twelve: "twelve-data.api-key"; case .chinaBond: nil } }
}
enum ReferenceResponseKind: String, Sendable { case table, quote, series, exchangeRate, search, chinaYield }
enum ReferenceStatusPolicy: String, Codable, Sendable { case latest, latestDate, collection }
struct ReferenceRequest: Sendable {
    let id: String
    let title: String
    let vendor: ReferenceVendor
    let endpoint: String
    var params: [String: String] = [:]
    var fields: [String] = []
    var dateField = "trade_date"
    var kind: ReferenceResponseKind = .table
    var lifetime: TimeInterval = 1800
    var incremental: ReferenceHistoryCache?
    var statusPolicy: ReferenceStatusPolicy = .latest
    var source: String { switch vendor { case .tushare: "Tushare Pro"; case .twelve: "Twelve Data"; case .chinaBond: "财政部中国国债收益率曲线" } }
}

struct ReferenceSnapshot: Codable, Sendable {
    var rows: [ReferenceRow]
    let fetchedAt: Date
    let source: String
    let dateField: String
    var latest: ReferenceRow? { rows.max { ($0[dateField]?.text ?? "") < ($1[dateField]?.text ?? "") } }
    var dataDate: String? { latest?[dateField]?.text }
    func currentStatus(for request: ReferenceRequest, now: Date = .now) -> Self {
        guard request.incremental == nil, request.statusPolicy != .collection else { return self }
        var candidates = rows
        if request.id == "newLoans" {
            candidates = candidates.filter { row in
                ReferenceLoan.latest(in: .init(rows: [row], fetchedAt: fetchedAt, source: source, dateField: dateField), now: now) != nil
            }
        }
        if request.fields.contains("close") {
            candidates = candidates.filter { ($0["close"]?.number ?? 0) > 0 }
        }
        guard let last = candidates.max(by: { ($0[dateField]?.text ?? "") < ($1[dateField]?.text ?? "") }) else {
            return .init(rows: [], fetchedAt: fetchedAt, source: source, dateField: dateField)
        }
        let current = request.statusPolicy == .latestDate ? candidates.filter { $0[dateField] == last[dateField] } : [last]
        return .init(rows: current, fetchedAt: fetchedAt, source: source, dateField: dateField)
    }
    func keepingLatest(from cached: Self?, for request: ReferenceRequest) -> Self {
        guard rows.isEmpty, let cached, cached.isUsable(for: request) else { return self }
        return .init(rows: cached.rows, fetchedAt: fetchedAt, source: source, dateField: dateField)
    }
    func isFresh(for request: ReferenceRequest, now: Date = .now) -> Bool {
        isUsable(for: request) && now.timeIntervalSince(fetchedAt) >= 0 && now.timeIntervalSince(fetchedAt) < request.lifetime
    }
    func isUsable(for request: ReferenceRequest) -> Bool {
        guard source == request.source, dateField == request.dateField, !rows.isEmpty else { return false }
        let valid = rows.allSatisfy { row in
            guard row[dateField]?.text != nil, request.fields.allSatisfy({ row[$0] != nil }) else { return false }
            if let symbol = request.params["ts_code"] { return row["ts_code"]?.text == symbol }
            return true
        }
        return valid
    }
}

struct ReferenceStatusEntry: Codable, Sendable {
    let snapshot: ReferenceSnapshot
    let expiresAt: Date
    init(_ snapshot: ReferenceSnapshot, request: ReferenceRequest, now: Date = .now) {
        self.snapshot = snapshot.currentStatus(for: request, now: now)
        expiresAt = snapshot.fetchedAt.addingTimeInterval(request.lifetime)
    }
    func isValid(now: Date) -> Bool { snapshot.fetchedAt <= now && now < expiresAt }
}

enum ReferenceCacheIdentity {
    static func isHistory(_ id: String) -> Bool { id.hasPrefix("history-") || (id.hasPrefix("watch-") && id.hasSuffix("-history")) }
}

struct ReferenceCacheContents: Sendable {
    let history: [String: ReferenceSnapshot]
    let statuses: [String: ReferenceStatusEntry]
    let statusReadFailed: Bool
}

/// Retained rows never expire. The request lifetime only limits how often we check for additions.
struct ReferenceHistoryCache: Sendable {
    var closedDayZone: String?
    var closeHour = 24
    var publishedLoans = false

    private func upperDate(now: Date, calendar: Calendar) -> Date {
        closedDayZone == nil || calendar.component(.hour, from: now) >= closeHour ? now : calendar.date(byAdding: .day, value: -1, to: now)!
    }

    private func formatter(_ query: ReferenceRequest) -> DateFormatter {
        let result = DateFormatter(); result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = TimeZone(identifier: closedDayZone ?? "Asia/Shanghai")
        result.dateFormat = query.dateField == "month" ? "yyyyMM" : query.vendor == .twelve || query.vendor == .chinaBond ? "yyyy-MM-dd" : "yyyyMMdd"
        result.isLenient = false
        return result
    }
    private func keys(_ query: ReferenceRequest) -> (String, String) {
        query.vendor == .chinaBond ? ("startDate", "endDate") : query.dateField == "month" ? ("start_m", "end_m") : ("start_date", "end_date")
    }
    private func period(_ row: ReferenceRow, query: ReferenceRequest) -> String? {
        guard let value = row[query.dateField]?.text else { return nil }
        return query.vendor == .chinaBond ? ReferenceFormatting.date(value) : value
    }
    private func retained(_ snapshot: ReferenceSnapshot?, query: ReferenceRequest, now: Date) -> [ReferenceRow] {
        let f = formatter(query)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = f.timeZone
        let upper = f.string(from: upperDate(now: now, calendar: calendar))
        return (snapshot?.rows ?? []).filter { row in
            guard let raw = period(row, query: query), raw <= upper, let date = f.date(from: raw), f.string(from: date) == raw else { return false }
            // Calendar forecasts must never advance the published-loan watermark.
            return !publishedLoans || ReferenceLoan.observations(in: .init(rows: [row], fetchedAt: now, source: query.source, dateField: query.dateField), now: now).count == 1
        }
    }
    func request(_ query: ReferenceRequest, cached: ReferenceSnapshot?, now: Date = .now) -> ReferenceRequest? {
        let f = formatter(query), (startKey, endKey) = keys(query)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = f.timeZone
        var result = query
        if closedDayZone != nil { result.params[endKey] = f.string(from: upperDate(now: now, calendar: calendar)) }
        if let cached, cached.isUsable(for: query),
           let latest = retained(cached, query: query, now: now).compactMap({ period($0, query: query) }).max(),
           let date = f.date(from: latest) {
            result.params[startKey] = f.string(from: calendar.date(byAdding: query.dateField == "month" ? .month : .day, value: 1, to: date)!)
        }
        guard let start = result.params[startKey], let end = result.params[endKey], start <= end else { return nil }
        return result
    }
    func merge(_ incoming: ReferenceSnapshot, cached: ReferenceSnapshot?, query: ReferenceRequest, now: Date = .now) throws -> ReferenceSnapshot {
        let (startKey, endKey) = keys(query)
        let old = cached?.isUsable(for: query) == true ? retained(cached, query: query, now: now) : []
        var rows: [String: ReferenceRow] = [:]
        for row in old { if let key = period(row, query: query) { rows[key] = row } }
        var seen = Set<String>()
        for row in retained(incoming, query: query, now: now) {
            guard let key = period(row, query: query), key >= (query.params[startKey] ?? ""), key <= (query.params[endKey] ?? ""), seen.insert(key).inserted else { throw ReferenceFailure.malformed(query.endpoint) }
            rows[key] = row
        }
        return .init(rows: rows.keys.sorted().compactMap { rows[$0] }, fetchedAt: incoming.fetchedAt, source: incoming.source, dateField: incoming.dateField)
    }
}

actor ReferenceDiskCache {
    private var versions: [URL: UInt64] = [:]
    func load(_ url: URL) throws -> [String: ReferenceSnapshot] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: ReferenceSnapshot].self, from: Data(contentsOf: url))
    }
    func save(_ values: [String: ReferenceSnapshot], to url: URL, revision: UInt64 = 0) throws {
        guard revision >= (versions[url] ?? 0) else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: url, options: .atomic)
        versions[url] = revision
    }
    func loadStatuses(_ url: URL, now: Date = .now) throws -> [String: ReferenceStatusEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: ReferenceStatusEntry].self, from: Data(contentsOf: url))
            .filter { !ReferenceCacheIdentity.isHistory($0.key) && $0.value.isValid(now: now) }
    }
    func saveStatuses(_ values: [String: ReferenceStatusEntry], to url: URL, revision: UInt64 = 0, now: Date = .now) throws {
        guard revision >= (versions[url] ?? 0) else { return }
        let active = values.filter { !ReferenceCacheIdentity.isHistory($0.key) && $0.value.isValid(now: now) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(active).write(to: url, options: .atomic)
        versions[url] = revision
    }
    func loadContents(historyURL: URL, statusURL: URL, now: Date = .now) throws -> ReferenceCacheContents {
        let history = try load(historyURL).filter { ReferenceCacheIdentity.isHistory($0.key) }
        // A disposable status file must not prevent the permanent history from loading.
        do { return .init(history: history, statuses: try loadStatuses(statusURL, now: now), statusReadFailed: false) }
        catch { return .init(history: history, statuses: [:], statusReadFailed: true) }
    }
}

enum ReferenceFailure: LocalizedError {
    case configuration, missingKey(String), http(Int), denied(String, Int), malformed(String), empty(String), invalid(String)
    var errorDescription: String? {
        switch self {
        case .configuration: "行情来源配置无效。"
        case .missingKey(let name): "请在金融 API Token 中配置 \(name)。"
        case .http(let status): "行情请求失败（HTTP \(status)）。"
        case .denied(let endpoint, let code): "\(endpoint) 请求被拒绝（\(code)），请检查权限与额度。"
        case .malformed(let endpoint): "\(endpoint) 返回的数据格式、代码或数值无效。"
        case .empty(let title): "\(title) 暂无已公布数据。"
        case .invalid(let message): message
        }
    }
}

struct ReferenceConfiguration: Decodable, Sendable {
    let tushare: URL
    let twelve: URL
    let chinaBond: URL
    static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "InvestmentReferenceEndpoints", withExtension: "json") else {
            throw ReferenceFailure.configuration
        }
        let config = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        for endpoint in [config.tushare, config.twelve, config.chinaBond] {
            guard endpoint.scheme == "https", endpoint.host != nil else { throw ReferenceFailure.configuration }
            guard endpoint.user == nil, endpoint.password == nil else { throw ReferenceFailure.configuration }
            guard endpoint.query == nil, endpoint.fragment == nil else { throw ReferenceFailure.configuration }
        }
        return config
    }
}

struct ReferenceProvider: Sendable {
    typealias Transport = @Sendable (URLRequest, String) async throws -> (Data, URLResponse)
    let configuration: ReferenceConfiguration
    let send: Transport

    func fetch(_ query: ReferenceRequest, key: String, now: Date = .now) async throws -> ReferenceSnapshot {
        if query.vendor == .chinaBond { return try await fetchChinaYields(query, now: now) }
        if query.vendor == .tushare, query.endpoint == "vix_index", query.incremental != nil {
            return try await fetchVIXHistory(query, key: key, now: now)
        }
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReferenceFailure.missingKey(query.source) }
        var request: URLRequest
        if query.vendor == .tushare {
            request = URLRequest(url: configuration.tushare, timeoutInterval: 20)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["api_name": query.endpoint, "token": key, "params": query.params, "fields": query.fields.joined(separator: ",")])
        } else {
            guard var components = URLComponents(url: configuration.twelve.appendingPathComponent(query.endpoint), resolvingAgainstBaseURL: false) else { throw ReferenceFailure.configuration }
            components.queryItems = (query.params.merging(["apikey": key]) { _, new in new }).sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = components.url else { throw ReferenceFailure.configuration }
            request = URLRequest(url: url, timeoutInterval: 20)
        }
        let (data, response) = try await send(request, key)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ReferenceFailure.malformed(query.endpoint) }
        let decoded = try? JSONDecoder().decode(ReferenceValue.self, from: data)
        guard let body = decoded?.object else { throw ReferenceFailure.malformed(query.endpoint) }
        if query.vendor == .twelve, query.kind == .series, query.incremental != nil,
           http.statusCode == 400, body["code"]?.number == 400, body["status"]?.text == "error",
           body["message"]?.text == "No data is available on the specified dates. Try setting different start/end dates." {
            return .init(rows: [], fetchedAt: now, source: query.source, dateField: query.dateField)
        }
        if query.vendor == .tushare, let code = body["code"]?.number, code != 0 { throw ReferenceFailure.denied(query.endpoint, Int(code)) }
        if query.vendor == .twelve, body["status"]?.text == "error" || http.statusCode == 403 || http.statusCode == 429 {
            throw ReferenceFailure.denied(query.endpoint, Int(body["code"]?.number ?? Double(http.statusCode)))
        }
        guard http.statusCode == 200 else { throw ReferenceFailure.http(http.statusCode) }
        let rows = try Self.rows(body: body, query: query)
        return .init(rows: rows, fetchedAt: now, source: query.source, dateField: query.dateField)
    }

    static func rows(body: ReferenceRow, query: ReferenceRequest) throws -> [ReferenceRow] {
        let bad = ReferenceFailure.malformed(query.endpoint)
        switch query.kind {
        case .chinaYield:
            guard let flag = body["flag"]?.text, ["0", "1"].contains(flag) else { throw bad }
            if flag == "1" { return [] }
            guard let values = body["heList"]?.array else { throw bad }
            let fields = ["y1": "oneYear", "y2": "twoYear", "y5": "fiveYear", "y10": "tenYear", "y30": "thirtyYear"]
            return try values.map { value in
                guard let row = value.object, let raw = row["workTime"]?.text, raw.count == 10 else { throw bad }
                let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
                guard let date = formatter.date(from: raw), formatter.string(from: date) == raw else { throw bad }
                var result: ReferenceRow = ["trade_date": .text(raw.replacingOccurrences(of: "-", with: ""))]
                for (field, name) in fields {
                    guard let cell = row[name] else { throw bad }
                    if cell == .null || cell.text == nil { result[field] = .null }
                    else { guard let number = cell.number else { throw bad }; result[field] = .number(number) }
                }
                return result
            }
        case .table:
            guard body["code"]?.number == 0, let table = body["data"]?.object,
                  let fieldValues = table["fields"]?.array, let values = table["items"]?.array else { throw bad }
            let fields = fieldValues.compactMap(\.text)
            guard fields.count == fieldValues.count, !fields.isEmpty, Set(fields).count == fields.count,
                  fields.contains(query.dateField), Set(query.fields).isSubset(of: Set(fields)) else { throw bad }
            return try values.map { value in
                guard let cells = value.array, cells.count == fields.count else { throw bad }
                let row = Dictionary(uniqueKeysWithValues: zip(fields, cells))
                guard row[query.dateField]?.text != nil else { throw bad }
                if let symbol = query.params["ts_code"], fields.contains("ts_code"), row["ts_code"]?.text != symbol { throw bad }
                return row
            }
        case .quote:
            guard body["symbol"]?.text == query.params["symbol"], let price = body["close"]?.number, price > 0,
                  body["datetime"]?.text != nil else { throw bad }
            if let mic = query.params["mic_code"], !mic.isEmpty {
                guard body["mic_code"]?.text == mic, body["currency"]?.text == "USD" else { throw bad }
            }
            return [body]
        case .exchangeRate:
            guard body["symbol"]?.text == query.params["symbol"], let price = body["rate"]?.number, price > 0,
                  let timestamp = body["timestamp"]?.number, timestamp > 0 else { throw bad }
            return [body]
        case .series:
            guard body["meta"]?.object?["symbol"]?.text == query.params["symbol"], let values = body["values"]?.array else { throw bad }
            if let mic = query.params["mic_code"], !mic.isEmpty {
                guard body["meta"]?.object?["mic_code"]?.text == mic, body["meta"]?.object?["currency"]?.text == "USD" else { throw bad }
            }
            return try values.map { value in
                guard let row = value.object, row["datetime"]?.text != nil, let price = row["close"]?.number, price > 0 else { throw bad }
                return row
            }
        case .search:
            guard let values = body["data"]?.array else { throw bad }
            return try values.map { value in
                guard let row = value.object, row["symbol"]?.text != nil, row["instrument_name"]?.text != nil else { throw bad }
                return row
            }
        }
    }

    private func fetchVIXHistory(_ query: ReferenceRequest, key: String, now: Date) async throws -> ReferenceSnapshot {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyyMMdd"; f.isLenient = false
        guard let firstRaw = query.params["start_date"], let lastRaw = query.params["end_date"],
              let first = f.date(from: firstRaw), let last = f.date(from: lastRaw), first <= last,
              f.string(from: first) == firstRaw, f.string(from: last) == lastRaw else { throw ReferenceFailure.malformed(query.endpoint) }
        var cursor = first, rows: [String: ReferenceRow] = [:]
        // This endpoint caps each response at 300 rows; 300 calendar days cannot exceed it.
        while cursor <= last {
            try Task.checkCancellation()
            let end = min(cursor.addingTimeInterval(299 * 86400), last)
            var page = query; page.incremental = nil
            page.params["start_date"] = f.string(from: cursor); page.params["end_date"] = f.string(from: end)
            page.params["limit"] = "300"
            let response = try await fetch(page, key: key, now: now)
            for row in response.rows {
                guard let raw = row[query.dateField]?.text, let date = f.date(from: raw), f.string(from: date) == raw,
                      date >= cursor, date <= end, rows[raw] == nil else { throw ReferenceFailure.malformed(query.endpoint) }
                rows[raw] = row
            }
            cursor = end.addingTimeInterval(86400)
        }
        return .init(rows: rows.keys.sorted().compactMap { rows[$0] }, fetchedAt: now, source: query.source, dateField: query.dateField)
    }

    private func fetchChinaYields(_ query: ReferenceRequest, now: Date) async throws -> ReferenceSnapshot {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        guard let firstRaw = query.params["startDate"], let lastRaw = query.params["endDate"],
              let first = formatter.date(from: firstRaw), let last = formatter.date(from: lastRaw), first <= last,
              formatter.string(from: first) == firstRaw, formatter.string(from: last) == lastRaw,
              last.timeIntervalSince(first) <= 6 * 366 * 86400,
              query.params["qxmc"] == "1", query.kind == .chinaYield else { throw ReferenceFailure.malformed(query.endpoint) }
        var cursor = first, combined: [String: ReferenceRow] = [:]
        // The official query accepts intervals shorter than one year.
        while cursor <= last {
            try Task.checkCancellation()
            let end = min(cursor.addingTimeInterval(360 * 86400), last)
            var params = query.params
            params["startDate"] = formatter.string(from: cursor); params["endDate"] = formatter.string(from: end)
            guard var components = URLComponents(url: configuration.chinaBond.appendingPathComponent(query.endpoint), resolvingAgainstBaseURL: false) else { throw ReferenceFailure.configuration }
            components.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            guard let url = components.url else { throw ReferenceFailure.configuration }
            var request = URLRequest(url: url, timeoutInterval: 20); request.httpMethod = "POST"
            let (data, response) = try await send(request, "")
            guard let response = response as? HTTPURLResponse else { throw ReferenceFailure.malformed(query.endpoint) }
            guard response.statusCode == 200 else { throw ReferenceFailure.http(response.statusCode) }
            guard let body = try JSONDecoder().decode(ReferenceValue.self, from: data).object else { throw ReferenceFailure.malformed(query.endpoint) }
            for row in try Self.rows(body: body, query: query) {
                let date = row["trade_date"]!.text!
                guard date >= params["startDate"]!.replacingOccurrences(of: "-", with: ""), date <= params["endDate"]!.replacingOccurrences(of: "-", with: ""), combined[date] == nil else { throw ReferenceFailure.malformed(query.endpoint) }
                combined[date] = row
            }
            cursor = end.addingTimeInterval(86400)
        }
        try Task.checkCancellation()
        return .init(rows: combined.values.sorted { $0["trade_date"]!.text! < $1["trade_date"]!.text! }, fetchedAt: now, source: query.source, dateField: query.dateField)
    }
}

struct ReferenceIndex: Identifiable, Sendable {
    let id: String
    let name: String
    let market: String
    var request: ReferenceRequest {
        .init(id: id, title: name, vendor: .tushare, endpoint: market == "A" ? "index_daily" : "index_global",
              params: ["ts_code": id, "limit": "2"], fields: ["ts_code", "trade_date", "close", "pct_chg", "amount", "vol"])
    }
    static let china: [Self] = [
        .init(id: "000001.SH", name: "上证指数", market: "A"), .init(id: "399001.SZ", name: "深证成指", market: "A"),
        .init(id: "399006.SZ", name: "创业板指", market: "A"), .init(id: "000300.SH", name: "沪深300", market: "A"),
        .init(id: "000688.SH", name: "科创50", market: "A"), .init(id: "000905.SH", name: "中证500", market: "A"),
        .init(id: "000852.SH", name: "中证1000", market: "A")
    ]
    static let usa: [Self] = [.init(id: "SPX", name: "标普500", market: "US"), .init(id: "IXIC", name: "纳斯达克综合", market: "US"), .init(id: "DJI", name: "道琼斯", market: "US")]
}

struct ReferenceIndexReturn: Identifiable, Sendable {
    let months: Int
    let label: String
    let value: Double?
    var id: Int { months }
    static let periods = [(1, "近1月"), (3, "近3月"), (6, "半年"), (12, "1年"), (24, "2年")]

    static func calculate(index: ReferenceIndex, quote: ReferenceSnapshot?, history: ReferenceSnapshot?, now: Date = .now) -> [Self] {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        guard let row = quote?.latest, row["ts_code"]?.text == index.id,
              let raw = row["trade_date"]?.text, raw.count == 8,
              let date = formatter.date(from: raw), formatter.string(from: date) == raw,
              raw <= ReferenceFormatting.day(now), let close = row["close"]?.number, close > 0 else {
            return periods.map { Self(months: $0.0, label: $0.1, value: nil) }
        }
        let rows = (history?.rows ?? []).filter {
            $0["ts_code"]?.text == index.id && $0["trade_date"]?.text != nil && ($0["close"]?.number ?? 0) > 0
        }.sorted { $0["trade_date"]!.text! > $1["trade_date"]!.text! }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
        return periods.map { months, label in
            let target = calendar.date(byAdding: .month, value: -months, to: date)!
            let targetRaw = formatter.string(from: target)
            // Weekends and holidays use the prior close; a large history gap stays missing.
            let oldest = calendar.date(byAdding: .day, value: -14, to: target)!
            let baseline = rows.first { row in
                let raw = row["trade_date"]!.text!
                guard raw <= targetRaw, raw.count == 8, let date = formatter.date(from: raw), formatter.string(from: date) == raw else { return false }
                return date >= oldest
            }?["close"]?.number
            let value = baseline.map { (close / $0 - 1) * 100 }
            return Self(months: months, label: label, value: value.flatMap { $0.isFinite ? $0 : nil })
        }
    }
}

enum ReferenceCatalog {
    static func table(_ id: String, _ title: String, _ api: String, fields: String, params: [String: String] = [:], date: String = "trade_date", lifetime: TimeInterval = 1800, statusPolicy: ReferenceStatusPolicy = .latest) -> ReferenceRequest {
        .init(id: id, title: title, vendor: .tushare, endpoint: api, params: params.merging(["limit": "2"]) { old, _ in old },
              fields: fields.split(separator: ",").map(String.init), dateField: date, lifetime: lifetime, statusPolicy: statusPolicy)
    }
    static let yields = table("yields", "美国国债收益率", "us_tycr", fields: "date,y1,y2,y10,y30", date: "date")
    static var chinaYields: ReferenceRequest {
        .init(id: "chinaYields", title: "中国国债收益率", vendor: .chinaBond, endpoint: "historyQuery",
              params: ["startDate": ReferenceFormatting.day(Date.now.addingTimeInterval(-14 * 86400), format: "yyyy-MM-dd"), "endDate": ReferenceFormatting.day(.now, format: "yyyy-MM-dd"), "gjqx": "0", "locale": "cn_ZH", "qxmc": "1"],
              fields: ["trade_date", "y1", "y2", "y5", "y10", "y30"], kind: .chinaYield)
    }
    static let gold = ReferenceRequest(id: "gold", title: "国际现货黄金", vendor: .twelve, endpoint: "quote", params: ["symbol": "XAU/USD"], dateField: "datetime", kind: .quote, lifetime: 300)
    static let domesticGold = table("domesticGold", "上海黄金 Au99.99", "sge_daily", fields: "ts_code,trade_date,close", params: ["ts_code": "Au99.99"])
    static let fixing = table("fixing", "人民币中间价", "fx_midrate", fields: "ts_code,trade_date,mid_rate", params: ["ts_code": "CNYUSD"])
    static let vix = table("vix", "VIX 波动率", "vix_index", fields: "trade_date,close,pct_change")
    static let lpr = table("lpr", "贷款市场报价利率 LPR", "shibor_lpr", fields: "date,1y,5y", date: "date", lifetime: 21600)
    static let cpi = table("cpi", "中国 CPI", "cn_cpi", fields: "month,nt_yoy,nt_mom", date: "month", lifetime: 21600)
    static let moneySupply = table("moneySupply", "货币供应量 M2", "cn_m", fields: "month,m2,m2_yoy", date: "month", lifetime: 21600)
    static let socialFinancing = table("socialFinancing", "社会融资规模", "sf_month", fields: "month,inc_month,stk_endval", date: "month", lifetime: 21600)
    static var newLoans: ReferenceRequest {
        table("newLoans", "每月新增人民币贷款", "eco_cal", fields: "date,country,currency,event,value", params: ["country": "中国", "currency": "CNY", "event": "中国新增人民币贷款*", "start_date": ReferenceFormatting.day(Date.now.addingTimeInterval(-400 * 86400)), "end_date": ReferenceFormatting.day(.now), "limit": "100"], date: "date", lifetime: 21600)
    }
    static func fx(_ symbol: String) -> ReferenceRequest {
        .init(id: symbol, title: symbol, vendor: .twelve, endpoint: "exchange_rate", params: ["symbol": symbol], dateField: "timestamp", kind: .exchangeRate, lifetime: 300)
    }
    static var home: [ReferenceRequest] { ReferenceIndex.china.map(\.request) + ReferenceIndex.usa.map(\.request) + [yields, chinaYields, gold, domesticGold, vix, lpr, cpi, moneySupply, socialFinancing, newLoans, fx("USD/CNY")] }
    static let market = [
        table("marketSH", "沪市成交", "daily_info", fields: "trade_date,ts_code,ts_name,amount", params: ["ts_code": "SH_MARKET"]),
        table("marketSZ", "深市成交", "daily_info", fields: "trade_date,ts_code,ts_name,amount", params: ["ts_code": "SZ_MARKET"]),
        table("margin", "融资融券", "margin", fields: "trade_date,exchange_id,rzye,rqye,rzrqye", params: ["exchange_id": "SSE"]),
        table("valuation", "沪深300估值", "index_dailybasic", fields: "ts_code,trade_date,pe_ttm,pb", params: ["ts_code": "000300.SH"]),
        table("industryCatalog", "申万一级行业目录", "index_classify", fields: "index_code,industry_name", params: ["level": "L1", "src": "SW2021", "limit": "100"], date: "index_code", lifetime: 86400, statusPolicy: .collection),
        table("industries", "申万行业", "sw_daily", fields: "ts_code,trade_date,name,close,pct_change,pe,pb", params: ["limit": "4000"], statusPolicy: .latestDate)
    ]
    static func macro(country: String, start: String, end: String) -> ReferenceRequest {
        table("macro-" + country, country + "经济日程", "eco_cal", fields: "date,time,country,event,value,pre_value,fore_value", params: ["country": country, "start_date": start, "end_date": end, "limit": "100"], date: "date", statusPolicy: .collection)
    }
}

struct ReferenceWatch: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let symbol: String
    let market: String
    let exchange: String
    var note = ""
    var target = ""
    var currency: String { market == "A" ? "CNY" : "USD" }
    var quoteID: String { "watch-" + id.uuidString }
    var quote: ReferenceRequest {
        if market == "A" { return ReferenceCatalog.table(quoteID, name, "rt_k", fields: "ts_code,close,trade_time", params: ["ts_code": symbol], date: "trade_time", lifetime: 300) }
        var params = ["symbol": symbol]
        if !exchange.isEmpty { params["mic_code"] = exchange }
        return .init(id: quoteID, title: name, vendor: .twelve, endpoint: "quote", params: params, dateField: "datetime", kind: .quote, lifetime: 300)
    }
    var history: ReferenceRequest {
        let end = ReferenceFormatting.day(.now), start = ReferenceFormatting.day(Date.now.addingTimeInterval(-120 * 86400))
        if market == "A" {
            var query = ReferenceCatalog.table(quoteID + "-history", name, "daily", fields: "ts_code,trade_date,close,pct_chg", params: ["ts_code": symbol, "limit": "2000", "start_date": start, "end_date": end])
            query.incremental = .init(closedDayZone: "Asia/Shanghai", closeHour: 18)
            return query
        }
        var params = ["symbol": symbol, "interval": "1day", "outputsize": "2000", "start_date": ReferenceFormatting.date(start), "end_date": ReferenceFormatting.date(end)]
        if !exchange.isEmpty { params["mic_code"] = exchange }
        return .init(id: quoteID + "-history", title: name, vendor: .twelve, endpoint: "time_series", params: params, dateField: "datetime", kind: .series, incremental: .init(closedDayZone: "America/New_York", closeHour: 18))
    }
    var fundamentals: [ReferenceRequest] {
        guard market == "A" else { return [] }
        return [
            ReferenceCatalog.table(quoteID + "-valuation", name, "daily_basic", fields: "ts_code,trade_date,pe_ttm,pb,dv_ttm", params: ["ts_code": symbol]),
            ReferenceCatalog.table(quoteID + "-financial", name, "fina_indicator", fields: "ts_code,ann_date,end_date,roe,netprofit_yoy,or_yoy", params: ["ts_code": symbol], date: "end_date"),
            ReferenceCatalog.table(quoteID + "-dividend", name, "dividend", fields: "ts_code,end_date,ann_date,div_proc,record_date,ex_date,pay_date,cash_div_tax", params: ["ts_code": symbol, "limit": "20"], date: "ann_date", statusPolicy: .collection)
        ]
    }
}

struct ReferenceCandidate: Identifiable, Sendable {
    let name: String
    let symbol: String
    let market: String
    let exchange: String
    var id: String { market + "|" + symbol }
}

enum ReferenceFormatting {
    static func trillions(fromHundredMillion value: Double?) -> Double? { value.map { $0 / 10000 } }
    static func number(_ value: Double?, digits: Int = 2, signed: Bool = false) -> String {
        guard let value, value.isFinite else { return "—" }
        return (signed && value > 0 ? "+" : "") + value.formatted(.number.precision(.fractionLength(digits)))
    }
    static func date(_ raw: String?) -> String {
        guard let raw else { return "暂无数据" }
        if raw.count == 8, raw.allSatisfy(\.isNumber) {
            return String(raw.prefix(4)) + "-" + raw.dropFirst(4).prefix(2) + "-" + raw.suffix(2)
        }
        if raw.count == 6, raw.allSatisfy(\.isNumber) { return String(raw.prefix(4)) + "年" + raw.suffix(2) + "月" }
        return raw
    }
    static func day(_ date: Date, format: String = "yyyyMMdd") -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = format
        return f.string(from: date)
    }
    static func fixing(_ raw: Double?) -> Double? { raw.map { $0 / 100 } }
}

struct ReferenceLoan {
    let month: String
    let releaseDate: String
    let hundredMillion: Double

    static func latest(in snapshot: ReferenceSnapshot?, now: Date = .now) -> Self? {
        observations(in: snapshot, now: now).max { $0.releaseDate < $1.releaseDate }
    }

    static func observations(in snapshot: ReferenceSnapshot?, now: Date = .now) -> [Self] {
        let months = ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]
        return (snapshot?.rows ?? []).compactMap { row -> Self? in
            guard row["country"]?.text == "中国", row["currency"]?.text == "CNY",
                  let event = row["event"]?.text,
                  let index = months.firstIndex(where: { event == "中国新增人民币贷款(人民币)(" + $0 + ")" }),
                  let date = row["date"]?.text, date.count == 8, date.allSatisfy(\.isNumber),
                  date <= ReferenceFormatting.day(now), let year = Int(date.prefix(4)),
                  let releaseMonth = Int(date.dropFirst(4).prefix(2)), (1...12).contains(releaseMonth),
                  let raw = row["value"]?.text?.replacingOccurrences(of: ",", with: ""),
                  let unit = raw.last, let multiplier = ["K": 0.00001, "M": 0.01, "B": 10.0, "T": 10000.0][String(unit)],
                  let amount = Double(raw.dropLast()), amount.isFinite else { return nil }
            let month = index + 1
            return Self(month: String(format: "%04d%02d", year - (month > releaseMonth ? 1 : 0), month), releaseDate: date, hundredMillion: amount * multiplier)
        }
    }
}

enum ReferenceHistoryRange: String, CaseIterable, Identifiable, Sendable {
    case month = "1月", quarter = "3月", year = "1年", threeYears = "3年", fiveYears = "5年"
    var id: Self { self }
    var months: Int { switch self { case .month: 1; case .quarter: 3; case .year: 12; case .threeYears: 36; case .fiveYears: 60 } }
}

struct ReferenceHistoryPoint: Identifiable, Equatable, Sendable {
    let period: String
    let date: Date
    let value: Double
    var id: String { period }
}

enum ReferenceHistoryComparison {
    static func percentage(latest: Double, selected: Double) -> Double? {
        guard latest.isFinite, selected.isFinite, selected != 0 else { return nil }
        let result = (latest - selected) / abs(selected) * 100
        return result.isFinite ? result : nil
    }
}

struct ReferenceHistorySeries: Sendable {
    let points: [ReferenceHistoryPoint]
    let recent: [ReferenceHistoryPoint]
    static let empty = Self(points: [], recent: [])
    static func prepare(_ item: ReferenceHistory, snapshot: ReferenceSnapshot?, range: ReferenceHistoryRange, now: Date = .now) -> Self {
        let points = item.points(in: snapshot, range: range, now: now)
        return .init(points: points, recent: Array(points.reversed().prefix(60)))
    }
}

struct ReferenceHistory: Identifiable, Sendable {
    let title: String
    let unit: String
    let base: ReferenceRequest
    let field: String
    var multiplier = 1.0
    var monthly = false
    var bars = false
    var stepped = false
    var positiveOnly = false
    var zone = ""
    var digits = 2
    var id: String { base.id + "-" + field }
    var ranges: [ReferenceHistoryRange] { monthly ? [.year, .threeYears, .fiveYears] : ReferenceHistoryRange.allCases }

    func request(now: Date = .now) -> ReferenceRequest {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let start = calendar.date(byAdding: .year, value: -5, to: now)!
        let isMacro = Self.domestic.contains { $0.base.id == base.id }
        let cache = ReferenceHistoryCache(closedDayZone: isMacro ? nil : base.vendor == .twelve ? "UTC" : base.id == "yields" || zone == "美东交易日" ? "America/New_York" : "Asia/Shanghai", closeHour: base.vendor == .twelve ? 24 : 18, publishedLoans: base.id == "newLoans")
        if base.vendor == .chinaBond {
            var params = base.params
            params["startDate"] = ReferenceFormatting.day(start, format: "yyyy-MM-dd"); params["endDate"] = ReferenceFormatting.day(now, format: "yyyy-MM-dd")
            return .init(id: "history-" + base.id, title: title + "历史走势", vendor: .chinaBond, endpoint: base.endpoint,
                         params: params, fields: base.fields, dateField: base.dateField, kind: .chinaYield, lifetime: base.lifetime, incremental: cache)
        }
        if base.vendor == .twelve {
            return .init(id: "history-" + base.id, title: title + "历史走势", vendor: .twelve, endpoint: "time_series",
                         params: ["symbol": base.params["symbol"]!, "interval": "1day", "outputsize": "2000",
                                  "start_date": ReferenceFormatting.day(start, format: "yyyy-MM-dd"), "end_date": ReferenceFormatting.day(now, format: "yyyy-MM-dd")],
                         dateField: "datetime", kind: .series, lifetime: 1800, incremental: cache)
        }
        var params = base.params
        params["limit"] = base.id == "newLoans" ? "100" : "2000"
        if base.dateField == "month" {
            params["start_m"] = ReferenceFormatting.day(start, format: "yyyyMM")
            params["end_m"] = ReferenceFormatting.day(now, format: "yyyyMM")
        } else {
            params["start_date"] = ReferenceFormatting.day(start)
            params["end_date"] = ReferenceFormatting.day(now)
        }
        return .init(id: "history-" + base.id, title: title + "历史走势", vendor: base.vendor, endpoint: base.endpoint,
                     params: params, fields: base.fields, dateField: base.dateField, lifetime: base.lifetime, incremental: cache)
    }

    func points(in snapshot: ReferenceSnapshot?, range: ReferenceHistoryRange = .fiveYears, now: Date = .now) -> [ReferenceHistoryPoint] {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = monthly ? "yyyyMM" : "yyyyMMdd"; formatter.isLenient = false
        let upper = ReferenceFormatting.day(now, format: monthly ? "yyyyMM" : "yyyyMMdd")
        var values: [String: Double] = [:]
        if base.id == "newLoans" {
            // Duplicate calendar releases for a month use the last published actual value.
            for loan in ReferenceLoan.observations(in: snapshot, now: now).sorted(by: { $0.releaseDate < $1.releaseDate }) {
                values[loan.month] = loan.hundredMillion
            }
        } else {
            for row in snapshot?.rows ?? [] {
                let dateField = base.vendor == .twelve ? "datetime" : base.dateField
                guard let raw = row[dateField]?.text, let value = row[field]?.number else { continue }
                let period = base.vendor == .twelve ? raw.replacingOccurrences(of: "-", with: "") : raw
                values[period] = value * multiplier
            }
        }
        let all = values.compactMap { period, value -> ReferenceHistoryPoint? in
            guard value.isFinite, !positiveOnly || value > 0, period <= upper,
                  let date = formatter.date(from: period), formatter.string(from: date) == period else { return nil }
            return .init(period: period, date: date, value: value)
        }.sorted { $0.date < $1.date }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
        guard let latest = all.last else { return [] }
        let start = calendar.date(byAdding: .month, value: monthly ? 1 - range.months : -range.months, to: latest.date)!
        return all.filter { $0.date >= start }
    }

    static func index(_ index: ReferenceIndex) -> Self {
        .init(title: index.name, unit: "点", base: index.request, field: "close", positiveOnly: true, zone: index.market == "A" ? "北京交易日" : "美东交易日")
    }
    static let domestic: [Self] = [
        .init(title: "M2 余额", unit: "万亿元", base: ReferenceCatalog.moneySupply, field: "m2", multiplier: 0.0001, monthly: true),
        .init(title: "M2 同比增速", unit: "%", base: ReferenceCatalog.moneySupply, field: "m2_yoy", monthly: true),
        .init(title: "社融当月增量", unit: "亿元", base: ReferenceCatalog.socialFinancing, field: "inc_month", monthly: true, bars: true),
        .init(title: "社融存量", unit: "万亿元", base: ReferenceCatalog.socialFinancing, field: "stk_endval", monthly: true),
        .init(title: "当月新增人民币贷款", unit: "亿元", base: ReferenceCatalog.newLoans, field: "value", monthly: true, bars: true),
        .init(title: "1年期 LPR", unit: "%", base: ReferenceCatalog.lpr, field: "1y", stepped: true),
        .init(title: "5年期以上 LPR", unit: "%", base: ReferenceCatalog.lpr, field: "5y", stepped: true),
        .init(title: "CPI 同比", unit: "%", base: ReferenceCatalog.cpi, field: "nt_yoy", monthly: true),
        .init(title: "CPI 环比", unit: "%", base: ReferenceCatalog.cpi, field: "nt_mom", monthly: true)
    ]
    static func domestic(_ base: String, _ field: String) -> Self { domestic.first { $0.base.id == base && $0.field == field }! }
    static func treasury(_ year: Int) -> Self { .init(title: "美债\(year)年期", unit: "%", base: ReferenceCatalog.yields, field: "y\(year)", zone: "美国日终收益率") }
    static func chinaTreasury(_ year: Int) -> Self { .init(title: "中国国债\(year)年期", unit: "%", base: ReferenceCatalog.chinaYields, field: "y\(year)", zone: "北京交易日 · 到期收益率") }
    static let gold = Self(title: "国际现货黄金", unit: "美元/金衡盎司", base: ReferenceCatalog.gold, field: "close", positiveOnly: true, zone: "日线收盘价")
    static let domesticGold = Self(title: "上海黄金 Au99.99", unit: "元/克", base: ReferenceCatalog.domesticGold, field: "close", positiveOnly: true, zone: "北京交易日 · 收盘价")
    static let vix = Self(title: "VIX 波动率", unit: "点", base: ReferenceCatalog.vix, field: "close", positiveOnly: true, zone: "美东交易日")
    static func turnover(_ id: String) -> Self {
        let base = ReferenceCatalog.market.first { $0.id == id }!
        return .init(title: id == "marketSH" ? "沪市成交额" : "深市成交额", unit: "亿元", base: base, field: "amount", positiveOnly: true, zone: "北京交易日")
    }
    static let exchangeRate = Self(title: "美元 / 在岸人民币", unit: "人民币/美元", base: ReferenceCatalog.fx("USD/CNY"), field: "close", positiveOnly: true, zone: "日线收盘汇率", digits: 4)
}
