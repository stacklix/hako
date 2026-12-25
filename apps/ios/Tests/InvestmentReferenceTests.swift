import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main struct InvestmentReferenceTests {
    private static func watchTagTests() throws {
        let bank = ReferenceCandidate(name: "银行", symbol: "600000.SH", market: "A", exchange: "SH").watch()
        let fund = ReferenceCandidate(name: "基金", symbol: "DEMO", market: "US-ETF", exchange: "XNAS").watch()
        let items = [bank, fund]
        precondition(bank.valuation?.fields.contains("dv_ttm") == true && fund.valuation == nil)
        func yieldForBank(_ value: ReferenceValue, symbol: String = "600000.SH") -> Double? {
            bank.dividendYield(in: .init(rows: [
                ["ts_code": .text(symbol), "trade_date": .text("20250506"), "dv_ttm": value],
                ["ts_code": .text(symbol), "trade_date": .text("20250430"), "dv_ttm": .number(8)]
            ], fetchedAt: .now, source: "Test", dateField: "trade_date"))
        }
        precondition(yieldForBank(.number(4.56)) == 4.56 && yieldForBank(.number(0)) == 0)
        precondition(yieldForBank(.null) == nil && yieldForBank(.number(-1)) == nil)
        precondition(yieldForBank(.number(3), symbol: "000001.SZ") == nil)
        var catalog = ReferenceWatchTags(tags: [])
        let builtin = ReferenceWatchTag.highDividend
        precondition(catalog.tags == [builtin] && catalog.highDividendMembers.isEmpty)
        // The server can return no tags. Only an explicit selection adds a member.
        var firstSync = ReferenceWatchlist(revision: 0, items: [], tags: [])
        try firstSync.add(bank, tagIDs: [], expected: catalog)
        precondition(firstSync.tags.isEmpty)
        try firstSync.add(fund, tagIDs: [builtin.id], expected: catalog)
        let wire = try JSONEncoder().encode(firstSync)
        let received = try JSONDecoder().decode(ReferenceWatchlist.self, from: wire)
        let synced = ReferenceWatchTags(tags: received.tags)
        precondition(synced.tags.count == 1 && synced.tags.first?.id == builtin.id)
        precondition(synced.highDividendMembers == [fund.id] && synced.tags(for: bank.id).isEmpty)
        precondition(synced.filtered(received.items, by: builtin.id) == [fund])
        print("Watch tags: empty server list, optional first selection and synced membership passed")
        precondition(catalog.nameError(" 高股息 ", excluding: nil) != nil)
        precondition((try? catalog.put(id: builtin.id, name: "改名", tint: .green)) == nil)
        var list = ReferenceWatchlist(revision: 1, items: [], tags: catalog.tags)
        try list.add(bank, tagIDs: [], expected: catalog)
        precondition(list.items == [bank] && list.tags == [builtin])
        precondition((try? list.editTags(expected: catalog) { $0.tags.removeAll() }) == nil)
        precondition(list.tags == [builtin])
        precondition((try? list.add(bank, tagIDs: [], expected: catalog)) == nil)
        let first = UUID(), second = UUID()
        try catalog.put(id: first, name: " 持仓 ", tint: .blue)
        try catalog.put(id: second, name: "ETF", tint: .orange)
        list.tags = catalog.tags
        try list.add(fund, tagIDs: [first, second], expected: catalog)
        precondition(list.items == items && list.tags.dropFirst().allSatisfy { $0.members == [fund.id] })
        precondition(list.tags.first == builtin)
        var untagged = ReferenceWatchlist(revision: 2, items: [], tags: catalog.tags)
        try untagged.add(bank, tagIDs: [], expected: catalog)
        precondition(untagged.items == [bank] && untagged.tags == catalog.tags)
        precondition(catalog.nameError("全部", excluding: nil) != nil)
        precondition(catalog.nameError("  ", excluding: nil) != nil)
        precondition(catalog.nameError(" etf ", excluding: nil) != nil)
        precondition(catalog.nameError(String(repeating: "字", count: 13), excluding: nil) != nil)
        precondition(catalog.filtered(items, by: nil) == items && catalog.filtered(items, by: first).isEmpty)
        try catalog.assign([first, second], to: fund.id)
        try catalog.assign([first], to: bank.id)
        precondition(catalog.filtered(items, by: first) == items && catalog.filtered(items, by: second) == [fund])
        try catalog.put(id: first, name: "长期", tint: .teal)
        catalog.tags.swapAt(0, 2)
        try catalog.put(id: builtin.id, name: builtin.name, tint: .green)
        try catalog.assign([first, builtin.id], to: bank.id)
        let encoded = try JSONEncoder().encode(ReferenceWatchlist(revision: 3, items: items, tags: catalog.tags))
        let decoded = ReferenceWatchTags(tags: try JSONDecoder().decode(ReferenceWatchlist.self, from: encoded).tags)
        precondition(decoded.tags.last?.tint == .green && decoded.highDividendMembers == [bank.id])
        precondition(decoded.filtered(items, by: builtin.id) == [bank])
        let named = ReferenceWatchTag(id: UUID(), name: "高股息", tint: .pink, members: [fund.id])
        precondition(ReferenceWatchTags(tags: [named]).tags == [named])
        precondition(decoded == catalog && decoded.tags(for: fund.id).map(\.name) == ["ETF", "长期"])
        precondition(decoded.tags(for: bank.id).first?.tint == .teal)
        catalog.tags.removeFirst()
        precondition(catalog.filtered(items, by: second) == items && catalog.tags(for: fund.id).count == 1)
        precondition((try? catalog.assign([second], to: fund.id)) == nil)
        catalog.retainMembers(in: [bank])
        precondition(catalog.tags(for: fund.id).isEmpty && catalog.tags(for: bank.id).count == 2)
        try catalog.assign([], to: bank.id)
        precondition(catalog.highDividendMembers.isEmpty)
        precondition(catalog.filtered(items, by: first).isEmpty && catalog.filtered(items, by: nil) == items)
        print("Watch tags: naming, membership, order, persistence, filtering and removal passed")
    }

    private static func watchlistSync() throws {
        let server = ReferenceWatch(id: UUID(), name: "已有", symbol: "TEST", market: "US-ETF", exchange: "XNAS", note: "线上", target: "")
        let local = ReferenceWatch(id: UUID(), name: "同一标的", symbol: "test", market: "US", exchange: "XNYS")
        let cn = ReferenceWatch(id: UUID(), name: "沪市", symbol: "600000.SH", market: "A", exchange: "SH", note: "观察", target: "12")
        let hk = ReferenceWatch(id: UUID(), name: "港股", symbol: "00700.HK", market: "HK", exchange: "HKEX")
        precondition(server.matches(local) && !server.matches(hk))
        var snapshot = ReferenceWatchlist(revision: 7, items: [server, cn, hk], tags: [])
        let empty = ReferenceWatchTags()
        let tag = UUID()
        try snapshot.editTags(expected: empty) {
            try $0.put(id: tag, name: "测试", tint: .teal)
            try $0.assign([tag], to: cn.id)
        }
        precondition((try? snapshot.editTags(expected: empty) { $0.tags.removeAll() }) == nil)
        precondition(snapshot.tags.last?.members == [cn.id])
        let cache = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ReferenceWatchlist.self, from: cache)
        precondition(decoded == snapshot && decoded.items[1].target == "12")
        let cleared = try JSONDecoder().decode(ReferenceWatchlist.self, from: Data(#"{"revision":8,"items":[],"tags":[]}"#.utf8))
        precondition(cleared.revision == 8 && cleared.items.isEmpty)
        let legacy = try JSONEncoder().encode(snapshot.items)
        precondition((try? JSONDecoder().decode(ReferenceWatchlist.self, from: legacy)) == nil)
        print("Watchlist: snapshot revision, order, identity, notes, targets and clearing passed")
    }

    private static func watchOrderTests() throws {
        let stocks = (0..<6).map { index in
            ReferenceWatch(id: UUID(), name: "股票\(index)", symbol: "S\(index)", market: "US", exchange: "XNAS")
        }
        let ids = stocks.map(\.id)
        var dividend = ReferenceWatchTag.highDividend
        dividend.members = [ids[0], ids[2], ids[5]]
        let overlap = ReferenceWatchTag(id: UUID(), name: "观察", tint: .blue, members: [ids[1], ids[5]])
        let catalog = ReferenceWatchTags(tags: [overlap, dividend])
        let original = ReferenceWatchlist(revision: 4, items: stocks, tags: catalog.tags)
        let group = ReferenceWatchOrder(tag: dividend, items: catalog.filtered(stocks, by: dividend.id))
        var list = original
        list.items[5].note = "另一台设备的笔记"
        list.items[0].target = "12.34"
        try list.reorder([ids[5], ids[0], ids[2]], from: group)
        precondition(list.items.map(\.id) == [ids[5], ids[1], ids[0], ids[3], ids[4], ids[2]])
        precondition(list.items[0].note == "另一台设备的笔记" && list.items[2].target == "12.34")
        precondition(list.tags == original.tags && list.revision == original.revision)
        precondition(catalog.filtered(list.items, by: overlap.id).map(\.id) == [ids[5], ids[1]])
        let all = ReferenceWatchOrder(tag: nil, items: list.items)
        try list.reorder(Array(ids.reversed()), from: all)
        let decoded = try JSONDecoder().decode(ReferenceWatchlist.self, from: JSONEncoder().encode(list))
        precondition(decoded == list && decoded.items.map(\.id) == Array(ids.reversed()))
        precondition(catalog.filtered(decoded.items, by: dividend.id).map(\.id) == [ids[5], ids[2], ids[0]])

        func reject(_ current: ReferenceWatchlist, _ order: ReferenceWatchOrder, _ proposed: [UUID]) {
            var copy = current
            precondition((try? copy.reorder(proposed, from: order)) == nil && copy == current)
        }
        let proposed = [ids[5], ids[2], ids[0]]
        reject(original, group, [ids[5], ids[5], ids[0]])
        reject(original, group, [ids[5], ids[0]])
        reject(original, group, [ids[5], ids[1], ids[0]])
        reject(list, group, proposed)
        reject(list, all, ids)
        var changed = original
        changed.tags[1].members.insert(ids[4])
        reject(changed, group, proposed)
        changed.tags.removeLast()
        reject(changed, group, proposed)
        changed.items.removeFirst()
        reject(changed, ReferenceWatchOrder(tag: nil, items: stocks), ids)
        print("Watch order: global and filtered moves, overlapping tags, fresh metadata, sync and stale drafts passed")
    }

    static func main() async throws {
        try stockCycles()
        try watchlistSync()
        try watchTagTests()
        try watchOrderTests()
        let rawPrices: [ReferenceRow] = [
            ["trade_date": .text("20250102"), "close": .number(100)],
            ["trade_date": .text("20250103"), "close": .number(50)]
        ]
        let factors: [ReferenceRow] = [
            ["trade_date": .text("20250103"), "adj_factor": .number(2)],
            ["trade_date": .text("20250102"), "adj_factor": .number(1)]
        ]
        let adjusted = try ForwardDailySeries.adjusted(prices: rawPrices, factors: factors, hongKong: false)
        let sampleStock = ReferenceWatch(id: UUID(), name: "测试", symbol: "600000.SH", market: "A", exchange: "SH")
        let series = try ForwardDailySeries.build(adjusted, watch: sampleStock, source: "fixture", from: "20250102", through: "20250103")
        precondition(series.rows.first?["close"]?.number == 50 && series.latest?["pct_chg"]?.number == 0)
        precondition(rawPrices.first?["close"]?.number == 100)
        precondition((try? ForwardDailySeries.adjusted(prices: rawPrices, factors: [factors[0]], hongKong: false)) == nil)
        precondition((try? ForwardDailySeries.build(adjusted + adjusted, watch: sampleStock, source: "fixture", from: "20250102", through: "20250103")) == nil)
        let origin = URL(string: "https://" + UUID().uuidString + ".invalid")!
        let config = ReferenceConfiguration(tushare: origin, twelve: origin, chinaBond: origin, usBondCalendar: origin)
        func fetch(_ json: String, query: ReferenceRequest, status: Int = 200) async throws -> ReferenceSnapshot {
            let data = Data(json.utf8)
            let provider = ReferenceProvider(configuration: config) { request, key in
                precondition(key == "fixture+&key")
                if query.vendor == .tushare {
                    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                    precondition(body["token"] as? String == key && body["api_name"] as? String == query.endpoint)
                } else {
                    let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                    precondition(parts.queryItems!.first { $0.name == "apikey" }!.value == key)
                }
                return (data, HTTPURLResponse(url: origin, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            return try await provider.fetch(query, key: "fixture+&key", now: Date(timeIntervalSince1970: 1000))
        }
        let lpr = try await fetch(#"{"code":0,"data":{"fields":["date","1y","5y"],"items":[["20261120",3.0,3.5],["20261020",3.0,3.5]]}}"#, query: ReferenceCatalog.lpr)
        precondition(lpr.latest?["1y"]?.number == 3 && lpr.dataDate == "20261120")
        precondition(ReferenceFormatting.date(lpr.dataDate) == "2026-11-20")
        let cpi = try await fetch(#"{"code":0,"data":{"fields":["month","nt_yoy","nt_mom"],"items":[["202611",0.6,-0.2],["202610",0.4,null]]}}"#, query: ReferenceCatalog.cpi)
        precondition(cpi.latest?["nt_mom"]?.number == -0.2 && cpi.rows[1]["nt_mom"]?.number == nil)
        precondition(ReferenceFormatting.date(cpi.dataDate) == "2026年11月")
        let money = try await fetch(#"{"code":0,"data":{"fields":["month","m2","m2_yoy"],"items":[["202610",3590550.61,7.1]]}}"#, query: ReferenceCatalog.moneySupply)
        precondition(abs(ReferenceFormatting.trillions(fromHundredMillion: money.latest?["m2"]?.number)! - 359.055061) < 1e-8)
        precondition(ReferenceFormatting.trillions(fromHundredMillion: nil) == nil && money.latest?["m2_yoy"]?.number == 7.1)
        let financing = try await fetch(#"{"code":0,"data":{"fields":["month","inc_month","stk_endval"],"items":[["202610",11429,469.16]]}}"#, query: ReferenceCatalog.socialFinancing)
        precondition(financing.latest?["stk_endval"]?.number == 469.16 && financing.latest?["inc_month"]?.number == 11429)
        let loans = try await fetch(#"{"code":0,"data":{"fields":["date","country","currency","event","value"],"items":[["20261211","中国","CNY","中国新增人民币贷款(人民币)(十一月)","900B"],["20261209","中国","CNY","中国新增人民币贷款(人民币)(十一月)",null],["20261113","中国","CNY","中国新增人民币贷款(人民币)(十月)","-100.0B"],["20261014","中国","CNY","中国新增人民币贷款(人民币)(九月)","1,080.0B"]]}}"#, query: ReferenceCatalog.newLoans)
        let loan = ReferenceLoan.latest(in: loans, now: ISO8601DateFormatter().date(from: "2026-12-10T00:00:00Z")!)!
        precondition(loan.month == "202610" && loan.releaseDate == "20261113" && loan.hundredMillion == -1000, "Use released actuals only; preserve negatives and convert billions to 亿元")
        let january = ReferenceSnapshot(rows: [["date": .text("20260115"), "country": .text("中国"), "currency": .text("CNY"), "event": .text("中国新增人民币贷款(人民币)(十二月)"), "value": .text("1,080.0B")]], fetchedAt: .now, source: "fixture", dateField: "date")
        precondition(ReferenceLoan.latest(in: january)?.month == "202512" && ReferenceLoan.latest(in: january)?.hundredMillion == 10800)
        precondition(ReferenceLoan.latest(in: nil) == nil)
        let historyNow = ISO8601DateFormatter().date(from: "2026-12-10T00:00:00Z")!
        let macroHistory = ReferenceSnapshot(rows: [
            ["month": .text("202610"), "m2": .number(3590550.61)],
            ["month": .text("202609"), "m2": .number(0)],
            ["month": .text("202608"), "m2": .null],
            ["month": .text("202613"), "m2": .number(100)],
            ["month": .text("202701"), "m2": .number(100)],
            ["month": .text("202410"), "m2": .number(3000000)]
        ], fetchedAt: historyNow, source: "fixture", dateField: "month")
        let m2History = ReferenceHistory.domestic("moneySupply", "m2")
        let m2Points = m2History.points(in: macroHistory, range: .year, now: historyNow)
        precondition(m2Points.map(\.period) == ["202609", "202610"] && m2Points.first?.value == 0)
        precondition(abs(m2Points.last!.value - 359.055061) < 1e-8, "Chart units must match the overview; missing months must not become zeros")
        let historyRequest = m2History.request(now: historyNow)
        precondition(historyRequest.id != ReferenceCatalog.moneySupply.id && historyRequest.params["limit"] == "2000")
        precondition(historyRequest.params["start_m"] == "202112" && historyRequest.params["end_m"] == "202612")
        let indexHistory = ReferenceHistory.index(ReferenceIndex.china[0])
        let indexRows = ReferenceSnapshot(rows: [
            ["trade_date": .text("20261209"), "close": .number(3600)],
            ["trade_date": .text("20261115"), "close": .number(3500)],
            ["trade_date": .text("20261101"), "close": .number(3400)],
            ["trade_date": .text("20261131"), "close": .number(100)],
            ["trade_date": .text("20261208"), "close": .number(0)]
        ], fetchedAt: historyNow, source: "fixture", dateField: "trade_date")
        precondition(indexHistory.points(in: indexRows, range: .month, now: historyNow).map(\.value) == [3500, 3600])
        precondition(indexHistory.request(now: historyNow).params["ts_code"] == "000001.SH")
        let returnIndex = ReferenceIndex.china[0]
        let returnNow = ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z")!
        func indexSnapshot(_ data: [(String, Double)], symbol: String = "000001.SH") -> ReferenceSnapshot {
            .init(rows: data.map { ["ts_code": .text(symbol), "trade_date": .text($0.0), "close": .number($0.1)] }, fetchedAt: returnNow, source: "fixture", dateField: "trade_date")
        }
        let returnQuote = indexSnapshot([("20260331", 1200)])
        let returnHistory = indexSnapshot([("20210331", 400), ("20230331", 600), ("20260302", 50), ("20260228", 0), ("20240329", 600), ("20251231", 1500), ("20260227", 1000), ("20250930", 1200), ("20250331", 800)])
        let returns = ReferenceIndexReturn.calculate(index: returnIndex, quote: returnQuote, history: returnHistory, now: returnNow)
        precondition(returns.map(\.range) == [.month, .quarter, .halfYear, .year, .yearToDate])
        for (actual, expected) in zip(returns.compactMap(\.value), [20.0, -20, 0, 50, -20]) { precondition(abs(actual - expected) < 1e-8) }
        precondition(returns.compactMap(\.value).count == 5, "Calendar month ends clamp correctly, weekends use prior closes, and future prices cannot become baselines")
        let shortHistory = indexSnapshot([("20260227", 1000)])
        precondition(ReferenceIndexReturn.calculate(index: returnIndex, quote: returnQuote, history: shortHistory, now: returnNow).last?.value == nil)
        let gapHistory = indexSnapshot([("20260201", 1000)])
        precondition(ReferenceIndexReturn.calculate(index: returnIndex, quote: returnQuote, history: gapHistory, now: returnNow).first?.value == nil)
        precondition(ReferenceIndexReturn.calculate(index: returnIndex, quote: returnQuote, history: indexSnapshot([("20260227", 1000)], symbol: "SPX"), now: returnNow).allSatisfy { $0.value == nil })
        precondition(ReferenceIndexReturn.calculate(index: returnIndex, quote: indexSnapshot([("20260331", 0)]), history: returnHistory, now: returnNow).allSatisfy { $0.value == nil })
        precondition(ReferenceHistory.index(ReferenceIndex.usa[0]).request(now: historyNow).endpoint == "index_global")
        let loanPoints = ReferenceHistory.domestic("newLoans", "value").points(in: loans, now: historyNow)
        precondition(loanPoints.map(\.period) == ["202609", "202610"] && loanPoints.map(\.value) == [10800, -1000])
        precondition(ReferenceHistory.treasury(30).field == "y30" && ReferenceHistory.treasury(30).request(now: historyNow).endpoint == "us_tycr")
        precondition(ReferenceCatalog.yields.fields.contains("y1") && ReferenceHistory.treasury(1).field == "y1")
        let chinaQuery = ReferenceHistory.chinaTreasury(10).request(now: historyNow)
        let chinaProvider = ReferenceProvider(configuration: config) { request, secret in
            precondition(secret.isEmpty && request.httpMethod == "POST" && request.httpBody == nil)
            let params = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            precondition(params["qxmc"] == "1" && params["gjqx"] == "0" && params["apikey"] == nil && params["token"] == nil)
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"
            let start = f.date(from: params["startDate"]!)!, end = f.date(from: params["endDate"]!)!
            precondition(end >= start && end.timeIntervalSince(start) < 365 * 86400, "Official annual query windows must not exceed the supported interval")
            let row: [String: Any] = ["workTime": params["startDate"]!, "oneYear": "1.14", "twoYear": "1.14", "fiveYear": "1.29", "tenYear": "1.54", "thirtyYear": NSNull()]
            let data = try JSONSerialization.data(withJSONObject: ["flag": "0", "heList": [row]])
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let chinaHistory = try await chinaProvider.fetch(chinaQuery, key: "", now: historyNow)
        precondition(chinaHistory.rows.count == 6 && chinaHistory.rows.first?["trade_date"]?.text == "20211210")
        precondition(chinaHistory.latest?["y10"]?.number == 1.54 && chinaHistory.latest?["y30"] == .null, "Percent values are not multiplied; missing maturities remain missing")
        precondition(chinaHistory.isFresh(for: chinaQuery, now: historyNow))
        precondition(ReferenceHistory.chinaTreasury(10).points(in: chinaHistory, now: historyNow).count == 6)
        let emptyChina: ReferenceRow = ["flag": .text("1")]
        let emptyChinaRows = try ReferenceProvider.rows(body: emptyChina, query: chinaQuery)
        precondition(emptyChinaRows.isEmpty)
        do {
            let badChina = try JSONDecoder().decode(ReferenceValue.self, from: Data(#"{"flag":"0","heList":[{"workTime":"2026-02-30","oneYear":"1.1","twoYear":"1.2","fiveYear":"1.3","tenYear":"1.5","thirtyYear":"2.0"}]}"#.utf8)).object!
            _ = try ReferenceProvider.rows(body: badChina, query: chinaQuery)
            preconditionFailure("An invalid official date must not populate a treasury chart")
        } catch ReferenceFailure.malformed { }
        for item in [ReferenceHistory.gold, .exchangeRate] {
            let request = item.request(now: historyNow)
            precondition(request.endpoint == "time_series" && request.kind == .series && request.dateField == "datetime")
            precondition(request.params["interval"] == "1day" && request.params["outputsize"] == "2000")
            precondition(request.params["start_date"] == "2021-12-10" && request.params["end_date"] == "2026-12-10")
            precondition(request.params["limit"] == nil && request.params["symbol"] == item.base.params["symbol"])
        }
        let fxHistory = try await fetch(#"{"meta":{"symbol":"USD/CNY"},"values":[{"datetime":"2026-12-09","close":"6.6789"},{"datetime":"2026-12-08","close":"6.6812"}]}"#, query: ReferenceHistory.exchangeRate.request(now: historyNow))
        let fxPoints = ReferenceHistory.exchangeRate.points(in: fxHistory, now: historyNow)
        precondition(fxPoints.map(\.period) == ["20261208", "20261209"] && fxPoints.last?.value == 6.6789)
        precondition(ReferenceHistory.exchangeRate.digits == 4 && ReferenceFormatting.number(fxPoints.last?.value, digits: 4).hasSuffix("6789"), "Historical FX keeps quote direction and four decimals")
        let goldHistory = try await fetch(#"{"meta":{"symbol":"XAU/USD"},"values":[{"datetime":"2026-12-09","close":"3824.92"}]}"#, query: ReferenceHistory.gold.request(now: historyNow))
        precondition(ReferenceHistory.gold.points(in: goldHistory, now: historyNow).first?.value == 3824.92)
        precondition(ReferenceHistory.domesticGold.request(now: historyNow).params["ts_code"] == "Au99.99")
        precondition(ReferenceHistory.domesticGold.request(now: historyNow).endpoint == "sge_daily")
        do {
            _ = try await fetch(#"{"meta":{"symbol":"USD/CNH"},"values":[{"datetime":"2026-12-09","close":"6.67"}]}"#, query: ReferenceHistory.exchangeRate.request(now: historyNow))
            preconditionFailure("Offshore FX cannot populate the onshore historical chart")
        } catch ReferenceFailure.malformed { }
        precondition(abs(ReferenceFormatting.fixing(670.81)! - 6.7081) < 1e-9 && ReferenceFormatting.fixing(nil) == nil)
        precondition(ReferenceFormatting.number(nil) == "—")
        precondition(lpr.isFresh(for: ReferenceCatalog.lpr, now: Date(timeIntervalSince1970: 2000)))
        precondition(!lpr.isFresh(for: ReferenceCatalog.lpr, now: Date(timeIntervalSince1970: 500)))
        precondition(!lpr.isFresh(for: ReferenceCatalog.lpr, now: Date(timeIntervalSince1970: 100000)))
        let wrongColumns = ReferenceSnapshot(rows: [["date": .text("20261120"), "1y": .number(3)]],
            fetchedAt: lpr.fetchedAt, source: lpr.source, dateField: "date")
        precondition(!wrongColumns.isFresh(for: ReferenceCatalog.lpr, now: Date(timeIntervalSince1970: 1001)),
                     "A cache missing requested columns must be refreshed even when its timestamp is recent")

        let quote = try await fetch(#"{"meta":{"symbol":"XAU/USD"},"values":[{"close":"3763.93843","datetime":"2026-12-09"},{"close":"3700","datetime":"2026-12-08"}]}"#, query: ReferenceCatalog.gold)
        precondition(quote.latest?["close"]?.number == 3763.93843)
        precondition(abs(quote.currentStatus(for: ReferenceCatalog.gold).latest!["percent_change"]!.number! - (3763.93843 / 3700 - 1) * 100) < 1e-8)
        for query in ReferenceCatalog.home + [ReferenceWatch(id: UUID(), name: "日线", symbol: "600036.SH", market: "A", exchange: "SSE").quote] {
            precondition(!["quote", "exchange_rate", "rt_k", "rt_hk_k"].contains(query.endpoint), "Home and watch use published daily endpoints only")
        }
        let rate = try await fetch(#"{"meta":{"symbol":"USD/CNH"},"values":[{"close":"6.67886","datetime":"2026-12-09"}]}"#, query: ReferenceCatalog.fx("USD/CNH"))
        precondition(rate.latest?["close"]?.number == 6.67886)
        let incomingDaily = ReferenceSnapshot(rows: [["datetime": .text("2026-12-10"), "close": .number(3800)]], fetchedAt: historyNow, source: quote.source, dateField: "datetime")
        var dailyIncrement = ReferenceHistory.gold.request(now: historyNow)
        dailyIncrement.params["start_date"] = "2026-12-10"
        let mergedDaily = try dailyIncrement.incremental!.merge(incomingDaily, cached: quote, query: dailyIncrement, now: historyNow)
        let summary = mergedDaily.currentStatus(for: ReferenceCatalog.gold)
        precondition(summary.rows.count == 1 && summary.latest?["close"]?.number == 3800)
        precondition(abs(summary.latest!["percent_change"]!.number! - (3800 / 3763.93843 - 1) * 100) < 1e-8, "After fetching just one new day, compute daily change from the preceding cached close")
        do { _ = try await fetch(#"{"code":40203,"msg":"permission denied"}"#, query: ReferenceCatalog.lpr); preconditionFailure("HTTP 200 must not hide a business error") }
        catch ReferenceFailure.denied(_, let code) { precondition(code == 40203) }
        do { _ = try await fetch(#"{"code":403,"status":"error","message":"upgrade"}"#, query: ReferenceCatalog.gold, status: 403); preconditionFailure("403 must fail") }
        catch ReferenceFailure.denied(_, let code) { precondition(code == 403) }
        precondition(ReferenceFailure.denied("time_series", 404).localizedDescription.contains("未找到对应标的或交易所"))
        precondition(!ReferenceFailure.denied("time_series", 404).localizedDescription.contains("额度"))
        precondition(ReferenceFailure.denied("time_series", 429).localizedDescription.contains("额度已用尽"))
        for invalid in [
            #"{"code":0,"data":{"fields":["month","month"],"items":[["202611","202611"]]}}"#,
            #"{"code":0,"data":{"fields":["month","nt_yoy"],"items":[["202611"]]}}"#,
            #"{"code":0,"data":{"fields":["wrong_date"],"items":[["202611"]]}}"#,
            #"{"code":0,"data":{"fields":["month","nt_yoy"],"items":[["202611",0.6]]}}"#
        ] {
            do { _ = try await fetch(invalid, query: ReferenceCatalog.cpi); preconditionFailure("Malformed table accepted") }
            catch ReferenceFailure.malformed { }
        }
        for invalid in [
            #"{"meta":{"symbol":"XAG/USD"},"values":[{"close":"3763","datetime":"2026-12-09"}]}"#,
            #"{"meta":{"symbol":"XAU/USD"},"values":[{"close":"0","datetime":"2026-12-09"}]}"#,
            #"{"meta":{"symbol":"XAU/USD"},"values":[{"close":null,"datetime":"2026-12-09"}]}"#
        ] {
            do { _ = try await fetch(invalid, query: ReferenceCatalog.gold); preconditionFailure("Wrong/invalid quote accepted") }
            catch ReferenceFailure.malformed { }
        }
        let empty = try await fetch(#"{"code":0,"data":{"fields":["month","nt_yoy","nt_mom"],"items":[]}}"#, query: ReferenceCatalog.cpi)
        precondition(empty.rows.isEmpty, "Empty is not zero and does not prove market coverage")
        let usStock = ReferenceWatch(id: UUID(), name: "目录美股", symbol: "NVDA", market: "US", exchange: "XNGS")
        do {
            _ = try await fetch(#"{"meta":{"symbol":"NVDA","mic_code":"XBUE","currency":"ARS"},"values":[{"close":"131","datetime":"2026-12-09"}]}"#, query: usStock.quote)
            preconditionFailure("A matching ticker on another market must not be accepted")
        } catch ReferenceFailure.malformed { }

        let day = ISO8601DateFormatter().date(from: "2026-12-10T00:00:00Z")!
        let stock = ReferenceWatch(id: UUID(), name: "目录股票", symbol: "600519.SH", market: "A", exchange: "")
        let macro = ReferenceSnapshot(rows: [["date": .text("20261210"), "time": .text("21:30"), "event": .text("CPI"), "fore_value": .null, "pre_value": .text("0.3%")]], fetchedAt: day, source: "fixture", dateField: "date")
        let dividends = ReferenceSnapshot(rows: [
            ["div_proc": .text("预案"), "ex_date": .text("20261211")],
            ["div_proc": .text("实施"), "ex_date": .null],
            ["div_proc": .text("实施"), "ex_date": .text("20261212")],
            ["div_proc": .text("实施"), "ex_date": .text("20261212")],
            ["div_proc": .text("实施"), "ex_date": .text("20261112")]
        ], fetchedAt: day, source: "fixture", dateField: "ann_date")
        let cache = ["macro-美国": macro, stock.quoteID + "-dividend": dividends]
        let events = ReferenceCalendar.events(snapshots: cache, watch: [stock], now: day)
        precondition(events.count == 2 && events[0].detail.contains("预期 —"))
        precondition(events.filter(\.related).count == 1 && events.last?.day == "20261212", "Proposals, missing dates, past dates and duplicate events must not be published")
        precondition(ReferenceCalendar.events(snapshots: cache, watch: [], now: day).count == 1, "Removing a watch removes related events")
        precondition(ReferenceIndex.china.count == 7 && ReferenceIndex.usa.count == 3)
        precondition(!ReferenceCatalog.home.contains { ["yc_cb", "statistics", "income_statement"].contains($0.endpoint) })
        let roundtrip = try JSONDecoder().decode(ReferenceSnapshot.self, from: JSONEncoder().encode(cpi))
        precondition(roundtrip.rows == cpi.rows, "Cache must preserve numeric, text and null fields")
        // A stale cache is a permanent archive; age must never reset its download window.
        var incrementalQuery = ReferenceCatalog.table("history-fixture", "指数历史", "index_daily", fields: "trade_date,close", params: ["start_date": "20211210", "end_date": "20261210", "limit": "2000"])
        incrementalQuery.incremental = .init(closedDayZone: "Asia/Shanghai")
        let policy = incrementalQuery.incremental!
        let archive = ReferenceSnapshot(rows: [["trade_date": .text("20200102"), "close": .number(100)], ["trade_date": .text("20261208"), "close": .number(200)]], fetchedAt: Date(timeIntervalSince1970: 0), source: incrementalQuery.source, dateField: "trade_date")
        precondition(!archive.isFresh(for: incrementalQuery, now: historyNow) && archive.isUsable(for: incrementalQuery))
        let addition = policy.request(incrementalQuery, cached: archive, now: historyNow)!
        precondition(addition.params["start_date"] == "20261209" && addition.params["end_date"] == "20261209", "Only dates after the watermark are requested, excluding unfinished days")
        let delta = ReferenceSnapshot(rows: [["trade_date": .text("20261209"), "close": .number(210)]], fetchedAt: historyNow, source: incrementalQuery.source, dateField: "trade_date")
        let combined = try policy.merge(delta, cached: archive, query: addition, now: historyNow)
        precondition(combined.rows.count == 3 && combined.rows.first?["trade_date"]?.text == "20200102", "Incremental merge retains data older than the initial five-year window")
        precondition(policy.request(incrementalQuery, cached: combined, now: historyNow) == nil, "Already current histories must not make a network request")
        let noNewRows = ReferenceSnapshot(rows: [], fetchedAt: historyNow, source: incrementalQuery.source, dateField: "trade_date")
        let unchanged = try policy.merge(noNewRows, cached: archive, query: addition, now: historyNow)
        precondition(unchanged.rows == archive.rows, "Weekend/holiday empties preserve the archive")
        let carried = noNewRows.keepingLatest(from: archive, for: incrementalQuery)
        precondition(carried.dataDate == "20261208" && carried.fetchedAt == historyNow && carried.rows == archive.rows, "No-data latest responses retain the last actual trading day and its original date")
        precondition(noNewRows.keepingLatest(from: nil, for: incrementalQuery).rows.isEmpty, "Never invent a last working-day value when no cache exists")
        let duplicate = ReferenceSnapshot(rows: delta.rows + delta.rows, fetchedAt: historyNow, source: delta.source, dateField: delta.dateField)
        do { _ = try policy.merge(duplicate, cached: archive, query: addition, now: historyNow); preconditionFailure("Duplicate incoming dates accepted") } catch ReferenceFailure.malformed { }
        do { _ = try policy.merge(archive, cached: archive, query: addition, now: historyNow); preconditionFailure("Out-of-window response accepted") } catch ReferenceFailure.malformed { }
        let monthlyPolicy = historyRequest.incremental!
        let monthlyCache = ReferenceSnapshot(rows: [["month": .text("202611"), "m2": .number(10), "m2_yoy": .number(2)]], fetchedAt: .distantPast, source: historyRequest.source, dateField: "month")
        precondition(monthlyPolicy.request(historyRequest, cached: monthlyCache, now: historyNow)?.params["start_m"] == "202612")
        var yearEndQuery = historyRequest; yearEndQuery.params["end_m"] = "202701"
        let december = ReferenceSnapshot(rows: [["month": .text("202612"), "m2": .number(10), "m2_yoy": .number(2)]], fetchedAt: .distantPast, source: historyRequest.source, dateField: "month")
        precondition(monthlyPolicy.request(yearEndQuery, cached: december, now: historyNow)?.params["start_m"] == "202701", "December rolls to January without adding an approximate 30 days")
        let isoQuery = ReferenceHistory.exchangeRate.request(now: historyNow)
        let weekend = try await fetch(#"{"status":"error","code":400,"message":"No data is available on the specified dates. Try setting different start/end dates."}"#, query: isoQuery, status: 400)
        precondition(weekend.rows.isEmpty, "A provider-confirmed empty date range is not a permission failure")
        do {
            _ = try await fetch(#"{"status":"error","code":400,"message":"Invalid API key"}"#, query: isoQuery, status: 400)
            preconditionFailure("Other provider errors must not be hidden")
        } catch ReferenceFailure.denied { }
        let isoArchive = ReferenceSnapshot(rows: [["datetime": .text("2026-12-08"), "close": .number(6.7)]], fetchedAt: .distantPast, source: isoQuery.source, dateField: "datetime")
        precondition(isoQuery.incremental!.request(isoQuery, cached: isoArchive, now: historyNow)?.params["start_date"] == "2026-12-09")
        let chinaArchive = ReferenceSnapshot(rows: [["trade_date": .text("20261208"), "y1": .number(1), "y2": .number(1), "y5": .number(1), "y10": .number(1), "y30": .number(1)]], fetchedAt: .distantPast, source: chinaQuery.source, dateField: "trade_date")
        precondition(chinaQuery.incremental!.request(chinaQuery, cached: chinaArchive, now: historyNow)?.params["startDate"] == "2026-12-09")
        let unpublishedLoans = ReferenceSnapshot(rows: loans.rows, fetchedAt: .distantPast, source: ReferenceCatalog.newLoans.source, dateField: "date")
        let loanQuery = ReferenceHistory.domestic("newLoans", "value").request(now: historyNow)
        precondition(loanQuery.incremental!.request(loanQuery, cached: unpublishedLoans, now: historyNow)?.params["start_date"] == "20261114", "Unpublished forecasts must not advance the incremental watermark")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("reference-cache-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let cacheURL = temp.appendingPathComponent("account.json")
        try await ReferenceDiskCache().save([incrementalQuery.id: combined], to: cacheURL)
        let restarted = try await ReferenceDiskCache().load(cacheURL)
        precondition(restarted[incrementalQuery.id]?.rows == combined.rows, "A new cache instance reads all persisted rows without expiry")
        try await ReferenceDiskCache().save([:], to: cacheURL)
        let cleared = try await ReferenceDiskCache().load(cacheURL)
        precondition(cleared.isEmpty, "Deleting cache must persist across restart")
        let orderedDisk = ReferenceDiskCache()
        try await orderedDisk.save([:], to: cacheURL, revision: 2)
        try await orderedDisk.save([incrementalQuery.id: combined], to: cacheURL, revision: 1)
        let afterObsoleteWrite = try await orderedDisk.load(cacheURL)
        precondition(afterObsoleteWrite.isEmpty, "An obsolete in-flight write cannot resurrect deleted cache")
        let chinaStatus = chinaHistory.currentStatus(for: ReferenceCatalog.chinaYields, now: historyNow)
        precondition(chinaStatus.rows.count == 1 && chinaStatus.dataDate == chinaHistory.dataDate, "The overview stores only the latest treasury observation")
        precondition(chinaHistory.currentStatus(for: chinaQuery, now: historyNow).rows == chinaHistory.rows, "Status trimming must never reduce historical series")
        precondition(cpi.currentStatus(for: ReferenceCatalog.cpi).rows.count == 1 && lpr.currentStatus(for: ReferenceCatalog.lpr).rows.count == 1)
        let publishedLoanStatus = loans.currentStatus(for: ReferenceCatalog.newLoans, now: historyNow)
        precondition(publishedLoanStatus.rows.count == 1 && publishedLoanStatus.dataDate == "20261113", "Latest loan status excludes forecasts and unpublished actuals")
        let industryQuery = ReferenceCatalog.market.first { $0.id == "industries" }!
        let industrySnapshot = ReferenceSnapshot(rows: [
            ["trade_date": .text("20261209"), "ts_code": .text("A"), "close": .number(10)],
            ["trade_date": .text("20261208"), "ts_code": .text("A"), "close": .number(9)],
            ["trade_date": .text("20261209"), "ts_code": .text("B"), "close": .number(20)]
        ], fetchedAt: historyNow, source: industryQuery.source, dateField: "trade_date")
        let currentIndustries = industrySnapshot.currentStatus(for: industryQuery)
        precondition(currentIndustries.rows.count == 2 && Set(currentIndustries.rows.compactMap { $0["ts_code"]?.text }) == ["A", "B"], "Retain all industries from the latest trading day")
        let calendarQuery = ReferenceCatalog.macro(country: "美国", start: "20261210", end: "20261231")
        precondition(industrySnapshot.currentStatus(for: calendarQuery).rows.count == 3, "A collection keeps its complete current batch")
        let statusURL = temp.appendingPathComponent("statuses.json")
        let historyURL = temp.appendingPathComponent("history.json")
        let statusDisk = ReferenceDiskCache()
        let statusEntry = ReferenceStatusEntry(lpr, request: ReferenceCatalog.lpr)
        precondition(statusEntry.snapshot.rows.count == 1 && statusEntry.expiresAt == lpr.fetchedAt.addingTimeInterval(2 * 86400), "Macro statuses retain one disposable value across the next daily check")
        try await statusDisk.saveStatuses(["lpr": statusEntry], to: statusURL, now: Date(timeIntervalSince1970: 2000))
        let activeStatuses = try await ReferenceDiskCache().loadStatuses(statusURL, now: Date(timeIntervalSince1970: 2000))
        precondition(activeStatuses["lpr"]?.snapshot.rows.count == 1)
        let expiredStatuses = try await ReferenceDiskCache().loadStatuses(statusURL, now: statusEntry.expiresAt)
        precondition(expiredStatuses.isEmpty, "Restart must not restore status entries at or beyond their expiration")
        try await statusDisk.save([incrementalQuery.id: combined, "chinaYields": chinaStatus], to: historyURL)
        let separated = try await statusDisk.loadContents(historyURL: historyURL, statusURL: statusURL, now: statusEntry.expiresAt)
        precondition(separated.history.keys.sorted() == [incrementalQuery.id] && separated.statuses.isEmpty, "Only historical series are loaded from permanent storage")
        try await statusDisk.saveStatuses(["lpr": statusEntry], to: statusURL, now: statusEntry.expiresAt)
        let prunedStatuses = try JSONDecoder().decode([String: ReferenceStatusEntry].self, from: Data(contentsOf: statusURL))
        precondition(prunedStatuses.isEmpty, "Expired statuses are removed from the disposable disk file")
        try Data("broken disposable cache".utf8).write(to: statusURL)
        let damagedStatus = try await statusDisk.loadContents(historyURL: historyURL, statusURL: statusURL, now: historyNow)
        precondition(damagedStatus.statusReadFailed && damagedStatus.history[incrementalQuery.id]?.rows == combined.rows, "A damaged status file cannot hide permanent history")
        precondition(!ReferenceCacheIdentity.isHistory("search-history") && ReferenceCacheIdentity.isHistory(stock.history.id), "Search text cannot turn a disposable result into permanent history")
        let vixQuery = ReferenceHistory.vix.request(now: historyNow)
        let vixProvider = ReferenceProvider(configuration: config) { request, key in
            precondition(key == "fixture-key")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let params = body["params"] as! [String: String]
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyyMMdd"
            let start = f.date(from: params["start_date"]!)!, end = f.date(from: params["end_date"]!)!
            precondition(end >= start && end.timeIntervalSince(start) <= 299 * 86400 && params["limit"] == "300", "Every VIX page stays within the vendor's 300-row cap")
            let data = try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["fields": ["trade_date", "close", "pct_change"], "items": [[params["start_date"]!, 20.73, 1.1]]]])
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let vixArchive = try await vixProvider.fetch(vixQuery, key: "fixture-key", now: historyNow)
        let vixPoints = ReferenceHistory.vix.points(in: vixArchive, now: historyNow)
        precondition(vixPoints.count > 1 && vixPoints.first?.period == "20211210" && vixPoints.allSatisfy { $0.value == 20.73 }, "All VIX pages are merged; index points are not percentage-scaled")
        let turnover = ReferenceHistory.turnover("marketSH")
        let turnoverArchive = ReferenceSnapshot(rows: [["trade_date": .text("20261209"), "amount": .number(6865.27)]], fetchedAt: historyNow, source: turnover.base.source, dateField: "trade_date")
        precondition(turnover.points(in: turnoverArchive, now: historyNow).last?.value == 6865.27 && turnover.unit == "亿元", "Turnover history retains the daily_info unit without another conversion")
        let denseRows: [ReferenceRow] = (1...1500).map { offset in
            ["trade_date": .text(ReferenceFormatting.day(historyNow.addingTimeInterval(Double(-offset) * 86400))), "close": .number(Double(1500 - offset + 1))]
        }
        let denseArchive = ReferenceSnapshot(rows: denseRows, fetchedAt: historyNow, source: returnIndex.request.source, dateField: "trade_date")
        let prepared = await Task.detached {
            ReferenceHistorySeries.prepare(.index(returnIndex), snapshot: denseArchive, range: .fiveYears, now: historyNow)
        }.value
        precondition(prepared.points.count == 1500 && prepared.recent.count == 60 && prepared.recent.first == prepared.points.last, "One preparation retains the full chart and the latest table rows")
        let renderStart = Date()
        var rendered = 0
        for _ in 0..<100 {
            let singlePoint = prepared.points.count == 1
            for _ in prepared.points { rendered += singlePoint ? 2 : 1 }
        }
        precondition(rendered == 150000)
        let renderSeconds = Date().timeIntervalSince(renderStart)
        precondition(renderSeconds < 1, "Repeated chart access must reuse prepared points instead of reparsing history for every mark")
        print("Prepared history: 1,500 points, 100 repeated chart traversals in \(renderSeconds)s")
        precondition(ReferenceHistoryComparison.percentage(latest: 120, selected: 100) == 20)
        precondition(ReferenceHistoryComparison.percentage(latest: 80, selected: 100) == -20)
        precondition(ReferenceHistoryComparison.percentage(latest: 100, selected: 100) == 0)
        precondition(ReferenceHistoryComparison.percentage(latest: -50, selected: -100) == 50)
        precondition(ReferenceHistoryComparison.percentage(latest: 100, selected: 0) == nil)
        precondition(ReferenceHistoryComparison.percentage(latest: .nan, selected: 100) == nil)
        precondition(ReferenceHistoryComparison.percentage(latest: 100, selected: .infinity) == nil)
        precondition(ReferenceHistoryComparison.percentage(latest: .greatestFiniteMagnitude, selected: -Double.greatestFiniteMagnitude) == nil)
        let previewRise = ReferenceHistoryComparison.percentage(latest: 3635.0712, selected: 2702.19)!
        let previewDecline = ReferenceHistoryComparison.percentage(latest: 3635.0712, selected: 4242.57)!
        precondition(abs(previewRise - 34.52) < 0.005 && abs(previewDecline + 14.32) < 0.005, "Compare latest against the selected point, matching the approved prototype")
        try stockTrends()
        pePercentiles()
        yearToDateReturns()
        try dailyPublication()
        try await commodityPublication(config: config, origin: origin)
        try await marginHistory(config: config, origin: origin)
        try await macroDaily()
        try await assetSupport(config: config, origin: origin)
        print("PASS: reference API auth, schema, M2/social financing units, published monthly loans, LPR/CPI dates, FX, cache and calendar events")
        print("PASS: permanent disk archive, incremental dates/months/FX/bonds/loans, no-new-data merge, duplicate/range rejection and persistent deletion")
        print("PASS: VIX bounded history pagination and turnover chart units")
        print("PASS: latest-only status, latest-day industry batch, collection retention, status expiry/pruning and permanent-history isolation")
        print("PASS: history comparison direction, rise/fall/flat, negative baseline, zero and non-finite guards, approved prototype values")
    }

    private static func marginHistory(config: ReferenceConfiguration, origin: URL) async throws {
        func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        let now = instant("2026-12-15T02:00:00Z"), item = ReferenceHistory.marginBalance
        let query = item.request(now: now), market = ReferenceTradingMarket.china
        precondition(query.id == "history-margin" && query.id != item.base.id && query.incremental != nil)
        precondition(query.endpoint == "margin" && query.params["exchange_id"] == "SSE" && query.params["start_date"] == "20100101")
        precondition(query.params["limit"] == "4000" && item.defaultRange == .all && item.ranges.first == .all)
        precondition(!ReferenceHistory.gold.ranges.contains(.all) && !ReferenceHistory.index(ReferenceIndex.china[0]).ranges.contains(.all))
        let calendar = ReferenceSnapshot(rows: (10...17).map { day in
            ["cal_date": .text("202612\(day)"), "is_open": .number(day == 12 || day == 13 ? 0 : 1)]
        }, fetchedAt: now, source: market.calendarRequest(now: now).source, dateField: "cal_date")
        let full = try market.request(query, cached: nil, calendar: calendar, now: now)!
        precondition(full.params["start_date"] == "20100101" && full.params["end_date"] == "20261214")
        let provider = ReferenceProvider(configuration: config) { request, key in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let params = body["params"] as! [String: String]
            precondition(key == "fixture" && body["api_name"] as? String == "margin")
            precondition(params["exchange_id"] == "SSE" && params["limit"] == "4000")
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyyMMdd"
            let start = f.date(from: params["start_date"]!)!, end = f.date(from: params["end_date"]!)!
            precondition(start <= end && end.timeIntervalSince(start) <= 3999 * 86400, "Bound each page below the endpoint's cap")
            var day = max(start, f.date(from: "20100331")!), rows: [[Any]] = []
            var utc = Calendar(identifier: .gregorian); utc.timeZone = f.timeZone
            while day <= end {
                let weekday = utc.component(.weekday, from: day)
                if weekday != 1 && weekday != 7 { rows.append([f.string(from: day), "SSE", 100000000, 0, 100000000]) }
                day = day.addingTimeInterval(86400)
            }
            let data = try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["fields": ["trade_date", "exchange_id", "rzye", "rqye", "rzrqye"], "items": rows]])
            return (data, HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let downloaded = try await provider.fetch(full, key: "fixture", now: now)
        let archive = try query.incremental!.merge(downloaded, cached: nil, query: full, now: now)
        precondition(archive.rows.count > 4000 && archive.rows.first?["trade_date"]?.text == "20100331" && archive.dataDate == "20261214", "All pages survive beyond one response's row cap")
        let points = item.points(in: archive, range: .all, now: now)
        precondition(points.count == archive.rows.count && points.first?.period == "20100331" && points.allSatisfy { $0.value == 1 }, "Preserve the source's actual start; convert 元 to 亿元 without filling missing dates")
        precondition(item.points(in: archive, range: .fiveYears, now: now).count < points.count)
        let before = instant("2026-12-16T01:04:59Z"), after = instant("2026-12-16T01:05:00Z")
        let beforeRequest = try market.request(query, cached: archive, calendar: calendar, force: true, now: before)
        precondition(beforeRequest == nil, "Retain published margin data until the following morning, including forced refresh")
        let delta = try market.request(query, cached: archive, calendar: calendar, now: after)!
        precondition(delta.params["start_date"] == "20261215" && delta.params["end_date"] == "20261215")
        let incoming = try await provider.fetch(delta, key: "fixture", now: after)
        let updated = try query.incremental!.merge(incoming, cached: archive, query: delta, now: after)
        precondition(updated.rows.count == archive.rows.count + 1 && updated.rows.first == archive.rows.first && updated.dataDate == "20261215")
        let sameDay = try market.request(query, cached: updated, calendar: calendar, now: after.addingTimeInterval(3600))
        precondition(sameDay == nil, "One completed publication does not repeatedly download years of data")
        let fridayBefore = try market.publishedDay(in: calendar, now: instant("2026-12-12T01:04:59Z"), publication: query.publicationTime)
        let fridayAfter = try market.publishedDay(in: calendar, now: instant("2026-12-12T01:05:00Z"), publication: query.publicationTime)
        precondition(fridayBefore.period == "20261210" && fridayAfter.period == "20261211", "Shanghai Friday margin data publishes Saturday morning")
        let empty = ReferenceSnapshot(rows: [], fetchedAt: after, source: query.source, dateField: query.dateField)
        let unchanged = try query.incremental!.merge(empty, cached: archive, query: delta, now: after)
        precondition(unchanged.rows == archive.rows, "An empty response must preserve the complete archive")
        let mixed = ReferenceSnapshot(rows: [
            ["trade_date": .text("20261214"), "exchange_id": .text("SSE"), "rzrqye": .number(0)],
            ["trade_date": .text("20261211"), "exchange_id": .text("SSE"), "rzrqye": .null],
            ["trade_date": .text("20261210"), "exchange_id": .text("SZSE"), "rzrqye": .number(1e8)]
        ], fetchedAt: now, source: query.source, dateField: query.dateField)
        precondition(item.points(in: mixed, range: .all, now: now).map(\.value) == [0], "Keep valid zero balances, exclude missing values and other exchanges")
        for invalid: [Any] in [["20261215", "SZSE", 1, 0, 1], ["20261215", "SSE", 1, 0, -1], ["20261215", "SSE", 1, 0, NSNull()], ["20261216", "SSE", 1, 0, 1]] {
            let data = try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["fields": ["trade_date", "exchange_id", "rzye", "rqye", "rzrqye"], "items": [invalid]]])
            let invalidProvider = ReferenceProvider(configuration: config) { _, _ in
                return (data, HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            do {
                _ = try await invalidProvider.fetch(delta, key: "fixture", now: after)
                preconditionFailure("Wrong exchange, negative balance and out-of-range dates cannot enter the archive")
            } catch ReferenceFailure.malformed { }
        }
        let failedLaterPage = ReferenceProvider(configuration: config) { request, _ in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let params = body["params"] as! [String: String]
            if params["start_date"]! > "20200101" { throw ReferenceFailure.http(503) }
            let data = Data(#"{"code":0,"data":{"fields":["trade_date","exchange_id","rzye","rqye","rzrqye"],"items":[["20100331","SSE",null,null,100000000]]}}"#.utf8)
            return (data, HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await failedLaterPage.fetch(full, key: "fixture", now: now)
            preconditionFailure("A later-page failure must not return a partial archive as complete")
        } catch ReferenceFailure.http(503) { }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("reference-margin-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let disk = ReferenceDiskCache(), file = temp.appendingPathComponent("history.json")
        try await disk.save([query.id: updated], to: file)
        let restored = try await disk.load(file)
        precondition(restored[query.id]?.rows == updated.rows, "Complete margin history survives disk reload independently of disposable status")
        print("PASS: margin full-history pagination, units, permanent archive, incremental updates and next-morning publication")
    }

    private static func macroDaily() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-11T02:00:00Z")!
        let nextDay = ISO8601DateFormatter().date(from: "2026-12-11T16:00:00Z")!
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("reference-macro-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let url = temp.appendingPathComponent("status.json")
        let queries = [ReferenceCatalog.lpr, ReferenceCatalog.cpi, ReferenceCatalog.moneySupply, ReferenceCatalog.socialFinancing, ReferenceCatalog.newLoans]
        precondition(Set(queries.compactMap(\.macroIndicator)).count == 5)
        for query in queries {
            var row = Dictionary(uniqueKeysWithValues: query.fields.map { field in
                (field, field == query.dateField ? ReferenceValue.text(query.dateField == "month" ? "202610" : "20261120") : .number(1))
            })
            if query.id == "newLoans" {
                row = ["date": .text("20261120"), "country": .text("中国"), "currency": .text("CNY"), "event": .text("中国新增人民币贷款(人民币)(十月)"), "value": .text("900B")]
            }
            let old = ReferenceSnapshot(rows: [row], fetchedAt: now.addingTimeInterval(-86400), source: query.source, dateField: query.dateField)
            let today = ReferenceSnapshot(rows: old.rows, fetchedAt: now, source: old.source, dateField: old.dateField)
            precondition(ReferenceMacroIndicator.shouldFetch(query, cached: old, entry: nil, now: now))
            precondition(!ReferenceMacroIndicator.shouldFetch(query, cached: today, entry: nil, now: now.addingTimeInterval(30000)), "Six-hour freshness no longer causes another same-day macro download")
            let entry = ReferenceMacroIndicator.checkEntry(now: now)
            precondition(!ReferenceMacroIndicator.shouldFetch(query, cached: nil, entry: entry, now: now.addingTimeInterval(1)), "A failed or empty first attempt still consumes today's request")
            let key = ReferenceMacroIndicator.checkID(query)
            try await ReferenceDiskCache().saveStatuses([key: entry], to: url, now: now)
            let restarted = try await ReferenceDiskCache().loadStatuses(url, now: now.addingTimeInterval(3600))
            precondition(!ReferenceMacroIndicator.shouldFetch(query, cached: nil, entry: restarted[key], now: now.addingTimeInterval(3600)), "Relaunching must not repeat a failed macro attempt on the same day")
            let expired = try await ReferenceDiskCache().loadStatuses(url, now: nextDay)
            precondition(expired.isEmpty && ReferenceMacroIndicator.shouldFetch(query, cached: today, entry: entry, now: nextDay), "A new Beijing calendar day allows one new request")
            let status = ReferenceStatusEntry(today, request: query, now: now)
            precondition(status.snapshot.rows.count <= 1 && status.expiresAt == now.addingTimeInterval(2 * 86400), "The home status is one disposable row, separate from permanent histories")
            let restored = query.dailyStatus(cached: nil, archive: today, now: now)
            precondition(restored != nil && !ReferenceMacroIndicator.shouldFetch(query, cached: restored, entry: nil, now: now), "An already-updated history supplies today's home value without another request")
        }
        for descriptor in ReferenceHistory.domestic { precondition(descriptor.request(now: now).macroIndicator != nil) }
        precondition(ReferenceCatalog.gold.macroIndicator == nil && ReferenceIndex.china[0].request.macroIndicator == nil)
        precondition(ReferenceCatalog.macro(country: "中国", start: "20261201", end: "20261231").macroIndicator == nil)
        print("PASS: once-per-Beijing-day macro checks, failures/empty responses, relaunch deduplication, midnight expiry, latest-only status and incremental-history isolation")
    }

    private static func assetSupport(config: ReferenceConfiguration, origin: URL) async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-11T04:00:00Z")!
        func snapshot(_ rows: [ReferenceRow], date: String = "ts_code") -> ReferenceSnapshot {
            .init(rows: rows, fetchedAt: now, source: "Tushare Pro", dateField: date)
        }
        let etfs = snapshot([["ts_code": .text("510300.SH"), "csname": .text("华泰柏瑞沪深300ETF"), "extname": .text("300ETF"), "exchange": .text("SH")]])
        let search = ReferenceSearch.candidates("510300", market: "A", snapshots: ["etf-catalog": etfs])
        precondition(search.count == 1 && search[0].market == "A-ETF" && search[0].symbol == "510300.SH")
        precondition(ReferenceSearch.candidates("沪深300", market: "A", snapshots: ["etf-catalog": etfs]).count == 1)
        precondition(ReferenceSearch.candidates("300ETF", market: "A", snapshots: ["etf-catalog": etfs]).count == 1)
        let etf = ReferenceWatch(id: UUID(), name: search[0].name, symbol: search[0].symbol, market: search[0].market, exchange: search[0].exchange)
        precondition(etf.isETF && etf.marketGroup == "A" && etf.currency == "CNY")
        precondition(etf.quote.endpoint == "fund_daily" && etf.quote.dateField == "trade_date" && etf.history.endpoint == "fund_daily")
        precondition(etf.quote.dailyMarket == .china && etf.fundamentals.isEmpty && ReferenceHistory.stock(etf).peRequest() == nil && ReferenceHistory.stock(etf).percentileRequest() == nil)
        let etfQuote = snapshot([["ts_code": .text(etf.symbol), "trade_date": .text("20261210"), "close": .number(4.093), "pct_chg": .number(0.5898)]], date: "trade_date")
        precondition(etf.latestPoint(quote: etfQuote, history: [], now: now)?.value == 4.093)
        let encoded = try JSONEncoder().encode(etf), decoded = try JSONDecoder().decode(ReferenceWatch.self, from: encoded)
        precondition(decoded == etf && decoded.isETF, "New asset categories use the existing watch schema without a data migration")

        func member(_ symbol: String, _ name: String, _ day: String, _ type: String) -> ReferenceRow {
            ["ts_code": .text(symbol), "name": .text(name), "trade_date": .text(day), "type": .text(type)]
        }
        let connect = ["connect-catalog-SH_HK": snapshot([member("00700.HK", "腾讯控股", "20261211", "SH_HK"), member("01700.HK", "测试股份", "20261211", "SH_HK"), member("00005.HK", "汇丰控股", "20261210", "SH_HK")], date: "trade_date"),
                       "connect-catalog-SZ_HK": snapshot([member("00700.HK", "腾讯控股", "20261211", "SZ_HK")], date: "trade_date")]
        let hkFound = ReferenceSearch.candidates("700", market: "HK", snapshots: connect)
        precondition(hkFound.first?.symbol == "00700.HK" && hkFound.count == 2, "Short HK codes match zero-padded codes, with exact numeric matches first")
        precondition(ReferenceSearch.candidates("腾讯", market: "HK", snapshots: connect).count == 1, "Union and deduplicate both southbound lists")
        precondition(ReferenceSearch.candidates("汇丰", market: "HK", snapshots: connect).isEmpty, "Old membership records must not re-add removed securities")
        let hk = ReferenceWatch(id: UUID(), name: "腾讯控股", symbol: "00700.HK", market: "HK", exchange: "HKEX")
        precondition(hk.currency == "HKD" && hk.quote.endpoint == "hk_daily" && hk.history.endpoint == "hk_daily")
        precondition(hk.history.dailyMarket == .hongKong && ReferenceTradingMarket.hongKong.calendarRequest().endpoint == "hk_tradecal")
        precondition(hk.fundamentals.isEmpty && ReferenceHistory.stock(hk).peRequest() == nil)
        let packet = #"{"code":0,"data":{"fields":["ts_code","trade_date","close","pct_chg"],"items":[["00700.HK","20261210",344.6,-1.37]]}}"#
        let provider = ReferenceProvider(configuration: config) { _, _ in
            (Data(packet.utf8), HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let quote = try await provider.fetch(hk.quote, key: "fixture", now: now)
        precondition(quote.dateField == "trade_date" && quote.dataDate == "20261210", "Hong Kong quotes use the actual daily trading date")
        let hkCalendar = snapshot([("20261210", 1.0), ("20261211", 1), ("20261212", 0), ("20261213", 0), ("20261214", 1)].map { ["cal_date": .text($0.0), "is_open": .number($0.1)] }, date: "cal_date")
        let historical = snapshot([("20241210", 200.0), ("20251210", 300), ("20260610", 320), ("20260910", 340), ("20261110", 350), ("20261209", 349.4)].map {
            ["ts_code": .text(hk.symbol), "trade_date": .text($0.0), "close": .number($0.1)]
        }, date: "trade_date")
        let returns = ReferenceIndexReturn.calculate(stock: hk, quote: quote, history: historical, now: now)
        precondition(returns.compactMap(\.value).count == 4 && abs(returns[3].value! - 14.866666666666667) < 1e-8)
        precondition(hk.latestPoint(quote: quote, history: ReferenceHistory.stock(hk).points(in: historical, now: now), now: now)?.period == "20261210")
        let closed = ISO8601DateFormatter().date(from: "2026-12-11T11:00:00Z")!
        let dailyRequest = try ReferenceTradingMarket.hongKong.request(hk.quote, cached: quote, calendar: hkCalendar, now: now)
        precondition(dailyRequest == nil, "During the next session, retain the prior published daily close")
        let nextClose = try ReferenceTradingMarket.hongKong.request(hk.quote, cached: quote, calendar: hkCalendar, now: closed)
        precondition(nextClose?.params["end_date"] == "20261211", "Refresh only after the next HK publication boundary")
        let batchQuery = ReferenceHongKongBatch.request(day: "20261211")
        precondition(batchQuery.params["ts_code"] == nil && batchQuery.params["trade_date"] == "20261211" && batchQuery.params["limit"] == "5000")
        let batchPacket = #"{"code":0,"data":{"fields":["ts_code","trade_date","close","pct_chg"],"items":[["00700.HK","20261211",350.0,1.57],["00005.HK","20261211",75.0,0.25]]}}"#
        let batchProvider = ReferenceProvider(configuration: config) { request, _ in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let params = body["params"] as! [String: String]
            precondition(params["ts_code"] == nil && params["trade_date"] == "20261211", "One market call replaces per-symbol daily calls")
            return (Data(batchPacket.utf8), HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let batch = try await batchProvider.fetch(batchQuery, key: "fixture", now: closed)
        try ReferenceHongKongBatch.validate(batch, day: "20261211")
        let hsbc = ReferenceWatch(id: UUID(), name: "汇丰控股", symbol: "00005.HK", market: "HK", exchange: "HKEX")
        precondition(ReferenceHongKongBatch.summary(batch, stock: hk, cached: quote).latest?["close"]?.number == 350)
        precondition(ReferenceHongKongBatch.summary(batch, stock: hsbc, cached: nil).latest?["close"]?.number == 75)
        let appended = try ReferenceHongKongBatch.append(batch, stock: hk, cached: quote, calendar: hkCalendar, now: closed)
        precondition(appended?.rows.count == 2 && appended?.dataDate == "20261211", "Daily batch appends to an existing archive")
        let bootstrap = try ReferenceHongKongBatch.append(batch, stock: hk, cached: nil, calendar: hkCalendar, now: closed)
        precondition(bootstrap == nil, "A quote must not become an allegedly complete five-year archive")
        let gap = ReferenceSnapshot(rows: [["ts_code": .text(hk.symbol), "trade_date": .text("20261209"), "close": .number(340), "pct_chg": .number(1)]], fetchedAt: .distantPast, source: quote.source, dateField: "trade_date")
        let gapCalendar = snapshot(hkCalendar.rows + [["cal_date": .text("20261209"), "is_open": .number(1)]], date: "cal_date")
        let gapAppend = try ReferenceHongKongBatch.append(batch, stock: hk, cached: gap, calendar: gapCalendar, now: closed)
        precondition(gapAppend == nil, "Never advance past an intervening missing session")
        let absent = ReferenceWatch(id: UUID(), name: "停牌", symbol: "09999.HK", market: "HK", exchange: "HKEX")
        let absentQuote = ReferenceSnapshot(rows: [["ts_code": .text(absent.symbol), "trade_date": .text("20261210"), "close": .number(10), "pct_chg": .number(0)]], fetchedAt: now, source: quote.source, dateField: "trade_date")
        precondition(ReferenceHongKongBatch.summary(batch, stock: absent, cached: absentQuote).dataDate == "20261210", "Suspended or absent symbols retain their last actual close")
        let retainedBatch = try JSONDecoder().decode(ReferenceStatusEntry.self, from: JSONEncoder().encode(ReferenceStatusEntry(batch, request: batchQuery, now: closed)))
        precondition(retainedBatch.snapshot.rows.count == 2 && retainedBatch.isValid(now: closed.addingTimeInterval(3600)), "A restarted app can fan out the same short-lived day batch")
        let budget = ReferenceRequestBackoff.entry(batchQuery, interval: ReferenceHongKongBatch.requestInterval, now: closed)
        let restoredBudget = try JSONDecoder().decode(ReferenceStatusEntry.self, from: JSONEncoder().encode(budget))
        precondition(restoredBudget.isValid(now: closed.addingTimeInterval(3599)) && !restoredBudget.isValid(now: closed.addingTimeInterval(3600)), "Successful calls also reserve the persistent shared hourly budget")
        do { try ReferenceHongKongBatch.validate(batch, day: "20261210"); preconditionFailure("Wrong trading day accepted") } catch ReferenceFailure.malformed { }
        let duplicateBatch = ReferenceSnapshot(rows: batch.rows + batch.rows, fetchedAt: closed, source: quote.source, dateField: "trade_date")
        do { try ReferenceHongKongBatch.validate(duplicateBatch, day: "20261211"); preconditionFailure("Duplicate symbol accepted") } catch ReferenceFailure.malformed { }
        print("PASS: one HK market batch fans out to multiple stocks, safe incremental append, bootstrap/gap isolation, suspension retention and persistent hourly budget")

        let usQuery = ReferenceSearch.requests("SPY", market: "US")[0]
        let usRows: [ReferenceRow] = [["country": .text("United States"), "currency": .text("USD"), "instrument_type": .text("ETF"), "symbol": .text("SPY"), "instrument_name": .text("SPDR S&P 500 ETF"), "mic_code": .text("ARCX")]]
        let us = ReferenceSearch.candidates("SPY", market: "US", snapshots: [usQuery.id: snapshot(usRows, date: "symbol")])
        precondition(us.count == 1 && us[0].market == "US-ETF")
        let usETF = ReferenceWatch(id: UUID(), name: us[0].name, symbol: us[0].symbol, market: us[0].market, exchange: us[0].exchange)
        precondition(usETF.marketGroup == "US" && usETF.currency == "USD" && usETF.quote.params["mic_code"] == "ARCX" && usETF.fundamentals.isEmpty)
        let tltRows: [ReferenceRow] = ["XNMS", "IEXG"].map { mic in
            ["country": .text("United States"), "currency": .text("USD"), "instrument_type": .text("ETF"), "symbol": .text("TLT"), "instrument_name": .text("iShares 20+ Year Treasury Bond ETF"), "mic_code": .text(mic)]
        }
        let tltQuery = ReferenceSearch.requests("TLT", market: "US")[0]
        let tlt = ReferenceSearch.candidates("TLT", market: "US", snapshots: [tltQuery.id: snapshot(tltRows, date: "symbol")])
        precondition(tlt.count == 1 && tlt[0].exchange == "XNMS", "Secondary listings must not overwrite the provider's first US match")

        precondition(ReferenceRequestBackoff.interval("频率超限(1次/小时)") == 3600 && ReferenceRequestBackoff.interval("频率超限(10次/分钟)") == 6)
        precondition(ReferenceRequestBackoff.interval("没有接口访问权限") == nil)
        let throttled = ReferenceProvider(configuration: config) { _, _ in
            (Data(#"{"code":40203,"msg":"频率超限(1次/小时)"}"#.utf8), HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await throttled.fetch(hk.history, key: "fixture", now: now)
            preconditionFailure("Report rate limits separately from missing permission")
        } catch ReferenceFailure.rateLimited(let endpoint, let interval) { precondition(endpoint == "hk_daily" && interval == 3600) }
        let backoff = ReferenceRequestBackoff.entry(hk.history, interval: 3600, now: now)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("reference-backoff-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("status.json"), key = ReferenceRequestBackoff.id(hk.history)
        try await ReferenceDiskCache().saveStatuses([key: backoff], to: file, now: now)
        let restarted = try await ReferenceDiskCache().loadStatuses(file, now: now.addingTimeInterval(60))
        precondition(restarted[key]?.isValid(now: now.addingTimeInterval(60)) == true && !backoff.isValid(now: now.addingTimeInterval(3600)))
        print("PASS: mainland/US ETF search and quote routing, southbound membership union/deduplication, HKD daily closes, HK publication boundaries/returns and persistent API backoff")
    }

    private static func commodityPublication(config: ReferenceConfiguration, origin: URL) async throws {
        func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        let now = instant("2026-12-11T00:00:00Z")
        let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.timeZone = TimeZone(identifier: "America/New_York"); day.dateFormat = "yyyyMMdd"
        let label = DateFormatter(); label.locale = day.locale; label.timeZone = day.timeZone; label.dateFormat = "EEEE, MMMM d, yyyy"
        func json(_ value: Any) throws -> String { String(data: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]), encoding: .utf8)! }
        func element(_ tag: String, _ props: [String: Any]) -> [Any] { ["$", tag, NSNull(), props] }
        let closes = [2026: ["20260101", "20260119", "20260216", "20260525", "20260619", "20260703", "20260907", "20261012", "20261111", "20261126", "20261225"],
                      2027: ["20270101", "20270118", "20270215", "20270326", "20270531", "20270618", "20270705", "20270906", "20271011", "20271111", "20271125", "20271224"]]
        var records = "", tabs: [Any] = [], counter = 10
        for year in closes.keys.sorted() {
            var entries: [Any] = []
            for date in closes[year]! {
                let key = String(counter, radix: 16); counter += 1
                records += key + ":" + (try json(element("span", ["children": label.string(from: day.date(from: date)!)]))) + "\n"
                entries.append("$L" + key)
            }
            // Early closes are not holidays. A half-day still produces a daily yield.
            entries.append(element("p", ["children": "Early Close: Friday, April 3, 2026"]))
            tabs.append(element("$Lcomponent", ["value": "\(year)-0", "children": entries]))
        }
        let root = element("div", ["children": [element("div", ["id": "us"])] + tabs])
        records += "1:" + (try json(root)) + "\n"
        records += "2:" + (try json(element("div", ["id": "uk", "children": element("span", ["children": "Monday, April 6, 2026"])]))) + "\n"
        let html = "<script>self.__next_f.push([1," + (try json(records)) + "])</script>"
        let bond = ReferenceTradingMarket.usTreasury, query = bond.calendarRequest(now: now)
        let provider = ReferenceProvider(configuration: config) { request, secret in
            precondition(request.url == config.usBondCalendar && secret.isEmpty && request.httpBody == nil)
            return (Data(html.utf8), HTTPURLResponse(url: origin, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let calendar = try await provider.fetch(query, key: "", now: now)
        precondition(calendar.rows.count == 730 && calendar.latest?["cal_date"]?.text == "20271231")
        for (date, expected) in [("20260403", 1.0), ("20260406", 1), ("20261012", 0), ("20261111", 0), ("20270326", 0), ("20270705", 0)] {
            precondition(calendar.rows.first { $0["cal_date"]?.text == date }?["is_open"]?.number == expected)
        }
        let columbus = try bond.publishedDay(in: calendar, now: instant("2026-10-12T22:05:00Z"))
        precondition(columbus.period == "20261009", "Treasuries use their bond-market holiday calendar, including Columbus Day")
        let halfDay = try bond.publishedDay(in: calendar, now: instant("2026-04-03T22:05:00Z"))
        precondition(halfDay.period == "20260403", "An early close still publishes rates; it must not be treated as a full holiday")
        do {
            _ = try ReferencePublicationCalendar.usTreasury(html.replacingOccurrences(of: "$La", with: "$Lffff"), query: query, now: now)
            preconditionFailure("Missing holiday records must not silently turn into trading days")
        } catch ReferenceFailure.malformed { }
        do {
            _ = try ReferencePublicationCalendar.usTreasury("<html>unavailable</html>", query: query, now: now)
            preconditionFailure("Unknown official page formats must preserve cache, not guess holidays")
        } catch ReferenceFailure.malformed { }
        if let path = ProcessInfo.processInfo.environment["HAKO_TEST_US_BOND_HTML"] {
            let live = try ReferencePublicationCalendar.usTreasury(String(contentsOfFile: path, encoding: .utf8), query: query, now: now)
            precondition(live.rows.count >= 365 && live.rows.first { $0["cal_date"]?.text == "20261012" }?["is_open"]?.number == 0)
            print("PASS: actual official U.S. bond-calendar document, \(live.rows.count) covered days")
        }

        let localProvider = ReferenceProvider(configuration: config) { _, _ in preconditionFailure("Continuous-source calendars must not consume API quota") }
        for market in [ReferenceTradingMarket.spotGold, .foreignExchange] {
            let continuous = try await localProvider.fetch(market.calendarRequest(now: now), key: "", now: now)
            precondition(continuous.rows.allSatisfy { $0["is_open"]?.number == 1 }, "The actual source publishes continuous daily bars, including weekends")
            for (time, expected) in [("2026-12-10T13:14:59Z", "20261209"), ("2026-12-10T13:15:00Z", "20261210"),
                                     ("2026-06-30T14:14:59Z", "20260629"), ("2026-06-30T14:15:00Z", "20260630"),
                                     ("2026-12-12T13:15:00Z", "20261212")] {
                let target = try market.publishedDay(in: continuous, now: instant(time))
                precondition(target.period == expected, "Continuous candles finalize only after the next source midnight, including Sydney DST")
            }
            let descriptor: ReferenceHistory = market == .spotGold ? .gold : .exchangeRate
            let history = descriptor.request(now: now)
            let old = ReferenceSnapshot(rows: [["datetime": .text("2026-12-09"), "close": .number(100)]], fetchedAt: instant("2026-12-10T12:00:00Z"), source: history.source, dateField: "datetime")
            let before = try market.request(history, cached: old, calendar: continuous, now: instant("2026-12-10T13:14:59Z"))
            let after = try market.request(history, cached: old, calendar: continuous, now: instant("2026-12-10T13:15:00Z"))!
            precondition(before == nil && after.params["start_date"] == "2026-12-10" && after.params["end_date"] == "2026-12-10 23:59:59")
            precondition(history.params["timezone"] == "Australia/Sydney" && history.incremental?.closedDayZone == "Australia/Sydney")
            let empty = ReferenceSnapshot(rows: [], fetchedAt: instant("2026-12-10T13:15:00Z"), source: history.source, dateField: history.dateField)
            let kept = try history.incremental!.merge(empty, cached: old, query: after, now: empty.fetchedAt)
            precondition(kept.rows == old.rows, "A delayed continuous candle must retain all historical observations")
        }
        let gold = ReferenceTradingMarket.shanghaiGold, china = ReferenceTradingMarket.chinaBond
        precondition(gold.calendarRequest().params["exchange"] == "SGE" && gold.calendarRequest().endpoint == "trade_cal")
        precondition(china.calendarRequest().params["exchange"] == "IB" && china.calendarRequest().endpoint == "trade_cal")
        func domesticCalendar(_ market: ReferenceTradingMarket, saturdayOpen: Bool) -> ReferenceSnapshot {
            .init(rows: ["20261008", "20261009", "20261010"].map { ["cal_date": .text($0), "is_open": .number($0 == "20261010" && !saturdayOpen ? 0 : 1)] },
                fetchedAt: now, source: market.calendarRequest().source, dateField: "cal_date")
        }
        let goldDay = try gold.publishedDay(in: domesticCalendar(gold, saturdayOpen: false), now: instant("2026-10-10T09:30:00Z"))
        let bondDay = try china.publishedDay(in: domesticCalendar(china, saturdayOpen: true), now: instant("2026-10-10T09:30:00Z"))
        precondition(goldDay.period == "20261009" && bondDay.period == "20261010", "A domestic bond make-up workday must not be mistaken for an SGE weekend closure")
        let chinaHistory = ReferenceHistory.chinaTreasury(10).request(now: instant("2026-10-10T09:30:00Z"))
        let fields = Dictionary(uniqueKeysWithValues: chinaHistory.fields.map { ($0, $0 == "trade_date" ? ReferenceValue.text("20261009") : .number(2)) })
        let cached = ReferenceSnapshot(rows: [fields], fetchedAt: instant("2026-10-09T10:00:00Z"), source: chinaHistory.source, dateField: chinaHistory.dateField)
        let notYet = try china.request(chinaHistory, cached: cached, calendar: domesticCalendar(china, saturdayOpen: true), now: instant("2026-10-10T09:29:59Z"))
        let ready = try china.request(chinaHistory, cached: cached, calendar: domesticCalendar(china, saturdayOpen: true), now: instant("2026-10-10T09:30:00Z"))!
        precondition(notYet == nil && ready.params["startDate"] == "2026-10-10" && ready.params["endDate"] == "2026-10-10" && ready.params["end_date"] == nil,
            "ChinaBond publication uses 17:30 precisely and the provider's camel-case ISO date parameters")
        precondition(ReferenceHistory.gold.request().dailyMarket == .spotGold && ReferenceHistory.exchangeRate.request().dailyMarket == .foreignExchange)
        precondition(ReferenceHistory.domesticGold.request().dailyMarket == .shanghaiGold && ReferenceHistory.treasury(10).request().dailyMarket == .usTreasury)
        precondition(ReferenceHistory.chinaTreasury(10).request().dailyMarket == .chinaBond)
        precondition(ReferenceCatalog.gold.dailyMarket == .spotGold && ReferenceCatalog.fx("USD/CNY").dailyMarket == .foreignExchange, "Home gold and FX reuse the same daily publication boundaries as their history")
        print("PASS: SGE/IB calendars, 17:30 bond publication, U.S. bond holidays/half-days, continuous gold/FX candles, Sydney DST, target-day query bounds and delayed-publication retention")
    }

    private static func dailyPublication() throws {
        func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        func schedule(_ market: ReferenceTradingMarket, from: String, count: Int, holidays: Set<String> = []) -> ReferenceSnapshot {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = market.zone
            let formatter = DateFormatter(); formatter.timeZone = market.zone; formatter.dateFormat = "yyyyMMdd"
            let start = formatter.date(from: from)!
            let rows: [ReferenceRow] = (0..<count).map { offset in
                let date = calendar.date(byAdding: .day, value: offset, to: start)!, day = formatter.string(from: date)
                let weekday = calendar.component(.weekday, from: date)
                return ["cal_date": .text(day), "is_open": .number(weekday != 1 && weekday != 7 && !holidays.contains(day) ? 1 : 0)]
            }
            return .init(rows: rows, fetchedAt: start, source: market.calendarRequest().source, dateField: "cal_date")
        }
        let market = ReferenceTradingMarket.china
        let calendar = schedule(market, from: "20261201", count: 31, holidays: ["20261214"])
        let before = instant("2026-12-15T09:59:59Z"), after = instant("2026-12-15T10:00:00Z")
        let index = ReferenceIndex.china[0], query = ReferenceHistory.index(index).request(now: after)
        func snapshot(_ day: String, checked: Date) -> ReferenceSnapshot {
            .init(rows: [["ts_code": .text(index.id), "trade_date": .text(day), "close": .number(3600), "pct_chg": .number(0), "amount": .number(1), "vol": .number(1)]],
                fetchedAt: checked, source: query.source, dateField: "trade_date")
        }
        let old = snapshot("20261211", checked: instant("2026-12-11T11:00:00Z"))
        for time in ["2026-12-12T11:00:00Z", "2026-12-13T11:00:00Z", "2026-12-14T11:00:00Z", "2026-12-15T09:59:59Z"] {
            let request = try market.request(query, cached: old, calendar: calendar, force: true, now: instant(time))
            precondition(request == nil, "Completed daily history survives weekends, exchange holidays and the next session before publication, even on pull-to-refresh")
        }
        let delta = try market.request(query, cached: old, calendar: calendar, now: after)!
        precondition(delta.params["start_date"] == "20261212" && delta.params["end_date"] == "20261215")
        let initiallyMissing = try market.request(query, cached: nil, calendar: calendar, now: before)!
        precondition(initiallyMissing.params["end_date"] == "20261211", "Initial history requests must exclude the unclosed/unpublished current session")
        let quote = try market.request(index.request, cached: old, calendar: calendar, now: after)!
        precondition(quote.params["end_date"] == "20261215" && quote.params["limit"] == "2")
        let recentlyChecked = snapshot("20261211", checked: instant("2026-12-15T09:55:00Z"))
        let firstCheck = try market.request(query, cached: recentlyChecked, calendar: calendar, now: after)
        precondition(firstCheck != nil, "A new publication boundary bypasses the ordinary thirty-minute freshness interval")
        let empty = ReferenceSnapshot(rows: [], fetchedAt: after, source: query.source, dateField: query.dateField)
        let waiting = try query.incremental!.merge(empty, cached: old, query: delta, now: after)
        precondition(waiting.dataDate == "20261211", "An unpublished response preserves the last available close")
        let tooSoon = try market.request(query, cached: waiting, calendar: calendar, now: after.addingTimeInterval(60))
        let retry = try market.request(query, cached: waiting, calendar: calendar, now: after.addingTimeInterval(1801))
        precondition(tooSoon == nil && retry != nil, "A delayed publication is retried after the request interval without redownloading the archive")
        let complete = snapshot("20261215", checked: after)
        let tomorrow = try market.request(query, cached: complete, calendar: calendar, now: instant("2026-12-16T09:00:00Z"))
        precondition(tomorrow == nil)
        let partial = snapshot("20261215", checked: instant("2026-12-15T09:55:00Z"))
        let recheck = try market.request(index.request, cached: partial, calendar: calendar, now: after)
        precondition(recheck != nil, "A daily summary obtained before publication is revalidated after the publication boundary")
        do {
            _ = try market.request(query, cached: old, calendar: nil, now: after)
            preconditionFailure("Unknown trading calendars must not guess a weekday schedule or download another full history")
        } catch ReferenceFailure.invalid { }
        let incomplete = ReferenceSnapshot(rows: Array(calendar.rows.dropLast(17)), fetchedAt: after, source: query.source, dateField: "cal_date")
        do {
            _ = try market.request(query, cached: old, calendar: incomplete, now: after)
            preconditionFailure("Calendar coverage gaps must remain explicit")
        } catch ReferenceFailure.invalid { }
        let us = ReferenceTradingMarket.usa
        let spring = schedule(us, from: "20260301", count: 15)
        let winterBefore = try us.publishedDay(in: spring, now: instant("2026-03-06T22:59:59Z")).period
        let winterAfter = try us.publishedDay(in: spring, now: instant("2026-03-06T23:00:00Z")).period
        let summerBefore = try us.publishedDay(in: spring, now: instant("2026-03-09T21:59:59Z")).period
        let summerAfter = try us.publishedDay(in: spring, now: instant("2026-03-09T22:00:00Z")).period
        precondition(winterBefore == "20260305" && winterAfter == "20260306")
        precondition(summerBefore == "20260306" && summerAfter == "20260309", "US publication follows Eastern daylight saving time, not a fixed UTC hour")
        let thanksgiving = schedule(us, from: "20261120", count: 12, holidays: ["20261126"])
        let holiday = try us.publishedDay(in: thanksgiving, now: instant("2026-11-26T23:30:00Z")).period
        precondition(holiday == "20261125")
        let restored = index.request.dailyStatus(cached: nil, archive: old)!
        precondition(restored.rows.count == 1 && restored.dataDate == old.dataDate && restored.fetchedAt == old.fetchedAt)
        let restoredRequest = try market.request(index.request, cached: restored, calendar: calendar, now: before)
        precondition(restoredRequest == nil, "Restarting after a disposable status expires reuses the permanent daily archive without another quote download")
        let updatedSummary = index.request.dailyStatus(cached: old, archive: complete)!
        precondition(updatedSummary.dataDate == "20261215", "A newer archive also updates an older in-memory daily summary")
        precondition(index.request.dailyMarket == .china && query.dailyMarket == .china)
        precondition(ReferenceHistory.index(ReferenceIndex.usa[0]).request().dailyMarket == .usa)
        let stock = ReferenceWatch(id: UUID(), name: "测试美股", symbol: "NVDA", market: "US", exchange: "XNGS")
        precondition(stock.history.dailyMarket == .usa && stock.quote.dailyMarket == .usa)
        precondition(ReferenceHistory.stock(stock).percentileRequest() == nil)
        precondition(ReferenceHistory.vix.request().dailyMarket == .usa && ReferenceHistory.turnover("marketSH").request().dailyMarket == .china)
        precondition(ReferenceCatalog.gold.dailyMarket == .spotGold && ReferenceCatalog.cpi.dailyMarket == nil, "Gold uses closed daily bars while monthly macro series keep daily checks")
        for entry in ReferenceTradingMarket.allCases {
            let request = entry.calendarRequest(now: after)
            precondition(request.statusPolicy == .collection && request.dailyMarket == nil && request.incremental == nil)
            precondition(ReferenceCacheIdentity.isHistory(request.id) && request.fields == ["cal_date", "is_open"])
            precondition(calendar.currentStatus(for: request).rows.count == calendar.rows.count, "Calendar storage retains every open and closed day")
        }
        print("PASS: exchange-calendar daily publication, weekend/holiday retention, delayed releases, fresh-boundary bypass, restart archive reuse, US DST and missing-calendar safety")
    }

    private static func yearToDateReturns() {
        let now = ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z")!
        let stock = ReferenceWatch(id: UUID(), name: "测试", symbol: "600036.SH", market: "A", exchange: "SSE")
        func snapshot(_ rows: [(String, Double)]) -> ReferenceSnapshot {
            .init(rows: rows.map { ["ts_code": .text(stock.symbol), "trade_date": .text($0.0), "close": .number($0.1)] }, fetchedAt: now, source: "fixture", dateField: "trade_date")
        }
        let history = snapshot([("20251230", 95), ("20251231", 100), ("20260102", 110), ("20260331", 120)])
        let descriptor = ReferenceHistory.stock(stock)
        let prepared = ReferenceHistorySeries.prepare(descriptor, snapshot: history, range: .yearToDate, now: now)
        precondition(prepared.returnBaseline?.period == "20251231" && prepared.rangeReturn == 20)
        precondition(prepared.points.map(\.period) == ["20260102", "20260331"], "YTD chart excludes the previous-year baseline while retaining it for return calculation")
        let summary = ReferenceIndexReturn.calculate(stock: stock, quote: snapshot([("20260331", 120)]), history: history, now: now)
        precondition(summary.last?.range == .yearToDate && summary.last?.value == prepared.rangeReturn)
        let freshQuote = ReferenceHistorySeries.prepare(descriptor, snapshot: history, quote: snapshot([("20260401", 130)]), range: .yearToDate, now: now)
        precondition(freshQuote.latest?.period == "20260401" && freshQuote.rangeReturn == 30, "Readout uses the latest valid daily close even while the history update is pending")
        let priorClose = snapshot([("20251231", 100)])
        let yearClosed = ReferenceHistorySeries.prepare(descriptor, snapshot: priorClose, range: .yearToDate, now: ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!)
        precondition(yearClosed.points.isEmpty && yearClosed.rangeReturn == 0, "No new-year trade yet retains the previous close with a zero YTD return")
        let missing = ReferenceHistorySeries.prepare(descriptor, snapshot: snapshot([("20260102", 110), ("20260331", 120)]), range: .yearToDate, now: now)
        precondition(missing.returnBaseline == nil && missing.rangeReturn == nil, "Missing previous-year close cannot become a fabricated first-January baseline")
        let january = ISO8601DateFormatter().date(from: "2027-01-01T01:00:00Z")!
        let shanghai = ReferenceTradingMarket.china.zone, newYork = ReferenceTradingMarket.usa.zone
        let chinaStart = ReferenceHistoryRange.yearToDate.start(endingAt: january, now: january, marketTimeZone: shanghai)
        let usStart = ReferenceHistoryRange.yearToDate.start(endingAt: january, now: january, marketTimeZone: newYork)
        precondition(ReferenceFormatting.day(chinaStart) == "20270101" && ReferenceFormatting.day(usStart) == "20260101", "Current year follows each market's local clock")
        let before = ISO8601DateFormatter().date(from: "2026-12-31T15:59:00Z")!
        let after = ISO8601DateFormatter().date(from: "2026-12-31T16:01:00Z")!
        precondition(ReferenceIndexReturn.cacheVersion(quote: nil, history: priorClose, marketTimeZone: shanghai, now: before) != ReferenceIndexReturn.cacheVersion(quote: nil, history: priorClose, marketTimeZone: shanghai, now: after))
        precondition(ReferenceIndexReturn.cacheVersion(quote: nil, history: priorClose, marketTimeZone: newYork, now: before) == ReferenceIndexReturn.cacheVersion(quote: nil, history: priorClose, marketTimeZone: newYork, now: after))
        precondition(!ReferenceHistory.gold.ranges.contains(.yearToDate) && !ReferenceHistory.domestic[0].ranges.contains(.yearToDate))
        print("PASS: five summary periods, YTD previous-year close, chart/readout alignment, missing baselines, fresh quotes, market-local year rollover and cache invalidation")
    }

    private static func pePercentiles() {
        let now = ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z")!
        let stock = ReferenceWatch(id: UUID(), name: "测试股票", symbol: "600036.SH", market: "A", exchange: "SSE")
        let item = ReferenceHistory.stock(stock)
        func row(_ day: String, _ pe: Double, symbol: String? = nil) -> ReferenceRow {
            ["ts_code": .text(symbol ?? stock.symbol), "trade_date": .text(day), "pe_ttm": .number(pe)]
        }
        func snapshot(_ rows: [ReferenceRow]) -> ReferenceSnapshot {
            .init(rows: rows, fetchedAt: now, source: item.request().source, dateField: "trade_date")
        }
        let source = snapshot([
            row("20200330", 1), row("20210330", 10), row("20210331", 20), row("20220331", 20),
            row("20250331", 30), row("20260331", 20), row("20260402", 1000),
            row("20260230", 50), row("20260301", 999, symbol: "000001.SZ"),
            row("20260302", 0), row("20260303", -5), row("20260304", .infinity),
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260305"), "pe_ttm": .null]
        ])
        let values = ReferencePEPercentilePoint.prepare(snapshot: source, symbol: stock.symbol, range: .fiveYears, now: now)
        let latest = values.last!
        precondition(latest.period == "20260331" && latest.sampleStart == "20210331" && latest.sampleCount == 4,
            "The rolling window includes its five-year boundary and excludes earlier, future and invalid PE observations")
        precondition(abs(latest.percentile - 37.5) < 1e-8, "Tied PE values receive the middle rank, not the upper rank")
        let earlier = values.first { $0.period == "20250331" }!
        let pastOnly = ReferencePEPercentilePoint.prepare(snapshot: snapshot(source.rows.filter { ($0["trade_date"]?.text ?? "") <= "20250331" }),
            symbol: stock.symbol, range: .fiveYears, now: now).last!
        precondition(earlier.percentile == pastOnly.percentile && earlier.sampleCount == pastOnly.sampleCount,
            "Later observations must not change an earlier date's percentile")
        let tied = ReferencePEPercentilePoint.prepare(snapshot: snapshot([row("20250331", 8), row("20260331", 8)]), symbol: stock.symbol, range: .fiveYears, now: now)
        precondition(tied.allSatisfy { $0.percentile == 50 }, "Single and all-equal samples have a neutral 50th percentile")
        let recent = ReferencePEPercentilePoint.prepare(snapshot: source, symbol: stock.symbol, range: .month, now: now)
        precondition(recent.count == 1 && recent.last?.percentile == latest.percentile && recent.last?.sampleCount == 4,
            "Changing the display range must not change the underlying five-year reference window")
        let prices = snapshot([
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260331"), "close": .number(42)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260330"), "close": .number(40)]
        ])
        let series = ReferenceHistorySeries.prepare(item, snapshot: prices, percentileValuation: source, range: .year, now: now)
        precondition(series.percentilePrices.count == 1 && series.percentilePrices[0].point.value == 42 && series.percentilePrices[0].sample.percentile == 37.5,
            "Price and percentile curves pair exact trading dates; missing PE must not be filled with zero")
        let request = item.percentileRequest(now: now)!
        precondition(request.params["start_date"] == "20160401" && request.params["end_date"] == "20260401" && request.params["ts_code"] == stock.symbol)
        precondition(request.endpoint == "daily_basic" && request.incremental != nil && ReferenceCacheIdentity.isHistory(request.id))
        precondition(request.id != item.peRequest()!.id && item.detailRequests.contains { $0.id == request.id },
            "The new ten-year sample archive is independent from the existing five-year PE archive")
        let tomorrow = request.incremental!.request(request, cached: snapshot([row("20260330", 20)]), now: now)
        precondition(tomorrow?.params["start_date"] == "20260331", "Sample archives update incrementally after their last stored date")
        precondition(ReferenceHistory.index(ReferenceIndex.china[0]).percentileRequest() == nil)
        let us = ReferenceWatch(id: UUID(), name: "测试美股", symbol: "NVDA", market: "US", exchange: "XNGS")
        precondition(ReferenceHistory.stock(us).percentileRequest() == nil, "Unsupported providers must not invent PE data")

        // Compare the sliding rank implementation against a direct calculation
        // on a dense ten-year archive, including repeated PE values and leap years.
        let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd"; formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
        let start = formatter.date(from: "20160401")!
        let rows = (0..<3650).map { index in row(formatter.string(from: calendar.date(byAdding: .day, value: index, to: start)!), Double((index * 17) % 83 + 1)) }
        let dense = ReferencePEPercentilePoint.prepare(snapshot: snapshot(rows), symbol: stock.symbol, range: .fiveYears, now: now)
        precondition(dense.count > 1800)
        for index in stride(from: 0, to: dense.count, by: 97) {
            let point = dense[index], cutoff = formatter.string(from: calendar.date(byAdding: .year, value: -5, to: point.date)!)
            let samples = rows.filter { $0["trade_date"]!.text! >= cutoff && $0["trade_date"]!.text! <= point.period }.map { $0["pe_ttm"]!.number! }
            let lower = samples.filter { $0 < point.pe }.count, equal = samples.filter { $0 == point.pe }.count
            let expected = (Double(lower) + Double(equal) / 2) / Double(samples.count) * 100
            precondition(abs(point.percentile - expected) < 1e-8 && point.sampleCount == samples.count)
        }
        print("PASS: rolling PE percentile, ties, five-year boundaries, no future bias, exact price pairing, dense archive and permanent incremental samples")
    }

    private static func stockCycles() throws {
        let stock = ReferenceWatch(id: UUID(), name: "示例", symbol: "TEST", market: "US", exchange: "XNAS")
        let now = ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z")!
        let rows: [(String, Double)] = [("20240126", 260), ("20250102", 130), ("20250103", 100),
            ("20250110", 100), ("20250117", 80), ("20250124", 75), ("20250131", 90), ("20250203", 70)]
        let snap = try ForwardDailySeries.build(rows, watch: stock, source: "sample", from: "20240126", through: "20250203")
        let points = ReferenceHistory.stock(stock).points(in: snap, range: .all, now: now)
        let archive = ReferenceCycleArchive(points: points, fetchedAt: now, source: snap.source)
        precondition(archive.summaries[.year]?.high.value == 130 && archive.summaries[.threeYears]?.high.value == 260)
        precondition(archive.summaries[.year]?.position == 0 && archive.summaries[.tenYears] == nil && archive.summaries[.all] == nil)
        let chart = ReferenceHistorySeries.price(archive, range: .year, zone: nil)
        precondition(chart.cycle?.high.value == 130 && chart.points.last == points.last)
        precondition(archive.summaries[.fiveYears]?.high.value == 260)
        precondition(ReferenceCycleArchive.requiredRange(chart: .month, analysis: .threeYears) == .fiveYears)
        precondition(ReferenceCycleArchive.requiredRange(chart: .tenYears, analysis: .year) == .tenYears)
        precondition(ReferenceCycleArchive.requiredRange(chart: .year, analysis: .tenYears) == .tenYears)
        precondition(ReferenceCycleArchive.requiredRange(chart: .all, analysis: .tenYears) == .all)
        precondition(ReferenceCycleArchive.requiredRange(chart: .tenYears, analysis: .all) == .all)
        precondition(ReferenceHistorySeries.price(archive, range: .tenYears, zone: nil).points.isEmpty)
        let flat = ReferenceCycle([points[2], points[3]])!
        precondition(flat.position == nil && flat.drawdown == 0 && flat.rebound == 0 && flat.high == points[3])
        let cycle = ReferenceCycle([points[2], points[4], points[5], points[6]])!
        precondition(cycle.drawdown == -10 && cycle.rebound == 20 && cycle.position == 60)
        let extended = try archive.extending([("20240126", 130), ("20130102", 50)], stock: stock, from: "20130101")
        precondition(extended.daily.first?.value == 100 && extended.daily.count == points.count + 1)
        precondition(extended.summaries[.tenYears] != nil && extended.summaries[.all] == nil)
        let full = try extended.extending([("20130102", 50)], stock: stock, from: "20100101")
        precondition(full.complete && full.summaries[.all] != nil)
        precondition(ReferenceHistorySeries.price(extended, range: .all, zone: nil).points.isEmpty)
        precondition(ReferenceHistorySeries.price(full, range: .year, zone: nil).points == chart.points)
        let history = ReferenceHistorySeries.price(full, range: .all, zone: nil)
        precondition(history.returnBaseline?.value == 100 && history.rangeReturn == -30)
        do {
            _ = try archive.extending([("20230102", 40)], stock: stock, from: "20230101")
            preconditionFailure("An unanchored page must not be joined")
        } catch ReferenceFailure.invalid { }
        print("PASS: independent stock chart and analysis periods, adjusted page joins and complete history")
    }

    private static func stockTrends() throws {
        let now = ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z")!
        let stock = ReferenceWatch(id: UUID(), name: "测试股票", symbol: "600036.SH", market: "A", exchange: "SSE")
        let usStock = ReferenceWatch(id: UUID(), name: "测试美股", symbol: "NVDA", market: "US", exchange: "XNGS")
        func snapshot(_ rows: [ReferenceRow], dateField: String = "trade_date") -> ReferenceSnapshot {
            .init(rows: rows, fetchedAt: now, source: stock.history.source, dateField: dateField)
        }
        func quote(_ date: String, _ value: Double, symbol: String = "600036.SH") -> ReferenceSnapshot {
            snapshot([["ts_code": .text(symbol), "trade_date": .text(String(date.prefix(10)).replacingOccurrences(of: "-", with: "")), "close": .number(value)]], dateField: "trade_date")
        }
        let prices = snapshot([
            ["ts_code": .text(stock.symbol), "trade_date": .text("20210331"), "close": .number(40)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20230331"), "close": .number(60)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20240329"), "close": .number(60)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20250331"), "close": .number(80)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20250930"), "close": .number(120)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20251231"), "close": .number(150)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260227"), "close": .number(100)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260330"), "close": .number(110)],
            ["ts_code": .text("000001.SZ"), "trade_date": .text("20260331"), "close": .number(999)]
        ])
        let live = quote("2026-03-31 09:31:00", 120)
        let returns = ReferenceIndexReturn.calculate(stock: stock, quote: live, history: prices, now: now)
        precondition(returns.map(\.range) == [.month, .quarter, .halfYear, .year, .yearToDate])
        for (actual, expected) in zip(returns.compactMap(\.value), [20.0, -20, 0, 50, -20]) {
            precondition(abs(actual - expected) < 1e-8)
        }
        precondition(returns.compactMap(\.value).count == 5, "Stock periods use the latest daily close, calendar months and the preceding available trading day")
        let descriptor = ReferenceHistory.stock(stock)
        let points = descriptor.points(in: prices, now: now)
        precondition(points.last?.value == 110 && points.count == 8, "Other symbols must not enter a stock history")
        precondition(stock.latestPoint(quote: live, history: points, now: now)?.value == 120)
        for invalid in [quote("2026-03-29 09:31:00", 120), quote("2026-04-02 09:31:00", 120), quote("2026-02-30 09:31:00", 120), quote("2026-03-31 09:31:00", 0), quote("2026-03-31 09:31:00", 500, symbol: "000001.SZ")] {
            precondition(stock.latestPoint(quote: invalid, history: points, now: now)?.value == 110,
                "An older, future, malformed or mismatched quote must use the latest valid historical price")
        }
        let request = stock.history(now: now)
        precondition(request.id == "history-" + stock.quoteID && request.id != stock.quoteID + "-history")
        precondition(request.params["start_date"] == "20210318" && request.params["end_date"] == "20260401")
        precondition(descriptor.request(now: now).id == request.id && request.incremental != nil,
            "The complete history has its own permanent cache and is shared by periods and detail charts")
        let retainedPrices = snapshot(prices.rows.filter { $0["ts_code"]?.text == stock.symbol }.map { $0.merging(["pct_chg": .number(0)]) { old, _ in old } })
        let increment = request.incremental!.request(request, cached: retainedPrices, now: now)
        precondition(increment?.params["start_date"] == "20260331", "After the first full fetch, only newly available trading dates are requested")
        let usRequest = usStock.history(now: now)
        precondition(usRequest.params["mic_code"] == "XNGS" && usRequest.params["start_date"] == "2021-03-18")
        let usRows = snapshot([["datetime": .text("2026-03-30"), "close": .number(100)]], dateField: "datetime")
        let usQuote = snapshot([["symbol": .text("NVDA"), "datetime": .text("2026-03-31"), "close": .number(120)]], dateField: "datetime")
        let usPoints = ReferenceHistory.stock(usStock).points(in: usRows, now: now)
        precondition(usStock.latestPoint(quote: usQuote, history: usPoints, now: now)?.value == 120)
        precondition(descriptor.ranges == [.yearToDate, .month, .quarter, .halfYear, .year, .threeYears, .fiveYears, .tenYears, .all])
        precondition(ReferenceIndexReturn.periods == [.month, .quarter, .halfYear, .year, .yearToDate])
        precondition(Array(descriptor.ranges.dropLast(2)) == ReferenceHistory.index(ReferenceIndex.china[0]).ranges)
        precondition(ReferenceHistoryRange.halfYear.months == 6 && ReferenceHistoryRange.fiveYears.months == 60)
        let cutoff = descriptor.points(in: prices, range: .halfYear, now: now)
        precondition(cutoff.first?.period == "20250930", "The half-year chart excludes observations before the selected six-month range")

        let peRequest = descriptor.peRequest(now: now)!
        precondition(peRequest.endpoint == "daily_basic" && peRequest.fields == ["ts_code", "trade_date", "pe_ttm"] && peRequest.incremental != nil)
        precondition(ReferenceHistory.index(ReferenceIndex.china[0]).peRequest(now: now)?.endpoint == "index_dailybasic")
        precondition(ReferenceHistory.stock(usStock).peRequest() == nil && ReferenceHistory.index(ReferenceIndex.usa[0]).peRequest() == nil)
        let valuations = snapshot([
            ["ts_code": .text(stock.symbol), "trade_date": .text("20240329"), "pe_ttm": .number(0)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20250331"), "pe_ttm": .number(8)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20250930"), "pe_ttm": .number(12)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20251231"), "pe_ttm": .null],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260227"), "pe_ttm": .number(-1)],
            ["ts_code": .text("000001.SZ"), "trade_date": .text("20260330"), "pe_ttm": .number(999)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260331"), "pe_ttm": .number(10)]
        ])
        let prepared = ReferenceHistorySeries.prepare(descriptor, snapshot: prices, valuation: valuations, range: .fiveYears, now: now)
        precondition(prepared.cycle?.high.value == prepared.points.map(\.value).max())
        precondition(prepared.cycle?.low.value == prepared.points.map(\.value).min(),
                     "The stock header uses all closes in the selected range, including days without PE data")
        precondition(prepared.comparison.map(\.id) == ["20250331", "20250930"], "PE comparison pairs only valid same-symbol, same-day closes and positive PE TTM")
        precondition(prepared.comparison.map(\.indexedPrice) == [100, 150] && prepared.comparison.map(\.indexedPE) == [100, 150])
        precondition(prepared.comparison.last?.point.value == 120 && prepared.comparison.last?.pe == 12, "Actual values remain available for the selected point")
        let rebased = ReferenceHistorySeries.prepare(descriptor, snapshot: prices, valuation: valuations, range: .year, now: now)
        precondition(rebased.cycle?.first == rebased.points.first && rebased.cycle?.latest == rebased.points.last)
        precondition(rebased.comparison.first?.id == "20250331" && rebased.comparison.first?.indexedPE == 100)
        let dividendRequest = descriptor.dividendRequest(now: now)!
        precondition(dividendRequest.endpoint == "daily_basic" && dividendRequest.fields == ["ts_code", "trade_date", "dv_ttm"])
        precondition(dividendRequest.params == descriptor.request(now: now).params, "Dividend and price history requests use identical date coverage, including the baseline buffer")
        precondition(dividendRequest.incremental != nil && ReferenceCacheIdentity.isHistory(dividendRequest.id))
        precondition(dividendRequest.id != peRequest.id && dividendRequest.id != descriptor.percentileRequest(now: now)!.id)
        precondition(descriptor.detailRequests.contains { $0.id == dividendRequest.id })
        precondition(ReferenceHistory.stock(usStock).dividendRequest() == nil && ReferenceHistory.index(ReferenceIndex.china[0]).dividendRequest() == nil)
        for market in ["A-ETF", "HK", "US-ETF"] {
            let unsupported = ReferenceWatch(id: UUID(), name: "测试", symbol: "510300.SH", market: market, exchange: "SSE")
            precondition(ReferenceHistory.stock(unsupported).dividendRequest() == nil)
        }
        let dividendHistory = snapshot([
            ["ts_code": .text(stock.symbol), "trade_date": .text("20210331"), "dv_ttm": .number(.infinity)],
            ["ts_code": .text("000001.SZ"), "trade_date": .text("20230331"), "dv_ttm": .number(99)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20240329"), "dv_ttm": .number(.nan)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20250331"), "dv_ttm": .number(4.5), "pe_ttm": .number(-1)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20250930"), "dv_ttm": .number(0)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20251231"), "dv_ttm": .null],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260227"), "dv_ttm": .number(-1)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260330"), "dv_ttm": .number(6)],
            ["ts_code": .text(stock.symbol), "trade_date": .text("20260331"), "dv_ttm": .number(5)]
        ])
        let dividends = ReferenceHistorySeries.prepare(descriptor, snapshot: prices, dividendValuation: dividendHistory, range: .fiveYears, now: now)
        precondition(dividends.dividendPrices.map(\.id) == ["20250331", "20250930", "20260330"], "Dividend comparisons require valid same-symbol, same-day prices; missing yields are not zero-filled")
        precondition(dividends.dividendPrices.map(\.yield) == [4.5, 0, 6], "TTM yield is already a percentage; genuine zero yields remain visible independently of PE")
        precondition(dividends.dividendPrices.last?.point.value == 110)
        let dividendHalfYear = ReferenceHistorySeries.prepare(descriptor, snapshot: prices, dividendValuation: dividendHistory, range: .halfYear, now: now)
        precondition(dividendHalfYear.dividendPrices.map(\.id) == ["20250930", "20260330"], "Dividend and price overlays share the selected date interval")
        let paymentsRequest = descriptor.dividendPaymentsRequest!
        precondition(paymentsRequest.endpoint == "dividend" && paymentsRequest.params["div_proc"] == "实施" && paymentsRequest.params["limit"] == "2000")
        precondition(paymentsRequest.statusPolicy == .collection && paymentsRequest.dateField == "end_date")
        precondition(descriptor.detailRequests.contains { $0.id == paymentsRequest.id })
        func payment(_ day: String, _ amount: Double, report: String = "20241231", announcement: String = "20250301", process: String = "实施", symbol: String? = nil) -> ReferenceRow {
            ["ts_code": .text(symbol ?? stock.symbol), "end_date": .text(report), "ann_date": .text(announcement),
             "pay_date": .text(day), "ex_date": .text("20250328"), "cash_div_tax": .number(amount), "div_proc": .text(process)]
        }
        let payments = snapshot([
            payment("20250331", 1), payment("20250331", 1.5, announcement: "20250302"),
            payment("20250331", 0.5, report: "20240630"),
            payment("20250929", 0.8, report: "20250630"),
            payment("20250930", 9, process: "预案"),
            payment("20250930", 9, symbol: "000001.SZ"),
            payment("20260330", 1, announcement: "20260402"),
            payment("20260402", 1), payment("20250230", 1),
            payment("20250930", 0), payment("20250930", -1), payment("20250930", .infinity)
        ])
        let paid = ReferenceHistorySeries.prepare(descriptor, snapshot: prices, dividendValuation: dividendHistory, payments: payments, range: .fiveYears, now: now)
        precondition(paid.dividendPayments.map(\.period) == ["20250331", "20250929"], "Use actual pay_date, not ex_date, and only implemented, already-paid, same-symbol cash distributions")
        precondition(paid.dividendPayments.first?.perShare == 2 && paid.dividendPayments.first?.point?.period == "20250331", "Deduplicate revised reports and aggregate distinct distributions on the same date")
        precondition(paid.dividendPayments.last?.point == nil, "Missing same-day quotes retain the payment date marker without inventing a price")
        let paidHalfYear = ReferenceHistorySeries.prepare(descriptor, snapshot: prices, dividendValuation: dividendHistory, payments: payments, range: .halfYear, now: now)
        precondition(paidHalfYear.dividendPayments.isEmpty, "Payment annotations follow the active chart date interval")
        print("PASS: actual dividend payment dates, completed cash distributions, revised-report deduplication, date-range alignment and missing-price markers")
        print("PASS: A-share TTM dividend yield and price overlay, zero/missing/invalid values, date/symbol alignment and independent incremental history cache")
        print("PASS: A/US stock periods, daily-close comparison, full-history cache identity, incremental updates, aligned half-year through five-year ranges and PE TTM comparison")
    }
}
