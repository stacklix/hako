import Foundation

/// Both the page and the assistant resolve daily prices through ForwardDailyProviders.
@MainActor struct FinanceMarketDataService {
    var settings = EquitySettings()

    func query(_ args: [String: Any]) async throws -> FinanceDataDataset {
        guard args["provider"] == nil, args["endpoint"] == nil,
              let market = args["market"] as? String, ["CN_A", "HK", "US"].contains(market), let symbol = args["symbol"] as? String,
              !symbol.isEmpty, symbol.count <= 40, let exchange = args["exchange"] as? String,
              let kind = args["kind"] as? String, ["latest", "daily"].contains(kind) else { throw FinanceDataError("请核对市场、代码、交易所和行情类型，数据源由应用配置决定。") }
        let asset = args["asset_type"] as? String ?? "stock"
        guard ["stock", "etf"].contains(asset) else { throw FinanceDataError("仅支持股票或 ETF。") }
        let instrument = EquityInstrument(market: market, symbol: symbol, exchange: exchange,
            currency: market == "CN_A" ? "CNY" : market == "HK" ? "HKD" : "USD", assetType: asset)
        guard let canonical = instrument.longbridgeSymbol else { throw FinanceDataError("代码与市场或交易所不匹配。") }
        let group = market == "CN_A" ? "A" : market
        let watch = ReferenceWatch(id: UUID(), name: symbol, symbol: market == "US" ? symbol.uppercased() : canonical,
            market: group + (asset == "etf" ? "-ETF" : ""), exchange: exchange)
        let client = EquityClient(source: .investmentReference)
        let providerID = settings.provider(instrument)
        if kind == "latest", providerID == "longbridge" {
            let bars = try await MarketAPIRequestContext.$reason.withValue("数据助手 · 最新行情") {
                try await client.longbridge(instrument, kind: .latest)
            }
            return .init(title: symbol + "最新行情", source: "长桥 · 最新报价", fetchedAt: .now, dateField: "date",
                rows: bars.map { ["symbol": .text(symbol), "date": .text($0.date), "price": .text($0.price), "observed_at": $0.observedAt.map(ReferenceValue.text) ?? .null] },
                notice: "使用配置所选行情提供商。以报价时间与市场状态判断时效。")
        }
        let from: String, through: String
        if kind == "daily" {
            guard let first = args["from"] as? String, let last = args["through"] as? String,
                  FinanceDataDate.valid(first), FinanceDataDate.valid(last) else { throw FinanceDataError("日线查询需要有效的 from 和 through 日期。") }
            from = first.replacingOccurrences(of: "-", with: ""); through = last.replacingOccurrences(of: "-", with: "")
            guard from <= through else { throw FinanceDataError("开始日期不能晚于结束日期。") }
        } else {
            through = ReferenceFormatting.day(.now)
            from = ReferenceFormatting.day(Calendar.current.date(byAdding: .month, value: -1, to: .now)!)
        }
        let provider = try ForwardDailyProviders.selected(for: watch, settings: settings, client: client)
        let values = try await MarketAPIRequestContext.$reason.withValue("数据助手 · 前复权日线") {
            try await provider.prices(watch, from: from, through: through)
        }
        let ordered = values.sorted { $0.0 < $1.0 }
        let chosen = kind == "latest" ? Array(ordered.suffix(1)) : ordered
        return .init(title: symbol + (kind == "latest" ? "最新已公布收盘" : "历史日线"), source: provider.source, fetchedAt: .now,
            dateField: "date", rows: chosen.map { ["symbol": .text(symbol), "date": .text($0.0), "price": .number($0.1)] },
            notice: "使用配置所选行情提供商的前复权日线；日线收盘价格不等于盘中实时成交价。")
    }
}
