import Foundation

@main enum FinanceMonitorTests {
    static func main() throws {
        let watch = ReferenceWatch(id: UUID(), name: "招商银行", symbol: "600036.SH", market: "A", exchange: "SSE")
        let instrument = FinanceMonitorInstrument(watch)
        precondition(instrument.market == "CN_A" && instrument.exchange == "SH" && instrument.matches(watch))
        var etfInstrument = instrument
        etfInstrument.assetType = "etf"
        var etfRule = FinanceMonitorRule(id: "etf", instrument: etfInstrument)
        etfRule.price = "5"
        precondition(etfRule.kind == .price && etfRule.summary == "价格小于 5 CNY")
        etfRule.kind = .change
        precondition(etfRule.summary.hasPrefix("当日") && etfRule.summary.hasSuffix("5%"))
        var rule = FinanceMonitorRule(id: "new-rule", instrument: instrument)
        for valid in ["38", "0.000001", "35.123456", "999999999.999999"] { rule.price = valid; precondition(rule.validPrice) }
        for invalid in ["", "0", "-35", "NaN", "35.1234567", "1e2", "1,000", "1000000000"] { rule.price = invalid; precondition(!rule.validPrice) }
        rule.price = "35"; rule.importance = "critical"
        let encoded = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(FinanceMonitorRule.self, from: encoded)
        precondition(decoded == rule && decoded.importanceText == "极其重要")
        precondition(rule.kind == .price && rule.summary == "价格小于 35 CNY")
        rule.kind = .change
        precondition(rule.condition == "fall" && rule.kind == .change)
        for valid in ["0.000001", "2", "5.5", "99.999999"] { rule.price = valid; precondition(rule.validPrice) }
        for invalid in ["0", "-5", "100", "100.000001"] { rule.price = invalid; precondition(!rule.validPrice) }
        rule.condition = "rise"; rule.price = "100"
        precondition(rule.validPrice && rule.summary == "当日涨幅超过 100%")
        rule.kind = .price
        precondition(rule.condition == "lt" && rule.summary == "价格小于 100 CNY")
        let observation = #"{"id":"c","instrument":{"id":"i","market":"CN_A","symbol":"600036.SH","exchange":"SH","name":"招商银行","currency":"CNY","assetType":"stock"},"tradeDate":"2026-12-11","scheduledAt":1,"expiresAt":2,"claimedAt":1,"finishedAt":2,"status":"completed","price":"38","previousClose":"40","changePercent":"-5","quoteKind":"price","source":"tushare","sourceTime":"2026-12-11T01:35:00Z","error":"","rules":[],"attempt":1}"#
        let check = try JSONDecoder().decode(FinanceMonitorCheck.self, from: Data(observation.utf8))
        precondition(check.price == "38" && check.changePercent == "-5" && !check.retryable)
        let etf = ReferenceWatch(id: UUID(), name: "ETF", symbol: "510300.SH", market: "A-ETF", exchange: "SSE")
        precondition(FinanceMonitorInstrument(etf).assetType == "etf")
        let hk = ReferenceWatch(id: UUID(), name: "腾讯控股", symbol: "00700.HK", market: "HK", exchange: "HK_CONNECT")
        precondition(FinanceMonitorInstrument(hk).exchange == "HK" && FinanceMonitorInstrument(hk).currency == "HKD")
        let hkFund = ReferenceWatch(id: UUID(), name: "港股 ETF", symbol: "02800.HK", market: "HK-ETF", exchange: "HKEX")
        precondition(hkFund.isETF && hkFund.marketGroup == "HK" && hkFund.currency == "HKD")
        precondition(hkFund.history.endpoint == "hk_daily" && FinanceMonitorInstrument(hkFund).assetType == "etf")
        let state = Data(#"{"protocolVersion":2,"rules":[],"checks":[],"notifications":[],"nextCursor":"","unreadCount":0,"workers":[],"calendarRequests":[],"apnsConfigured":false,"deviceRegistered":false,"serverTime":1}"#.utf8)
        let snapshot = try JSONDecoder().decode(FinanceMonitorSnapshot.self, from: state)
        precondition(snapshot.workers.isEmpty && snapshot.rules.isEmpty, "Financial monitoring must not depend on third-party application registration data")
        print("Finance monitor model checks passed")
    }
}
