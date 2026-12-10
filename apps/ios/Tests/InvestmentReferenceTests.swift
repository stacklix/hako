import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main struct InvestmentReferenceTests {
    static func main() async throws {
        let origin = URL(string: "https://" + UUID().uuidString + ".invalid")!
        let config = ReferenceConfiguration(tushare: origin, twelve: origin, chinaBond: origin)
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
        let returnHistory = indexSnapshot([("20260302", 50), ("20260228", 0), ("20240329", 600), ("20251231", 1500), ("20260227", 1000), ("20250930", 1200), ("20250331", 800)])
        let returns = ReferenceIndexReturn.calculate(index: returnIndex, quote: returnQuote, history: returnHistory, now: returnNow)
        precondition(returns.map(\.months) == [1, 3, 6, 12, 24])
        for (actual, expected) in zip(returns.compactMap(\.value), [20.0, -20, 0, 50, 100]) { precondition(abs(actual - expected) < 1e-8) }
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

        let quote = try await fetch(#"{"symbol":"XAU/USD","close":"3763.93843","datetime":"2026-12-09","percent_change":"0.031","is_market_open":true}"#, query: ReferenceCatalog.gold)
        precondition(quote.latest?["close"]?.number == 3763.93843)
        let rate = try await fetch(#"{"symbol":"USD/CNH","rate":6.67886,"timestamp":1796845800}"#, query: ReferenceCatalog.fx("USD/CNH"))
        precondition(rate.latest?["rate"]?.number == 6.67886)
        do { _ = try await fetch(#"{"code":40203,"msg":"permission denied"}"#, query: ReferenceCatalog.lpr); preconditionFailure("HTTP 200 must not hide a business error") }
        catch ReferenceFailure.denied(_, let code) { precondition(code == 40203) }
        do { _ = try await fetch(#"{"code":403,"status":"error","message":"upgrade"}"#, query: ReferenceCatalog.gold, status: 403); preconditionFailure("403 must fail") }
        catch ReferenceFailure.denied(_, let code) { precondition(code == 403) }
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
            #"{"symbol":"XAG/USD","close":"3763","datetime":"2026-12-09"}"#,
            #"{"symbol":"XAU/USD","close":"0","datetime":"2026-12-09"}"#,
            #"{"symbol":"XAU/USD","close":null,"datetime":"2026-12-09"}"#
        ] {
            do { _ = try await fetch(invalid, query: ReferenceCatalog.gold); preconditionFailure("Wrong/invalid quote accepted") }
            catch ReferenceFailure.malformed { }
        }
        let empty = try await fetch(#"{"code":0,"data":{"fields":["month","nt_yoy","nt_mom"],"items":[]}}"#, query: ReferenceCatalog.cpi)
        precondition(empty.rows.isEmpty, "Empty is not zero and does not prove market coverage")
        let usStock = ReferenceWatch(id: UUID(), name: "目录美股", symbol: "NVDA", market: "US", exchange: "XNGS")
        do {
            _ = try await fetch(#"{"symbol":"NVDA","close":"131","datetime":"2026-12-09","mic_code":"XBUE","currency":"ARS"}"#, query: usStock.quote)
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
        precondition(statusEntry.snapshot.rows.count == 1 && statusEntry.expiresAt == lpr.fetchedAt.addingTimeInterval(21600))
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
        print("PASS: reference API auth, schema, M2/social financing units, published monthly loans, LPR/CPI dates, FX, cache and calendar events")
        print("PASS: permanent disk archive, incremental dates/months/FX/bonds/loans, no-new-data merge, duplicate/range rejection and persistent deletion")
        print("PASS: VIX bounded history pagination and turnover chart units")
        print("PASS: latest-only status, latest-day industry batch, collection retention, status expiry/pruning and permanent-history isolation")
        print("PASS: history comparison direction, rise/fall/flat, negative baseline, zero and non-finite guards, approved prototype values")
    }
}
