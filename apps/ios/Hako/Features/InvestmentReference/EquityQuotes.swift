import Foundation

extension ReferenceWatch {
    func dividendValuation(_ settings: EquitySettings) -> ReferenceRequest? {
        guard market == "A", settings.provider(EquityInstrument(self)) == "tushare" else { return nil }
        return valuation
    }
}

extension EquityInstrument {
    init(_ watch: ReferenceWatch) {
        let item = FinanceMonitorInstrument(watch)
        self.init(market: item.market, symbol: item.symbol, exchange: item.exchange,
                  currency: item.currency, assetType: item.assetType)
    }
}

@MainActor protocol ForwardDailyProvider {
    var source: String { get }
    func prices(_ watch: ReferenceWatch, from: String, through: String) async throws -> [(String, Double)]
}

@MainActor enum ForwardDailyProviders {
    static func selected(for watch: ReferenceWatch, settings: EquitySettings, client: EquityClient) throws -> any ForwardDailyProvider {
        switch settings.provider(EquityInstrument(watch)) {
        case "longbridge": return client
        case "tushare": return RegionalDailyProvider(vendor: .tushare)
        case "twelve": return RegionalDailyProvider(vendor: .twelve)
        default: throw ReferenceFailure.configuration
        }
    }
}

extension EquityClient: ForwardDailyProvider {
    var source: String { "长桥 · 前复权" }
    func prices(_ watch: ReferenceWatch, from: String, through: String) async throws -> [(String, Double)] {
        let bars = try await longbridge(EquityInstrument(watch), kind: .forward,
                                        from: ReferenceFormatting.date(from), through: ReferenceFormatting.date(through))
        return try bars.map { bar in
            guard let value = Double(bar.price) else { throw ReferenceFailure.malformed(source) }
            return (bar.date.replacingOccurrences(of: "-", with: ""), value)
        }
    }
}

@MainActor struct RegionalDailyProvider: ForwardDailyProvider {
    let vendor: ReferenceVendor
    var source: String { vendor == .twelve ? "Twelve Data · 前复权" : "Tushare Pro · 前复权" }
    func prices(_ watch: ReferenceWatch, from: String, through: String) async throws -> [(String, Double)] {
        let provider = ReferenceProvider(configuration: try .load()) { request, secret in
            try await MarketAPIRequestContext.$reason.withValue("金融数据 · 前复权日线") {
                try await HTTPTransport.data(for: request, source: .investmentReference, secrets: [secret], logBody: false)
            }
        }
        guard let credential = vendor.credentialKey else { throw ReferenceFailure.configuration }
        let key = try HakoTokens.read(credential)
        if vendor == .twelve {
            var query = watch.history
            query.params["adjust"] = "all"
            query.params["start_date"] = ReferenceFormatting.date(from)
            query.params["end_date"] = ReferenceFormatting.date(through)
            let data = try await provider.fetch(query, key: key)
            return try data.rows.map { row in
                guard let date = row["datetime"]?.text, let value = row["close"]?.number else { throw ReferenceFailure.malformed(source) }
                return (date.replacingOccurrences(of: "-", with: ""), value)
            }
        }
        let params = ["ts_code": watch.symbol, "start_date": from, "end_date": through, "limit": "2000"]
        func table(_ api: String, _ fields: String) async throws -> [ReferenceRow] {
            let query = ReferenceCatalog.table(watch.history.id, watch.name, api, fields: fields, params: params)
            let snapshot = try await provider.fetch(query, key: key)
            guard snapshot.rows.count < 2000 else { throw ReferenceFailure.malformed(api) }
            return snapshot.rows
        }
        if watch.marketGroup == "HK" {
            let rows = try await table("hk_daily_adj", "ts_code,trade_date,close,adj_factor")
            return try ForwardDailySeries.adjusted(prices: rows, factors: rows, hongKong: true)
        }
        let rows = try await table(watch.isETF ? "fund_daily" : "daily", "ts_code,trade_date,close")
        let factors = try await table(watch.isETF ? "fund_adj" : "adj_factor", "ts_code,trade_date,adj_factor")
        return try ForwardDailySeries.adjusted(prices: rows, factors: factors, hongKong: false)
    }
}
