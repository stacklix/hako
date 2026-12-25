import Foundation

struct InvestmentDataIssue: Identifiable, Sendable {
    enum Level: String, Sendable { case error = "影响计算", notice = "请留意" }
    let id: Int
    let level: Level
    let title: String
    let location: String
    let detail: String
    var dates: [Date]

    var dateRanges: String {
        let formatter = InvestmentBook.snapshotDateFormatter()
        var ranges: [(Date, Date)] = []
        for date in Set(dates).sorted() {
            if let last = ranges.last, InvestmentBook.addDays(1, to: last.1) == date {
                ranges[ranges.count - 1].1 = date
            } else { ranges.append((date, date)) }
        }
        return ranges.map { start, end in
            formatter.string(from: start) + (start == end ? "" : " 至 " + formatter.string(from: end))
        }.joined(separator: "；")
    }
}

struct InvestmentDataReport: Sendable {
    let checkedAt: Date
    let firstDay: Date?
    let lastDay: Date
    let accounts: Int
    let events: Int
    let snapshotDays: Int
    let latestSnapshotDay: Date?
    let missingSnapshotDays: Int
    var snapshotDirtyFrom: Date? = nil
    var issues: [InvestmentDataIssue]
    var errors: Int { issues.filter { $0.level == .error }.count }
    var notices: Int { issues.filter { $0.level == .notice }.count }
    var snapshotCheckThrough: Date { InvestmentBook.addDays(-1, to: InvestmentBook.day(lastDay)) }
    var historicalSnapshotDirtyFrom: Date? {
        snapshotDirtyFrom.flatMap { $0 <= snapshotCheckThrough ? $0 : nil }
    }

    mutating func recordSnapshotDirtyFrom(_ date: Date?) {
        snapshotDirtyFrom = date
        if let dirty = historicalSnapshotDirtyFrom {
            let formatter = InvestmentBook.snapshotDateFormatter()
            issues.append(.init(id: (issues.map(\.id).max() ?? -1) + 1, level: .notice,
                title: "历史快照待重算", location: "整个账本",
                detail: "账本或估值已更新，需从 " + formatter.string(from: dirty) + " 起重新计算历史快照。",
                dates: [dirty]))
        }
    }
}

struct InvestmentDailySnapshots: Codable {
    var through: Date
    var values: [Date: InvestmentValuation]
    var hasUSD: Bool? = nil
    var accountValues: [UUID: [Date: InvestmentAccountDay]]? = nil
}

struct InvestmentAccountDay: Codable {
    let cash: Decimal
    let holdings: Decimal?
    let gain: Decimal?
    var exact: Bool? = true

    var isComplete: Bool { holdings != nil && gain != nil }
}

struct InvestmentSelectiveSnapshots {
    let snapshots: InvestmentDailySnapshots
    let calculatedAccounts: Set<UUID>
    var calibratedAccounts: Set<UUID> = []
}

struct InvestmentSnapshotQuoteRequests {
    var assets: [UUID: [ClosedRange<Date>]] = [:]
    var rates: [InvestmentCurrency: [ClosedRange<Date>]] = [:]
}

extension InvestmentAsset {
    var usesPublishedFundNAV: Bool { kind == .fund && currency == .cny && mainlandSymbol?.venue == "OF" }

    var usesUSEquityClose: Bool { currency == .usd && (kind == .stock || kind == .etf) }

    func marketClose(on sessionDay: Date) -> Date {
        if usesUSEquityClose { return InvestmentBook.usEquityClose(on: sessionDay) }
        let hour = kind == .crypto ? 24 : (isHongKongEquity || isStockConnect ? 16 : 15)
        return InvestmentBook.calendar.date(byAdding: .hour, value: hour, to: InvestmentBook.day(sessionDay))!
    }

    func lastClosedMarketDay(at now: Date) -> Date {
        var day = InvestmentBook.day(now)
        if usesUSEquityClose || kind == .crypto { day = InvestmentBook.addDays(-1, to: day) }
        if marketClose(on: day) > now { day = InvestmentBook.addDays(-1, to: day) }
        return kind == .crypto ? day : InvestmentBook.weekdayMarketDate(on: day)
    }

    func availableDailyQuoteDay(at now: Date, calendars: [InvestmentTradingCalendar]) -> Date? {
        if let market = InvestmentTradingCalendar.market(for: self) {
            return InvestmentTradingCalendar.lastDailyQuoteDay(calendars, market: market, now: now)
        }
        return lastClosedMarketDay(at: kind == .fund ? now.addingTimeInterval(-6 * 3600) : now)
    }
}

struct InvestmentDailySnapshotReport {
    let day: Date
    let saved: Int
    let missing: Int
    let includesDay: Bool
    var latest: InvestmentValuation? = nil
    var missingExamples: [Date] = []
    var missingUSD = 0
    var noUpdateNeeded = false
    var missingDetails: [String] = []

    var failureMessage: String? {
        guard !includesDay || (latest != nil && latest?.valueUSD == nil) else { return nil }
        return "投资日终快照待补齐（" + InvestmentBook.snapshotDateFormatter().string(from: day) + "）。\n" + message +
            "\n请在投资记账的行情渠道中查看失败详情；数据补齐后重新计算历史快照。"
    }

    var totals: String {
        let cny = latest?.value.formatted(.currency(code: "CNY")) ?? "—"
        let usd = latest?.valueUSD?.formatted(.currency(code: "USD")) ?? "—"
        return "折算人民币总额 \(cny)\n折算美元总额 \(usd)"
    }

    var message: String {
        if saved == 0, missing == 0 { return "暂无已结束的记账日。" }
        let date = InvestmentBook.snapshotDateFormatter().string(from: day)
        var result = noUpdateNeeded && missing == 0 && missingUSD == 0 && includesDay ? "日终快照已齐备，本次无需更新。" : ""
        result += "现有 \(saved) 天的日终快照，截至\(date)。"
        if missing > 0 {
            let formatter = InvestmentBook.snapshotDateFormatter()
            let dates = missingExamples.map { formatter.string(from: $0) }.joined(separator: "、")
            result += "\(missing) 天缺少完整的估值数据\(dates.isEmpty ? "" : "，包括 " + dates)。"
        }
        if missingUSD > 0 { result += "\(missingUSD) 天缺少美元折算汇率。" }
        if !missingDetails.isEmpty { result += "\n缺失明细：\n" + missingDetails.joined(separator: "\n") }
        return result
    }
}

extension InvestmentBook {
    /// Replay only invalidated or absent account rows. Portfolio totals consume
    /// these results together with the untouched accounts' saved native values.
    func makeSelectiveSnapshots(in window: ClosedRange<Date>, accountDirtyFrom: [UUID: Date],
                                rebuild: Bool = false, now: Date = .now,
                                didReplay: ((UUID, [Date]) -> Void)? = nil) throws -> InvestmentSelectiveSnapshots {
        let today = Self.day(now)
        let anchor = min(window.upperBound, max(earliest ?? window.lowerBound, Self.addDays(-1, to: window.lowerBound)))
        let dates = Self.days(in: anchor...window.upperBound)
        var histories = dailySnapshots?.accountValues ?? [:]
        let accountIDs = Set(accounts.map(\.id))
        histories = histories.filter { accountIDs.contains($0.key) }
        var calculated = Set((dailySnapshots?.accountValues ?? [:]).keys).subtracting(accountIDs)
        var calibrated: Set<UUID> = []
        let closing = closingValuationBook(on: today)
        let readyForClosing = window.contains(today) ? closingSnapshotAccountIDs(now: now) : []
        for account in accounts {
            try Task.checkCancellation()
            guard let first = account.earliest else {
                if histories[account.id]?.isEmpty == false || accountDirtyFrom[account.id] != nil { calculated.insert(account.id) }
                histories.removeValue(forKey: account.id)
                continue
            }
            let last = account.snapshotDay(on: window.upperBound)
            if let saved = histories[account.id], saved.keys.contains(where: { $0 < first || (window.contains($0) && $0 > last) }) {
                histories[account.id] = saved.filter { $0.key >= first && (!window.contains($0.key) || $0.key <= last) }
                calculated.insert(account.id)
            }
            let dirty = accountDirtyFrom[account.id]
            let pending = dates.filter { date in
                guard date >= first, date <= last else { return false }
                let saved = histories[account.id]?[date]
                return rebuild || dirty.map { date >= $0 } == true || saved?.exact != true
                    || date < today && saved?.isComplete != true
                    || date == today && readyForClosing.contains(account.id)
            }
            guard !pending.isEmpty else {
                if dirty.map({ $0 <= window.upperBound }) == true { calculated.insert(account.id) }
                continue
            }
            if pending.contains(where: { histories[account.id]?[$0].map { $0.exact != true } == true }) { calibrated.insert(account.id) }
            calculated.insert(account.id)
            didReplay?(account.id, pending)
            for date in pending { histories[account.id]?.removeValue(forKey: date) }
            // The closing view retains only today's required equity session.
            // Historical rows need the full series to resolve their own sessions.
            var scoped = self
            scoped.accounts = [account]
            scoped.visitDailyLedgers(on: pending) { date, ledgers in
                guard let ledger = ledgers.first else { return }
                let valuation = date < today ? scoped : closing
                let ready = date < today || closing.canCloseSnapshot(ledger, on: date, now: now)
                let value = ready ? valuation.value(ledger, on: date, requiresDailyPrices: true) : nil
                histories[account.id, default: [:]][date] = .init(
                    cash: ledger.cash, holdings: value.map { $0.value - ledger.cash }, gain: value?.gain)
            }
            try Task.checkCancellation()
            // A failed replay stops visiting days. Never commit the resulting
            // truncated history as a replacement for the saved batch.
            if let failed = pending.first(where: { histories[account.id]?[$0] == nil }) {
                throw InvestmentError.invalid(account.name + " 在 " + Self.snapshotDateFormatter().string(from: failed)
                    + " 的流水无法计算，本批快照未保存。")
            }
        }
        try Task.checkCancellation()
        var totals = dailySnapshots?.values ?? [:]
        for date in dates {
            let valuation = date < today ? self : closing
            totals[date] = valuation.aggregateAccountSnapshots(on: date, histories: histories)
        }
        let snapshots = InvestmentDailySnapshots(through: window.upperBound, values: totals,
            hasUSD: true, accountValues: histories)
        return .init(snapshots: snapshots, calculatedAccounts: calculated, calibratedAccounts: calibrated)
    }

    private func aggregateAccountSnapshots(on day: Date, histories: [UUID: [Date: InvestmentAccountDay]]) -> InvestmentValuation? {
        var total = InvestmentValuation(value: 0, gain: 0)
        for account in accounts where account.earliest.map({ $0 <= day }) == true {
            guard let saved = histories[account.id]?[account.snapshotDay(on: day)],
                  let holdings = saved.holdings, let gain = saved.gain else { return nil }
            let value = saved.cash + holdings
            if value == 0, gain == 0 { continue }
            guard let rate = rateToCNY(account.currency, on: day, requiresDailyPrice: true) else { return nil }
            total.value += value * rate
            total.gain += gain * rate
        }
        total.valueUSD = total.value == 0 ? 0 : rateToCNY(.usd, on: day, requiresDailyPrice: true).map { total.value / $0 }
        return total
    }

    /// Recheck actual observations even when an older query covered this range.
    func missingClosingSessions(for asset: InvestmentAsset, in window: ClosedRange<Date>,
                                observations: [InvestmentQuote]) -> [ClosedRange<Date>] {
        guard let market = InvestmentTradingCalendar.market(for: asset) else { return [] }
        let known = Set(observations.filter {
            $0.price > 0 && $0.isDailyClose == true && $0.source != "手动录入"
        }.map(\.day))
        let format = Self.snapshotDateFormatter()
        var missing: [ClosedRange<Date>] = []
        var day = window.lowerBound
        while day <= window.upperBound {
            if let sessions = InvestmentTradingCalendar.sessions(tradingCalendars, market: market, date: format.string(from: day)),
               !sessions.isEmpty, !known.contains(day) {
                Self.addQuoteWindow(day...day, to: &missing)
            }
            day = Self.addDays(1, to: day)
        }
        return missing
    }

    static func snapshotDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func usEquityClose(on sessionDay: Date) -> Date {
        var exchange = Calendar(identifier: .gregorian)
        exchange.timeZone = TimeZone(identifier: "America/New_York")!
        var date = calendar.dateComponents([.year, .month, .day], from: sessionDay)
        date.hour = 16
        return exchange.date(from: date) ?? addDays(1, to: sessionDay)
    }

    mutating func invalidateDailySnapshots(from day: Date) {
        guard var snapshots = dailySnapshots, day <= snapshots.through else { return }
        snapshots.through = Self.addDays(-1, to: day)
        snapshots.values = snapshots.values.filter { $0.key < day }
        snapshots.accountValues = snapshots.accountValues?.mapValues { $0.filter { $0.key < day } }
        dailySnapshots = snapshots
    }

    // A committed batch can contain partial rows. Reopen a finished day only
    // when an account or the portfolio can actually gain a missing value.
    func firstHistoricalSnapshotGap(through end: Date, now: Date = .now, requireInputs: Bool) -> Date? {
        guard let snapshots = dailySnapshots, let earliest else { return nil }
        let last = min(end, snapshots.through, Self.addDays(-1, to: Self.day(now)))
        guard earliest <= last else { return nil }
        let histories = snapshots.accountValues ?? [:]
        let active = accounts.compactMap { account in account.earliest.map { (account, $0) } }
        for day in Self.days(in: earliest...last) {
            if Task.isCancelled { return nil }
            var complete = true
            for (account, first) in active where first <= day {
                let required = account.snapshotDay(on: day)
                guard histories[account.id]?[required]?.isComplete != true else { continue }
                if !requireInputs { return required }
                complete = false
                if required == day, let ledger = try? ledger(account, through: day),
                   value(ledger, on: day, requiresDailyPrices: true) != nil { return day }
            }
            if complete, snapshots.values[day]?.valueUSD == nil {
                if !requireInputs { return day }
                if let total = aggregateAccountSnapshots(on: day, histories: histories),
                   snapshots.values[day] == nil || total.valueUSD != nil { return day }
            }
        }
        return nil
    }

    func needsDailySnapshots(through day: Date) -> Bool {
        guard let earliest, earliest <= day else { return false }
        guard let snapshots = dailySnapshots, snapshots.through >= day, snapshots.hasUSD == true else { return true }
        return firstHistoricalSnapshotGap(through: day, requireInputs: false) != nil
    }

    func snapshotStart(rebuild: Bool) -> Date? {
        guard let earliest else { return nil }
        let existing = rebuild || dailySnapshots?.hasUSD != true ? nil : dailySnapshots
        let start = max(earliest, existing.map { Self.addDays(1, to: $0.through) } ?? earliest)
        return start
    }

    func makeDailySnapshots(through end: Date, rebuild: Bool) -> InvestmentDailySnapshots? {
        guard let start = snapshotStart(rebuild: rebuild), start <= end else { return nil }
        let keepExisting = !rebuild && dailySnapshots?.hasUSD == true
        var accountValues: [UUID: [Date: InvestmentAccountDay]] = [:]
        if keepExisting {
            for account in accounts {
                guard let first = account.earliest,
                      let history = dailySnapshots?.accountValues?[account.id] else { continue }
                let last = account.snapshotDay(on: end)
                accountValues[account.id] = history.filter { $0.key >= first && $0.key <= last }
            }
        }
        let history = portfolioHistory(on: Self.days(in: start...end), requiresDailyPrices: true) { date, id, value in
            accountValues[id, default: [:]][date] = value
        }
        guard !Task.isCancelled else { return nil }
        var values = rebuild || dailySnapshots?.hasUSD != true ? [:] : dailySnapshots?.values ?? [:]
        for (day, var valuation) in history {
            valuation.valueUSD = valuation.value == 0 ? 0 :
                rateToCNY(.usd, on: day, requiresDailyPrice: true).map { valuation.value / $0 }
            values[day] = valuation
        }
        return InvestmentDailySnapshots(through: end, values: values, hasUSD: true, accountValues: accountValues)
    }

    /// Reuse the historical calculation, then close today's accounts separately.
    /// This consumes existing final inputs only; it never requests market data.
    func makeClosingSnapshots(through end: Date, rebuild: Bool, now: Date) -> InvestmentDailySnapshots? {
        let today = Self.day(now)
        var historical = self
        historical.invalidateDailySnapshots(from: today)
        let previous = Self.addDays(-1, to: today)
        let result = historical.makeDailySnapshots(through: min(end, previous), rebuild: rebuild)
            ?? (rebuild ? nil : historical.dailySnapshots)
        guard end >= today, let earliest, earliest <= today else { return result }
        var snapshots = result ?? InvestmentDailySnapshots(through: previous, values: [:], hasUSD: true, accountValues: [:])
        let closing = closingValuationBook(on: today)
        for account in accounts where account.earliest.map({ $0 <= today }) == true {
            guard account.snapshotDay(on: today) == today else { continue }
            guard let ledger = try? closing.ledger(account, through: today) else {
                snapshots.accountValues?[account.id]?.removeValue(forKey: today)
                continue
            }
            let ready = closing.canCloseSnapshot(ledger, on: today, now: now)
            let value = ready ? closing.value(ledger, on: today, requiresDailyPrices: true) : nil
            if snapshots.accountValues == nil { snapshots.accountValues = [:] }
            snapshots.accountValues?[account.id, default: [:]][today] = .init(
                cash: ledger.cash, holdings: value.map { $0.value - ledger.cash }, gain: value?.gain)
        }
        snapshots.values[today] = closing.aggregateAccountSnapshots(on: today, histories: snapshots.accountValues ?? [:])
        snapshots.through = today
        return snapshots
    }

    /// The publication window can open without changing any stored quote or
    /// revision. Revisit only accounts that can now complete their pending row.
    func needsClosingSnapshotUpdate(now: Date) -> Bool {
        !closingSnapshotAccountIDs(now: now).isEmpty
    }

    func closingSnapshotAccountIDs(now: Date) -> Set<UUID> {
        let today = Self.day(now)
        let pending = accounts.filter { account in
            guard account.earliest.map({ $0 <= today }) == true, account.snapshotDay(on: today) == today else { return false }
            let saved = dailySnapshots?.accountValues?[account.id]?[today]
            return saved?.holdings == nil || saved?.gain == nil
        }
        guard !pending.isEmpty else { return [] }
        let closing = closingValuationBook(on: today)
        return Set(pending.compactMap { account in
            guard let ledger = try? closing.ledger(account, through: today),
                  closing.canCloseSnapshot(ledger, on: today, now: now),
                  closing.value(ledger, on: today, requiresDailyPrices: true) != nil else { return nil }
            return account.id
        })
    }

    private func canCloseSnapshot(_ ledger: InvestmentLedger, on day: Date, now: Date) -> Bool {
        for (id, position) in ledger.positions where position.quantity != 0 {
            guard let asset = assets[id] else { return false }
            if asset.kind.isManual { continue }
            if let market = InvestmentTradingCalendar.market(for: asset) {
                guard let required = requiredClosingSession(for: asset, on: day),
                      InvestmentTradingCalendar.lastDailyQuoteDay(tradingCalendars, market: market, now: now) == required,
                      let quote = positionQuote(for: asset, on: day, requiresDailyPrices: true, position: position),
                      quote.day == required, quote.isDailyClose == true else { return false }
            } else {
                // Continuous markets have not finished today's bar until midnight.
                // Funds and derivatives need their own published final observation.
                guard asset.marketClose(on: day).addingTimeInterval(asset.kind == .fund ? 6 * 3600 : 0) <= now,
                      let quote = positionQuote(for: asset, on: day, requiresDailyPrices: true, position: position),
                      quote.day == day, quote.isDailyClose == true else { return false }
            }
        }
        return true
    }

    func dailySnapshotReport(through day: Date) -> InvestmentDailySnapshotReport {
        guard let earliest, earliest <= day else {
            return InvestmentDailySnapshotReport(day: day, saved: 0, missing: 0, includesDay: false)
        }
        let count = (Self.calendar.dateComponents([.day], from: earliest, to: day).day ?? 0) + 1
        let values = dailySnapshots?.values ?? [:]
        let saved = values.filter { $0.key >= earliest && $0.key <= day }
        var examples: [Date] = []
        if saved.count < count {
            var date = earliest
            while date <= day, examples.count < 3 {
                if values[date] == nil { examples.append(date) }
                date = Self.addDays(1, to: date)
            }
        }
        return InvestmentDailySnapshotReport(day: day, saved: saved.count, missing: count - saved.count,
                                             includesDay: values[day] != nil, latest: values[day],
                                             missingExamples: examples, missingUSD: saved.values.filter { $0.valueUSD == nil }.count,
                                             missingDetails: snapshotMissingDetails(on: Array(Set(examples +
                                                (values[day] == nil || values[day]?.valueUSD == nil ? [day] : [])))))
    }

    /// An unfinished current day is expected; only completed-day gaps fail a
    /// shortcut. Keep the successful per-account work visible in its result.
    func shortcutSnapshotResult(on day: Date) -> (message: String, failure: String?) {
        let previous = Self.addDays(-1, to: day)
        let historical = dailySnapshotReport(through: previous)
        let hasHistory = earliest.map { $0 <= previous } == true
        let failure = hasHistory ? historical.failureMessage : nil
        let active = accounts.filter { $0.earliest.map { $0 <= day } == true && $0.snapshotDay(on: day) == day }
        guard !active.isEmpty else { return (historical.message, failure) }
        let complete = active.filter { account in
            guard let saved = dailySnapshots?.accountValues?[account.id]?[day] else { return false }
            return saved.holdings != nil && saved.gain != nil
        }.count
        let current = dailySnapshotReport(through: day)
        let totalReady = current.latest?.valueUSD != nil
        let status = totalReady ? "今日组合快照已完成。" : "今日组合快照等待收盘条件或确认数据。"
        return (historical.message + "\n今日账户快照已完成 \(complete)/\(active.count) 个。\n"
                + status + "\n" + current.totals, failure)
    }

    func snapshotMissingDetails(on dates: [Date], limit: Int = 8) -> [String] {
        let formatter = Self.snapshotDateFormatter()
        var details: [String] = []
        func add(_ text: String) { if !details.contains(text) { details.append(text) } }
        for day in Set(dates).sorted(by: >) {
            let date = formatter.string(from: day)
            let previousCount = details.count
            var currencies = Set<InvestmentCurrency>()
            for account in accounts {
                let ledger: InvestmentLedger
                do { ledger = try self.ledger(account, through: day) }
                catch {
                    add("\(date) · \(account.name)：流水无法计算，\(error.localizedDescription)")
                    continue
                }
                if ledger.cash != 0 || ledger.flows != 0 { currencies.formUnion([account.currency, .usd]) }
                for id in ledger.positions.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                    guard let position = ledger.positions[id], position.quantity != 0 else { continue }
                    currencies.formUnion([account.currency, .usd])
                    guard let asset = assets[id] else {
                        add("\(date) · \(account.name)：持仓引用的标的不存在。")
                        continue
                    }
                    if asset.isStockConnect { currencies.insert(.hkd) }
                    guard positionValue(position, asset: asset, on: day, requiresDailyPrices: true) == nil else { continue }
                    let location = "\(date) · \(account.name) / \(asset.name)（\(asset.displayCode)）："
                    add(location + missingValuationDescription(for: asset, on: day))
                }
            }
            for currency in currencies.sorted(by: { $0.rawValue < $1.rawValue }) where currency != .cny && rateToCNY(currency, on: day, requiresDailyPrice: true) == nil {
                add("\(date) · \(currency.rawValue)/CNY：缺少截至该日可用的正式汇率。")
            }
            if details.count == previousCount {
                add("\(date) · 当前估值输入未发现缺项，但该日快照尚未保存完整结果，请重新计算历史快照。")
            }
        }
        guard details.count > limit else { return details }
        return Array(details.prefix(limit)) + ["另有 \(details.count - limit) 项缺失，请在投资记账的数据检验中查看。"]
    }

    func missingValuationDescription(for asset: InvestmentAsset, on day: Date) -> String {
        let formatter = Self.snapshotDateFormatter()
        if asset.kind == .stock || asset.kind == .etf {
            guard let session = requiredClosingSession(for: asset, on: day) else {
                return "无法确定应使用的收盘交易日，请检查所属市场的交易日历。"
            }
            let observations = quotes[asset.id] ?? []
            let provisional = observations.contains { $0.day == session && $0.price > 0 && $0.isDailyClose != true && $0.source != "手动录入" }
            let reason = provisional ? "仅有盘中或暂估报价，尚未取得正式日线收盘价" : "未取得正式日线收盘价"
            let old = observations.last { $0.day < session && $0.isDailyClose == true && $0.source != "手动录入" }
            return "需要 \(formatter.string(from: session)) 交易日的价格，\(reason)。" +
                (old.map { "最近较早收盘价为 \(formatter.string(from: $0.day))，不能替代。" } ?? "")
        }
        if asset.kind.usesBalance { return "请检查标的余额记录。" }
        let kind = asset.usesPublishedFundNAV ? "正式公布净值" : (asset.kind.isManual ? "估值记录" : "正式历史报价")
        return "缺少截至 \(formatter.string(from: day)) 可用于日终估值的\(kind)。"
    }

    func lastCompleteSnapshotDay(through day: Date = Self.day(), accountID: UUID? = nil) -> Date? {
        if let id = accountID {
            let last = account(id)?.snapshotDay(on: day) ?? day
            return dailySnapshots?.accountValues?[id]?.filter {
                $0.key <= last && $0.value.holdings != nil && $0.value.gain != nil
            }.keys.max()
        }
        return dailySnapshots?.values.filter { $0.key <= day && $0.value.valueUSD != nil }.keys.max()
    }

    /// No new data/cache: a read-only view of existing final inputs at a named snapshot date.
    func closingValuationBook(on day: Date) -> InvestmentBook {
        var result = self
        result.accounts = accounts.map { account in
            var account = account
            account.events = account.events.filter { $0.day <= day }
            return account
        }
        result.quotes = quotes.mapValues { $0.filter { $0.day <= day && $0.isDailyClose != false } }
        for asset in assets.values where asset.kind == .stock || asset.kind == .etf {
            let required = requiredClosingSession(for: asset, on: day)
            result.quotes[asset.id] = (quotes[asset.id] ?? []).filter {
                $0.day == required && $0.isDailyClose == true && $0.source != "手动录入"
            }
        }
        result.fx = fx.mapValues { $0.filter { $0.day <= day && $0.isDailyClose != false } }
        return result
    }

    func confirmedPortfolio(through day: Date = Self.day(), currency: InvestmentCurrency = .cny) -> InvestmentValuation? {
        guard let date = lastCompleteSnapshotDay(through: day) else { return nil }
        return closingValuationBook(on: date).portfolio(on: date, currency: currency, requiresDailyPrices: true)
    }

    func dailyPortfolio(on dates: [Date]) -> [Date: InvestmentValuation] {
        if usesServerSnapshots {
            var result: [Date: InvestmentValuation] = [:]
            for day in dates {
                if let value = dailySnapshots?.values[day], value.valueUSD != nil { result[day] = value }
            }
            return result
        }
        guard let snapshots = dailySnapshots, let earliest else {
            return portfolioHistory(on: dates, requiresDailyPrices: true)
        }
        let pending = dates.filter { $0 < earliest || $0 > snapshots.through }
        var result = portfolioHistory(on: pending, requiresDailyPrices: true)
        for day in dates where day >= earliest && day <= snapshots.through {
            result[day] = snapshots.values[day]
        }
        return result
    }

    func dailyQuoteWindow(through end: Date, fullHistory: Bool = false) -> ClosedRange<Date>? {
        guard let earliest, earliest <= end else { return nil }
        guard !fullHistory, let snapshots = dailySnapshots, snapshots.hasUSD == true else { return earliest...end }
        let next = max(earliest, Self.addDays(1, to: snapshots.through))
        let recent = max(earliest, Self.addDays(-6, to: end))
        let firstGap = Self.missingQuoteWindow(in: recent...end) { day in
            snapshots.values[day]?.valueUSD != nil
        }?.lowerBound
        let start = min(next, firstGap ?? next)
        return start <= end ? start...end : nil
    }

    func historicalMarketDataRequests(through end: Date, fullHistory: Bool,
                                      includePlans: Bool = false, notBefore first: Date? = nil,
                                      closedMarketsAt now: Date? = nil) -> InvestmentSnapshotQuoteRequests {
        let window = dailyQuoteWindow(through: end, fullHistory: fullHistory).flatMap { range -> ClosedRange<Date>? in
            let start = max(first ?? range.lowerBound, range.lowerBound)
            return start <= range.upperBound ? start...range.upperBound : nil
        }
        var requests = window.map { missingDailyMarketData(in: $0) } ?? InvestmentSnapshotQuoteRequests()
        // Snapshot completeness is independent of whether yesterday's FX was
        // finalized. Both app entry and Shortcuts must check this even with no gaps.
        if let earliest, earliest <= end {
            let last = Self.weekdayMarketDate(on: end)
            var currencies = Set(accounts.map(\.currency)).union([.usd])
            if assets.values.contains(where: \.isStockConnect) { currencies.insert(.hkd) }
            for currency in currencies where currency != .cny {
                var pending = (fx[currency] ?? []).filter {
                    $0.day >= earliest && $0.day <= last && $0.isDailyClose != true
                }.map { $0.day...$0.day }
                if last >= earliest, !(fx[currency] ?? []).contains(where: {
                    $0.day == last && $0.price > 0 && $0.isDailyClose == true
                }) { pending.append(last...last) }
                let ranges = requests.rates[currency, default: []] + pending
                requests.rates[currency] = []
                for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                    Self.addQuoteWindow(range, to: &requests.rates[currency, default: []])
                }
                if requests.rates[currency]?.isEmpty == true { requests.rates.removeValue(forKey: currency) }
            }
        }
        if includePlans {
            for plan in plans.sorted(by: { $0.nextDay < $1.nextDay }) {
                guard plan.enabled, plan.nextDay <= end,
                      let account = account(plan.accountID), !account.isArchived else { continue }
                // New deposits and first purchases can introduce valuation needs before any ledger exists.
                let first = Self.weekdayMarketDate(on: plan.nextDay)
                for currency in Set([account.currency, .usd]) where currency != .cny {
                    let ranges = requests.rates[currency, default: []] + [first...end]
                    requests.rates[currency] = []
                    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                        Self.addQuoteWindow(range, to: &requests.rates[currency, default: []])
                    }
                }
                if let id = plan.assetID, let asset = assets[id], asset.supportsPlan {
                    let session = asset.usesUSEquityClose ? Self.addDays(-1, to: plan.nextDay) : plan.nextDay
                    let ranges = requests.assets[id, default: []] + [Self.weekdayMarketDate(on: session)...end]
                    requests.assets[id] = []
                    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                        Self.addQuoteWindow(range, to: &requests.assets[id, default: []])
                    }
                }
            }
        }
        if let first {
            func bounded(_ ranges: [ClosedRange<Date>], weekdaysOnly: Bool = false) -> [ClosedRange<Date>]? {
                let result = ranges.compactMap { range -> ClosedRange<Date>? in
                    var start = max(first, range.lowerBound)
                    let last = min(end, range.upperBound)
                    if weekdaysOnly {
                        while [1, 7].contains(Self.calendar.component(.weekday, from: start)) {
                            start = Self.addDays(1, to: start)
                        }
                    }
                    return start <= last ? start...last : nil
                }
                return result.isEmpty ? nil : result
            }
            requests.assets = requests.assets.compactMapValues { bounded($0) }
            requests.rates = requests.rates.compactMapValues { bounded($0, weekdaysOnly: true) }
        }
        if let now {
            let today = Self.day(now)
            var ids = Set<UUID>()
            visitDailyLedgers(on: [today]) { _, ledgers in
                for (account, ledger) in zip(accounts, ledgers) where !account.isArchived {
                    for (id, position) in ledger.positions where position.quantity != 0 { ids.insert(id) }
                }
            }
            if includePlans {
                for plan in plans where plan.enabled && plan.nextDay <= today {
                    if let id = plan.assetID, let account = account(plan.accountID), !account.isArchived { ids.insert(id) }
                }
            }
            for id in ids {
                guard let asset = assets[id], !asset.kind.isManual else { continue }
                guard let session = asset.availableDailyQuoteDay(at: now, calendars: tradingCalendars) else { continue }
                guard first.map({ session >= $0 }) ?? true,
                      !(quotes[id] ?? []).contains(where: { $0.day == session && $0.price > 0 && $0.isDailyClose == true }) else { continue }
                // Valuation may carry an earlier price, but that does not fill the latest session's quote.
                let ranges = requests.assets[id, default: []] + [session...session]
                requests.assets[id] = []
                for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                    Self.addQuoteWindow(range, to: &requests.assets[id, default: []])
                }
            }
        }
        return requests
    }

    func missingDailyMarketData(in window: ClosedRange<Date>) -> InvestmentSnapshotQuoteRequests {
        var requests = InvestmentSnapshotQuoteRequests()
        func includeAsset(_ id: UUID, on day: Date) {
            guard let asset = assets[id], !asset.kind.isManual,
                  positionQuote(for: asset, on: day, requiresDailyPrices: true) == nil else { return }
            // The session closing on this Beijing day may be Friday in New York.
            if asset.kind == .stock || asset.kind == .etf {
                guard let session = requiredClosingSession(for: asset, on: day) else { return }
                Self.addQuoteWindow(session...session, to: &requests.assets[id, default: []])
                return
            }
            let continuous = asset.kind == .crypto
            let marketDay = day
            let first = continuous ? marketDay : Self.weekdayMarketDate(on: marketDay)
            let last = asset.usesUSEquityClose ? first : marketDay
            Self.addQuoteWindow(first...last, to: &requests.assets[id, default: []])
        }
        visitDailyLedgers(on: Self.days(in: window)) { day, ledgers in
            var currencies = Set<InvestmentCurrency>()
            for (account, ledger) in zip(accounts, ledgers) {
                if ledger.cash != 0 || ledger.flows != 0 {
                    currencies.insert(account.currency)
                    currencies.insert(.usd)
                }
                for (id, position) in ledger.positions {
                    if position.quantity != 0 || position.realized != 0 { currencies.insert(account.currency) }
                    guard position.quantity != 0, let asset = assets[id] else { continue }
                    currencies.insert(.usd)
                    if asset.isStockConnect { currencies.insert(.hkd) }
                    if position.settledDay != day { includeAsset(id, on: day) }
                }
            }
            for currency in currencies where rateToCNY(currency, on: day, requiresDailyPrice: true) == nil {
                Self.addQuoteWindow(Self.weekdayMarketDate(on: day)...day, to: &requests.rates[currency, default: []])
            }
        }
        return requests
    }

    static func addQuoteWindow(_ range: ClosedRange<Date>, to ranges: inout [ClosedRange<Date>]) {
        if let previous = ranges.last, range.lowerBound <= addDays(1, to: previous.upperBound) {
            ranges[ranges.count - 1] = min(previous.lowerBound, range.lowerBound)...max(previous.upperBound, range.upperBound)
        } else {
            ranges.append(range)
        }
    }

    private static func days(in window: ClosedRange<Date>) -> [Date] {
        let count = calendar.dateComponents([.day], from: window.lowerBound, to: window.upperBound).day ?? 0
        return (0...count).map { addDays($0, to: window.lowerBound) }
    }

    static func weekdayMarketDate(on day: Date) -> Date {
        switch calendar.component(.weekday, from: day) {
        case 1: addDays(-2, to: day)
        case 7: addDays(-1, to: day)
        default: day
        }
    }

    static func missingQuoteWindow(in window: ClosedRange<Date>, hasValue: (Date) -> Bool) -> ClosedRange<Date>? {
        var first: Date?
        var last: Date?
        var day = window.lowerBound
        while day <= window.upperBound {
            if !hasValue(day) {
                first = first ?? day
                last = day
            }
            day = Self.addDays(1, to: day)
        }
        guard let first, let last else { return nil }
        return first...last
    }
}


extension InvestmentBook {
    // Compare source records rather than relying on a cached snapshot cutoff. The cache
    // can already be truncated or absent when a holding is deleted and registered again.
    func snapshotInputChange(comparedTo previous: InvestmentBook) -> Date? {
        var first: Date?
        func include(_ day: Date?) {
            if let day { first = min(first ?? day, day) }
        }
        let oldAccounts = Dictionary(uniqueKeysWithValues: previous.accounts.map { ($0.id, $0) })
        let newAccounts = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        for id in Set(oldAccounts.keys).union(newAccounts.keys) {
            let old = oldAccounts[id], new = newAccounts[id]
            func input(_ event: InvestmentEvent) -> (UUID, InvestmentEvent) {
                var value = event
                value.note = nil
                value.version = nil
                value.createdAt = nil
                value.updatedAt = nil
                return (value.id, value)
            }
            let before = Dictionary(uniqueKeysWithValues: (old?.events ?? []).map(input))
            let after = Dictionary(uniqueKeysWithValues: (new?.events ?? []).map(input))
            for eventID in Set(before.keys).union(after.keys) where before[eventID] != after[eventID] {
                include(before[eventID]?.day)
                include(after[eventID]?.day)
            }
            if old?.currency != new?.currency || old?.type != new?.type {
                include(old?.events.map(\.day).min())
                include(new?.events.map(\.day).min())
            }
        }
        for id in Set(assets.keys).union(previous.assets.keys) where assets[id] != previous.assets[id] {
            include((accounts + previous.accounts).flatMap(\.events).filter { $0.assetID == id }.map(\.day).min())
        }
        return first
    }
}
