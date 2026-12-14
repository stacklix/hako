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
        try selectiveHistoryRepairsPartialRowsAcrossWeekend()
        try intradayPricesOnlyAffectOverviewSummary()
        try closesCompleteAccountsIndependently()
        try provisionalTicksDoNotRecalculatePendingToday()
        try shortcutDistinguishesPendingTodayFromHistoricalFailure()
        try fundsWaitSixHoursBeforeClosingSnapshots()
        try missingYesterdayNeverRepeatsAnOlderGain()
        try oneMissingMarketPreservesOtherAccounts()
        try missingSnapshotReportsExplainRequiredInputs()
        try inspectionOnlyRequiresCompletedAccountingDays()
        dirtyFlagsRespectTheSnapshotInspectionWindow()
        fundNAVIsIndependent()
        print("Exact final closes: stocks/ETFs, all three markets, holidays, weekends, US cross-day, manual invalidation and late repair passed")
    }

    static func selectiveHistoryRepairsPartialRowsAcrossWeekend() throws {
        let friday = day("2026-11-27"), saturday = day("2026-11-28"), sunday = day("2026-11-29")
        let monday = day("2026-11-30")
        let now = InvestmentTradingCalendar.instant(market: "CN_A", date: "2026-11-30", time: "18:00")!
        let account = InvestmentAccount(name: "Broker", currency: .cny, type: .securities)
        var book = InvestmentBook(accounts: [account], tradingCalendars: calendars())
        let id = try book.register(.init(name: "ETF", code: "159941.SZ", market: "SZ", kind: .etf, currency: .cny))
        try book.post(.init(day: friday, kind: .opening, assetID: id, quantity: 10, price: 10), accountID: account.id)
        book.fx[.usd] = [.init(day: friday, price: 6, isDailyClose: true), .init(day: monday, price: 9, isDailyClose: false)]
        book.addQuotes([.init(day: friday, price: 11, isDailyClose: true),
                        .init(day: monday, price: 12, isDailyClose: true)], assetID: id)
        let full = try book.makeSelectiveSnapshots(in: friday...monday, accountDirtyFrom: [:], rebuild: true, now: now)
        for date in [friday, saturday, sunday] {
            check(full.snapshots.accountValues?[account.id]?[date]?.holdings == 110, "History needs Friday's own close")
        }
        check(full.snapshots.values[monday]?.valueUSD == 20, "Today's total must exclude provisional FX")
        book.dailySnapshots = full.snapshots
        book.dailySnapshots?.accountValues?[account.id]?[saturday] = .init(cash: 0, holdings: nil, gain: nil)
        book.dailySnapshots?.accountValues?[account.id]?[sunday] = nil
        book.dailySnapshots?.values[sunday] = nil
        let state = InvestmentClosingPriceFixtures.state(calendars: book.tradingCalendars, generation: 1, revision: 1,
            through: "2026-11-30", tables: try records.encode(book, revision: 1))
        var restored = try records.decode(state)
        check(restored.snapshotBatchStart(state: state, through: monday, rebuild: false, now: now) == saturday,
              "A completed checkpoint and a saved portfolio must not hide an incomplete account")
        let repair = try restored.makeSelectiveSnapshots(in: saturday...monday, accountDirtyFrom: [:], now: now) { _, dates in
            check(dates == [saturday, sunday], "Only the two broken rows need replay")
        }
        restored.dailySnapshots = repair.snapshots
        check(repair.snapshots.values[saturday]?.gain == 10 && repair.snapshots.values[sunday]?.gain == 10,
              "Repaired accounts must restore portfolio gains")
        check(restored.snapshotBatchStart(state: state, through: monday, rebuild: false, now: now) == nil,
              "A completed repair must not schedule another write")
        restored.dailySnapshots?.values[sunday] = nil
        check(restored.snapshotBatchStart(state: state, through: monday, rebuild: false, now: now) == sunday,
              "An isolated missing total must be repairable without an account change")
        restored.quotes[id] = [.init(day: monday, price: 12, isDailyClose: true)]
        let gap = try restored.makeSelectiveSnapshots(in: friday...monday, accountDirtyFrom: [:], rebuild: true, now: now)
        restored.dailySnapshots = gap.snapshots
        check(gap.snapshots.values[sunday] == nil && restored.snapshotBatchStart(state: state, through: monday, rebuild: false, now: now) == nil,
              "Do not use future prices or keep scheduling missing closes")
    }

    static func provisionalTicksDoNotRecalculatePendingToday() throws {
        let account = InvestmentAccount(name: "Crypto", currency: .usd, type: .crypto)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let asset = try book.register(.init(name: "TRON", code: "TRX", market: "BINANCE", kind: .crypto, currency: .usd))
        let today = day("2026-12-06"), prior = day("2026-12-05")
        let now = InvestmentTradingCalendar.instant(market: "CN_A", date: "2026-12-06", time: "18:00")!
        try book.post(.init(day: prior, kind: .opening, assetID: asset, quantity: 10, price: 10), accountID: account.id)
        book.fx[.usd] = [.init(day: prior, price: 7, isDailyClose: true)]
        book.addQuotes([.init(day: prior, price: 10, isDailyClose: true)], assetID: asset)
        book.dailySnapshots = book.makeClosingSnapshots(through: today, rebuild: true, now: now)
        check(book.dailySnapshots?.accountValues?[account.id]?[today]?.holdings == nil, "Today's continuous market must remain pending")
        for price: Decimal in [11, 12] {
            book.addQuotes([.init(day: today, price: price, source: "Binance 现货", isDailyClose: false)], assetID: asset)
            let tables = try records.encode(book, revision: 2)
            let state = InvestmentClosingPriceFixtures.state(generation: 2, revision: 2, through: "2026-12-06", tables: tables)
            check(tables["market_daily_prices"]?.contains { $0["session_date"] == "2026-12-06" && $0["is_final"] == "0" } == true,
                  "Live ticks must explicitly encode is_final=0")
            check(book.dailySnapshots?.through == today && !book.needsClosingSnapshotUpdate(now: now),
                  "Changing a live tick must not invalidate or close pending today's snapshots")
            check(book.snapshotBatchStart(state: state, through: today, rebuild: false, now: now) == nil,
                  "A processed pending day without newly eligible final inputs needs no calculation")
        }
        book.addQuotes([.init(day: prior, price: 13, isDailyClose: true)], assetID: asset)
        let state = InvestmentClosingPriceFixtures.state(generation: 3, revision: 3, dirtyFrom: "2026-12-05", through: "2026-12-06", tables: try records.encode(book, revision: 3))
        check(book.snapshotBatchStart(state: state, through: today, rebuild: false, now: now) == prior,
              "An actual final close correction must still rebuild its affected snapshots")
    }

    static func closesCompleteAccountsIndependently() throws {
        let today = InvestmentBook.day(), prior = InvestmentBook.addDays(-1, to: today)
        let cn = InvestmentAccount(name: "A股", currency: .cny, type: .securities)
        let hk = InvestmentAccount(name: "港股通", currency: .cny, type: .securities)
        let crypto = InvestmentAccount(name: "未结束的加密市场", currency: .usd, type: .crypto)
        var book = InvestmentClosingPriceFixtures.book(accounts: [cn, hk, crypto], usesServerSnapshots: true)
        let a = try book.register(.init(name: "A股ETF", code: "510300.SH", market: "SH", kind: .etf, currency: .cny))
        let h = try book.register(.init(name: "港股ETF", code: "02800.HK", market: InvestmentAsset.stockConnectMarket, kind: .etf, currency: .hkd))
        let c = try book.register(.init(name: "BTC", code: "BTC", market: "BINANCE", kind: .crypto, currency: .usd))
        for (account, asset) in [(cn, a), (hk, h), (crypto, c)] {
            try book.post(.init(day: prior, kind: .opening, assetID: asset, quantity: 10, price: 10,
                                settledAmount: account.id == hk.id ? 100 : nil), accountID: account.id)
            book.addQuotes([.init(day: prior, price: 10, isDailyClose: true), .init(day: today, price: 99, isDailyClose: false)], assetID: asset)
        }
        book.fx[.usd] = [.init(day: prior, price: 7, isDailyClose: true), .init(day: today, price: 9, isDailyClose: false)]
        book.fx[.hkd] = [.init(day: prior, price: 1, isDailyClose: true), .init(day: today, price: 2, isDailyClose: false)]
        book.dailySnapshots = book.makeDailySnapshots(through: prior, rebuild: true)
        let format = InvestmentBook.snapshotDateFormatter()
        func time(_ clock: String) -> Date { InvestmentTradingCalendar.instant(market: "CN_A", date: format.string(from: today), time: clock)! }
        func calculate(_ clock: String) -> InvestmentDailySnapshots {
            book.makeClosingSnapshots(through: today, rebuild: false, now: time(clock))!
        }
        check(calculate("14:59").accountValues?[cn.id]?[today]?.holdings == nil, "Do not close a trading account before market close")
        check(calculate("15:01").accountValues?[cn.id]?[today]?.holdings == nil, "Old or provisional prices cannot complete today's snapshot")
        book.addQuotes([.init(day: today, price: 12, isDailyClose: true)], assetID: a)
        let waiting = calculate("15:59")
        book.dailySnapshots = waiting
        check(waiting.accountValues?[cn.id]?[today]?.holdings == nil, "A confirmed close still waits for the one-hour publication window")
        check(!book.needsClosingSnapshotUpdate(now: time("15:59")) && book.needsClosingSnapshotUpdate(now: time("16:00")),
              "A pending snapshot must become eligible when time advances even with unchanged inputs")
        let waitingState = InvestmentClosingPriceFixtures.state(generation: 1, revision: 1, through: format.string(from: today), tables: try records.encode(book, revision: 1))
        check(waitingState.tables["market_daily_prices"]?.contains { $0["session_date"] == format.string(from: today) && $0["price"] == "12" && $0["is_final"] == "1" } == true,
              "Confirmed daily prices must be encoded in the market table as final")
        check(book.snapshotBatchStart(state: waitingState, through: today, rebuild: false, now: time("16:00")) == today,
              "A previously processed partial day must be retried at the newly opened publication window")
        let first = calculate("16:00")
        check(first.accountValues?[cn.id]?[today]?.holdings == 120, "Confirmed A-share close is sufficient without waiting for midnight")
        check(first.accountValues?[cn.id]?[today]?.gain == 20, "Today closes use current positions and cost")
        check(first.accountValues?[hk.id]?[today]?.holdings == nil && first.values[today] == nil, "One closed account must not complete an open market or the portfolio")
        book.dailySnapshots = first
        let state = InvestmentClosingPriceFixtures.state(generation: 1, revision: 1, through: format.string(from: today), tables: try records.encode(book, revision: 1))
        let restored = try records.decode(state)
        check(restored.dailySnapshots?.accountValues?[cn.id]?[today]?.holdings == 120, "Today's per-account snapshots survive server round trips")
        check(restored.performanceHistory(accountID: cn.id, from: prior, through: today).samples.last?.value == 120, "An account chart can include its completed snapshot before the whole portfolio closes")
        check(restored.performanceHistory(from: prior, through: today).samples.last?.day != today, "An incomplete portfolio must not acquire a today's curve point")
        try book.post(.init(day: today, kind: .deposit, amount: 50), accountID: cn.id)
        let updated = calculate("16:02")
        check(updated.accountValues?[cn.id]?[today]?.cash == 50 && updated.accountValues?[cn.id]?[today]?.gain == 20,
              "Later transactions must invalidate and recalculate the already-saved day")
        check(updated.values[prior]?.value == first.values[prior]?.value, "Early calculation must preserve historical values")
        book.addQuotes([.init(day: today, price: 15, isDailyClose: true)], assetID: h)
        check(calculate("17:59").accountValues?[hk.id]?[today]?.holdings == nil, "Hong Kong waits until its 18:00 publication window")
        let afterHK = calculate("18:00")
        check(afterHK.accountValues?[hk.id]?[today]?.holdings == 150, "Hong Kong uses its confirmed close and final FX")
        check(afterHK.accountValues?[crypto.id]?[today]?.holdings == nil && afterHK.values[today] == nil, "Continuous markets stay incomplete until their day ends")
        book.accounts.removeAll { $0.id == crypto.id }
        book.invalidateDailySnapshots(from: prior)
        let complete = calculate("18:00")
        check(complete.values[today]?.value == 320 && complete.values[today]?.gain == 70, "Only all-complete accounts produce a current-day portfolio snapshot")
        check(complete.values[prior]?.value == 200, "Early calculation must preserve historical values")
        var usBook = InvestmentClosingPriceFixtures.book()
        let usAccount = InvestmentAccount(name: "美股", currency: .usd, type: .securities)
        usBook.accounts = [usAccount]
        let us = try usBook.register(.init(name: "US ETF", code: "SPYM", market: "XNMS", kind: .etf, currency: .usd))
        let winter = day("2026-11-25"), session = day("2026-11-24")
        try usBook.post(.init(day: session, kind: .opening, assetID: us, quantity: 10, price: 10), accountID: usAccount.id)
        usBook.addQuotes([.init(day: session, price: 12, isDailyClose: true)], assetID: us)
        let clock = ISO8601DateFormatter()
        let before = usBook.makeClosingSnapshots(through: winter, rebuild: true, now: clock.date(from: "2026-11-25T05:59:00+08:00")!)
        let after = usBook.makeClosingSnapshots(through: winter, rebuild: true, now: clock.date(from: "2026-11-25T06:00:00+08:00")!)
        check(before?.accountValues?[usAccount.id]?[winter]?.holdings == nil && after?.accountValues?[usAccount.id]?[winter]?.holdings == 120,
              "US snapshots preserve the Beijing cross-day and exchange close boundaries")
    }

    static func shortcutDistinguishesPendingTodayFromHistoricalFailure() throws {
        let today = InvestmentBook.day(), prior = InvestmentBook.addDays(-1, to: today)
        let ready = InvestmentAccount(name: "通用余额", currency: .usd, type: .crypto)
        let pending = InvestmentAccount(name: "加密现货", currency: .usd, type: .crypto)
        var book = InvestmentClosingPriceFixtures.book(accounts: [ready, pending])
        let balance = try book.register(.init(name: "余额", code: "BALANCE", market: "", kind: .generic, currency: .usd))
        let crypto = try book.register(.init(name: "BTC", code: "BTC", market: "BINANCE", kind: .crypto, currency: .usd))
        try book.post(.init(day: prior, kind: .opening, assetID: balance, quantity: 1, price: 100), accountID: ready.id)
        try book.post(.init(day: prior, kind: .opening, assetID: crypto, quantity: 1, price: 2), accountID: pending.id)
        book.addQuotes([.init(day: prior, price: 2, isDailyClose: true), .init(day: today, price: 9, isDailyClose: false)], assetID: crypto)
        book.fx[.usd] = [.init(day: prior, price: 7, isDailyClose: true)]
        let now = InvestmentBook.calendar.date(bySettingHour: 16, minute: 1, second: 0, of: today)!
        book.dailySnapshots = book.makeClosingSnapshots(through: today, rebuild: true, now: now)
        let mixed = book.shortcutSnapshotResult(on: today)
        check(mixed.failure == nil && mixed.message.contains("已完成 1/2 个") && mixed.message.contains("等待收盘条件"),
              "An unfinished market today must not fail the shortcut or hide the completed account")
        book.dailySnapshots?.values.removeValue(forKey: prior)
        check(book.shortcutSnapshotResult(on: today).failure?.contains(InvestmentBook.snapshotDateFormatter().string(from: prior)) == true,
              "A real historical gap must still fail the shortcut")
        var firstDay = InvestmentClosingPriceFixtures.book(accounts: [ready], assets: [balance: book.assets[balance]!], fx: book.fx)
        try firstDay.post(.init(day: today, kind: .opening, assetID: balance, quantity: 1, price: 100), accountID: ready.id)
        firstDay.dailySnapshots = firstDay.makeClosingSnapshots(through: today, rebuild: false, now: now)
        let first = firstDay.shortcutSnapshotResult(on: today)
        check(first.failure == nil && first.message.contains("已完成 1/1 个") && first.message.contains("今日组合快照已完成"),
              "An account first recorded today can complete a snapshot without an earlier accounting day")
        check(firstDay.dailySnapshots?.accountValues?[ready.id]?[today]?.holdings == 100, "The first current-day account snapshot must actually be saved")
    }

    static func fundsWaitSixHoursBeforeClosingSnapshots() throws {
        let today = InvestmentBook.day(), prior = InvestmentBook.addDays(-1, to: today)
        let account = InvestmentAccount(name: "基金", currency: .cny, type: .fundWealth)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let fund = try book.register(.init(name: "基金", code: "017302.OF", market: "", kind: .fund, currency: .cny))
        try book.post(.init(day: prior, kind: .opening, assetID: fund, quantity: 10, price: 1), accountID: account.id)
        book.addQuotes([.init(day: prior, price: 1, isDailyClose: true), .init(day: today, price: Decimal(string: "1.2")!, isDailyClose: true)], assetID: fund)
        book.fx[.usd] = [.init(day: prior, price: 7, isDailyClose: true)]
        let eligible = InvestmentBook.calendar.date(bySettingHour: 21, minute: 0, second: 0, of: today)!
        book.dailySnapshots = book.makeClosingSnapshots(through: today, rebuild: true, now: eligible.addingTimeInterval(-1))
        check(book.dailySnapshots?.accountValues?[account.id]?[today]?.holdings == nil, "Even a published NAV waits six hours after the fund close")
        check(!book.needsClosingSnapshotUpdate(now: eligible.addingTimeInterval(-1)) && book.needsClosingSnapshotUpdate(now: eligible),
              "The fund's pending snapshot becomes eligible at 21:00 without an input revision change")
        book.dailySnapshots = book.makeClosingSnapshots(through: today, rebuild: false, now: eligible)
        check(book.dailySnapshots?.accountValues?[account.id]?[today]?.holdings == 12, "The corresponding fund account closes when final NAV data and the window are ready")
        let tables = try records.encode(book, revision: 1)
        check(tables["market_daily_prices"]?.contains { $0["session_date"] == records.day.string(from: today) && $0["is_final"] == "1" } == true,
              "Official NAVs must be saved as final market records")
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
