import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension InvestmentMarketDataTests {
    static func twelveDailyRangeIncludesRequestedClosingSession() async throws {
        let format = InvestmentBook.snapshotDateFormatter()
        let now = ISO8601DateFormatter().date(from: "2027-01-04T12:00:00Z")!
        for (symbol, kind) in [("QQQM", InvestmentKind.etf), ("SPYM", .etf), ("SPCX", .stock)] {
            for text in ["2026-11-27", "2026-12-31"] {
                let session = format.date(from: text)!
                let next = format.string(from: InvestmentBook.addDays(1, to: session))
                let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                    let query = eastmoneyQuery(request)
                    precondition(query["start_date"] == text && query["end_date"] == next,
                                 "A single-session query must include the entire requested day, including year boundaries")
                    let type = kind == .etf ? "ETF" : "Common Stock"
                    return response(request, "{\"meta\":{\"symbol\":\"\(symbol)\",\"currency\":\"USD\",\"mic_code\":\"XNMS\",\"type\":\"\(type)\"},\"values\":[{\"datetime\":\"\(next)\",\"close\":\"999\"},{\"datetime\":\"\(text)\",\"close\":\"100\"}]}")
                }
                let result = try await provider.history(asset: asset(symbol, kind, .usd, market: "XNMS"),
                    start: session, through: session, cached: nil, keys: [.twelveData: "fixture"], now: now)
                precondition(result.count == 1 && result[0].day == session && result[0].price == 100 && result[0].isDailyClose == true,
                             "The exact requested close must become final without importing a later bar")
            }
        }
    }

    static func twelveEmptyDatesRemainDistinctFromAPIFailures() async throws {
        let empty = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            (Data(#"{"code":400,"message":"No data is available on the specified dates. Try setting different start/end dates.","status":"error","meta":{"symbol":"AAPL","interval":"1day","exchange":""}}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await empty.history(asset: asset("AAPL", .stock, .usd), start: day(1), through: day(2), cached: nil, keys: [.twelveData: "fixture"])
            preconditionFailure("Explicit no-data response lost")
        } catch InvestmentError.noMarketData(_) { }
        for code in [400, 401, 403, 429, 500] {
            let failure = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                response(request, "{\"code\":\(code),\"message\":\"Invalid request\",\"status\":\"error\"}")
            }
            do {
                _ = try await failure.history(asset: asset("AAPL", .stock, .usd), start: day(1), through: day(2), cached: nil, keys: [.twelveData: "fixture"])
                preconditionFailure("Failed request accepted as data")
            } catch InvestmentError.noMarketData(_) { preconditionFailure("API errors must never become holiday coverage") }
            catch is InvestmentError { }
        }
    }

    static func tushareBenchmarkIdentitiesAndClosingDates() async throws {
        let formatter = InvestmentBook.snapshotDateFormatter()
        let today = formatter.date(from: "2026-11-18")!
        let now = today.addingTimeInterval(4 * 3600)
        for benchmark in InvestmentBenchmark.allCases {
            let symbol = benchmark == .hs300 ? "000300.SH" : "SPX"
            let provider = InvestmentQuoteProvider { request, secrets in
                precondition(request.url?.host == "api.tushare.pro" && secrets == ["fixture"])
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                precondition(body["api_name"] as? String == (benchmark == .hs300 ? "index_daily" : "index_global"))
                let params = body["params"] as! [String: String]
                precondition(params["ts_code"] == symbol)
                precondition(params["end_date"] == (benchmark == .hs300 ? "20261117" : "20261116"),
                             "Only query index daily bars after the next exchange-local date")
                return response(request, "{\"code\":0,\"data\":{\"fields\":[\"ts_code\",\"trade_date\",\"close\"],\"items\":[[\"\(symbol)\",\"20261116\",101],[\"\(symbol)\",\"20261117\",102],[\"\(symbol)\",\"20261118\",103]]}}")
            }
            let values = try await provider.tushareBenchmarkHistory(benchmark, from: InvestmentBook.addDays(-10, to: today),
                through: today, key: "fixture", now: now)
            precondition(values.allSatisfy { $0.isDailyClose == true && $0.source == "Tushare Pro · " + benchmark.rawValue })
            precondition(values.last?.day == InvestmentBook.addDays(-1, to: today))
            precondition(values.count == (benchmark == .hs300 ? 2 : 1))
        }
        let noRequest = InvestmentQuoteProvider { _, _ in preconditionFailure("Missing credentials must not request public fallbacks") }
        do {
            _ = try await noRequest.tushareBenchmarkHistory(.hs300, from: today, through: today, key: "", now: now)
            preconditionFailure("Missing index credentials accepted")
        } catch is InvestmentError { }
        let wrong = InvestmentQuoteProvider { request, _ in
            response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["510300.SH","20261117",10]]}}"#)
        }
        do {
            let values = try await wrong.tushareBenchmarkHistory(.hs300, from: InvestmentBook.addDays(-10, to: today), through: today, key: "fixture", now: now)
            precondition(values.isEmpty, "An ETF must never be accepted as the index benchmark")
        } catch is InvestmentError { }
    }

    static func benchmarkCacheSeparatesCredentials() async throws {
        var calls = 0
        let provider = InvestmentQuoteProvider { request, _ in
            calls += 1
            precondition(request.url?.host == "api.tushare.pro")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["000300.SH","20261117",100]]}}"#)
        }
        let cache = InvestmentBenchmarkCache(provider: provider)
        let first = InvestmentBook.snapshotDateFormatter().date(from: "2026-11-01")!
        let last = InvestmentBook.snapshotDateFormatter().date(from: "2026-11-18")!
        _ = try await cache.history(.hs300, from: first, through: last, key: "fixture-a")
        _ = try await cache.history(.hs300, from: first, through: last, key: "fixture-a")
        precondition(calls == 1, "Repeated benchmark requests should reuse the short-lived cache")
        _ = try await cache.history(.hs300, from: first, through: last, key: "fixture-b")
        precondition(calls == 2, "Changing the credential must not reuse a previous credential's benchmark response")
        do {
            _ = try await cache.history(.hs300, from: first, through: last, key: "")
            preconditionFailure("An empty credential must not expose a cached response")
        } catch is InvestmentError { }
        precondition(calls == 2)
        _ = try await cache.history(.hs300, from: first, through: last, key: "fixture-b", refresh: true)
        precondition(calls == 3, "Explicit retry must bypass the benchmark cache")
    }

    static func eastmoneySearch(_ request: URLRequest, _ entries: [[String: String]]) throws -> (Data, URLResponse) {
        (try JSONSerialization.data(withJSONObject: ["QuotationCodeTable": ["Status": 0, "Data": entries]]),
         HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    static func eastmoneyBars(_ request: URLRequest, code: String, market: Int, bars: [String]) throws -> (Data, URLResponse) {
        (try JSONSerialization.data(withJSONObject: ["rc": 0, "data": ["code": code, "market": market, "klines": bars]]),
         HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    static func eastmoneyQuery(_ request: URLRequest) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    }

    static func eastmoneyCatalogFindsNamesCodesAndMarkets() async throws {
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            precondition(request.url?.host == "searchapi.eastmoney.com" && secrets.isEmpty)
            precondition(eastmoneyQuery(request)["type"] == "14")
            return try eastmoneySearch(request, [
                ["Code": "600036", "Name": "招商银行", "Classify": "AStock", "MktNum": "1"],
                ["Code": "600036", "Name": "招商银行", "Classify": "AStock", "MktNum": "1"],
                ["Code": "600036", "Name": "错误市场", "Classify": "AStock", "MktNum": "0"],
                ["Code": "000001", "Name": "平安银行", "Classify": "AStock", "MktNum": "0"],
                ["Code": "920002", "Name": "万达轴承", "Classify": "AStock", "MktNum": "0"],
                ["Code": "510300", "Name": "沪深300ETF", "Classify": "Fund", "MktNum": "1"],
                ["Code": "159919", "Name": "沪深300ETF嘉实", "Classify": "Fund", "MktNum": "0"],
                ["Code": "110022", "Name": "易方达消费行业股票", "Classify": "OTCFUND", "MktNum": "150"]])
        }
        let cases: [(String, InvestmentKind, Set<String>)] = [
            ("招商", .stock, ["600036.SH"]), ("6000", .stock, ["600036.SH"]),
            ("600036", .stock, ["600036.SH"]), ("600036.SH", .stock, ["600036.SH"]),
            ("600036.SZ", .stock, []), ("银行", .stock, ["600036.SH", "000001.SZ"]),
            ("920002", .stock, ["920002.BJ"]),
            ("沪深300", .etf, ["510300.SH", "159919.SZ"]), ("510300.SH", .etf, ["510300.SH"]),
            ("510300", .stock, []), ("易方达消费", .fund, ["110022.OF"]), ("110022.OF", .fund, ["110022.OF"])]
        for (query, kind, expected) in cases {
            let rows = try await provider.searchInstruments(.init(query: query, kind: kind, currency: .cny), keys: [:])
            precondition(Set(rows.map(\.code)) == expected && rows.count == expected.count, query)
        }
    }

    static func twelveUSCatalogSeparatesStocksAndETFs() async throws {
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            let query = eastmoneyQuery(request)
            precondition(request.url?.host == "api.twelvedata.com" && request.url?.path == "/symbol_search")
            precondition(query["apikey"] == "fixture" && secrets == ["fixture"])
            return response(request, #"""
                {"data":[
                {"symbol":"AAPL","instrument_name":"Apple Inc","instrument_type":"Common Stock","mic_code":"XNAS","currency":"USD","country":"United States"},
                {"symbol":"AAPL22","instrument_name":"Apple Notes","instrument_type":"Bond","mic_code":"XNAS","currency":"USD","country":"United States"},
                {"symbol":"VOO","instrument_name":"Vanguard S&P 500 ETF","instrument_type":"ETF","mic_code":"ARCX","currency":"USD","country":"United States"},
                {"symbol":"AAPL","instrument_name":"Wrong country","instrument_type":"Common Stock","mic_code":"XTSE","currency":"USD","country":"Canada"},
                {"symbol":"AAPL","instrument_name":"Wrong currency","instrument_type":"Common Stock","mic_code":"XNAS","currency":"CAD","country":"United States"}]}
                """#)
        }
        let keys: [InvestmentQuoteSource: String] = [.twelveData: "fixture", .tushare: "must-not-use"]
        let stocks = try await provider.searchInstruments(.init(query: "AAPL.US", kind: .stock, currency: .usd), keys: keys)
        precondition(stocks.map(\.code) == ["AAPL"] && stocks.first?.market == "XNAS")
        let etfs = try await provider.searchInstruments(.init(query: "VOO", kind: .etf, currency: .usd), keys: keys)
        precondition(etfs.map(\.code) == ["VOO"] && etfs.first?.market == "ARCX")
        let byName = try await provider.searchInstruments(.init(query: "Apple", kind: .stock, currency: .usd), keys: keys)
        precondition(byName.map(\.code) == ["AAPL"])
        let wrong = try await provider.searchInstruments(.init(query: "VOO", kind: .stock, currency: .usd), keys: keys)
        precondition(wrong.isEmpty)
    }

    static func twelveUSCatalogConsolidatesMatchingVenueRecords() async throws {
        func row(_ code: String, _ market: String, _ name: String = "Space Exploration Technologies Corp. Class A Common Stock",
                 _ type: String = "Common Stock", country: String = "United States", currency: String = "USD") -> [String: String] {
            ["symbol": code, "mic_code": market, "instrument_name": name, "instrument_type": type,
             "currency": currency, "country": country]
        }
        func search(_ rows: [[String: String]], query: String = "SPCX", kind: InvestmentKind = .stock,
                    consolidate: Bool = true) async throws -> [InvestmentAsset] {
            let body = String(data: try JSONSerialization.data(withJSONObject: ["data": rows]), encoding: .utf8)!
            var requests = 0
            let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                requests += 1
                precondition(request.url?.path == "/symbol_search", "Consolidation must not make extra API requests")
                return response(request, body)
            }
            let result = try await provider.searchInstruments(.init(query: query, kind: kind, currency: .usd),
                keys: [.twelveData: "fixture"], consolidateUSListings: consolidate)
            precondition(requests == 1)
            return result
        }
        let spcx = [row("SPCX", "IEXG"), row("SPCX", "XNMS")]
        for rows in [spcx, Array(spcx.reversed())] {
            let result = try await search(rows)
            precondition(result.count == 1 && result[0].market == "XNMS")
            precondition(InvestmentQuoteSymbol(result[0]).twelveMIC == "XNMS", "Chosen venue must remain in quote routing")
        }
        for market in ["XNAS", "XNGS", "XNCM", "XNYS", "ARCX", "XASE", "BATS"] {
            let result = try await search([row("SPCX", "IEXG"), row("SPCX", market)])
            precondition(result.map(\.market) == [market])
        }
        let etfs = try await search([row("SPYM", "IEXG", "State Street SPDR Portfolio S&P 500 ETF", "ETF"),
                                    row("SPYM", "XNMS", "State Street SPDR Portfolio S&P 500 ETF", "ETF")], query: "SPYM", kind: .etf)
        precondition(etfs.count == 1 && etfs[0].market == "XNMS")
        let normalized = try await search([row("SPCX", "IEXG", "Example  Class A"), row("SPCX", "XNMS", "example Class A")])
        precondition(normalized.count == 1 && normalized[0].name == "example Class A")

        // Do not collapse merely similar names, share classes, subtypes, or ambiguous markets.
        for rows in [
            [row("SPCX", "IEXG"), row("SPCX", "XNMS", "Different Company Class A")],
            [row("SPCX", "IEXG"), row("SPCX", "XNMS", "Space Exploration Technologies Corp. Class B Common Stock")],
            [row("SPCX", "IEXG"), row("SPCX", "XNMS", "Space Exploration Technologies Corp. Class A Common Stock", "Preferred Stock")],
            [row("SPCX", "IEXG"), row("SPCX", "OTCM")],
            [row("SPCX", "IEXG"), row("SPCX", "XNMS"), row("SPCX", "XNYS")],
            [row("SPCX", "IEXG"), row("SPCX", "XNMS"), row("SPCX", "OTCM")],
            [row("SPCX", "XNMS"), row("SPCX", "XNYS")],
            [row("SPCX.A", "IEXG"), row("SPCX.B", "XNMS")]
        ] {
            let result = try await search(rows)
            precondition(result.count == rows.count, "Uncertain securities must remain separate")
        }
        let onlyIEX = try await search([spcx[0]])
        precondition(onlyIEX.count == 1 && onlyIEX[0].market == "IEXG")
        let foreign = try await search([spcx[0], row("SPCX", "XNMS", country: "Canada"), row("SPCX", "XNMS", currency: "CAD")])
        precondition(foreign.map(\.market) == ["IEXG"], "Country and currency filtering must precede consolidation")
        let raw = try await search(spcx, consolidate: false)
        precondition(raw.map(\.market) == ["IEXG", "XNMS"], "Saved-asset validation needs the uncollapsed catalog")
        try spcxAsset().validateCatalogIdentity(raw[0])
        precondition(InvestmentQuoteSymbol(raw[0]).twelveMIC == "IEXG")
    }

    private static func spcxAsset() -> InvestmentAsset {
        InvestmentAsset(name: "Space Exploration Technologies Corp. Class A Common Stock", code: "SPCX",
                        market: "IEXG", kind: .stock, currency: .usd)
    }

    static func latestQuotesDoNotFetchChartHistory() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-10-30T18:00:00Z")!
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            let query = eastmoneyQuery(request)
            precondition(request.url?.path == "/quote" && query["symbol"] == "SPCX")
            precondition(query["mic_code"] == "XNMS" && query["apikey"] == "fixture" && secrets == ["fixture"])
            precondition(query["start_date"] == nil && query["end_date"] == nil && query["outputsize"] == nil)
            return response(request, #"{"symbol":"SPCX","currency":"USD","mic_code":"XNMS","datetime":"2026-10-30","close":"137.36"}"#)
        }
        let quote = try await provider.latestQuote(for: asset("SPCX", .stock, .usd, market: "XNMS"), keys: [.twelveData: "fixture"], now: now)
        precondition(quote.price == Decimal(string: "137.36") && quote.isDailyClose == false)
        let target = asset("SPCX", .stock, .usd, market: "XNMS")
        for time in ["2026-10-30T21:00:00Z", "2026-10-31T03:59:59Z", "2026-10-31T04:00:00Z"] {
            let observed = ISO8601DateFormatter().date(from: time)!
            let latest = try await provider.latestQuote(for: target, keys: [.twelveData: "fixture"], now: observed)
            precondition(latest.day == day(30) && latest.isDailyClose == false,
                         "After-close and next-day latest prices must keep their actual session date and remain provisional")
            precondition(!provider.needsLatestQuote(for: target, observations: [latest], now: observed),
                         "A missing final close must not trigger repeated after-hours latest-price calls")
            var confirmed = latest; confirmed.isDailyClose = true
            precondition(!provider.needsLatestQuote(for: target, observations: [confirmed], now: observed),
                         "A saved daily close replaces the need to fetch the closed session's latest price")
        }
        for payload in [
            #"{"symbol":"OTHER","currency":"USD","mic_code":"XNMS","datetime":"2026-10-30","close":"137.36"}"#,
            #"{"symbol":"SPCX","currency":"CNY","mic_code":"XNMS","datetime":"2026-10-30","close":"137.36"}"#,
            #"{"symbol":"SPCX","currency":"USD","mic_code":"IEXG","datetime":"2026-10-30","close":"137.36"}"#,
            #"{"symbol":"SPCX","currency":"USD","mic_code":"XNMS","datetime":"2027-10-30","close":"137.36"}"#,
            #"{"code":429,"status":"error"}"#
        ] {
            let invalid = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in response(request, payload) }
            do {
                _ = try await invalid.latestQuote(for: asset("SPCX", .stock, .usd, market: "XNMS"), keys: [.twelveData: "fixture"], now: now)
                preconditionFailure("Invalid latest quotes must never be saved")
            } catch is InvestmentError { }
        }
        let etf = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["api_name"] as? String == "fund_daily", "ETF quote requests must use formal daily closes")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["159941.SZ","20261029",2.3456]]}}"#)
        }
        let etfNow = ISO8601DateFormatter().date(from: "2026-10-30T06:00:00Z")!
        let mainlandETF = asset("159941.SZ", .etf, .cny)
        precondition(!etf.needsLatestQuote(for: mainlandETF, observations: [], now: etfNow))
        let etfQuote = try await etf.latestQuote(for: mainlandETF, keys: [.tushare: "fixture"], now: etfNow)
        precondition(etfQuote.day == InvestmentBook.snapshotDateFormatter().date(from: "2026-10-29"))
        precondition(etfQuote.isDailyClose == true)
        var calls = 0
        let fund = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            calls += 1
            precondition(request.url?.path == "/f10/lsjz" && eastmoneyQuery(request)["pageSize"] == "1")
            return response(request, #"{"ErrCode":0,"TotalCount":100,"PageIndex":1,"Data":{"FundType":"001","LSJZList":[{"FSRQ":"2026-10-30","DWJZ":"1.2345"}]}}"#)
        }
        let fundQuote = try await fund.latestQuote(for: asset("110022.OF", .fund, .cny), keys: [:], now: now)
        precondition(fundQuote.price == Decimal(string: "1.2345") && calls == 1,
                     "Fetching one valuation must not paginate through fund history")
    }

    static func twelveUSEquitiesRequireKeysAndPreserveErrors() async throws {
        let unused = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in preconditionFailure("No other provider may be queried") }
        for keys: [InvestmentQuoteSource: String] in [[:], [.tushare: "fixture"], [.twelveData: "  "]] {
            do {
                _ = try await unused.searchInstruments(.init(query: "AAPL", kind: .stock, currency: .usd), keys: keys)
                preconditionFailure("Missing Twelve Data Key must be explicit")
            } catch { precondition(error.localizedDescription.contains("Twelve Data API Key")) }
            do {
                _ = try await unused.history(asset: asset("VOO", .etf, .usd), start: day(1), through: day(30), cached: nil, keys: keys)
                preconditionFailure("US history needs Twelve Data Key")
            } catch { precondition(error.localizedDescription.contains("Twelve Data API Key")) }
        }
        for code in [401, 429] {
            let rejected = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                precondition(request.url?.host == "api.twelvedata.com")
                return response(request, "{\"status\":\"error\",\"code\":\(code)}")
            }
            do {
                _ = try await rejected.history(asset: asset("AAPL", .stock, .usd), start: day(1), through: day(30), cached: nil,
                                               keys: [.twelveData: "fixture", .tushare: "must-not-use"])
                preconditionFailure("API rejection must not fall back")
            } catch is InvestmentError { }
        }
        for meta in [
            #"{"symbol":"OTHER","currency":"USD","mic_code":"XNAS"}"#,
            #"{"symbol":"AAPL","currency":"CNY","mic_code":"XNAS"}"#,
            #"{"symbol":"AAPL","currency":"USD","mic_code":"XNYS"}"#] {
            let wrong = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                response(request, "{\"meta\":\(meta),\"values\":[{\"datetime\":\"2026-10-30\",\"close\":\"20\"}]}")
            }
            do {
                _ = try await wrong.history(asset: asset("AAPL", .stock, .usd, market: "XNAS"), start: day(1), through: day(30),
                                            cached: nil, keys: [.twelveData: "fixture"])
                preconditionFailure("Wrong US identity must never be accepted")
            } catch is InvestmentError { }
        }
    }

    static func twelveNasdaqOperatingMarketIncludesSegments() async throws {
        for mic in ["XNAS", "XNMS", "XNGS", "XNCM"] {
            let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                let query = eastmoneyQuery(request)
                precondition(query["symbol"] == "QQQM" && query["interval"] == "1day")
                precondition(query["exchange"] == "NASDAQ" && query["mic_code"] == nil)
                precondition(query["country"] == "United States" && query["type"] == "ETF" && query["adjust"] == "none")
                return response(request, "{\"meta\":{\"symbol\":\"QQQM\",\"currency\":\"USD\",\"mic_code\":\"\(mic)\",\"type\":\"ETF\"},\"values\":[{\"datetime\":\"2026-10-30\",\"close\":\"250\"}]}")
            }
            let values = try await provider.history(asset: asset("QQQM", .etf, .usd, market: "XNAS"),
                start: day(1), through: day(30), cached: nil, keys: [.twelveData: "fixture"])
            precondition(values.count == 1 && values[0].price == 250)
        }
        let exact = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            let query = eastmoneyQuery(request)
            precondition(query["mic_code"] == "XNMS" && query["exchange"] == nil)
            return response(request, #"{"meta":{"symbol":"QQQM","currency":"USD","mic_code":"XNGS","type":"ETF"},"values":[{"datetime":"2026-10-30","close":"250"}]}"#)
        }
        do {
            _ = try await exact.history(asset: asset("QQQM", .etf, .usd, market: "XNMS"),
                start: day(1), through: day(30), cached: nil, keys: [.twelveData: "fixture"])
            preconditionFailure("Explicit Nasdaq segments must not be widened to other segments")
        } catch is InvestmentError { }
        for mic in ["XNYS", "IEXG", "XMEX", ""] {
            let wrong = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                response(request, "{\"meta\":{\"symbol\":\"QQQM\",\"currency\":\"USD\",\"mic_code\":\"\(mic)\",\"type\":\"ETF\"},\"values\":[{\"datetime\":\"2026-10-30\",\"close\":\"250\"}]}")
            }
            do {
                _ = try await wrong.history(asset: asset("QQQM", .etf, .usd, market: "XNAS"),
                    start: day(1), through: day(30), cached: nil, keys: [.twelveData: "fixture"])
                preconditionFailure("Nasdaq scope must reject other exchanges and missing MICs")
            } catch is InvestmentError { }
        }
        for code in [404, 429] {
            var calls = 0
            let rejected = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                calls += 1
                return response(request, "{\"status\":\"error\",\"code\":\(code)}")
            }
            do {
                _ = try await rejected.history(asset: asset("QQQM", .etf, .usd, market: "XNAS"),
                    start: day(1), through: day(30), cached: nil, keys: [.twelveData: "fixture"])
                preconditionFailure("Failed requests must remain errors")
            } catch is InvestmentError { }
            precondition(calls == 1, "Market selection must not introduce error-driven retry requests")
        }
    }

    static func eastmoneyStockConnectCatalogNormalizesCodes() async throws {
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            if request.url?.host == "push2.eastmoney.com" {
                let code = eastmoneyQuery(request)["secid"] == "116.00823" ? "00823" : "02800"
                return response(request, code == "02800"
                    ? #"{"rc":0,"data":{"f57":"02800","f107":116,"f127":"","f172":"HKD","f198":""}}"#
                    : #"{"rc":0,"data":{"f57":"00823","f107":116,"f127":"地产","f172":"HKD","f198":"HK25"}}"#)
            }
            return try eastmoneySearch(request, [
                ["Code": "00700", "Name": "腾讯控股", "Classify": "HK", "MktNum": "116", "SecurityType": "19"],
                ["Code": "02800", "Name": "盈富基金", "Classify": "HK", "MktNum": "116", "SecurityType": "6"],
                ["Code": "00823", "Name": "领展房产基金", "Classify": "HK", "MktNum": "116", "SecurityType": "6"],
                ["Code": "09010", "Name": "美元柜台", "Classify": "HK", "MktNum": "116", "SecurityType": "6"]])
        }
        for query in ["700", "00700", "00700.HK", "腾讯"] {
            let rows = try await provider.searchInstruments(.init(query: query, kind: .stock, currency: .hkd, stockConnect: true), keys: [:])
            precondition(rows.map(\.code) == ["00700.HK"] && rows.first?.settlementCurrency == .cny)
        }
        let etfs = try await provider.searchInstruments(.init(query: "2800", kind: .etf, currency: .hkd, stockConnect: true), keys: [:])
        precondition(etfs.map(\.code) == ["02800.HK"])
        let wrong = try await provider.searchInstruments(.init(query: "00700", kind: .etf, currency: .hkd, stockConnect: true), keys: [:])
        precondition(wrong.isEmpty)
        let reit = try await provider.searchInstruments(.init(query: "00823", kind: .etf, currency: .hkd, stockConnect: true), keys: [:])
        precondition(reit.isEmpty, "A REIT must not be returned as an ETF")
    }

    static func eastmoneyHistoryUsesUnadjustedClosesWithoutKeys() async throws {
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            precondition(request.url?.host == "api.tushare.pro" && secrets == ["fixture"])
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["api_name"] as? String == "daily")
            let params = body["params"] as! [String: String]
            precondition(params["ts_code"] == "600036.SH" && params["end_date"] == "20261030")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["600036.SH","20261029",31.5],["600036.SH","20261030",32.25]]}}"#)
        }
        let rows = try await provider.history(asset: asset("600036.SH", .stock, .cny), start: day(1), through: day(30), cached: nil,
                                              keys: [.tushare: "fixture", .twelveData: "must-not-use"], now: day(31))
        precondition(rows.map(\.price) == [Decimal(string: "31.50")!, Decimal(string: "32.25")!])
        precondition(rows.allSatisfy { $0.source == "Tushare Pro" && $0.isDailyClose == true })
        let unused = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in
            preconditionFailure("Missing Tushare credentials must not invoke Eastmoney")
        }
        do {
            _ = try await unused.history(asset: asset("600036.SH", .stock, .cny), start: day(1), through: day(30), cached: nil, keys: [:])
            preconditionFailure("Tushare Token must be required")
        } catch { precondition(error.localizedDescription.contains("Tushare Pro API Token")) }
    }

    static func eastmoneyDerivativeMarketsAndContractFormats() async throws {
        let cases: [(String, InvestmentKind, String)] = [
            ("RB2701.SHF", .future, "113.rb2701"), ("M2701.DCE", .future, "114.m2701"),
            ("MA2701.ZCE", .future, "115.MA701"), ("IF2612.CFX", .future, "220.IF2612"),
            ("SC2612.INE", .future, "142.sc2612"), ("SI2701.GFE", .future, "225.si2701"),
            ("10012189.SH", .option, "10.10012189"), ("90007769.SZ", .option, "12.90007769"),
            ("EB2612-P-9000.DCE", .option, "140.eb2612p9000"), ("MO2611-P-6000.CFX", .option, "221.MO2611-P-6000")]
        for (code, kind, quoteID) in cases {
            let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
                let query = eastmoneyQuery(request)
                precondition(secrets.isEmpty && query["secid"] == quoteID)
                precondition(query["forcect"] == "1" && query["iscca"] == "1")
                let parts = quoteID.split(separator: ".")
                return try eastmoneyBars(request, code: String(parts[1]), market: Int(parts[0])!, bars: ["2026-10-30,3030,3007,3032,3006,100"])
            }
            let rows = try await provider.history(asset: asset(code, kind, .cny), start: day(1), through: day(30), cached: nil, keys: [:])
            precondition(rows.first?.price == 3007)
        }
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            try eastmoneySearch(request, [["Code": "IF2612", "Name": "沪深2612", "Classify": "CFFEX", "JYS": "CFFEX",
                                          "SecurityTypeName": "期货", "MktNum": "220"]])
        }
        let matches = try await provider.searchInstruments(.init(query: "IF2612.CFX", kind: .future, currency: .cny), keys: [:])
        precondition(matches.map(\.code) == ["IF2612.CFX"])
    }

    static func eastmoneyExpiredContractsCanUseTushare() async throws {
        var hosts: [String] = []
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            hosts.append(request.url!.host!)
            if request.url?.host == "push2his.eastmoney.com" { return response(request, #"{"rc":100,"data":null}"#) }
            precondition(request.url?.host == "api.tushare.pro")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["api_name"] as? String == "fut_daily")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["RB2610.SHF","20261012",3100]]}}"#)
        }
        let rows = try await provider.history(asset: asset("RB2610.SHF", .future, .cny), start: day(1), through: day(30), cached: nil,
                                              keys: [.tushare: "fixture"])
        precondition(hosts == ["push2his.eastmoney.com", "api.tushare.pro"])
        precondition(rows.first?.price == 3100 && rows.first?.source == "Tushare Pro")
        let empty = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in response(request, #"{"rc":100,"data":null}"#) }
        do {
            _ = try await empty.history(asset: asset("RB2610.SHF", .future, .cny), start: day(1), through: day(30), cached: nil, keys: [:])
            preconditionFailure("Missing expired data must not become zero prices")
        } catch is InvestmentError { }
    }

    static func eastmoneyFundNAVPaginatesAndRejectsMoneyYields() async throws {
        var pages: [String] = []
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            precondition(request.url?.host == "api.fund.eastmoney.com" && secrets.isEmpty)
            precondition(request.value(forHTTPHeaderField: "Referer") == "https://fundf10.eastmoney.com/")
            let query = eastmoneyQuery(request)
            precondition(query["fundCode"] == "110022" && query["startDate"] == "2026-10-01" && query["endDate"] == "2026-10-30")
            pages.append(query["pageIndex"]!)
            if query["pageIndex"] == "1" {
                return response(request, #"{"ErrCode":0,"TotalCount":3,"PageIndex":1,"Data":{"FundType":"001","LSJZList":[{"FSRQ":"2026-10-30","DWJZ":"1.42","LJJZ":"9.42"},{"FSRQ":"2026-10-29","DWJZ":"1.40"}]}}"#)
            }
            return response(request, #"{"ErrCode":0,"TotalCount":3,"PageIndex":2,"Data":{"FundType":"001","LSJZList":[{"FSRQ":"2026-10-28","DWJZ":"1.39"}]}}"#)
        }
        let rows = try await provider.history(asset: asset("110022.OF", .fund, .cny), start: day(1), through: day(30), cached: nil, keys: [:])
        precondition(pages == ["1", "2"] && rows.count == 3 && rows.last?.price == Decimal(string: "1.42"))
        precondition(rows.allSatisfy { $0.isDailyClose == true && $0.source == "东方财富 · 天天基金" })
        let money = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            precondition(request.url?.host == "api.fund.eastmoney.com")
            return response(request, #"{"ErrCode":0,"TotalCount":1,"Data":{"FundType":"005","SYType":"每万份收益","LSJZList":[{"FSRQ":"2026-10-30","DWJZ":"0.2150"}]}}"#)
        }
        do {
            _ = try await money.history(asset: asset("000198.OF", .fund, .cny), start: day(1), through: day(30), cached: nil, keys: [.tushare: "unused"])
            preconditionFailure("A money-market yield is not a NAV")
        } catch let error as InvestmentError { precondition(error.localizedDescription.contains("每万份收益")) }
    }


    static func publishedFundNAVUsesPublishedDatesAndNormalPendingResults() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-26T02:00:00+08:00")!
        let format = InvestmentBook.snapshotDateFormatter()
        let today = InvestmentBook.day(now), yesterday = InvestmentBook.addDays(-1, to: today)
        let published = InvestmentBook.addDays(-2, to: today)
        let fund = asset("017302.OF", .fund, .cny)
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            precondition(eastmoneyQuery(request)["endDate"] == format.string(from: yesterday),
                         "Before the session closes, never request today's fund NAV")
            return response(request, "{\"ErrCode\":0,\"TotalCount\":1,\"Data\":{\"LSJZList\":[{\"FSRQ\":\"\(format.string(from: published))\",\"DWJZ\":\"1.2345\"}]}}")
        }
        let quote = try await provider.latestQuote(for: fund, keys: [:], now: now)
        precondition(quote.day == published && quote.isDailyClose == true, "QDII's published date must never be relabeled")
        let empty = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            response(request, #"{"ErrCode":0,"TotalCount":0,"Data":{"LSJZList":[]}}"#)
        }
        let pending = try await empty.history(asset: fund, start: yesterday, through: today, cached: nil, keys: [:], now: now)
        precondition(pending.isEmpty, "An unpublished NAV is a pending result, not a provider failure")
        let noRequest = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in preconditionFailure("A future NAV date must not reach the network") }
        let future = try await noRequest.history(asset: fund, start: today, through: today, cached: nil, keys: [:], now: now)
        precondition(future.isEmpty)
        let evening = today.addingTimeInterval(21 * 3600)
        let beforeNAV = try await noRequest.history(asset: fund, start: today, through: today, cached: nil, keys: [:], now: evening.addingTimeInterval(-1))
        precondition(beforeNAV.isEmpty, "Do not query today's NAV before the six-hour publication window")
        let publishedToday = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            precondition(eastmoneyQuery(request)["endDate"] == format.string(from: today))
            return response(request, "{\"ErrCode\":0,\"TotalCount\":1,\"Data\":{\"LSJZList\":[{\"FSRQ\":\"\(format.string(from: today))\",\"DWJZ\":\"1.3456\"}]}}")
        }
        let actual = try await publishedToday.latestQuote(for: fund, keys: [:], now: evening)
        precondition(actual.day == today && actual.isDailyClose == true, "Same-evening official NAVs remain available")
    }

    static func currentDayDailyFailuresWaitUntilNextMarketDate() async throws {
        let clock = ISO8601DateFormatter()
        let format = InvestmentBook.snapshotDateFormatter()
        let current = format.date(from: "2026-11-25")!, previous = format.date(from: "2026-11-24")!
        let cn = asset("510300.SH", .etf, .cny, market: "SH")
        var calls = 0
        let failing = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in
            calls += 1
            throw URLError(.timedOut)
        }
        let now = clock.date(from: "2026-11-25T16:00:00+08:00")!
        let absent = try await failing.history(asset: cn, start: current, through: current, cached: nil, keys: [.tushare: "fixture"], now: now)
        precondition(absent.isEmpty && calls == 1, "A current-session failure is pending and must not be retried immediately")
        do {
            _ = try await failing.history(asset: cn, start: current, through: current, cached: nil, keys: [.tushare: "fixture"], now: clock.date(from: "2026-11-26T09:00:00+08:00")!)
            preconditionFailure("The same failed query must surface on the next market date")
        } catch is URLError { }
        var mixedCalls = 0
        let mixed = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            mixedCalls += 1
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let params = body["params"] as! [String: String]
            if params["start_date"] == "20261125" { throw URLError(.timedOut) }
            precondition(params["end_date"] == "20261124")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["510300.SH","20261124",10]]}}"#)
        }
        let older = try await mixed.history(asset: cn, start: previous, through: current, cached: nil, keys: [.tushare: "fixture"], now: now)
        precondition(older.count == 1 && older[0].day == previous && mixedCalls == 2, "A current-day failure must preserve successfully fetched history")
        do {
            _ = try await failing.history(asset: cn, start: previous, through: current, cached: nil, keys: [.tushare: "fixture"], now: now)
            preconditionFailure("Do not hide a historical failure inside a mixed-date request")
        } catch is URLError { }
        let us = asset("SPYM", .etf, .usd, market: "US")
        let sameNYDate = clock.date(from: "2026-11-25T22:30:00Z")!
        let overnight = try await failing.history(asset: us, start: current, through: current, cached: nil, keys: [.twelveData: "fixture"], now: sameNYDate)
        precondition(overnight.isEmpty, "US errors remain pending until the New York date changes")
        do {
            _ = try await failing.history(asset: us, start: current, through: current, cached: nil, keys: [.twelveData: "fixture"], now: clock.date(from: "2026-11-26T05:00:00Z")!)
            preconditionFailure("New York midnight advances failure reporting even when Beijing is already next day")
        } catch is URLError { }
        var fundCalls = 0
        let fundFailure = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in
            fundCalls += 1
            throw URLError(.timedOut)
        }
        let fund = asset("017302.OF", .fund, .cny)
        let fundAbsent = try await fundFailure.history(asset: fund, start: current, through: current, cached: nil, keys: [:], now: clock.date(from: "2026-11-25T21:00:00+08:00")!)
        precondition(fundAbsent.isEmpty && fundCalls == 1, "A current NAV failure must skip the provider's transient retry")
        do {
            _ = try await fundFailure.history(asset: fund, start: current, through: current, cached: nil, keys: [:], now: clock.date(from: "2026-11-26T02:00:00+08:00")!)
            preconditionFailure("A NAV query failure on the following date must be reported")
        } catch is InvestmentError { }
        let cancelled = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in throw CancellationError() }
        do {
            _ = try await cancelled.history(asset: cn, start: current, through: current, cached: nil, keys: [.tushare: "fixture"], now: now)
            preconditionFailure("Cancellation must not become a successful empty response")
        } catch is CancellationError { }
    }

    static func localMarketsBecomeFinalAtClose() async throws {
        let format = ISO8601DateFormatter()
        let session = day(30)
        for (symbol, market, currency, secid, code, hour) in [
            ("510300.SH", "XSHG", InvestmentCurrency.cny, 1, "510300", 15),
            ("02800.HK", InvestmentAsset.stockConnectMarket, InvestmentCurrency.hkd, 116, "02800", 16)
        ] {
            let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
                if request.url?.host == "api.tushare.pro" {
                    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                    precondition(body["api_name"] as? String == (currency == .hkd ? "hk_daily" : "fund_daily"))
                    return response(request, "{\"code\":0,\"data\":{\"fields\":[\"ts_code\",\"trade_date\",\"close\"],\"items\":[[\"\(symbol)\",\"20261030\",24]]}}")
                }
                return try eastmoneyBars(request, code: code, market: secid, bars: ["2026-10-30,23,24,25,22,1"])
            }
            let close = format.date(from: "2026-10-30T\(hour):00:00+08:00")!
            let eligible = currency == .hkd ? format.date(from: "2026-10-30T18:00:00+08:00")! : close.addingTimeInterval(3600)
            let target = asset(symbol, .etf, currency, market: market)
            for now in [close.addingTimeInterval(-1), close, eligible.addingTimeInterval(-1)] {
                do {
                    _ = try await provider.history(asset: target, start: session, through: session,
                        cached: nil, keys: [.tushare: "fixture"], now: now)
                    preconditionFailure("Daily bars must not be requested before their publication window")
                } catch InvestmentError.noMarketData(_) { }
            }
            let after = try await provider.history(asset: target, start: session, through: session,
                cached: nil, keys: [.tushare: "fixture"], now: eligible)
            precondition(after.last?.isDailyClose == true)
        }
    }

    static func twelveUSCloseTimesAndWatchFreshness() async throws {
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            let query = eastmoneyQuery(request)
            precondition(request.url?.host == "api.twelvedata.com" && request.url?.path == "/time_series")
            precondition(query["apikey"] == "fixture" && secrets == ["fixture"])
            precondition(query["interval"] == "1day" && query["adjust"] == "none" && query["type"] == "ETF")
            precondition(query["country"] == "United States")
            if query["start_date"] != "2026-10-01" {
                precondition(["2026-10-16", "2026-10-30"].contains(query["start_date"] ?? "") && query["end_date"] == "2026-10-31",
                             "Watch validation uses 14 days; a current session can be queried separately")
            }
            let code = query["symbol"]!
            if code == "VOO" { precondition(query["mic_code"] == "ARCX") }
            let date = code == "OLD" ? "2026-10-01" : (query["end_date"] == "2026-10-30" ? "2026-10-29" : "2026-10-30")
            return response(request, "{\"meta\":{\"symbol\":\"\(code)\",\"currency\":\"USD\",\"mic_code\":\"ARCX\",\"type\":\"ETF\"},\"values\":[{\"datetime\":\"\(date)\",\"close\":\"500.20\"}]}")
        }
        let keys: [InvestmentQuoteSource: String] = [.twelveData: "fixture"]
        let close = InvestmentBook.usEquityClose(on: day(30))
        let symbol = asset("VOO", .etf, .usd, market: "ARCX")
        precondition(!symbol.usesEastmoneyMarketData)
        let early = try await provider.history(asset: symbol, start: day(1), through: day(30), cached: nil, keys: keys, now: close.addingTimeInterval(-60))
        let atClose = try await provider.history(asset: symbol, start: day(1), through: day(30), cached: nil, keys: keys, now: close)
        precondition(atClose.last?.day == day(29), "US daily bars must wait one hour after close")
        let eligible = close.addingTimeInterval(3600)
        let waiting = try await provider.history(asset: symbol, start: day(1), through: day(30), cached: nil, keys: keys, now: eligible.addingTimeInterval(-1))
        precondition(waiting.last?.day == day(29))
        let done = try await provider.history(asset: symbol, start: day(1), through: day(30), cached: nil, keys: keys, now: eligible)
        precondition(early.last?.day == day(29) && early.last?.isDailyClose == true && done.last?.day == day(30) && done.last?.isDailyClose == true)
        precondition(done.last?.source == "Twelve Data" && done.last?.price == Decimal(string: "500.20"))
        let watch = try await provider.watchQuotes(for: symbol, keys: keys, through: day(30))
        precondition(watch.last?.price == Decimal(string: "500.20"))
        do {
            _ = try await provider.watchQuotes(for: asset("OLD", .etf, .usd), keys: keys, through: day(30))
            preconditionFailure("Stale prices must not pass watch validation")
        } catch is InvestmentError { }
        let hk = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            precondition(request.url?.host == "api.tushare.pro")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["api_name"] as? String == "hk_daily")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["02800.HK","20261030",24]]}}"#)
        }
        let rows = try await hk.history(asset: asset("02800.HK", .etf, .hkd, market: InvestmentAsset.stockConnectMarket),
                                        start: day(1), through: day(30), cached: nil, keys: [.tushare: "fixture"])
        precondition(rows.first?.price == 24)
    }

    static func eastmoneyFailuresAndRetryAreExplicit() async throws {
        var attempts = 0
        let retry = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            attempts += 1
            if attempts == 1 { throw URLError(.networkConnectionLost) }
            return try eastmoneySearch(request, [])
        }
        let empty = try await retry.searchInstruments(.init(query: "不存在", kind: .fund, currency: .cny), keys: [:])
        precondition(empty.isEmpty && attempts == 2)
        let offline = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { _, _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await offline.searchInstruments(.init(query: "110022", kind: .fund, currency: .cny), keys: [:])
            preconditionFailure("Network failure must not be reported as no matches")
        } catch is URLError { }
    }

    static func hongKongTushareSnapshotsAndFailures() async throws {
        let target = asset("00700.HK", .stock, .hkd, market: InvestmentAsset.stockConnectMarket)
        precondition(target.usesTushareEquityData && !target.usesEastmoneyMarketData)
        let format = ISO8601DateFormatter()
        let now = format.date(from: "2026-10-30T10:00:00+08:00")!
        var apis: [String] = []
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            precondition(request.url?.host == "api.tushare.pro" && secrets == ["fixture"])
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let api = body["api_name"] as! String
            apis.append(api)
            precondition((body["params"] as! [String: String])["ts_code"] == "00700.HK")
            if api == "rt_hk_k" {
                return response(request, #"{"code":0,"data":{"fields":["ts_code","close"],"items":[["00700.HK",341]]}}"#)
            }
            precondition(api == "hk_daily")
            return response(request, #"{"code":0,"data":{"fields":["ts_code","trade_date","close"],"items":[["00700.HK","20261030",337.4]]}}"#)
        }
        let live = try await provider.latestQuote(for: target, keys: [.tushare: "fixture"], now: now)
        precondition(live.price == 341 && live.day == day(30) && live.isDailyClose == false)
        let weekend = try await provider.latestQuote(for: target, keys: [.tushare: "fixture"], now: day(31))
        precondition(weekend.day == day(30) && weekend.price == Decimal(string: "337.4") && weekend.isDailyClose == true)
        precondition(apis == ["rt_hk_k", "hk_daily"])
        var failures = 0
        let denied = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            failures += 1
            precondition(request.url?.host == "api.tushare.pro")
            return response(request, #"{"code":2002,"msg":"No permission"}"#)
        }
        do {
            _ = try await denied.latestQuote(for: target, keys: [.tushare: "fixture"], now: now)
            preconditionFailure("Permission denial must not fall back to Eastmoney")
        } catch is InvestmentError { }
        precondition(failures == 1)
    }

    static func referenceRates() async throws {
        var calls = 0
        let provider = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, secrets in
            precondition(request.url?.host == "api.tushare.pro" && secrets == ["TOKEN"])
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["api_name"] as? String == "fx_midrate")
            let params = body["params"] as! [String: String]
            let symbol = params["ts_code"]!
            calls += 1
            return response(request, "{\"code\":0,\"data\":{\"fields\":[\"ts_code\",\"trade_date\",\"mid_rate\"],\"items\":[[\"\(symbol)\",\"20261030\",\(symbol == "CNYUSD" ? "670.96" : "85.582")]]}}")
        }
        let rates = try await provider.referenceRates(for: [.usd, .hkd], start: day(1), end: day(30), keys: [.tushare: "TOKEN"])
        precondition(calls == 2 && rates[.usd]?.first?.price == Decimal(string: "6.7096") && rates[.hkd]?.first?.price == Decimal(string: "0.85582"))
        precondition(rates.values.flatMap { $0 }.allSatisfy { $0.source == "Tushare Pro" && $0.isDailyClose == true })
        do {
            _ = try await provider.referenceRates(for: [.usd], start: day(1), end: day(30), keys: [:])
            preconditionFailure("Missing Tushare token must fail without a request")
        } catch is InvestmentError { }
        precondition(calls == 2)
        let empty = InvestmentQuoteProvider(calendars: sampleTradingCalendars()) { request, _ in
            response(request, "{\"code\":0,\"data\":{\"fields\":[\"ts_code\",\"trade_date\",\"mid_rate\"],\"items\":[]}}")
        }
        let absent = try await empty.referenceRates(for: [.usd], start: day(1), end: day(30), keys: [.tushare: "TOKEN"])
        precondition(absent[.usd]?.isEmpty == true)
    }
}


extension InvestmentMarketDataTests {
    static func sharedTradingCalendarSkipsUnopenedAndHolidayQuotes() async throws {
        var calendars = sampleTradingCalendars()
        for market in ["CN_A", "HK", "US"] {
            let close = InvestmentTradingCalendar.instant(market: market, date: "2026-10-30", time: market == "CN_A" ? "15:00" : "16:00")!
            let eligible = market == "HK" ? InvestmentTradingCalendar.instant(market: market, date: "2026-10-30", time: "18:00")! : close.addingTimeInterval(3600)
            let formatter = InvestmentBook.snapshotDateFormatter()
            precondition(InvestmentTradingCalendar.lastDailyQuoteDay(calendars, market: market, now: eligible.addingTimeInterval(-1)) == formatter.date(from: "2026-10-29"),
                         "A closed session must wait for publication in \(market)")
            precondition(InvestmentTradingCalendar.lastDailyQuoteDay(calendars, market: market, now: eligible) == formatter.date(from: "2026-10-30"),
                         "The daily bar becomes eligible at its publication time in \(market)")
            let weekend = InvestmentTradingCalendar.instant(market: market, date: "2026-10-31", time: "12:00")!
            precondition(InvestmentTradingCalendar.lastDailyQuoteDay(calendars, market: market, now: weekend) == formatter.date(from: "2026-10-30"))
        }
        let hkIndex = calendars.firstIndex { $0.market == "HK" && $0.year == 2026 }!
        calendars[hkIndex].sessionOverrides["2026-10-30"] = [.init(open: "09:30", close: "12:00")]
        for (time, expected) in [("13:00", "2026-10-29"), ("17:59", "2026-10-29"), ("18:00", "2026-10-30")] {
            let now = InvestmentTradingCalendar.instant(market: "HK", date: "2026-10-30", time: time)!
            precondition(InvestmentTradingCalendar.lastDailyQuoteDay(calendars, market: "HK", now: now)
                         == InvestmentBook.snapshotDateFormatter().date(from: expected), "Hong Kong half-days still wait until 18:00")
        }
        for (time, expected) in [("2026-07-15T20:59:59Z", "2026-07-14"), ("2026-07-15T21:00:00Z", "2026-07-15"),
                                 ("2026-11-25T21:59:59Z", "2026-11-24"), ("2026-11-25T22:00:00Z", "2026-11-25")] {
            let now = ISO8601DateFormatter().date(from: time)!
            precondition(InvestmentTradingCalendar.lastDailyQuoteDay(calendars, market: "US", now: now)
                         == InvestmentBook.snapshotDateFormatter().date(from: expected), "The US publication window follows daylight saving time")
        }
        let index = calendars.firstIndex { $0.market == "US" && $0.year == 2026 }!
        var days = Array(calendars[index].tradingDays)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let holiday = utc.date(from: DateComponents(year: 2026, month: 11, day: 26))!
        days[utc.ordinality(of: .day, in: .year, for: holiday)! - 1] = "0"
        calendars[index].tradingDays = String(days)
        calendars[index].sessionOverrides["2026-11-27"] = [.init(open: "09:30", close: "13:00")]
        for (time, end) in [("2026-11-26T05:00:00Z", "2026-11-25"), ("2026-11-27T14:29:59Z", "2026-11-25"), ("2026-11-27T18:00:00Z", "2026-11-25"),
                            ("2026-11-27T18:59:59Z", "2026-11-25"), ("2026-11-27T19:00:00Z", "2026-11-27"),
                            ("2026-11-27T22:53:41Z", "2026-11-27"), ("2026-11-28T04:59:59Z", "2026-11-27"), ("2026-11-28T05:00:00Z", "2026-11-27")] {
            let now = ISO8601DateFormatter().date(from: time)!
            let provider = InvestmentQuoteProvider(calendars: calendars) { request, _ in
                precondition(request.url?.path == "/time_series", "Historical snapshots must only query daily bars")
                let session = InvestmentBook.snapshotDateFormatter().date(from: end)!
                let requested = eastmoneyQuery(request)["end_date"]!
                precondition(requested <= InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.addDays(1, to: session)))
                let returned = end == "2026-11-27" && requested <= "2026-11-27" ? "2026-11-25" : end
                return response(request, "{\"meta\":{\"symbol\":\"SPYM\",\"currency\":\"USD\",\"mic_code\":\"ARCX\",\"type\":\"ETF\"},\"values\":[{\"datetime\":\"\(returned)\",\"close\":\"100\"}]}")
            }
            let quote = try await provider.history(asset: asset("SPYM", .etf, .usd, market: "US"), start: day(1),
                through: InvestmentBook.snapshotDateFormatter().date(from: "2026-11-28")!, cached: nil,
                keys: [.twelveData: "fixture"], now: now).last!
            precondition(InvestmentBook.snapshotDateFormatter().string(from: quote.day) == end && quote.isDailyClose == true)
        }
        let pending = InvestmentQuoteProvider(calendars: calendars) { _, _ in
            preconditionFailure("A daily bar before the one-hour publication window must not reach the network")
        }
        do {
            let date = InvestmentBook.snapshotDateFormatter().date(from: "2026-11-27")!
            _ = try await pending.history(asset: asset("SPYM", .etf, .usd, market: "US"), start: date, through: date,
                                          cached: nil, keys: [.twelveData: "fixture"],
                                          now: ISO8601DateFormatter().date(from: "2026-11-27T18:59:59Z")!)
            preconditionFailure("An unpublished daily bar must be deferred")
        } catch InvestmentError.noMarketData(_) { }
        let unknown = InvestmentQuoteProvider { _, _ in preconditionFailure("Unknown calendars must not be guessed") }
        do {
            _ = try await unknown.latestQuote(for: asset("SPYM", .etf, .usd, market: "US"), keys: [.twelveData: "fixture"])
            preconditionFailure("Missing calendar accepted")
        } catch InvestmentError.noMarketData(_) { }
        let leap = InvestmentTradingCalendar(market: "CN_A", year: 2028, tradingDays: String(repeating: "1", count: 366), sessionOverrides: [:])
        precondition(leap.sessions(on: "2028-02-29")?.count == 2)
        let truncated = InvestmentTradingCalendar(market: "CN_A", year: 2028, tradingDays: String(repeating: "1", count: 365), sessionOverrides: [:])
        precondition(truncated.sessions(on: "2028-02-29") == nil)
    }

    static func sampleTradingCalendars() -> [InvestmentTradingCalendar] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return [2025, 2026, 2027].flatMap { year in
            ["CN_A", "US", "HK"].map { market in
                let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
                let count = calendar.range(of: .day, in: .year, for: first)!.count
                let days = (0..<count).map { offset in
                    let day = calendar.date(byAdding: .day, value: offset, to: first)!
                    let weekday = calendar.component(.weekday, from: day)
                    return weekday == 1 || weekday == 7 ? "0" : "1"
                }.joined()
                return InvestmentTradingCalendar(market: market, year: year, tradingDays: days, sessionOverrides: [:])
            }
        }
    }
}
