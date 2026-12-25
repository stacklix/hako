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
    case tushare, twelve, chinaBond, usBondCalendar, continuousCalendar
    var credentialKey: String? { switch self { case .tushare: "tushare.token"; case .twelve: "twelve-data.api-key"; case .chinaBond, .usBondCalendar, .continuousCalendar: nil } }
}
enum ReferenceResponseKind: String, Sendable { case table, series, search, chinaYield }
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
    var equityWatch: ReferenceWatch?
    var incremental: ReferenceHistoryCache?
    var statusPolicy: ReferenceStatusPolicy = .latest
    var macroIndicator: ReferenceMacroIndicator? {
        guard vendor == .tushare else { return nil }
        switch endpoint {
        case "shibor_lpr": return .lpr
        case "cn_cpi": return .cpi
        case "cn_m": return .moneySupply
        case "sf_month": return .socialFinancing
        case "eco_cal" where id == "newLoans" || incremental?.publishedLoans == true: return .newLoans
        default: return nil
        }
    }
    // Keep one disposable macro status across the daily refresh boundary;
    // historical observations remain in the separate permanent archive.
    var statusRetention: TimeInterval { macroIndicator == nil ? lifetime : 2 * 86400 }
    var publicationTime: (dayOffset: Int, hour: Int, minute: Int)? {
        vendor == .tushare && endpoint == "margin" ? (1, 9, 5) : nil
    }
    var source: String { switch vendor { case .tushare: "Tushare Pro"; case .twelve: "Twelve Data"; case .chinaBond: "财政部中国国债收益率曲线"; case .usBondCalendar: "SIFMA 美国债市日历"; case .continuousCalendar: "Twelve Data 连续日线日历" } }
    var dailyMarket: ReferenceTradingMarket? {
        if vendor == .tushare {
            if ["daily", "fund_daily", "daily_basic", "index_daily", "index_dailybasic", "daily_info", "margin", "sw_daily"].contains(endpoint) { return .china }
            if endpoint == "hk_daily", id != ReferenceHongKongBatch.id { return .hongKong }
            if ["index_global", "vix_index"].contains(endpoint) { return .usa }
            if endpoint == "sge_daily" { return .shanghaiGold }
            if endpoint == "us_tycr" { return .usTreasury }
        }
        if vendor == .chinaBond { return .chinaBond }
        if vendor == .twelve, kind == .series, params["timezone"] == "America/New_York" || incremental?.closedDayZone == "America/New_York" { return .usa }
        if vendor == .twelve, kind == .series {
            if params["symbol"] == "XAU/USD" { return .spotGold }
            if params["symbol"] == "USD/CNY" { return .foreignExchange }
        }
        return nil
    }
    func dailyStatus(cached: ReferenceSnapshot?, archive: ReferenceSnapshot?, now: Date = .now) -> ReferenceSnapshot? {
        guard dailyMarket != nil || macroIndicator != nil, incremental == nil, let archive, archive.isUsable(for: self),
              cached == nil || (archive.dataDate ?? "") > (cached?.dataDate ?? "") else { return cached }
        let summary = archive.currentStatus(for: self, now: now)
        return summary.rows.isEmpty ? cached : summary
    }
}

enum ReferenceMacroIndicator: String, CaseIterable, Sendable {
    case lpr, cpi, moneySupply, socialFinancing, newLoans
    static func checkID(_ query: ReferenceRequest) -> String { "macro-daily-check-" + query.id }
    static func checked(_ entry: ReferenceStatusEntry?, now: Date = .now) -> Bool {
        guard let entry, entry.isValid(now: now) else { return false }
        return entry.snapshot.latest?["date"]?.text == ReferenceFormatting.day(now)
    }
    static func shouldFetch(_ query: ReferenceRequest, cached: ReferenceSnapshot?, entry: ReferenceStatusEntry?, now: Date = .now) -> Bool {
        if checked(entry, now: now) { return false }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        if let cached, cached.isUsable(for: query), cached.fetchedAt <= now, calendar.isDate(cached.fetchedAt, inSameDayAs: now) { return false }
        return true
    }
    static func checkEntry(now: Date = .now) -> ReferenceStatusEntry {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let snapshot = ReferenceSnapshot(rows: [["date": .text(ReferenceFormatting.day(now))]], fetchedAt: now, source: "本机每日获取记录", dateField: "date")
        return .init(snapshot: snapshot, expiresAt: end)
    }
}

/// Exchange calendars decide when a new daily observation can be requested.
/// Completed observations remain in the permanent history archive.
enum ReferenceTradingMarket: String, CaseIterable, Sendable {
    case china, usa, hongKong, shanghaiGold, chinaBond, usTreasury, spotGold, foreignExchange
    var title: String {
        switch self {
        case .china: "A 股交易日历"
        case .usa: "美股交易日历"
        case .hongKong: "港股交易日历"
        case .shanghaiGold: "上海黄金交易所日历"
        case .chinaBond: "国内银行间债市日历"
        case .usTreasury: "美国国债交易日历"
        case .spotGold: "国际黄金数据日历"
        case .foreignExchange: "外汇数据日历"
        }
    }
    var continuous: Bool { self == .spotGold || self == .foreignExchange }
    var zone: TimeZone {
        TimeZone(identifier: continuous ? "Australia/Sydney" : self == .usa || self == .usTreasury ? "America/New_York" : self == .hongKong ? "Asia/Hong_Kong" : "Asia/Shanghai")!
    }
    var calendarID: String { "history-trading-calendar-" + rawValue }
    // Allow the vendor's end-of-day publication window after the market closes.
    var publicationHour: Int { continuous ? 0 : self == .chinaBond ? 17 : self == .shanghaiGold ? 16 : 18 }
    var publicationMinute: Int { continuous ? 15 : self == .chinaBond ? 30 : 0 }
    // The source labels continuous candles by their opening date. Finalize
    // yesterday's candle only after the next Sydney midnight, with a buffer.
    var publicationDayOffset: Int { continuous ? 1 : 0 }

    func calendarRequest(now: Date = .now) -> ReferenceRequest {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let year = calendar.component(.year, from: now)
        var params = ["start_date": "\(year - 1)0101", "end_date": "\(year + 1)1231", "limit": "2000"]
        if continuous || self == .usTreasury {
            return .init(id: calendarID, title: title, vendor: continuous ? .continuousCalendar : .usBondCalendar,
                endpoint: "publication_calendar", params: params, fields: ["cal_date", "is_open"], dateField: "cal_date", lifetime: 86400, statusPolicy: .collection)
        }
        if self != .usa && self != .hongKong { params["exchange"] = self == .shanghaiGold ? "SGE" : self == .chinaBond ? "IB" : "SSE" }
        return ReferenceCatalog.table(calendarID, title, self == .usa ? "us_tradecal" : self == .hongKong ? "hk_tradecal" : "trade_cal",
            fields: "cal_date,is_open", params: params, date: "cal_date", lifetime: 86400, statusPolicy: .collection)
    }

    func publishedDay(in snapshot: ReferenceSnapshot?, now: Date = .now, publication: (dayOffset: Int, hour: Int, minute: Int)? = nil) throws -> (period: String, release: Date) {
        guard let snapshot, snapshot.isUsable(for: calendarRequest(now: now)) else {
            throw ReferenceFailure.invalid(title + "暂不可用，继续显示已有数据。")
        }
        var days: [String: Bool] = [:]
        for row in snapshot.rows {
            guard let day = row["cal_date"]?.text, day.count == 8, day.allSatisfy(\.isNumber),
                  let open = row["is_open"]?.number, open == 0 || open == 1,
                  days.updateValue(open == 1, forKey: day) == nil else { throw ReferenceFailure.malformed(title) }
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let offset = publication?.dayOffset ?? publicationDayOffset
        let hour = publication?.hour ?? publicationHour, minute = publication?.minute ?? publicationMinute
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone; formatter.dateFormat = "yyyyMMdd"
        func release(_ date: Date) -> Date {
            let day = calendar.date(byAdding: .day, value: offset, to: date)!
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }
        var date = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!
        if now < release(date) { date = calendar.date(byAdding: .day, value: -1, to: date)! }
        for _ in 0..<370 {
            let period = formatter.string(from: date)
            guard let open = days[period] else { throw ReferenceFailure.invalid(title + "未覆盖所需日期，继续显示已有数据。") }
            if open {
                return (period, release(date))
            }
            date = calendar.date(byAdding: .day, value: -1, to: date)!
        }
        throw ReferenceFailure.malformed(title)
    }

    func request(_ query: ReferenceRequest, cached: ReferenceSnapshot?, calendar: ReferenceSnapshot?, force: Bool = false, now: Date = .now) throws -> ReferenceRequest? {
        let target = try publishedDay(in: calendar, now: now, publication: query.publicationTime)
        if let cached, cached.isUsable(for: query) {
            let latest = cached.dataDate?.replacingOccurrences(of: "-", with: "") ?? ""
            if latest > target.period || (latest == target.period && cached.fetchedAt >= target.release) { return nil }
            // An empty/not-yet-published response may be checked again after the
            // request interval; the first check after a new release bypasses TTL.
            if !force, cached.fetchedAt >= target.release, cached.isFresh(for: query, now: now) { return nil }
        }
        var result = query
        if let incremental = query.incremental {
            guard let addition = incremental.request(query, cached: cached, now: now) else { return nil }
            result = addition
        }
        let startKey = query.vendor == .chinaBond ? "startDate" : "start_date"
        let endKey = query.vendor == .chinaBond ? "endDate" : "end_date"
        let end = query.vendor == .twelve || query.vendor == .chinaBond ? ReferenceFormatting.date(target.period) : target.period
        result.params[endKey] = end + (continuous ? " 23:59:59" : "")
        if let first = result.params[startKey], first > result.params[endKey]! { return nil }
        return result
    }
}

enum ReferencePublicationCalendar {
    private static func rows(_ query: ReferenceRequest, years: Set<Int>, holidays: Set<String>, weekendsOpen: Bool) throws -> [ReferenceRow] {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        guard let first = query.params["start_date"], let last = query.params["end_date"],
              var date = formatter.date(from: first), let end = formatter.date(from: last), date <= end,
              end.timeIntervalSince(date) < 1500 * 86400 else { throw ReferenceFailure.malformed(query.title) }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
        var result: [ReferenceRow] = []
        while date <= end {
            if years.contains(calendar.component(.year, from: date)) {
                let day = formatter.string(from: date), weekday = calendar.component(.weekday, from: date)
                let open = (weekendsOpen || weekday != 1 && weekday != 7) && !holidays.contains(day)
                result.append(["cal_date": .text(day), "is_open": .number(open ? 1 : 0)])
            }
            date = calendar.date(byAdding: .day, value: 1, to: date)!
        }
        guard !result.isEmpty else { throw ReferenceFailure.malformed(query.title) }
        return result
    }

    static func continuous(_ query: ReferenceRequest, now: Date) throws -> ReferenceSnapshot {
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let values = try rows(query, years: Set((year - 2)...(year + 2)), holidays: [], weekendsOpen: true)
        return .init(rows: values, fetchedAt: now, source: query.source, dateField: "cal_date")
    }

    /// Read the official U.S. section, including the next-year tab's server
    /// records. Dates in <span> are full closes; early-close notes in <p> remain
    /// trading days. Fail closed on missing sections, broken references or years.
    static func usTreasury(_ html: String, query: ReferenceRequest, now: Date) throws -> ReferenceSnapshot {
        let bad = ReferenceFailure.malformed(query.title)
        let expression = try NSRegularExpression(pattern: #"self\.__next_f\.push\(\[1,("(?:[^"\\]|\\.)*")\]\)"#)
        let matches = expression.matches(in: html, range: NSRange(html.startIndex..., in: html))
        var stream = ""
        for match in matches {
            guard let range = Range(match.range(at: 1), in: html),
                  let chunk = try JSONSerialization.jsonObject(with: Data(html[range].utf8), options: .fragmentsAllowed) as? String else { throw bad }
            stream += chunk
        }
        var records: [String: Any] = [:]
        for line in stream.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]), body = line[line.index(after: colon)...]
            if let value = try? JSONSerialization.jsonObject(with: Data(body.utf8), options: .fragmentsAllowed) { records[key] = value }
        }
        func containsUS(_ value: Any) -> Bool {
            if let object = value as? [String: Any] { return object["id"] as? String == "us" || object.values.contains(where: containsUS) }
            if let values = value as? [Any] { return values.contains(where: containsUS) }
            return false
        }
        let roots = records.values.filter(containsUS)
        guard roots.count == 1, let root = roots.first else { throw bad }
        var missingReference = false
        func visit(_ node: Any, depth: Int = 0, body: (Any) -> Void) {
            guard depth < 80 else { missingReference = true; return }
            if let key = node as? String, key.hasPrefix("$L") {
                guard let value = records[String(key.dropFirst(2))] else { missingReference = true; return }
                visit(value, depth: depth + 1, body: body); return
            }
            body(node)
            if let object = node as? [String: Any] {
                for value in object.values { visit(value, depth: depth + 1, body: body) }
            } else if let values = node as? [Any] {
                for (index, value) in values.enumerated() {
                    // Component/module identifiers are not data references.
                    if index == 1, values.first as? String == "$" { continue }
                    visit(value, depth: depth + 1, body: body)
                }
            }
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/New_York"); formatter.dateFormat = "EEEE, MMMM d, yyyy"; formatter.isLenient = false
        let dayFormatter = DateFormatter(); dayFormatter.locale = formatter.locale; dayFormatter.timeZone = formatter.timeZone; dayFormatter.dateFormat = "yyyyMMdd"
        var coveredYears = Set<Int>(), holidays = Set<String>()
        visit(root) { node in
            guard let object = node as? [String: Any], let value = object["value"] as? String,
                  let year = Int(value.prefix(4)), value.dropFirst(4).hasPrefix("-") else { return }
            var dates = Set<String>()
            visit(object) { child in
                guard let parts = child as? [Any], parts.count == 4, parts[1] as? String == "span",
                      let props = parts[3] as? [String: Any], let raw = props["children"] as? String,
                      let date = formatter.date(from: raw) else { return }
                dates.insert(dayFormatter.string(from: date))
            }
            guard dates.count >= 8, dates.contains(where: { $0.hasPrefix("\(year)01") }), dates.contains(where: { $0.hasPrefix("\(year)12") }) else { return }
            coveredYears.insert(year); holidays.formUnion(dates)
        }
        guard !coveredYears.isEmpty, !missingReference else { throw bad }
        let values = try rows(query, years: coveredYears, holidays: holidays, weekendsOpen: false)
        return .init(rows: values, fetchedAt: now, source: query.source, dateField: "cal_date")
    }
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
        guard var last = candidates.max(by: { ($0[dateField]?.text ?? "") < ($1[dateField]?.text ?? "") }) else {
            return .init(rows: [], fetchedAt: fetchedAt, source: source, dateField: dateField)
        }
        if request.kind == .series, let day = last[dateField]?.text, let close = last["close"]?.number,
           let previous = candidates.filter({ ($0[dateField]?.text ?? "") < day }).max(by: { ($0[dateField]?.text ?? "") < ($1[dateField]?.text ?? "") }),
           let baseline = previous["close"]?.number, baseline > 0 {
            let percent = (close / baseline - 1) * 100
            if percent.isFinite { last["percent_change"] = .number(percent) }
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
    init(snapshot: ReferenceSnapshot, expiresAt: Date) { self.snapshot = snapshot; self.expiresAt = expiresAt }
    init(_ snapshot: ReferenceSnapshot, request: ReferenceRequest, now: Date = .now) {
        self.snapshot = snapshot.currentStatus(for: request, now: now)
        expiresAt = snapshot.fetchedAt.addingTimeInterval(request.statusRetention)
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
    var closeMinute = 0
    var publishedLoans = false

    private func upperDate(now: Date, calendar: Calendar) -> Date {
        closedDayZone == nil || calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now) >= closeHour * 60 + closeMinute ? now : calendar.date(byAdding: .day, value: -1, to: now)!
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
    case configuration, missingKey(String), http(Int), denied(String, Int), malformed(String), empty(String), invalid(String), rateLimited(String, TimeInterval)
    var errorDescription: String? {
        switch self {
        case .configuration: "行情来源配置无效。"
        case .missingKey(let name): "请在金融 API Token 中配置 \(name)。"
        case .http(let status): "行情请求失败（HTTP \(status)）。"
        case .denied(let endpoint, 400): "\(endpoint) 请求参数无效（400）。"
        case .denied(let endpoint, 401): "\(endpoint) API Key 无效或认证失败（401）。"
        case .denied(let endpoint, 403): "\(endpoint) 当前 API Key 未开通所需权限（403）。"
        case .denied(let endpoint, 404): "\(endpoint) 未找到对应标的或交易所的数据（404）。"
        case .denied(let endpoint, 429): "\(endpoint) 请求额度已用尽（429），请稍后再试。"
        case .denied(let endpoint, let code): "\(endpoint) 请求被拒绝（\(code)）。"
        case .malformed(let endpoint): "\(endpoint) 返回的数据格式、代码或数值无效。"
        case .empty(let title): "\(title) 暂无已公布数据。"
        case .invalid(let message): message
        case .rateLimited(let endpoint, let interval): "\(endpoint) 调用频率受限，约 \(max(1, Int(ceil(interval / 60)))) 分钟后可再次获取。"
        }
    }
}

/// A single published trading day's market response supplies every watched HK
/// symbol. Only append it to an archive when no intervening session is missing.
enum ReferenceHongKongBatch {
    static let id = "hk-daily-batch"
    static let pageSize = 5000
    static let requestInterval: TimeInterval = 3600
    static func request(day: String) -> ReferenceRequest {
        ReferenceCatalog.table(id, "港股每日批量行情", "hk_daily", fields: "ts_code,trade_date,close,pct_chg",
            params: ["trade_date": day, "limit": String(pageSize)], lifetime: 36 * 3600, statusPolicy: .latestDate)
    }
    static func validate(_ snapshot: ReferenceSnapshot, day: String) throws {
        guard !snapshot.rows.isEmpty else { throw ReferenceFailure.empty("港股每日行情") }
        // A saturated page cannot prove that an absent symbol was suspended.
        guard snapshot.rows.count < pageSize else {
            throw ReferenceFailure.invalid("港股单日数据达到接口单页上限，暂不使用不完整的批量行情。")
        }
        var codes = Set<String>()
        for row in snapshot.rows {
            guard let code = row["ts_code"]?.text, code.hasSuffix(".HK"), codes.insert(code).inserted,
                  row["trade_date"]?.text == day,
                  let close = row["close"]?.number, close.isFinite, close >= 0 else {
                throw ReferenceFailure.malformed("hk_daily")
            }
        }
    }
    static func summary(_ batch: ReferenceSnapshot, stock: ReferenceWatch, cached: ReferenceSnapshot?) -> ReferenceSnapshot {
        if let cached, (cached.dataDate ?? "") > (batch.dataDate ?? "") { return cached }
        let rows = batch.rows.filter { $0["ts_code"]?.text == stock.symbol && ($0["close"]?.number ?? 0) > 0 }
        let value = ReferenceSnapshot(rows: rows, fetchedAt: batch.fetchedAt, source: batch.source, dateField: "trade_date")
        return value.keepingLatest(from: cached, for: stock.quote)
    }
    static func appendRequest(stock: ReferenceWatch, cached: ReferenceSnapshot?, calendar: ReferenceSnapshot?, now: Date = .now) throws -> ReferenceRequest? {
        let query = stock.history(now: now)
        guard let cached, cached.isUsable(for: query),
              let actual = try ReferenceTradingMarket.hongKong.request(query, cached: cached, calendar: calendar, now: now),
              let start = actual.params["start_date"], let end = actual.params["end_date"] else { return nil }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = ReferenceTradingMarket.hongKong.zone; formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        guard let firstDate = formatter.date(from: start), let lastDate = formatter.date(from: end), firstDate <= lastDate else { return nil }
        let coveredDays = calendar?.rows.filter { row in
            guard let date = row["cal_date"]?.text else { return false }
            return date >= start && date <= end
        }.count ?? 0
        guard coveredDays == Int(lastDate.timeIntervalSince(firstDate) / 86400) + 1 else { return nil }
        let missing = calendar?.rows.compactMap { row -> String? in
            guard row["is_open"]?.number == 1, let date = row["cal_date"]?.text, date >= start, date <= end else { return nil }
            return date
        }.sorted() ?? []
        // Missing old sessions and first-time archives use the full incremental
        // history endpoint, so today's row never skips their history watermark.
        guard missing == [end] else { return nil }
        return actual
    }
    static func append(_ batch: ReferenceSnapshot, stock: ReferenceWatch, cached: ReferenceSnapshot?, calendar: ReferenceSnapshot?, now: Date = .now) throws -> ReferenceSnapshot? {
        guard let day = batch.dataDate,
              let actual = try appendRequest(stock: stock, cached: cached, calendar: calendar, now: now),
              actual.params["end_date"] == day else { return nil }
        let rows = batch.rows.filter { $0["ts_code"]?.text == stock.symbol && ($0["close"]?.number ?? 0) > 0 }
        let incoming = ReferenceSnapshot(rows: rows, fetchedAt: batch.fetchedAt, source: batch.source, dateField: "trade_date")
        return try actual.incremental?.merge(incoming, cached: cached, query: actual, now: now)
    }
}

enum ReferenceRequestBackoff {
    static func id(_ query: ReferenceRequest) -> String { "api-backoff-" + query.vendor.rawValue + "-" + query.endpoint }
    static func interval(_ message: String) -> TimeInterval? {
        guard let expression = try? NSRegularExpression(pattern: #"(\d+)次/(小时|分钟)"#),
              let match = expression.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let countRange = Range(match.range(at: 1), in: message), let count = Double(message[countRange]), count > 0,
              let unitRange = Range(match.range(at: 2), in: message) else { return nil }
        return (message[unitRange] == "小时" ? 3600 : 60) / count
    }
    static func entry(_ query: ReferenceRequest, interval: TimeInterval, now: Date = .now) -> ReferenceStatusEntry {
        let snapshot = ReferenceSnapshot(rows: [["date": .text(ReferenceFormatting.day(now)), "endpoint": .text(query.endpoint)]], fetchedAt: now, source: "接口限频记录", dateField: "date")
        return .init(snapshot: snapshot, expiresAt: now.addingTimeInterval(interval))
    }
}

struct ReferenceConfiguration: Decodable, Sendable {
    let tushare: URL
    let twelve: URL
    let chinaBond: URL
    let usBondCalendar: URL
    static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "InvestmentReferenceEndpoints", withExtension: "json") else {
            throw ReferenceFailure.configuration
        }
        let config = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        for endpoint in [config.tushare, config.twelve, config.chinaBond, config.usBondCalendar] {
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
        if query.vendor == .continuousCalendar { return try ReferencePublicationCalendar.continuous(query, now: now) }
        if query.vendor == .usBondCalendar {
            var request = URLRequest(url: configuration.usBondCalendar, timeoutInterval: 20)
            request.setValue("text/html", forHTTPHeaderField: "Accept")
            let (data, response) = try await send(request, "")
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw ReferenceFailure.malformed(query.title) }
            guard http.statusCode == 200 else { throw ReferenceFailure.http(http.statusCode) }
            guard let html = String(data: data, encoding: .utf8) else { throw ReferenceFailure.malformed(query.title) }
            return try ReferencePublicationCalendar.usTreasury(html, query: query, now: now)
        }
        if query.vendor == .chinaBond { return try await fetchChinaYields(query, now: now) }
        if query.vendor == .tushare, ["vix_index", "margin"].contains(query.endpoint), query.incremental != nil {
            return try await fetchBoundedHistory(query, key: key, now: now)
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
        if query.vendor == .tushare, let code = body["code"]?.number, code != 0 {
            if let message = body["msg"]?.text, let interval = ReferenceRequestBackoff.interval(message) { throw ReferenceFailure.rateLimited(query.endpoint, interval) }
            throw ReferenceFailure.denied(query.endpoint, Int(code))
        }
        if query.vendor == .twelve, body["status"]?.text == "error" || http.statusCode == 403 || http.statusCode == 429 {
            throw ReferenceFailure.denied(query.endpoint, Int(body["code"]?.number ?? Double(http.statusCode)))
        }
        guard http.statusCode == 200 else { throw ReferenceFailure.http(http.statusCode) }
        let rows = try Self.rows(body: body, query: query, now: now)
        return .init(rows: rows, fetchedAt: now, source: query.source, dateField: query.dateField)
    }

    static func rows(body: ReferenceRow, query: ReferenceRequest, now: Date = .now) throws -> [ReferenceRow] {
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
        case .series:
            guard body["meta"]?.object?["symbol"]?.text == query.params["symbol"], let values = body["values"]?.array else { throw bad }
            if let mic = query.params["mic_code"], !mic.isEmpty {
                guard body["meta"]?.object?["mic_code"]?.text == mic, body["meta"]?.object?["currency"]?.text == "USD" else { throw bad }
            }
            return try values.map { value -> ReferenceRow in
                guard var row = value.object, let day = row["datetime"]?.text, day.count == 10,
                      let price = row["close"]?.number, price > 0 else { throw bad }
                row["symbol"] = .text(query.params["symbol"]!)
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

    private func fetchBoundedHistory(_ query: ReferenceRequest, key: String, now: Date) async throws -> ReferenceSnapshot {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyyMMdd"; f.isLenient = false
        guard let firstRaw = query.params["start_date"], let lastRaw = query.params["end_date"],
              let first = f.date(from: firstRaw), let last = f.date(from: lastRaw), first <= last,
              f.string(from: first) == firstRaw, f.string(from: last) == lastRaw else { throw ReferenceFailure.malformed(query.endpoint) }
        var cursor = first, rows: [String: ReferenceRow] = [:]
        let margin = query.endpoint == "margin", pageSize = margin ? 4000 : 300
        if margin, !["SSE", "SZSE", "BSE"].contains(query.params["exchange_id"] ?? "") { throw ReferenceFailure.malformed(query.endpoint) }
        // Each source has at most one row per date for the requested series.
        // A bounded calendar interval cannot exceed its endpoint's row cap.
        while cursor <= last {
            try Task.checkCancellation()
            let end = min(cursor.addingTimeInterval(Double(pageSize - 1) * 86400), last)
            var page = query; page.incremental = nil
            page.params["start_date"] = f.string(from: cursor); page.params["end_date"] = f.string(from: end)
            page.params["limit"] = String(pageSize)
            let response = try await fetch(page, key: key, now: now)
            guard response.rows.count <= pageSize else { throw ReferenceFailure.malformed(query.endpoint) }
            for row in response.rows {
                if margin {
                    guard row["exchange_id"]?.text == query.params["exchange_id"],
                          let balance = row["rzrqye"]?.number, balance >= 0 else { throw ReferenceFailure.malformed(query.endpoint) }
                }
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
    let range: ReferenceHistoryRange
    let value: Double?
    var id: ReferenceHistoryRange { range }
    var label: String { range.rawValue }
    static let periods: [ReferenceHistoryRange] = [.month, .quarter, .halfYear, .year, .yearToDate]
    static func cacheVersion(quote: ReferenceSnapshot?, history: ReferenceSnapshot?, marketTimeZone: TimeZone?, now: Date = .now) -> [Date?] {
        [quote?.fetchedAt, history?.fetchedAt, ReferenceHistoryRange.yearToDate.start(endingAt: now, now: now, marketTimeZone: marketTimeZone)]
    }

    static func calculate(index: ReferenceIndex, quote: ReferenceSnapshot?, history: ReferenceSnapshot?, now: Date = .now) -> [Self] {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        guard let row = quote?.latest, row["ts_code"]?.text == index.id,
              let raw = row["trade_date"]?.text, raw.count == 8,
              let date = formatter.date(from: raw), formatter.string(from: date) == raw,
              raw <= ReferenceFormatting.day(now), let close = row["close"]?.number, close > 0 else {
            return periods.map { Self(range: $0, value: nil) }
        }
        let rows = (history?.rows ?? []).filter {
            $0["ts_code"]?.text == index.id && $0["trade_date"]?.text != nil && ($0["close"]?.number ?? 0) > 0
        }
        let snapshot = ReferenceSnapshot(rows: rows, fetchedAt: history?.fetchedAt ?? now, source: "", dateField: "trade_date")
        return calculate(latest: .init(period: raw, date: date, value: close), history: ReferenceHistory.index(index).points(in: snapshot, now: now, baselineBufferDays: 14), now: now, marketTimeZone: index.request.dailyMarket?.zone)
    }

    static func calculate(stock: ReferenceWatch, quote: ReferenceSnapshot?, history: ReferenceSnapshot?, now: Date = .now) -> [Self] {
        let points = ReferenceHistory.stock(stock).points(in: history, now: now, baselineBufferDays: 14)
        return calculate(latest: stock.latestPoint(quote: quote, history: points, now: now), history: points, now: now, marketTimeZone: stock.history.dailyMarket?.zone)
    }

    private static func calculate(latest: ReferenceHistoryPoint?, history: [ReferenceHistoryPoint], now: Date, marketTimeZone: TimeZone?) -> [Self] {
        return periods.map { range in
            let baseline = latest.flatMap { ReferenceHistoryComparison.baseline(latest: $0, history: history, range: range, now: now, marketTimeZone: marketTimeZone) }
            let value = baseline.flatMap { baseline in latest.flatMap { ReferenceHistoryComparison.percentage(latest: $0.value, selected: baseline.value) } }
            return Self(range: range, value: value)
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
    static func dailySeries(_ id: String, _ title: String, symbol: String, zone: String, exchange: String = "") -> ReferenceRequest {
        var params = ["symbol": symbol, "interval": "1day", "outputsize": "2", "timezone": zone]
        if !exchange.isEmpty { params["mic_code"] = exchange }
        return .init(id: id, title: title, vendor: .twelve, endpoint: "time_series", params: params,
            fields: ["datetime", "close"], dateField: "datetime", kind: .series)
    }
    static let gold = dailySeries("gold", "国际现货黄金", symbol: "XAU/USD", zone: "Australia/Sydney")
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
        dailySeries(symbol, symbol, symbol: symbol, zone: "Australia/Sydney")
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

struct ReferenceWatchOrder: Identifiable, Sendable {
    let id = UUID()
    let tag: ReferenceWatchTag?
    let items: [ReferenceWatch]
}

struct ReferenceWatchlist: Codable, Equatable, Sendable {
    let revision: Int64
    var items: [ReferenceWatch]
    var tags: [ReferenceWatchTag]

    mutating func add(_ item: ReferenceWatch, tagIDs: Set<UUID>, expected: ReferenceWatchTags) throws {
        if let existing = items.first(where: { $0.matches(item) }) {
            guard existing.isETF == item.isETF else { throw ReferenceFailure.invalid("该代码已按另一种标的类型添加。") }
            throw ReferenceFailure.invalid("该股票已在自选中，请重新打开后编辑标签。")
        }
        if !tagIDs.isEmpty {
            try editTags(expected: expected) { try $0.assign(tagIDs, to: item.id) }
        }
        items.append(item)
    }

    mutating func reorder(_ ids: [UUID], from original: ReferenceWatchOrder) throws {
        let expected = original.items.map(\.id)
        guard ids.count == expected.count, Set(ids).count == ids.count, Set(ids) == Set(expected) else {
            throw ReferenceFailure.invalid("股票排序不完整，请重新排序。")
        }
        let members: Set<UUID>?
        if let tag = original.tag {
            guard let current = tags.first(where: { $0.id == tag.id }) else {
                throw ReferenceFailure.invalid("该标签已删除，排序未保存。")
            }
            members = current.members
        } else {
            members = nil
        }
        // Rearrange only visible slots, using the latest records so edits to notes and targets survive.
        let slots = items.indices.filter { members?.contains(items[$0].id) ?? true }
        guard slots.map({ items[$0].id }) == expected else {
            throw ReferenceFailure.invalid("其他设备已更新股票或顺序，请关闭后重新排序。")
        }
        let byID = Dictionary(uniqueKeysWithValues: slots.map { (items[$0].id, items[$0]) })
        for (slot, id) in zip(slots, ids) {
            if let stock = byID[id] { items[slot] = stock }
        }
    }

    mutating func editTags(expected: ReferenceWatchTags, _ change: (inout ReferenceWatchTags) throws -> Void) throws {
        guard ReferenceWatchTags(tags: tags) == expected else {
            throw ReferenceFailure.invalid("其他设备已更新标签，已刷新自选。请核对后重试。")
        }
        var catalog = expected
        try change(&catalog)
        guard let builtin = expected.tags.first(where: { $0.isHighDividend }),
              catalog.tags.contains(where: { $0.id == builtin.id && $0.isHighDividend }) else {
            throw ReferenceFailure.invalid("内置标签「高股息」不能删除或改名。")
        }
        tags = catalog.tags
    }
}

struct ReferenceWatchTag: Identifiable, Codable, Equatable, Sendable {
    static let highDividend = Self(id: UUID(uuidString: "8123f851-7450-4ddb-8a94-5e7160685fa5")!,
                                   name: "高股息", tint: .orange)
    var isHighDividend: Bool { name == Self.highDividend.name }

    enum Tint: String, CaseIterable, Codable, Sendable {
        case blue = "蓝色", orange = "橙色", purple = "紫色", teal = "青色"
        case red = "红色", pink = "粉色", green = "绿色"
    }
    let id: UUID
    var name: String
    var tint: Tint
    var members: Set<UUID> = []
}

// Membership follows the watch UUID, not the ticker or the editable tag name.
struct ReferenceWatchTags: Equatable, Sendable {
    var tags: [ReferenceWatchTag]

    init(tags: [ReferenceWatchTag] = []) {
        self.tags = tags
        if !tags.contains(where: { $0.isHighDividend }) { self.tags.append(.highDividend) }
    }

    var highDividendMembers: Set<UUID> {
        tags.first(where: { $0.isHighDividend })?.members ?? []
    }

    func tags(for stockID: UUID) -> [ReferenceWatchTag] {
        tags.filter { $0.members.contains(stockID) }
    }

    func filtered(_ items: [ReferenceWatch], by tagID: UUID?) -> [ReferenceWatch] {
        guard let tagID, let tag = tags.first(where: { $0.id == tagID }) else { return items }
        return items.filter { tag.members.contains($0.id) }
    }

    func nameError(_ input: String, excluding id: UUID?) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "请输入标签名称。" }
        if name.count > 12 { return "标签名称最多 12 个字符。" }
        if let id, tags.contains(where: { $0.id == id && $0.isHighDividend }), name != ReferenceWatchTag.highDividend.name {
            return "内置标签「高股息」不能改名。"
        }
        if name == "全部" || tags.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return "标签名称已存在，请换一个名称。"
        }
        return nil
    }

    mutating func put(id: UUID, name: String, tint: ReferenceWatchTag.Tint) throws {
        if let issue = nameError(name, excluding: id) { throw ReferenceFailure.invalid(issue) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = tags.firstIndex(where: { $0.id == id }) {
            tags[index].name = trimmed
            tags[index].tint = tint
        } else {
            tags.append(.init(id: id, name: trimmed, tint: tint))
        }
    }

    mutating func assign(_ ids: Set<UUID>, to stockID: UUID) throws {
        guard ids.isSubset(of: Set(tags.map(\.id))) else {
            throw ReferenceFailure.invalid("标签已变化，请重新选择。")
        }
        for index in tags.indices {
            if ids.contains(tags[index].id) { tags[index].members.insert(stockID) }
            else { tags[index].members.remove(stockID) }
        }
    }

    mutating func retainMembers(in items: [ReferenceWatch]) {
        let ids = Set(items.map(\.id))
        for index in tags.indices { tags[index].members.formIntersection(ids) }
    }
}

struct ReferenceWatch: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let symbol: String
    let market: String
    let exchange: String
    var note = ""
    var target = ""
    var marketGroup: String { isETF ? String(market.dropLast(4)) : market }
    func matches(_ other: ReferenceWatch) -> Bool {
        marketGroup == other.marketGroup && symbol.uppercased() == other.symbol.uppercased()
    }
    var displayName: String { marketGroup == "US" ? symbol : name }
    var displaySubtitle: String { marketGroup == "US" ? "" : symbol }
    var isETF: Bool { ["A-ETF", "HK-ETF", "US-ETF"].contains(market) }
    var usesTushare: Bool { marketGroup != "US" }
    var currency: String { marketGroup == "A" ? "CNY" : marketGroup == "HK" ? "HKD" : "USD" }
    var quoteZone: String { marketGroup == "HK" ? "香港交易日 · 收盘" : marketGroup == "A" ? "北京交易日 · 收盘" : "美东交易日 · 收盘" }
    var quoteID: String { "watch-" + id.uuidString }
    var quote: ReferenceRequest {
        var query = quoteTemplate
        query.equityWatch = self
        return query
    }
    private var quoteTemplate: ReferenceRequest {
        if usesTushare {
            return ReferenceCatalog.table(quoteID, name, marketGroup == "HK" ? "hk_daily" : isETF ? "fund_daily" : "daily",
                fields: "ts_code,trade_date,close,pct_chg", params: ["ts_code": symbol])
        }
        return ReferenceCatalog.dailySeries(quoteID, name, symbol: symbol, zone: "America/New_York", exchange: exchange)
    }
    var history: ReferenceRequest {
        history(now: .now)
    }
    func history(now: Date) -> ReferenceRequest {
        var query = historyTemplate(now: now)
        query.equityWatch = self
        return query
    }
    private func historyTemplate(now: Date) -> ReferenceRequest {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let end = ReferenceFormatting.day(now), start = ReferenceFormatting.day(calendar.date(byAdding: .day, value: -14, to: calendar.date(byAdding: .year, value: -5, to: now)!)!)
        if usesTushare {
            var query = ReferenceCatalog.table("history-" + quoteID, name + "历史走势", marketGroup == "HK" ? "hk_daily" : isETF ? "fund_daily" : "daily", fields: "ts_code,trade_date,close,pct_chg", params: ["ts_code": symbol, "limit": "2000", "start_date": start, "end_date": end])
            query.incremental = .init(closedDayZone: marketGroup == "HK" ? "Asia/Hong_Kong" : "Asia/Shanghai", closeHour: 18)
            return query
        }
        var params = ["symbol": symbol, "interval": "1day", "outputsize": "2000", "timezone": "America/New_York", "start_date": ReferenceFormatting.date(start), "end_date": ReferenceFormatting.date(end)]
        if !exchange.isEmpty { params["mic_code"] = exchange }
        return .init(id: "history-" + quoteID, title: name + "历史走势", vendor: .twelve, endpoint: "time_series", params: params, dateField: "datetime", kind: .series, incremental: .init(closedDayZone: "America/New_York", closeHour: 18))
    }
    func latestPoint(quote: ReferenceSnapshot?, history: [ReferenceHistoryPoint], now: Date = .now) -> ReferenceHistoryPoint? {
        let fallback = history.last
        guard let row = quote?.latest,
              row[usesTushare ? "ts_code" : "symbol"]?.text == symbol,
              let raw = row[self.quote.dateField]?.text,
              let value = row["close"]?.number, value.isFinite, value > 0 else { return fallback }
        let period = String(raw.prefix(10)).replacingOccurrences(of: "-", with: "")
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        guard period.count == 8, let date = formatter.date(from: period), formatter.string(from: date) == period,
              period <= ReferenceFormatting.day(now, format: "yyyyMMdd"),
              fallback == nil || period >= fallback!.period else { return fallback }
        return .init(period: period, date: date, value: value)
    }
    var valuation: ReferenceRequest? {
        guard market == "A" else { return nil }
        return ReferenceCatalog.table(quoteID + "-valuation", name, "daily_basic",
                                      fields: "ts_code,trade_date,pe_ttm,pb,dv_ttm", params: ["ts_code": symbol])
    }
    func dividendYield(in valuation: ReferenceSnapshot?) -> Double? {
        guard market == "A", let row = valuation?.latest, row["ts_code"]?.text == symbol,
              let value = row["dv_ttm"]?.number, value >= 0 else { return nil }
        return value
    }
    var fundamentals: [ReferenceRequest] {
        guard let valuation else { return [] }
        return [
            valuation,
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
    func watch() -> ReferenceWatch {
        ReferenceWatch(id: UUID(), name: name, symbol: symbol, market: market, exchange: exchange)
    }
    var marketLabel: String { market == "HK-ETF" ? "港股通 ETF" : market == "A-ETF" ? "A 股 ETF" : market == "US-ETF" ? "美股 ETF" : market == "HK" ? "港股通" : market == "A" ? "A 股" : "美股" }
}

enum ReferenceSearch {
    static func requests(_ query: String, market: String) -> [ReferenceRequest] {
        if market == "A" {
            return [ReferenceCatalog.table("stock-catalog", "A 股目录", "stock_basic", fields: "ts_code,name,exchange,market", params: ["list_status": "L", "limit": "10000"], date: "ts_code", lifetime: 86400, statusPolicy: .collection),
                ReferenceCatalog.table("etf-catalog", "ETF 目录", "etf_basic", fields: "ts_code,csname,extname,exchange", params: ["list_status": "L", "limit": "5000"], date: "ts_code", lifetime: 86400, statusPolicy: .collection)]
        }
        if market == "HK" {
            return ["SH_HK", "SZ_HK"].map { type in
                ReferenceCatalog.table("connect-catalog-" + type, "港股通目录", "stock_hsgt", fields: "ts_code,trade_date,type,name", params: ["type": type, "limit": "2000"], lifetime: 86400, statusPolicy: .latestDate)
            }
        }
        return [.init(id: "search-" + query, title: "美股目录搜索", vendor: .twelve, endpoint: "symbol_search", params: ["symbol": query, "outputsize": "50"], dateField: "symbol", kind: .search, lifetime: 300, statusPolicy: .collection)]
    }
    static func candidates(_ query: String, market: String, snapshots: [String: ReferenceSnapshot]) -> [ReferenceCandidate] {
        var found: [String: ReferenceCandidate] = [:]
        for request in requests(query, market: market) {
            let data = snapshots[request.id]
            let rows = market == "HK" ? data?.rows.filter { $0["trade_date"]?.text == data?.dataDate } ?? [] : data?.rows ?? []
            for row in rows {
                let candidate: ReferenceCandidate
                if market == "A" {
                    let etf = request.endpoint == "etf_basic"
                    guard let symbol = row["ts_code"]?.text, let name = row[etf ? "csname" : "name"]?.text,
                          symbol.localizedCaseInsensitiveContains(query) || name.localizedCaseInsensitiveContains(query) || row["extname"]?.text?.localizedCaseInsensitiveContains(query) == true else { continue }
                    candidate = .init(name: name, symbol: symbol, market: etf ? "A-ETF" : "A", exchange: row["exchange"]?.text ?? "")
                } else if market == "HK" {
                    guard row["type"]?.text == request.params["type"], let symbol = row["ts_code"]?.text, symbol.hasSuffix(".HK"), let name = row["name"]?.text,
                          symbol.localizedCaseInsensitiveContains(query) || name.localizedCaseInsensitiveContains(query) || numericMatch(query, symbol) else { continue }
                    candidate = .init(name: name, symbol: symbol, market: "HK", exchange: "HKEX")
                } else {
                    guard row["country"]?.text == "United States", row["currency"]?.text == "USD",
                          let type = row["instrument_type"]?.text, ["Common Stock", "ETF"].contains(type), let symbol = row["symbol"]?.text,
                          let name = row["instrument_name"]?.text, let mic = row["mic_code"]?.text, !mic.isEmpty else { continue }
                    candidate = .init(name: name, symbol: symbol, market: type == "ETF" ? "US-ETF" : "US", exchange: mic)
                }
                // Preserve the provider's first match for US listings. A later
                // secondary venue may have the same symbol but no daily data.
                if market != "US" || found[candidate.id] == nil { found[candidate.id] = candidate }
            }
        }
        return Array(found.values).sorted { lhs, rhs in
            let a = lhs.symbol.caseInsensitiveCompare(query) == .orderedSame || numericMatch(query, lhs.symbol)
            let b = rhs.symbol.caseInsensitiveCompare(query) == .orderedSame || numericMatch(query, rhs.symbol)
            return a != b ? a : lhs.symbol == rhs.symbol ? lhs.market < rhs.market : lhs.symbol < rhs.symbol
        }.prefix(50).map { $0 }
    }
    private static func numericMatch(_ query: String, _ symbol: String) -> Bool {
        guard !query.isEmpty, query.allSatisfy(\.isNumber), let code = Int(query), let numeric = Int(symbol.split(separator: ".").first ?? "") else { return false }
        return code == numeric
    }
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
    case month = "1月", quarter = "3月", halfYear = "半年", year = "1年", threeYears = "3年", fiveYears = "5年", yearToDate = "今年", all = "历史以来"
    var id: Self { self }
    case tenYears = "10年"
    static let cycles: [Self] = [.year, .threeYears, .fiveYears, .tenYears, .all]
    var months: Int? { switch self { case .month: 1; case .quarter: 3; case .halfYear: 6; case .year: 12; case .threeYears: 36; case .fiveYears: 60; case .tenYears: 120; case .yearToDate, .all: nil } }
    func start(endingAt latest: Date, now: Date = .now, marketTimeZone: TimeZone? = nil, monthly: Bool = false) -> Date {
        // Market date keys are represented at Beijing midnight throughout the
        // archive. Only the current-year lookup uses the exchange's clock.
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        if self == .all { return .distantPast }
        if self == .yearToDate {
            var marketCalendar = calendar
            if let marketTimeZone { marketCalendar.timeZone = marketTimeZone }
            return calendar.date(from: DateComponents(year: marketCalendar.component(.year, from: now), month: 1, day: 1))!
        }
        return calendar.date(byAdding: .month, value: monthly ? 1 - months! : -months!, to: latest)!
    }
}

struct ReferenceHistoryPoint: Identifiable, Equatable, Sendable {
    let period: String
    let date: Date
    let value: Double
    var id: String { period }
}

enum ReferenceHistoryComparison {
    static func baseline(latest: ReferenceHistoryPoint, history: [ReferenceHistoryPoint], range: ReferenceHistoryRange, now: Date = .now, marketTimeZone: TimeZone? = nil) -> ReferenceHistoryPoint? {
        if range == .all { return history.first }
        let target = range.start(endingAt: latest.date, now: now, marketTimeZone: marketTimeZone)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let oldest = calendar.date(byAdding: .day, value: -14, to: target)!
        // YTD starts at the previous year's final available close, not the
        // first closing price in January. Large gaps stay missing.
        return history.filter { point in
            point.value.isFinite && point.value > 0 && point.date >= oldest && point.date <= latest.date &&
                (range == .yearToDate ? point.date < target : point.date <= target)
        }.max { $0.date < $1.date }
    }
    static func percentage(latest: Double, selected: Double) -> Double? {
        guard latest.isFinite, selected.isFinite, selected != 0 else { return nil }
        let result = (latest - selected) / abs(selected) * 100
        return result.isFinite ? result : nil
    }
}

struct ReferenceHistorySeries: Sendable {
    var cycle: ReferenceCycle?
    let latest: ReferenceHistoryPoint?
    let returnBaseline: ReferenceHistoryPoint?
    let points: [ReferenceHistoryPoint]
    let recent: [ReferenceHistoryPoint]
    let comparison: [ReferencePEPoint]
    let percentiles: [ReferencePEPercentilePoint]
    let percentilePrices: [ReferencePEPercentilePricePoint]
    let dividendPrices: [ReferenceDividendPricePoint]
    let dividendPayments: [ReferenceDividendPayment]
    var rangeReturn: Double? { latest.flatMap { latest in returnBaseline.flatMap { ReferenceHistoryComparison.percentage(latest: latest.value, selected: $0.value) } } }
    static func price(_ archive: ReferenceCycleArchive, range: ReferenceHistoryRange,
                      zone: TimeZone?, now: Date = .now) -> Self {
        guard archive.covers(range), let latest = archive.daily.last else { return .empty }
        let start = range.start(endingAt: latest.date, now: now, marketTimeZone: zone)
        let prices = archive.daily.filter { $0.date >= start }
        let baseline = ReferenceHistoryComparison.baseline(latest: latest, history: archive.daily, range: range,
                                                           now: now, marketTimeZone: zone)
        return .init(cycle: archive.summaries[range] ?? ReferenceCycle(prices),
                     latest: latest, returnBaseline: baseline, points: prices, recent: [], comparison: [],
                     percentiles: [], percentilePrices: [], dividendPrices: [], dividendPayments: [])
    }
    static let empty = Self(latest: nil, returnBaseline: nil, points: [], recent: [], comparison: [], percentiles: [], percentilePrices: [], dividendPrices: [], dividendPayments: [])
    static func prepare(_ item: ReferenceHistory, snapshot: ReferenceSnapshot?, quote: ReferenceSnapshot? = nil, valuation: ReferenceSnapshot? = nil, percentileValuation: ReferenceSnapshot? = nil, dividendValuation: ReferenceSnapshot? = nil, payments: ReferenceSnapshot? = nil, range: ReferenceHistoryRange, now: Date = .now) -> Self {
        let points = item.points(in: snapshot, range: range, now: now)
        let all = item.isPriceInstrument ? item.points(in: snapshot, now: now, baselineBufferDays: 14) : points
        let quotePoint = item.isPriceInstrument ? item.points(in: quote, now: now).last : nil
        let latest = item.watch?.latestPoint(quote: quote, history: all, now: now) ?? [all.last, quotePoint].compactMap { $0 }.max { $0.date < $1.date }
        let baseline = item.isPriceInstrument ? latest.flatMap { ReferenceHistoryComparison.baseline(latest: $0, history: all, range: range, now: now, marketTimeZone: item.base.dailyMarket?.zone) } : nil
        let comparison = ReferencePEPoint.prepare(prices: points, valuation: valuation, symbol: item.watch?.symbol ?? item.base.params["ts_code"])
        let percentiles = item.watch.map { ReferencePEPercentilePoint.prepare(snapshot: percentileValuation, symbol: $0.symbol, range: range, now: now) } ?? []
        let samples = Dictionary(uniqueKeysWithValues: percentiles.map { ($0.period, $0) })
        let paired = points.compactMap { point -> ReferencePEPercentilePricePoint? in
            guard let sample = samples[point.period], point.value > 0 else { return nil }
            return .init(point: point, sample: sample)
        }
        let dividends = ReferenceDividendPricePoint.prepare(prices: points, valuation: dividendValuation, symbol: item.watch?.symbol)
        let paid = ReferenceDividendPayment.prepare(snapshot: payments, prices: dividends.map(\.point), symbol: item.watch?.symbol, now: now)
        return .init(cycle: item.watch == nil ? nil : ReferenceCycle(points), latest: latest, returnBaseline: baseline,
                     points: points, recent: Array(points.reversed().prefix(60)), comparison: comparison,
                     percentiles: percentiles, percentilePrices: paired, dividendPrices: dividends, dividendPayments: paid)
    }
}

struct ReferenceDividendPayment: Identifiable, Sendable {
    let period: String
    let date: Date
    let perShare: Double
    let point: ReferenceHistoryPoint?
    var id: String { period }
    static func prepare(snapshot: ReferenceSnapshot?, prices: [ReferenceHistoryPoint], symbol: String?, now: Date = .now) -> [Self] {
        guard let symbol, let first = prices.first, let last = prices.last else { return [] }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        let today = formatter.string(from: now)
        var records: [String: ReferenceRow] = [:]
        for row in snapshot?.rows ?? [] {
            guard row["ts_code"]?.text == symbol, row["div_proc"]?.text == "实施",
                  let period = row["pay_date"]?.text, let date = formatter.date(from: period), formatter.string(from: date) == period,
                  period <= today, date >= first.date, date <= last.date,
                  let amount = row["cash_div_tax"]?.number, amount.isFinite, amount > 0,
                  let report = row["end_date"]?.text, (row["ann_date"]?.text ?? "") <= today else { continue }
            let key = report + "|" + period
            if let prior = records[key], (prior["ann_date"]?.text ?? "") > (row["ann_date"]?.text ?? "") { continue }
            records[key] = row
        }
        var totals: [String: Double] = [:]
        for row in records.values { totals[row["pay_date"]!.text!, default: 0] += row["cash_div_tax"]!.number! }
        return totals.keys.sorted().compactMap { period in
            guard let amount = totals[period], amount.isFinite else { return nil }
            return .init(period: period, date: formatter.date(from: period)!, perShare: amount, point: prices.first { $0.period == period })
        }
    }
}

struct ReferenceDividendPricePoint: Identifiable, Sendable {
    let point: ReferenceHistoryPoint
    let yield: Double
    var id: String { point.period }

    static func prepare(prices: [ReferenceHistoryPoint], valuation: ReferenceSnapshot?, symbol: String?) -> [Self] {
        guard let symbol else { return [] }
        var values: [String: Double] = [:]
        for row in valuation?.rows ?? [] {
            guard row["ts_code"]?.text == symbol, let period = row["trade_date"]?.text,
                  let value = row["dv_ttm"]?.number, value.isFinite, value >= 0 else { continue }
            values[period] = value
        }
        return prices.compactMap { price in
            guard price.value.isFinite, price.value > 0, let value = values[price.period] else { return nil }
            return .init(point: price, yield: value)
        }
    }
}

struct ReferencePEPercentilePricePoint: Identifiable, Sendable {
    let point: ReferenceHistoryPoint
    let sample: ReferencePEPercentilePoint
    var id: String { point.period }
}

struct ReferencePEPercentilePoint: Identifiable, Sendable {
    let period: String
    let date: Date
    let pe: Double
    let percentile: Double
    let sampleCount: Int
    let sampleStart: String
    var id: String { period }

    static func prepare(snapshot: ReferenceSnapshot?, symbol: String, range: ReferenceHistoryRange, now: Date = .now) -> [Self] {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyyMMdd"; formatter.isLenient = false
        let upper = formatter.string(from: now)
        var values: [String: Double] = [:]
        for row in snapshot?.rows ?? [] {
            guard row["ts_code"]?.text == symbol, let period = row["trade_date"]?.text, period <= upper,
                  let pe = row["pe_ttm"]?.number, pe.isFinite, pe > 0,
                  let date = formatter.date(from: period), formatter.string(from: date) == period else { continue }
            values[period] = pe
        }
        let observations = values.keys.sorted().map { (period: $0, date: formatter.date(from: $0)!, pe: values[$0]!) }
        guard let latest = observations.last else { return [] }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
        let displayStart = range.start(endingAt: latest.date, now: now)
        let levels = Array(Set(observations.map(\.pe))).sorted()
        let ranks = Dictionary(uniqueKeysWithValues: levels.enumerated().map { ($0.element, $0.offset + 1) })
        var counts = Array(repeating: 0, count: levels.count + 1)
        func total(_ rank: Int) -> Int {
            var index = rank, result = 0
            while index > 0 { result += counts[index]; index -= index & -index }
            return result
        }
        var first = 0, result: [Self] = []
        for (index, observation) in observations.enumerated() {
            let cutoff = calendar.date(byAdding: .year, value: -5, to: observation.date)!
            while observations[first].date < cutoff {
                var rank = ranks[observations[first].pe]!
                while rank < counts.count { counts[rank] -= 1; rank += rank & -rank }
                first += 1
            }
            let rank = ranks[observation.pe]!
            var insertion = rank
            while insertion < counts.count { counts[insertion] += 1; insertion += insertion & -insertion }
            let lower = total(rank - 1), equal = total(rank) - lower, count = index - first + 1
            // Midrank handles ties; counts contain only observations available
            // on this date, so future PE values cannot affect its percentile.
            let percentile = (Double(lower) + Double(equal) / 2) / Double(count) * 100
            if observation.date >= displayStart {
                result.append(.init(period: observation.period, date: observation.date, pe: observation.pe,
                    percentile: percentile, sampleCount: count, sampleStart: observations[first].period))
            }
        }
        return result
    }
}

struct ReferencePEPoint: Identifiable, Sendable {
    let point: ReferenceHistoryPoint
    let pe: Double
    let indexedPrice: Double
    let indexedPE: Double
    var id: String { point.period }

    static func prepare(prices: [ReferenceHistoryPoint], valuation: ReferenceSnapshot?, symbol: String?) -> [Self] {
        guard let symbol else { return [] }
        var values: [String: Double] = [:]
        for row in valuation?.rows ?? [] {
            guard row["ts_code"]?.text == symbol, let period = row["trade_date"]?.text,
                  let pe = row["pe_ttm"]?.number, pe.isFinite, pe > 0 else { continue }
            values[period] = pe
        }
        let paired = prices.filter { $0.value.isFinite && $0.value > 0 && values[$0.period] != nil }
        guard let first = paired.first, let firstPE = values[first.period] else { return [] }
        return paired.compactMap { price in
            let pe = values[price.period]!, indexedPrice = price.value / first.value * 100, indexedPE = pe / firstPE * 100
            guard indexedPrice.isFinite, indexedPE.isFinite else { return nil }
            return .init(point: price, pe: pe, indexedPrice: indexedPrice, indexedPE: indexedPE)
        }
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
    var watch: ReferenceWatch?
    var id: String { base.id + "-" + field }
    var supportsAllHistory: Bool { base.vendor == .tushare && base.endpoint == "margin" }
    var defaultRange: ReferenceHistoryRange { supportsAllHistory ? .all : isPriceInstrument ? .yearToDate : .year }
    var ranges: [ReferenceHistoryRange] {
        if watch != nil { return [.yearToDate, .month, .quarter, .halfYear] + ReferenceHistoryRange.cycles }
        if supportsAllHistory { return [.all, .month, .quarter, .halfYear, .year, .threeYears, .fiveYears] }
        if isPriceInstrument { return [.yearToDate, .month, .quarter, .halfYear, .year, .threeYears, .fiveYears] }
        return monthly ? [.year, .threeYears, .fiveYears] : [.month, .quarter, .halfYear, .year, .threeYears, .fiveYears]
    }
    var isPriceInstrument: Bool { watch != nil || base.endpoint == "index_daily" || base.endpoint == "index_global" }
    var detailRequests: [ReferenceRequest] {
        (isPriceInstrument ? [watch?.quote ?? base] : []) + [request()] + [peRequest(), percentileRequest(), dividendRequest(), dividendPaymentsRequest].compactMap { $0 }
    }
    var dividendPaymentsRequest: ReferenceRequest? {
        guard let watch, watch.market == "A" else { return nil }
        // Corporate-action records may be revised after announcement. Refresh
        // this small collection daily; do not treat it as append-only candles.
        return ReferenceCatalog.table("dividend-payments-" + watch.quoteID, title + "已实施派息记录", "dividend",
            fields: "ts_code,end_date,ann_date,div_proc,pay_date,cash_div_tax",
            params: ["ts_code": watch.symbol, "div_proc": "实施", "limit": "2000"], date: "end_date", lifetime: 86400, statusPolicy: .collection)
    }
    func dividendRequest(now: Date = .now) -> ReferenceRequest? {
        guard let watch, watch.market == "A" else { return nil }
        var request = ReferenceCatalog.table("history-dividend-yield-" + watch.quoteID, title + " 股息率 TTM 历史", "daily_basic",
            fields: "ts_code,trade_date,dv_ttm", params: watch.history(now: now).params)
        request.incremental = .init(closedDayZone: "Asia/Shanghai", closeHour: 18)
        return request
    }
    func percentileRequest(now: Date = .now) -> ReferenceRequest? {
        guard let watch, watch.market == "A" else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // Ten years supplies the five-year reference window for every point
        // shown in the five-year chart, without changing existing PE caches.
        var request = ReferenceCatalog.table("history-pe-percentile-" + watch.quoteID, title + " PE 百分位样本", "daily_basic",
            fields: "ts_code,trade_date,pe_ttm", params: ["ts_code": watch.symbol, "limit": "4000",
            "start_date": ReferenceFormatting.day(calendar.date(byAdding: .year, value: -10, to: now)!), "end_date": ReferenceFormatting.day(now)])
        request.incremental = .init(closedDayZone: "Asia/Shanghai", closeHour: 18)
        return request
    }
    func peRequest(now: Date = .now) -> ReferenceRequest? {
        let symbol: String, endpoint: String, key: String
        if let watch {
            guard watch.market == "A" else { return nil }
            symbol = watch.symbol; endpoint = "daily_basic"; key = watch.quoteID
        } else {
            guard base.endpoint == "index_daily", let code = base.params["ts_code"] else { return nil }
            symbol = code; endpoint = "index_dailybasic"; key = base.id
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var request = ReferenceCatalog.table("history-pe-" + key, title + " PE TTM 历史", endpoint,
            fields: "ts_code,trade_date,pe_ttm", params: ["ts_code": symbol, "limit": "2000",
            "start_date": ReferenceFormatting.day(calendar.date(byAdding: .year, value: -5, to: now)!), "end_date": ReferenceFormatting.day(now)])
        request.incremental = .init(closedDayZone: "Asia/Shanghai", closeHour: 18)
        return request
    }

    func request(now: Date = .now) -> ReferenceRequest {
        if let watch { return watch.history(now: now) }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let fiveYears = calendar.date(byAdding: .year, value: -5, to: now)!
        let start = supportsAllHistory ? calendar.date(from: DateComponents(year: 2010, month: 1, day: 1))! : ["index_daily", "index_global"].contains(base.endpoint) ? calendar.date(byAdding: .day, value: -14, to: fiveYears)! : fiveYears
        let isMacro = Self.domestic.contains { $0.base.id == base.id }
        let market = base.vendor == .twelve ? (base.id == "gold" ? ReferenceTradingMarket.spotGold : ReferenceTradingMarket.foreignExchange) : base.dailyMarket
        let cache = ReferenceHistoryCache(closedDayZone: isMacro ? nil : market?.zone.identifier ?? (base.id == "yields" || zone == "美东交易日" ? "America/New_York" : "Asia/Shanghai"),
            closeHour: market?.publicationHour ?? 18, closeMinute: market?.publicationMinute ?? 0, publishedLoans: base.id == "newLoans")
        if base.vendor == .chinaBond {
            var params = base.params
            params["startDate"] = ReferenceFormatting.day(start, format: "yyyy-MM-dd"); params["endDate"] = ReferenceFormatting.day(now, format: "yyyy-MM-dd")
            return .init(id: "history-" + base.id, title: title + "历史走势", vendor: .chinaBond, endpoint: base.endpoint,
                         params: params, fields: base.fields, dateField: base.dateField, kind: .chinaYield, lifetime: base.lifetime, incremental: cache)
        }
        if base.vendor == .twelve {
            return .init(id: "history-" + base.id, title: title + "历史走势", vendor: .twelve, endpoint: "time_series",
                         params: ["symbol": base.params["symbol"]!, "interval": "1day", "outputsize": "2000",
                                  "timezone": market!.zone.identifier,
                                  "start_date": ReferenceFormatting.day(start, format: "yyyy-MM-dd"), "end_date": ReferenceFormatting.day(now, format: "yyyy-MM-dd")],
                         dateField: "datetime", kind: .series, lifetime: 1800, incremental: cache)
        }
        var params = base.params
        params["limit"] = supportsAllHistory ? "4000" : base.id == "newLoans" ? "100" : "2000"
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

    func points(in snapshot: ReferenceSnapshot?, range: ReferenceHistoryRange = .fiveYears, now: Date = .now, baselineBufferDays: Int = 0) -> [ReferenceHistoryPoint] {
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
                if let watch, watch.usesTushare, row["ts_code"]?.text != watch.symbol { continue }
                if let exchange = base.params["exchange_id"], row["exchange_id"]?.text != exchange { continue }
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
        if range == .all { return all }
        let rangeStart = range.start(endingAt: latest.date, now: now, marketTimeZone: base.dailyMarket?.zone, monthly: monthly)
        let start = calendar.date(byAdding: .day, value: -baselineBufferDays, to: rangeStart)!
        return all.filter { $0.date >= start }
    }

    static func index(_ index: ReferenceIndex) -> Self {
        .init(title: index.name, unit: "点", base: index.request, field: "close", positiveOnly: true, zone: index.market == "A" ? "北京交易日" : "美东交易日")
    }
    static func stock(_ stock: ReferenceWatch) -> Self {
        .init(title: stock.displayName, unit: stock.currency, base: stock.history, field: "close", positiveOnly: true,
              zone: stock.marketGroup == "A" ? "北京交易日" : stock.marketGroup == "HK" ? "香港交易日" : "美东交易日", watch: stock)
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
    static let marginBalance = Self(title: "沪市融资融券余额", unit: "亿元", base: ReferenceCatalog.market.first { $0.id == "margin" }!, field: "rzrqye", multiplier: 1e-8, zone: "北京交易日")
    static func turnover(_ id: String) -> Self {
        let base = ReferenceCatalog.market.first { $0.id == id }!
        return .init(title: id == "marketSH" ? "沪市成交额" : "深市成交额", unit: "亿元", base: base, field: "amount", positiveOnly: true, zone: "北京交易日")
    }
    static let exchangeRate = Self(title: "美元 / 在岸人民币", unit: "人民币/美元", base: ReferenceCatalog.fx("USD/CNY"), field: "close", positiveOnly: true, zone: "日线收盘汇率", digits: 4)
}


// Rebuild a complete window when the anchor date changes. Appending a newly
// adjusted close to yesterday's factors would corrupt ex-dividend returns.
struct ReferenceCycle: Sendable {
    typealias Point = ReferenceHistoryPoint
    let high: Point
    let low: Point
    let latest: Point
    let first: Point
    let spark: [Point]
    var drawdown: Double? { ReferenceHistoryComparison.percentage(latest: latest.value, selected: high.value) }
    var rebound: Double? { ReferenceHistoryComparison.percentage(latest: latest.value, selected: low.value) }
    var position: Double? {
        guard high.value > low.value else { return nil }
        return (latest.value - low.value) / (high.value - low.value) * 100
    }

    init?(_ points: [Point]) {
        guard let start = points.first, let end = points.last else { return nil }
        first = start; latest = end
        let top = points.reduce(start) { $0.value > $1.value ? $0 : $1 }
        let bottom = points.reduce(start) { $0.value < $1.value ? $0 : $1 }
        high = top; low = bottom
        let step = max(1, points.count / 72)
        spark = points.enumerated().compactMap { index, point in
            index % step == 0 || point == top || point == bottom || point == end ? point : nil
        }
    }
}

struct ReferenceCycleArchive: Sendable {
    typealias Point = ReferenceHistoryPoint
    let daily: [Point]
    let summaries: [ReferenceHistoryRange: ReferenceCycle]
    let complete: Bool
    let fetchedAt: Date
    let source: String
    static var calendar: Calendar {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }

    // Both selectors use the same paged history. Only the two longest ranges
    // require fetching anything beyond the initial five-year snapshot.
    static func requiredRange(chart: ReferenceHistoryRange, analysis: ReferenceHistoryRange) -> ReferenceHistoryRange {
        if chart == .all || analysis == .all { return .all }
        if chart == .tenYears || analysis == .tenYears { return .tenYears }
        return .fiveYears
    }

    func covers(_ range: ReferenceHistoryRange) -> Bool {
        (range != .tenYears && range != .all) || summaries[range] != nil
    }

    init(points: [Point], fetchedAt: Date, source: String, complete: Bool = false) {
        self.fetchedAt = fetchedAt; self.source = source; self.complete = complete
        daily = points
        var values: [ReferenceHistoryRange: ReferenceCycle] = [:]
        if let latest = points.last, let first = points.first {
            for range in ReferenceHistoryRange.cycles {
                let start = range.start(endingAt: latest.date)
                if !complete && (range == .all || (range == .tenYears && first.date > start)) { continue }
                values[range] = ReferenceCycle(points.filter { $0.date >= start })
            }
        }
        summaries = values
    }

    // Every older page ends on a known trading day. Some providers normalize
    // adjustment factors to that page's last close. Rebase before joining.
    func extending(_ page: [(String, Double)], stock: ReferenceWatch, from: String) throws -> Self {
        guard let anchor = daily.first else { throw ReferenceFailure.empty(stock.name) }
        let snapshot = try ForwardDailySeries.build(page, watch: stock, source: source, from: from, through: anchor.period)
        let points = ReferenceHistory.stock(stock).points(in: snapshot, range: .all)
        guard let overlap = points.last, overlap.period == anchor.period, points.count == page.count else {
            throw ReferenceFailure.invalid("历史分页缺少衔接交易日，无法校准复权价格。")
        }
        let ratio = anchor.value / overlap.value
        let earlier = try points.dropLast().map { point in
            let price = point.value * ratio
            guard price > 0, price.isFinite else { throw ReferenceFailure.malformed(source) }
            return Point(period: point.period, date: point.date, value: price)
        }
        return Self(points: earlier + daily, fetchedAt: fetchedAt, source: source, complete: earlier.isEmpty)
    }
}

enum ForwardDailySeries {
    static func build(_ values: [(String, Double)], watch: ReferenceWatch, source: String,
                      from: String, through: String, now: Date = .now) throws -> ReferenceSnapshot {
        var rows: [ReferenceRow] = []
        var previous: Double?
        var last = ""
        for (day, price) in values.sorted(by: { $0.0 < $1.0 }) {
            guard day.count == 8, day.allSatisfy(\.isNumber), day >= from, day <= through, day > last,
                  price.isFinite, price > 0 else { throw ReferenceFailure.malformed(source) }
            let change: ReferenceValue = previous.map { .number((price / $0 - 1) * 100) } ?? .null
            let row: ReferenceRow = watch.usesTushare
                ? ["trade_date": .text(day), "ts_code": .text(watch.symbol), "close": .number(price), "pct_chg": change]
                : ["datetime": .text(ReferenceFormatting.date(day)), "symbol": .text(watch.symbol), "close": .number(price), "percent_change": change]
            rows.append(row)
            previous = price
            last = day
        }
        guard !rows.isEmpty else { throw ReferenceFailure.empty(watch.name) }
        return .init(rows: rows, fetchedAt: now, source: source, dateField: watch.quote.dateField)
    }

    static func adjusted(prices: [ReferenceRow], factors: [ReferenceRow], hongKong: Bool) throws -> [(String, Double)] {
        var index: [String: Double] = [:]
        for row in factors {
            guard let day = row["trade_date"]?.text, let factor = row["adj_factor"]?.number, factor > 0,
                  factor.isFinite, index.updateValue(factor, forKey: day) == nil else { throw ReferenceFailure.malformed("复权因子") }
        }
        guard let last = prices.compactMap({ $0["trade_date"]?.text }).max(), let anchor = index[last] else {
            throw ReferenceFailure.empty("复权因子")
        }
        return try prices.map { row in
            guard let day = row["trade_date"]?.text, let value = row["close"]?.number, let factor = index[day] else {
                throw ReferenceFailure.invalid("交易日缺少收盘价或复权因子。")
            }
            return (day, value * factor / (hongKong ? 1 : anchor))
        }
    }
}
