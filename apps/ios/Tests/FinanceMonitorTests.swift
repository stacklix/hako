import Foundation

@main enum FinanceMonitorTests {
    static func main() throws {
        let watch = ReferenceWatch(id: UUID(), name: "招商银行", symbol: "600036.SH", market: "A", exchange: "SSE")
        let instrument = FinanceMonitorInstrument(watch)
        precondition(instrument.market == "CN_A" && instrument.exchange == "SH" && instrument.matches(watch))
        var rule = FinanceMonitorRule(id: "new-rule", instrument: instrument)
        for valid in ["38", "0.000001", "35.123456", "999999999.999999"] { rule.price = valid; precondition(rule.validPrice) }
        for invalid in ["", "0", "-35", "NaN", "35.1234567", "1e2", "1,000", "1000000000"] { rule.price = invalid; precondition(!rule.validPrice) }
        rule.price = "35"; rule.importance = "critical"
        let encoded = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(FinanceMonitorRule.self, from: encoded)
        precondition(decoded == rule && decoded.importanceText == "极其重要")
        let etf = ReferenceWatch(id: UUID(), name: "ETF", symbol: "510300.SH", market: "A-ETF", exchange: "SSE")
        precondition(FinanceMonitorInstrument(etf).assetType == "etf")
        let hk = ReferenceWatch(id: UUID(), name: "腾讯控股", symbol: "00700.HK", market: "HK", exchange: "HK_CONNECT")
        precondition(FinanceMonitorInstrument(hk).exchange == "HK" && FinanceMonitorInstrument(hk).currency == "HKD")
        print("Finance monitor model checks passed")
    }
}
