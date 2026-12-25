import Foundation

@main enum EquityPricesTests {
    static func main() async throws {
        let domain = "test.equity." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let hk = EquityInstrument(market: "HK", symbol: "00700.HK", exchange: "HK", currency: "HKD", assetType: "stock")
        let cn = EquityInstrument(market: "CN_A", symbol: "600519.SH", exchange: "SH", currency: "CNY", assetType: "stock")
        let us = EquityInstrument(market: "US", symbol: "AAPL", exchange: "XNAS", currency: "USD", assetType: "stock")
        let funds = [
            EquityInstrument(market: "CN_A", symbol: "510300", exchange: "XSHG", currency: "CNY", assetType: "etf"),
            EquityInstrument(market: "HK", symbol: "02800.HK", exchange: "HK", currency: "HKD", assetType: "etf"),
            EquityInstrument(market: "US", symbol: "SPY.US", exchange: "US", currency: "USD", assetType: "etf")
        ]
        var settings = EquitySettings(defaults: defaults)
        let assets = [cn, hk, us] + funds
        precondition(settings.providers.count == 4 && assets.allSatisfy { settings.provider($0) == "longbridge" })
        precondition(assets.map(\.longbridgeSymbol) == ["600519.SH", "700.HK", "AAPL.US", "510300.SH", "2800.HK", "SPY.US"])
        settings.providers["US"] = "twelve"
        precondition(settings.provider(us) == "twelve" && settings.provider(funds[2]) == "longbridge")
        settings.providers["ETF"] = "regional"
        settings.save(defaults: defaults)
        let restored = EquitySettings(defaults: defaults)
        precondition(restored == settings && restored.provider(hk) == "longbridge")
        precondition(funds.map { restored.provider($0) } == ["tushare", "tushare", "twelve"])
        let invalid = EquityInstrument(market: "CN_A", symbol: "600519.SH", exchange: "XSHE", currency: "CNY", assetType: "stock")
        precondition(invalid.longbridgeSymbol == nil)
        let latest = try await LongbridgePrices.read(us, kind: .latest) { op, body in
            precondition(op == .latest && body["symbol"] as? [String] == ["AAPL.US"])
            return Data(#"{"secu_quote":[{"symbol":"AAPL.US","last_done":"90.00","trade_status":0,"timestamp":"1735862400"}]}"#.utf8)
        }
        precondition(latest.first?.price == "90.00" && latest.first?.date == "2025-01-02")
        let yields = try await LongbridgePrices.dividendYields(symbols: ["AAPL.US", "700.HK", "SPY.US", "600519.SH", "2800.HK"]) { op, body in
            precondition(op.rawValue == "/v1/quote/calc-indexes" && body["calc_index"] as? [Int] == [14])
            precondition(body["symbols"] as? [String] == ["2800.HK","600519.SH","700.HK","AAPL.US","SPY.US"])
            return Data(#"{"security_calc_index":[{"symbol":"700.HK","dividend_ratio_ttm":"4.85"},{"symbol":"SPY.US","dividend_ratio_ttm":"0"},{"symbol":"AAPL.US","dividend_ratio_ttm":""},{"symbol":"600519.SH","dividend_ratio_ttm":"-1"},{"symbol":"2800.HK","dividend_ratio_ttm":"NaN"}]}"#.utf8)
        }
        precondition(yields == ["700.HK": 4.85, "SPY.US": 0])
        var sizes: [Int] = []
        _ = try await LongbridgePrices.dividendYields(symbols: Set((0...500).map { "S\($0).US" })) { _, body in
            sizes.append((body["symbols"] as! [String]).count)
            return Data(#"{"security_calc_index":[]}"#.utf8)
        }
        precondition(sizes == [500, 1])
        do {
            _ = try await LongbridgePrices.dividendYields(symbols: ["700.HK"]) { _, _ in
                Data(#"{"security_calc_index":[{"symbol":"AAPL.US","dividend_ratio_ttm":"3.2"}]}"#.utf8)
            }
            preconditionFailure("Unexpected dividend symbol")
        } catch LongbridgePrices.Failure.malformed {}
        for kind in [LongbridgePrices.Kind.dailyClose, .forward] {
            var pages = 0
            let rows = try await LongbridgePrices.read(hk, kind: kind, from: "2022-01-01", through: "2025-01-03") { op, body in
                precondition(op == .history && body["adjust_type"] as? Int == (kind == .forward ? 1 : 0))
                pages += 1
                if pages == 1 { return Data(#"{"symbol":"700.HK","candlesticks":[]}"#.utf8) }
                return Data(#"{"symbol":"700.HK","candlesticks":[{"timestamp":"1735862400","close":"90"},{"timestamp":1735862400,"close":"90"}]}"#.utf8)
            }
            precondition(pages == 2 && rows.count == 1 && rows[0].date == "2025-01-03")
        }
        do {
            _ = try await LongbridgePrices.read(hk, kind: .forward, from: "2025-01-03", through: "2025-01-03") { _, _ in
                Data(#"{"symbol":"700.HK","candlesticks":[{"timestamp":"1735862400","close":"90"},{"timestamp":1735862400,"close":"91"}]}"#.utf8)
            }
            preconditionFailure("Conflicting prices must fail")
        } catch LongbridgePrices.Failure.malformed {}
        print("Local provider selections, three ETF markets, symbols, time zones, daily adjustments and duplicate checks passed")
    }
}
