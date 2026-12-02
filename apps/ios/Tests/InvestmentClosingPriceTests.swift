import Foundation

@main struct InvestmentClosingPriceTests {
    static let records = InvestmentServerRecords()
    static func day(_ text: String) -> Date { records.day.date(from: text)! }
    static func check(_ value: Bool, _ message: String) { precondition(value, message) }
    static func calendars() -> [InvestmentTradingCalendar] {
        var calendar = InvestmentBook.calendar
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return [2025, 2026].flatMap { year in ["CN_A", "HK", "US"].map { market in
            let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
            let count = calendar.range(of: .day, in: .year, for: start)!.count
            let bits = (0..<count).map { offset -> String in
                let date = calendar.date(byAdding: .day, value: offset, to: start)!
                let dateText = records.day.string(from: date.addingTimeInterval(8 * 3600))
                let holiday = (market == "US" && dateText == "2026-11-26") ||
                    (market == "CN_A" && ["2026-10-01", "2026-10-02"].contains(dateText)) ||
                    (market == "HK" && dateText == "2026-10-01")
                return [1, 7].contains(calendar.component(.weekday, from: date)) || holiday ? "0" : "1"
            }.joined()
            return InvestmentTradingCalendar(market: market, year: year, tradingDays: bits,
                sessionOverrides: market == "US" ? ["2026-11-27": [.init(open: "09:30", close: "13:00")]] : [:])
        } }
    }
    static func main() throws {
        for kind in [InvestmentKind.stock, .etf] {
            for (market, code, currency) in [("SZ", "000001.SZ", InvestmentCurrency.cny),
                                            ("XHKG", "00700.HK", .hkd), ("HK_CONNECT", "00700.HK", .hkd),
                                            ("XNMS", "SPYM", .usd)] {
                let symbol = kind == .etf ? (market == "SZ" ? "159941.SZ" : (market == "XHKG" || market == "HK_CONNECT" ? "02800.HK" : code)) : code
                let asset = InvestmentAsset(name: symbol, code: symbol, market: market, kind: kind, currency: currency)
                var book = InvestmentBook(assets: [asset.id: asset], tradingCalendars: calendars())
                let old = day("2026-11-25"), required = day("2026-11-27"), saturday = day("2026-11-28"), sunday = day("2026-11-29")
                book.addQuotes([.init(day: old, price: 10, isDailyClose: true)], assetID: asset.id)
                for snapshot in [saturday, sunday] {
                    check(book.requiredClosingSession(for: asset, on: snapshot) == required, "Weekend must resolve to Friday: \(market) \(kind)")
                    check(book.positionQuote(for: asset, on: snapshot, requiresDailyPrices: true) == nil, "Missing Friday must never fall back to Wednesday")
                }
                book.addQuotes([.init(day: required, price: 11, isDailyClose: false)], assetID: asset.id)
                check(book.positionQuote(for: asset, on: sunday, requiresDailyPrices: true) == nil, "Provisional Friday is not a final close")
                book.addQuotes([.init(day: required, price: 99, source: "手动录入", isDailyClose: true)], assetID: asset.id)
                check(book.positionQuote(for: asset, on: sunday, requiresDailyPrices: true) == nil, "A manual quote is not an official daily close")
                book.addQuotes([.init(day: required, price: 12, isDailyClose: true)], assetID: asset.id)
                for snapshot in [saturday, sunday] {
                    check(book.positionQuote(for: asset, on: snapshot, requiresDailyPrices: true)?.price == 12, "Filled Friday serves both weekend snapshots")
                }
                let tradingDay = day("2026-11-30")
                let expected = market == "XNMS" ? required : tradingDay
                check(book.requiredClosingSession(for: asset, on: tradingDay) == expected, "US Monday has not closed by Beijing Monday EOD")
                if market != "XNMS" { check(book.positionQuote(for: asset, on: tradingDay, requiresDailyPrices: true) == nil, "Monday needs its own close") }
                let holiday = day(market == "XNMS" ? "2026-11-27" : "2026-10-01")
                check(book.requiredClosingSession(for: asset, on: holiday) == day(market == "XNMS" ? "2026-11-25" : "2026-09-30"), "Holiday close must follow the supplied calendar")
                book.tradingCalendars = []
                check(book.positionQuote(for: asset, on: sunday, requiresDailyPrices: true) == nil, "Unknown calendars must not guess a close")
            }
        }
        try manualRebuildRevokesAndRepairsCompleteRows()
        try intradayPricesOnlyAffectOverviewSummary()
        try missingYesterdayNeverRepeatsAnOlderGain()
        try oneMissingMarketPreservesOtherAccounts()
        try missingSnapshotReportsExplainRequiredInputs()
        try inspectionOnlyRequiresCompletedAccountingDays()
        dirtyFlagsRespectTheSnapshotInspectionWindow()
        fundNAVIsIndependent()
        print("Exact final closes: stocks/ETFs, all three markets, holidays, weekends, US cross-day, manual invalidation and late repair passed")
    }

    static func dirtyFlagsRespectTheSnapshotInspectionWindow() {
        let today = day("2026-12-02"), yesterday = day("2026-12-01")
        let base = InvestmentDataReport(checkedAt: today, firstDay: day("2024-07-12"), lastDay: today,
            accounts: 9, events: 69, snapshotDays: 873, latestSnapshotDay: yesterday,
            missingSnapshotDays: 0, issues: [])
        for dirty in [nil, Optional(today), day("2026-12-03")] {
            var report = base
            report.recordSnapshotDirtyFrom(dirty)
            check(report.snapshotCheckThrough == yesterday && report.historicalSnapshotDirtyFrom == nil,
                  "Current/future work is outside the inspected final-snapshot window")
            check(report.errors == 0 && report.notices == 0 && report.issues.isEmpty,
                  "Today's pending final snapshot is normal, not an inspection warning")
        }
        for dirty in [yesterday, day("2026-11-30")] {
            var report = base
            report.recordSnapshotDirtyFrom(dirty)
            check(report.historicalSnapshotDirtyFrom == dirty && report.notices == 1 && report.errors == 0,
                  "A historical rebuild flag must appear in the notice count and details")
            check(report.issues.last?.dates == [dirty] && report.issues.last?.title == "历史快照待重算", "Notice must identify the affected date")
        }
    }

    static func manualRebuildRevokesAndRepairsCompleteRows() throws {
        let first = day("2026-11-26"), saturday = day("2026-11-28"), sunday = day("2026-11-29")
        let account = InvestmentAccount(name: "US", currency: .usd, type: .securities)
        var book = InvestmentBook(accounts: [account], tradingCalendars: calendars())
        let id = try book.register(.init(name: "SPYM", code: "SPYM", market: "XNMS", kind: .etf, currency: .usd))
        try book.post(.init(day: first, kind: .deposit, amount: 1000), accountID: account.id)
        try book.post(.init(day: first, kind: .buy, assetID: id, quantity: 10, price: 10), accountID: account.id)
        book.addQuotes([.init(day: day("2026-11-25"), price: 10, source: "Twelve Data", isDailyClose: true)], assetID: id)
        book.addExchangeRates([.init(day: first, price: 1, isDailyClose: true)], for: .usd)
        book.dailySnapshots = .init(through: sunday, values: [saturday: .init(value: 1000, gain: 0, valueUSD: 1000), sunday: .init(value: 1000, gain: 0, valueUSD: 1000)], hasUSD: true)
        let state = InvestmentServerState(calendars: book.tradingCalendars, generation: 1, revision: 7, dirtyFrom: "2026-11-29", through: "2026-11-29", tables: try records.encode(book, revision: 7))
        check(book.snapshotBatchStart(state: state, through: sunday, rebuild: true) == first, "Manual recalculation must not reuse a complete matching-revision prefix")
        book.dailySnapshots = book.makeDailySnapshots(through: sunday, rebuild: true)
        let missing = try records.encode(book, revision: 7)
        for date in ["2026-11-28", "2026-11-29"] {
            let row = missing["investment_daily_snapshots"]!.first { $0["snapshot_date"] == date }!
            check(row["status"] == "missing" && row["total_cny"] == nil, "Rebuild must revoke stale totals")
            check(missing["investment_account_daily_snapshots"]!.first { $0["snapshot_date"] == date }?["status"] == "partial", "Account must remain pending")
        }
        let gaps = book.missingDailyMarketData(in: saturday...sunday)
        check(gaps.assets[id] == [day("2026-11-27")...day("2026-11-27")], "Both weekend gaps must request the exact US Friday")
        book.addQuotes([.init(day: day("2026-11-27"), price: 12, source: "Twelve Data", isDailyClose: true)], assetID: id)
        book.dailySnapshots = book.makeDailySnapshots(through: sunday, rebuild: true)
        let filled = try records.encode(book, revision: 8)
        check(filled["investment_daily_snapshots"]!.first { $0["snapshot_date"] == "2026-11-28" }?["daily_gain_cny"] == "20", "Late Friday close belongs to Saturday")
        check(filled["investment_daily_snapshots"]!.first { $0["snapshot_date"] == "2026-11-29" }?["daily_gain_cny"] == "0", "Sunday must not repeat Friday's movement")
        check(book.quotes[id]?.count == 2, "Other acquired observations must survive a gap/repair")
        let restored = try records.decode(.init(calendars: book.tradingCalendars, generation: 1, revision: 8, dirtyFrom: nil, through: "2026-11-29", tables: filled))
        check(restored.tradingCalendars == book.tradingCalendars, "Reuse calendars from server/disk state")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(book)) as! [String: Any]
        check(encoded["tradingCalendars"] == nil, "No second calendar cache may be persisted")
    }
    static func fundNAVIsIndependent() {
        let asset = InvestmentAsset(name: "NAV", code: "017302.OF", market: "", kind: .fund, currency: .cny)
        let book = InvestmentBook(assets: [asset.id: asset], quotes: [asset.id: [.init(day: day("2026-11-25"), price: 1, isDailyClose: true)]])
        check(book.positionQuote(for: asset, on: day("2026-11-29"), requiresDailyPrices: true)?.price == 1, "Published fund NAV must keep its own rules")
    }

    static func intradayPricesOnlyAffectOverviewSummary() throws {
        let today = InvestmentBook.day(), prior = InvestmentBook.addDays(-1, to: InvestmentBook.day())
        let first = InvestmentBook.addDays(-4, to: today)
        let account = InvestmentAccount(name: "Isolated live", currency: .usd, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let id = try book.register(.init(name: "ETF", code: "SPYM", market: "XNMS", kind: .etf, currency: .usd))
        try book.post(.init(day: first, kind: .deposit, amount: 1000), accountID: account.id)
        try book.post(.init(day: first, kind: .buy, assetID: id, quantity: 10, price: 10), accountID: account.id)
        book.fx[.usd] = [.init(day: first, price: 1, isDailyClose: true)]
        book.addQuotes((-5 ... -2).map { .init(day: InvestmentBook.addDays($0, to: today), price: 10, source: "Twelve Data", isDailyClose: true) }, assetID: id)
        book.dailySnapshots = book.makeDailySnapshots(through: prior, rebuild: true)
        book.usesServerSnapshots = true
        book.addQuotes([.init(day: prior, price: 20, source: "Twelve Data", isDailyClose: false)], assetID: id)
        let live = InvestmentPresentation(book: book)
        check(live.total?.value == 1100 && live.dailyGain == 100, "Overview's first card may use the live price")
        check(live.dailyAccountGains.first?.gain == 100, "Only first-card account daily estimates may be live")
        check(live.accounts[account.id]?.value?.value == 1000 && live.accountAnalysis.first?.valueCNY == 1000, "Other account estimates must use confirmed closes")
        check(live.accounts[account.id]?.allocation.first(where: { $0.id == id.uuidString })?.value == 100, "Holding allocation must remain at the final close")
        let history = book.performanceHistory(from: first, through: today)
        check(!history.samples.contains(where: { $0.day == today }), "Value/return curves must not append today's estimate")
        check(book.dailyPortfolio(on: [today])[today] == nil && book.dailyGains(from: today, through: today)[today] == nil, "Historical daily P&L must not include live P&L")
        let calendar = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        check(calendar.dailyGains[today] == nil, "Calendar/month total must not include today's estimate")
        check(!book.holdingHistory(accountID: account.id, assetID: id, on: [prior, today]).contains(where: { $0.day == today }), "Holding chart must not append today's estimate")
        book.addQuotes([.init(day: prior, price: 30, source: "Twelve Data", isDailyClose: false)], assetID: id)
        let changed = InvestmentPresentation(book: book)
        check(changed.total?.value == 1200 && changed.dailyGain == 200, "First-card live estimates should keep updating")
        check(changed.accounts[account.id]?.value?.value == 1000 && changed.accountAnalysis.first?.valueCNY == 1000, "Live changes must not leak into other sections")
        let after = book.performanceHistory(from: first, through: today)
        check(after.samples.map(\.value) == history.samples.map(\.value) && after.samples.map(\.rate) == history.samples.map(\.rate), "Live changes must not change value or return curves")
        check(InvestmentProfitCalendarData(book: book, yearContaining: today, today: today).summary.gain == calendar.summary.gain, "Live changes must not change monthly/yearly P&L")
    }

    static func missingYesterdayNeverRepeatsAnOlderGain() throws {
        let account = InvestmentAccount(name: "Missing baseline", currency: .cny, type: .securities)
        var book = InvestmentBook(accounts: [account], tradingCalendars: calendars())
        let id = try book.register(.init(name: "ETF", code: "510300.SH", market: "SH", kind: .etf, currency: .cny))
        try book.post(.init(day: day("2026-11-25"), kind: .deposit, amount: 1000), accountID: account.id)
        try book.post(.init(day: day("2026-11-25"), kind: .buy, assetID: id, quantity: 10, price: 10), accountID: account.id)
        book.addQuotes([.init(day: day("2026-11-25"), price: 10, isDailyClose: true),
                        .init(day: day("2026-11-27"), price: 12, isDailyClose: false)], assetID: id)
        check(book.provisionalDailyGain(on: day("2026-11-29")) == nil, "Missing yesterday's close must not count an older movement as today's gain")
        book.addQuotes([.init(day: day("2026-11-27"), price: 12, isDailyClose: true)], assetID: id)
        check(book.provisionalDailyGain(on: day("2026-11-29")) == 0, "After the correct close is supplied, a no-change weekend day has zero movement")
    }

    static func inspectionOnlyRequiresCompletedAccountingDays() throws {
        let friday = day("2026-11-27"), sunday = day("2026-11-29"), monday = day("2026-11-30")
        for kind in [InvestmentKind.stock, .etf] {
            for (market, currency) in [("SH", InvestmentCurrency.cny), (InvestmentAsset.stockConnectMarket, .hkd), ("XNMS", .usd)] {
                let account = InvestmentAccount(name: "审计账户", currency: currency == .hkd ? .cny : currency, type: .securities)
                var book = InvestmentBook(accounts: [account], tradingCalendars: calendars())
                let code = market == "SH" ? (kind == .stock ? "600036.SH" : "510300.SH")
                    : (currency == .hkd ? (kind == .stock ? "00700.HK" : "02800.HK") : "QQQM")
                let id = try book.register(.init(name: code, code: code, market: market, kind: kind, currency: currency))
                try book.post(.init(day: friday, kind: .opening, assetID: id, quantity: 1, price: 10,
                                    settledAmount: currency == .hkd ? 10 : nil), accountID: account.id)
                book.addQuotes([.init(day: day("2026-11-25"), price: 10, isDailyClose: true),
                                .init(day: friday, price: 10, isDailyClose: true)], assetID: id)
                book.fx[.usd] = [.init(day: day("2026-11-25"), price: 7, isDailyClose: true)]
                book.fx[.hkd] = [.init(day: day("2026-11-25"), price: 1, isDailyClose: true)]
                book.dailySnapshots = book.makeDailySnapshots(through: sunday, rebuild: true)
                check(book.inspectData(through: monday).errors == 0,
                      "An unpublished current-day close is not an audit error: \(market) \(kind)")
                var missing = book
                missing.quotes[id]?.removeAll { $0.day == friday }
                let issues = missing.inspectData(through: monday).issues
                check(issues.contains { $0.title == "缺少历史估值" && $0.dates.contains(sunday) && $0.detail.contains("2026-11-27") },
                      "Real weekend close gaps must retain the exact required trading date")
                check(!issues.contains { $0.title == "缺少当前估值" }, "Today's final valuation must not be reported as missing")
                book.accounts[0].events.append(.init(day: monday, kind: .buy, assetID: id, quantity: 1, price: 10))
                check(book.inspectData(through: monday).issues.contains { $0.title == "交易记录无法计算" && $0.dates.contains(monday) },
                      "Excluding today's final prices must not skip today's invalid transactions")
            }
        }
    }

    static func missingSnapshotReportsExplainRequiredInputs() throws {
        let friday = day("2026-11-27"), sunday = day("2026-11-29")
        let account = InvestmentAccount(name: "美股账户", currency: .usd, type: .securities)
        var book = InvestmentBook(accounts: [account], tradingCalendars: calendars())
        let id = try book.register(.init(name: "标普 ETF", code: "SPYM", market: "XNMS", kind: .etf, currency: .usd))
        try book.post(.init(day: day("2026-11-25"), kind: .opening, assetID: id, quantity: 10, price: 10), accountID: account.id)
        book.fx[.usd] = [.init(day: day("2026-11-25"), price: 7, isDailyClose: true)]
        book.addQuotes([.init(day: day("2026-11-25"), price: 10, isDailyClose: true),
                        .init(day: friday, price: 11, source: "Twelve Data", isDailyClose: false)], assetID: id)
        book.dailySnapshots = book.makeDailySnapshots(through: sunday, rebuild: true)
        let report = book.dailySnapshotReport(through: sunday)
        let failure = report.failureMessage ?? ""
        for expected in ["2026-11-29", "美股账户", "SPYM", "2026-11-27", "盘中或暂估", "2026-11-25", "不能替代"] {
            check(failure.contains(expected), "Missing snapshot diagnostics must explain \(expected)")
        }
        check(!failure.contains("尚未发布"), "Missing observations do not prove a provider publication delay")
        book.tradingCalendars = []
        check(book.snapshotMissingDetails(on: [sunday]).joined().contains("交易日历"), "Missing calendars need a distinct explanation")
        book.tradingCalendars = calendars()
        book.addQuotes([.init(day: friday, price: 11, isDailyClose: true)], assetID: id)
        book.fx = [:]
        check(book.snapshotMissingDetails(on: [sunday]).joined().contains("USD/CNY"), "FX gaps must identify the currency pair")
        book.fx[.usd] = [.init(day: friday, price: 7, isDailyClose: true)]
        book.dailySnapshots = book.makeDailySnapshots(through: sunday, rebuild: true)
        check(book.dailySnapshotReport(through: sunday).failureMessage == nil, "Filled inputs must clear the failure")
        book.fx = [:]
        book.dailySnapshots = .init(through: sunday, values: [sunday: .init(value: 100, gain: 0)], hasUSD: true)
        check(book.dailySnapshotReport(through: sunday).failureMessage?.contains("USD/CNY") == true,
              "A stored CNY total without USD conversion must still explain the failure")
        check(book.snapshotMissingDetails(on: [friday, sunday], limit: 1).count == 2, "Long diagnostics retain a truncation notice")
    }

    static func oneMissingMarketPreservesOtherAccounts() throws {
        let first = day("2026-11-26"), end = day("2026-11-29")
        let us = InvestmentAccount(name: "US missing", currency: .usd, type: .securities)
        let cn = InvestmentAccount(name: "CN complete", currency: .cny, type: .securities)
        var book = InvestmentBook(accounts: [us, cn], tradingCalendars: calendars())
        let usID = try book.register(.init(name: "US", code: "SPYM", market: "XNMS", kind: .etf, currency: .usd))
        let cnID = try book.register(.init(name: "CN", code: "510300.SH", market: "SH", kind: .etf, currency: .cny))
        for (account, asset) in [(us, usID), (cn, cnID)] {
            try book.post(.init(day: first, kind: .deposit, amount: 1000), accountID: account.id)
            try book.post(.init(day: first, kind: .buy, assetID: asset, quantity: 10, price: 10), accountID: account.id)
        }
        book.fx[.usd] = [.init(day: first, price: 1, isDailyClose: true)]
        book.addQuotes([.init(day: day("2026-11-25"), price: 10, isDailyClose: true)], assetID: usID)
        book.addQuotes([.init(day: first, price: 10, isDailyClose: true),
                        .init(day: day("2026-11-27"), price: 11, isDailyClose: true)], assetID: cnID)
        book.dailySnapshots = book.makeDailySnapshots(through: end, rebuild: true)
        let rows = try records.encode(book, revision: 1)
        check(book.dailySnapshots?.values[end] == nil, "Missing US Friday keeps the total pending")
        let accounts = rows["investment_account_daily_snapshots"]!
        check(accounts.first { $0["account_id"] == us.id.uuidString && $0["snapshot_date"] == "2026-11-29" }?["status"] == "partial", "Only the incomplete account stays pending")
        check(accounts.first { $0["account_id"] == cn.id.uuidString && $0["snapshot_date"] == "2026-11-29" }?["status"] == "complete", "The other account's final data must survive")
        check(book.quotes[cnID]?.last?.price == 11 && book.quotes[cnID]?.last?.isDailyClose == true, "Acquired observations must not be discarded")
    }
}
