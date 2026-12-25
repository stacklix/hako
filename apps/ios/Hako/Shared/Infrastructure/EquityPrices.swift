import Foundation

struct EquityInstrument: Sendable {
    let market, symbol, exchange, currency, assetType: String

    var longbridgeSymbol: String? {
        guard ["stock", "etf"].contains(assetType) else { return nil }
        let raw = symbol.uppercased()
        switch (market, currency) {
        case ("CN_A", "CNY"):
            guard let suffix = ["SH":"SH", "SSE":"SH", "XSHG":"SH", "SZ":"SZ", "SZSE":"SZ", "XSHE":"SZ"][exchange.uppercased()] else { return nil }
            let code = raw.hasSuffix("." + suffix) ? String(raw.dropLast(3)) : raw
            guard code.range(of: #"^[0-9]{6}$"#, options: .regularExpression) != nil else { return nil }
            return code + "." + suffix
        case ("HK", "HKD"):
            let code = raw.hasSuffix(".HK") ? String(raw.dropLast(3)) : raw
            guard code.range(of: #"^[0-9]{1,5}$"#, options: .regularExpression) != nil,
                  let number = Int(code), number > 0 else { return nil }
            return "\(number).HK"
        case ("US", "USD"):
            let code = raw.hasSuffix(".US") ? String(raw.dropLast(3)) : raw
            guard code.range(of: #"^[A-Z][A-Z0-9.-]{0,23}$"#, options: .regularExpression) != nil else { return nil }
            return code + ".US"
        default: return nil
        }
    }
}

struct EquitySettings: Equatable, Sendable {
    typealias Group = (id: String, title: String, alternativeID: String, alternativeTitle: String)
    static let groups: [Group] = [
        ("CN_A", "A 股", "tushare", "Tushare Pro"),
        ("HK", "港股", "tushare", "Tushare Pro"),
        ("US", "美股", "twelve", "Twelve Data"),
        ("ETF", "ETF", "regional", "按上市市场")
    ]
    private static let key = "investment.equityProviders"
    var providers: [String: String]

    init(defaults: UserDefaults = .standard) {
        let saved = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        providers = Dictionary(uniqueKeysWithValues: Self.groups.map {
            ($0.id, saved[$0.id] == $0.alternativeID ? $0.alternativeID : "longbridge")
        })
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(providers, forKey: Self.key)
    }

    func provider(_ instrument: EquityInstrument) -> String {
        let group = instrument.assetType == "etf" ? "ETF" : instrument.market
        let provider = providers[group] ?? "longbridge"
        return provider == "regional" ? (instrument.market == "US" ? "twelve" : "tushare") : provider
    }
}

struct EquityBar {
    let date: String
    let price: String
    var observedAt: String?
}

struct LongbridgePrices {
    enum Kind { case latest, dailyClose, forward }
    enum Failure: LocalizedError {
        case malformed, unsupported
        var errorDescription: String? {
            switch self {
            case .malformed: "长桥报价与请求不匹配，或返回了无效日期和价格。"
            case .unsupported: "长桥不支持该标的或交易所，请核对代码或切换提供商。"
            }
        }
    }
    struct Quote: Decodable {
        let symbol, last_done: String
        let timestamp: Timestamp
        let trade_status: Int
    }
    struct Timestamp: Decodable {
        let date: Date
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            guard let seconds = (try? value.decode(Int64.self)) ?? (try? value.decode(String.self)).flatMap(Int64.init),
                  seconds > 0 else { throw Failure.malformed }
            date = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
    }
    struct QuoteList: Decodable { let secu_quote: [Quote] }
    struct Candle: Decodable { let timestamp: Timestamp; let close: String }
    struct History: Decodable { let symbol: String; let candlesticks: [Candle] }
    enum Operation: String {
        case latest = "/v1/quote/quotes", history = "/v1/quote/history-candlesticks"
        case indicators = "/v1/quote/calc-indexes"
    }

    static func dividendYields(symbols: Set<String>,
                               send: (Operation, [String: Any]) async throws -> Data) async throws -> [String: Double] {
        struct Index: Decodable { let symbol: String; let dividend_ratio_ttm: String? }
        struct Response: Decodable { let security_calc_index: [Index] }
        let ordered = symbols.sorted()
        var result: [String: Double] = [:]
        for start in stride(from: 0, to: ordered.count, by: 500) {
            try Task.checkCancellation()
            let batch = Array(ordered[start...].prefix(500))
            // CalcIndex 14 is the trailing twelve-month yield in percentage points.
            let data = try await send(.indicators, ["symbols": batch, "calc_index": [14]])
            let rows = try JSONDecoder().decode(Response.self, from: data).security_calc_index
            var pending = Set(batch)
            for row in rows {
                guard pending.remove(row.symbol) != nil else { throw Failure.malformed }
                if let raw = row.dividend_ratio_ttm, let value = Double(raw), value.isFinite, value >= 0 {
                    result[row.symbol] = value
                }
            }
        }
        return result
    }

    static func valid(_ price: String) -> Bool {
        price.range(of: #"^[0-9]{1,18}(\.[0-9]{1,12})?$"#, options: .regularExpression) != nil &&
            (Double(price) ?? 0) > 0
    }

    static func read(_ instrument: EquityInstrument, kind: Kind, from: String = "", through: String = "",
                     send: (Operation, [String: Any]) async throws -> Data) async throws -> [EquityBar] {
        guard let symbol = instrument.longbridgeSymbol else { throw Failure.unsupported }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: instrument.market == "US" ? "America/New_York" :
                                        instrument.market == "HK" ? "Asia/Hong_Kong" : "Asia/Shanghai")!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let decoder = JSONDecoder()
        if kind == .latest {
            let data = try await send(.latest, ["symbol": [symbol]])
            guard let quotes = try? decoder.decode(QuoteList.self, from: data).secu_quote,
                  quotes.count == 1, let quote = quotes.first, quote.symbol == symbol else { throw Failure.malformed }
            guard quote.trade_status == 0 else { return [] }
            let time = quote.timestamp.date
            guard time <= Date.now.addingTimeInterval(120), valid(quote.last_done) else { throw Failure.malformed }
            return [EquityBar(date: formatter.string(from: time), price: quote.last_done,
                              observedAt: ISO8601DateFormatter().string(from: time))]
        }
        guard var start = formatter.date(from: from), let last = formatter.date(from: through),
              formatter.string(from: start) == from, formatter.string(from: last) == through, start <= last else { throw Failure.malformed }
        var prices: [String: String] = [:]
        while start <= last {
            try Task.checkCancellation()
            // Limit each request to 900 calendar days for the 1,000-candle API limit.
            let end = min(last, calendar.date(byAdding: .day, value: 899, to: start)!)
            let lower = formatter.string(from: start), upper = formatter.string(from: end)
            let data = try await send(.history, [
                "symbol": symbol, "period": 1000, "adjust_type": kind == .forward ? 1 : 0,
                "query_type": 2, "trade_session": 0,
                "date_request": ["start_date": lower.replacingOccurrences(of: "-", with: ""),
                                 "end_date": upper.replacingOccurrences(of: "-", with: "")]
            ])
            guard let history = try? decoder.decode(History.self, from: data), history.symbol == symbol else { throw Failure.malformed }
            for bar in history.candlesticks {
                let day = formatter.string(from: bar.timestamp.date)
                guard (lower...upper).contains(day), valid(bar.close),
                      prices[day] == nil || prices[day] == bar.close else { throw Failure.malformed }
                prices[day] = bar.close
            }
            start = calendar.date(byAdding: .day, value: 1, to: end)!
        }
        return prices.sorted { $0.key < $1.key }.map { EquityBar(date: $0.key, price: $0.value) }
    }
}
