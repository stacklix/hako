import Foundation

@main
struct InvestmentProfitCalendarTests {
    static func main() throws {
        partialFirstAndCurrentMonths()
        missingDaysNeverBecomeZero()
        zeroGainIsACompleteRecord()
        yearsAndLeapDaysStaySeparate()
        emptyAndFuturePeriodsStayEmpty()
        unfinishedTodayIsNotAHistoricalGap()
        calendarCellsKeepMonthStartVisible()
        todayEstimateIsDisplayOnly()
        missingSnapshotsNameAccountsAndActualDates()
        try cashFlowsDoNotBecomeMonthlyProfit()
        print("Profit calendar: daily/monthly/yearly totals, partial periods, missing snapshots, zero gains, leap years, year boundaries and cash-flow exclusion passed")
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        InvestmentBook.calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    static func missingSnapshotsNameAccountsAndActualDates() {
        let first = day(2026, 11, 30), one = day(2026, 12, 1), two = day(2026, 12, 2)
        let three = day(2026, 12, 3), today = day(2026, 12, 4)
        var book = fixture(from: first, through: three)
        let owner = book.accounts[0].id
        let healthy = InvestmentAccount(name: "完整账户", currency: .cny,
            events: [.init(day: first, kind: .deposit, amount: 100)], type: .securities)
        var archived = InvestmentAccount(name: "已归档", currency: .cny,
            events: [.init(day: first, kind: .deposit, amount: 100)], type: .securities)
        archived.archivedAt = three
        let future = InvestmentAccount(name: "今天新建", currency: .cny,
            events: [.init(day: today, kind: .deposit, amount: 100)], type: .securities)
        book.accounts += [healthy, archived, future, InvestmentAccount(name: "空账户", currency: .cny, type: .securities)]
        let complete = Dictionary(uniqueKeysWithValues: [first, one, two, three].map {
            ($0, InvestmentAccountDay(cash: 100, holdings: 0, gain: 0))
        })
        book.dailySnapshots!.accountValues = [owner: complete, healthy.id: complete, archived.id: complete]
        book.dailySnapshots!.accountValues![owner]![one] = .init(cash: 100, holdings: nil, gain: nil)
        book.dailySnapshots!.accountValues![archived.id]!.removeValue(forKey: two)
        book.dailySnapshots!.values.removeValue(forKey: one)
        book.dailySnapshots!.values.removeValue(forKey: two)
        let data = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        let firstGaps = data.missingSnapshots(on: [one])
        precondition(firstGaps.count == 1 && firstGaps[0].accountID == owner && firstGaps[0].dates == [one])
        let following = data.missingSnapshots(on: [two])
        precondition(following.map(\.accountID) == [owner, archived.id])
        precondition(following[0].dates == [one] && following[1].dates == [two],
                     "Report the preceding baseline's actual date, not the selected day")
        let third = data.missingSnapshots(on: [three])
        precondition(third.count == 1 && third[0].accountID == archived.id && third[0].dates == [two],
                     "A confirmed selected day may still lack its previous day's baseline")
        let month = data.missingSnapshots(on: data.months[11].summary.missingDates)
        precondition(month.count == 2 && month[0].dates == [one] && month[1].dates == [two],
                     "Month details deduplicate the same account/date across consecutive daily gaps")
        precondition(data.missingSnapshots(on: [first, today, InvestmentBook.addDays(1, to: today)]).isEmpty,
                     "Do not flag empty/future accounts, complete dates, today estimates or future days")

        book.dailySnapshots!.accountValues![owner]![one] = complete[one]
        book.dailySnapshots!.accountValues![archived.id]![two] = complete[two]
        let aggregate = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today).missingSnapshots(on: [one, two, three])
        precondition(aggregate.count == 1 && aggregate[0].accountID == nil && aggregate[0].dates == [one, two],
                     "Complete account snapshots must not be blamed for an FX/portfolio-only gap")
        book.dailySnapshots!.values[one] = .init(value: 100, gain: 0, valueUSD: 100)
        book.dailySnapshots!.values[two] = .init(value: 100, gain: 0, valueUSD: 100)
        let repaired = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(repaired.missingSnapshots(on: [one, two, three]).isEmpty && repaired.months[11].summary.missingDays == 0)

        book.dailySnapshots!.values[one]!.valueUSD = nil
        let fxOnly = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today).missingSnapshots(on: [one])
        precondition(fxOnly.count == 1 && fxOnly[0].accountID == nil && fxOnly[0].dates == [one])

        book.accounts[2].archivedAt = one
        book.dailySnapshots!.accountValues![archived.id] = [one: .init(cash: 0, holdings: 0, gain: 5)]
        book.dailySnapshots!.values.removeValue(forKey: two)
        book.dailySnapshots!.values.removeValue(forKey: three)
        let after = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today).missingSnapshots(on: [three])
        precondition(after.count == 1 && after[0].accountID == nil && after[0].dates == [two, three])
        book.dailySnapshots!.accountValues![archived.id]?.removeValue(forKey: one)
        let missingClose = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today).missingSnapshots(on: [three])
        precondition(missingClose.count == 1 && missingClose[0].accountID == archived.id && missingClose[0].dates == [one])
    }

    static func todayEstimateIsDisplayOnly() {
        let first = day(2026, 11, 30), yesterday = day(2026, 12, 1), today = day(2026, 12, 2)
        let loss = Decimal(string: "-2621.31")!
        var book = fixture(from: first, through: yesterday, gains: [yesterday: loss])
        let data = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(data.isProvisional(today) && !data.isProvisional(yesterday))
        precondition(data.displayedGain(on: today, todayEstimate: 25) == 25)
        precondition(data.displayedGain(on: today, todayEstimate: -7) == -7)
        precondition(data.displayedGain(on: today, todayEstimate: 0) == 0)
        precondition(data.displayedGain(on: today, todayEstimate: nil) == nil)
        precondition(data.displayedGain(on: yesterday, todayEstimate: 25) == loss)
        precondition(data.dailyGains[today] == nil && data.months[11].summary.gain == loss)
        precondition(book.dailySnapshots?.values[today] == nil, "The estimate must never be persisted as a final snapshot")

        let tomorrow = InvestmentBook.addDays(1, to: today)
        let next = InvestmentProfitCalendarData(book: book, yearContaining: tomorrow, today: tomorrow)
        precondition(next.displayedGain(on: today, todayEstimate: 25) == nil && !next.isProvisional(today))
        precondition(next.months[11].summary.missingDates == [today], "Yesterday's estimate must become a gap until confirmed")
        precondition(next.displayedGain(on: tomorrow, todayEstimate: 3) == 3)

        book = fixture(from: first, through: today, gains: [yesterday: loss, today: 12])
        let confirmed = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(!confirmed.isProvisional(today) && confirmed.displayedGain(on: today, todayEstimate: 25) == 12)
        precondition(confirmed.months[11].summary.gain == loss + 12)
        let previousYear = InvestmentProfitCalendarData(book: book, yearContaining: day(2025, 1, 1), today: today)
        precondition(previousYear.displayedGain(on: today, todayEstimate: 25) == nil)
    }

    static func calendarCellsKeepMonthStartVisible() {
        let first = day(2026, 11, 30), december = day(2026, 12, 1), today = day(2026, 12, 2)
        let loss = Decimal(string: "-2621.31")!
        let book = fixture(from: first, through: december, gains: [december: loss])
        let data = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        let month = data.months[11]
        precondition(month.cells.count == 32 && month.cells[0].day == nil && month.cells[1].day == december)
        precondition(data.dailyGains[december] == loss && month.summary.gain == loss)
        var offsets = Set<Int>()
        for year in 2024...2028 {
            let data = InvestmentProfitCalendarData(book: book, yearContaining: day(year, 1, 1), today: today)
            for month in data.months {
                let cells = month.cells
                let dates = cells.compactMap(\.day)
                let count = InvestmentBook.calendar.range(of: .day, in: .month, for: month.start)!.count
                offsets.insert(cells.prefix { $0.day == nil }.count)
                precondition(Set(cells.map(\.id)).count == cells.count, "Padding and dates must never reuse a lazy-grid identity")
                precondition(dates.count == count && dates.first == month.start && dates.last == month.end)
            }
        }
        precondition(offsets == Set(0...6), "Cover every month-start weekday and leap February")
    }

    static func fixture(from first: Date, through last: Date, gains: [Date: Decimal] = [:]) -> InvestmentBook {
        var account = InvestmentAccount(name: "月历测试", currency: .cny, type: .securities)
        account.events = [.init(day: first, kind: .deposit, amount: 100)]
        var values: [Date: InvestmentValuation] = [:], cumulative: Decimal = 0, date = first
        while date <= last {
            cumulative += gains[date] ?? 0
            values[date] = .init(value: 100 + cumulative, gain: cumulative, valueUSD: 100 + cumulative)
            date = InvestmentBook.addDays(1, to: date)
        }
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        book.usesServerSnapshots = true
        book.dailySnapshots = .init(through: last, values: values, hasUSD: true)
        return book
    }

    static func partialFirstAndCurrentMonths() {
        let first = day(2024, 11, 16), today = day(2024, 11, 24)
        let gains: [Date: Decimal] = [first: -6900, day(2024, 11, 17): 3400, day(2024, 11, 18): Decimal(string: "-46.2")!,
            day(2024, 11, 19): Decimal(string: "0.3")!, day(2024, 11, 20): -6200, day(2024, 11, 21): -16,
            day(2024, 11, 22): Decimal(string: "4.8")!, day(2024, 11, 23): -3600, today: Decimal(string: "11957.47")!]
        let data = InvestmentProfitCalendarData(book: fixture(from: first, through: today, gains: gains), yearContaining: today, today: today)
        precondition(data.months.count == 12 && data.months.map(\.number) == Array(1...12))
        precondition(data.months.prefix(10).allSatisfy { $0.summary.gain == nil && $0.summary.expectedDays == 0 })
        let november = data.months[10].summary
        precondition(november.first == first && november.last == today && november.expectedDays == 9 && november.recordedDays == 9)
        precondition(november.gain == Decimal(string: "-1399.63")! && data.summary.gain == november.gain)
        precondition(data.dailyGains == gains && data.dailyGains[today] == Decimal(string: "11957.47")!)
        precondition(data.months[11].summary.gain == nil && data.months[11].summary.expectedDays == 0)
    }

    static func missingDaysNeverBecomeZero() {
        let first = day(2024, 11, 16), today = day(2024, 11, 24)
        var book = fixture(from: first, through: today, gains: [first: 10, day(2024, 11, 18): 2, day(2024, 11, 19): 3, today: 20])
        book.dailySnapshots!.values.removeValue(forKey: day(2024, 11, 18))
        let data = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        let month = data.months[10].summary
        precondition(month.expectedDays == 9 && month.recordedDays == 7 && month.missingDays == 2)
        precondition(month.gain == nil && month.knownGain == 30 && data.summary.gain == nil)
        precondition(month.missingDates == [day(2024, 11, 18), day(2024, 11, 19)])
        precondition(data.dailyGains[day(2024, 11, 18)] == nil && data.dailyGains[day(2024, 11, 19)] == nil,
                     "A missing snapshot and the following daily delta must not be invented")
        book.dailySnapshots!.values.removeValue(forKey: first)
        let missingFirst = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(missingFirst.dailyGains[first] == nil && missingFirst.months[10].summary.gain == nil)
    }

    static func zeroGainIsACompleteRecord() {
        let first = day(2024, 2, 1), today = day(2024, 2, 29)
        let data = InvestmentProfitCalendarData(book: fixture(from: first, through: today), yearContaining: today, today: today)
        precondition(data.months[1].summary.expectedDays == 29 && data.months[1].summary.recordedDays == 29)
        precondition(data.months[1].summary.gain == 0 && data.summary.gain == 0)
        precondition(data.months[0].summary.gain == nil && data.months[2].summary.gain == nil)
    }

    static func yearsAndLeapDaysStaySeparate() {
        let first = day(2023, 12, 31), today = day(2024, 3, 1)
        let book = fixture(from: first, through: today, gains: [first: 100, day(2024, 1, 1): 5, day(2024, 2, 29): -2, today: 3])
        let current = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(current.start == day(2024, 1, 1) && current.summary.expectedDays == 61)
        precondition(current.months[0].summary.gain == 5 && current.months[1].summary.gain == -2 && current.months[2].summary.gain == 3)
        precondition(current.summary.gain == 6 && current.months[1].end == day(2024, 2, 29))
        let previous = InvestmentProfitCalendarData(book: book, yearContaining: first, today: today)
        precondition(previous.summary.gain == 100 && previous.summary.expectedDays == 1)
        precondition(previous.months[11].summary.last == first && previous.dailyGains[today] == nil)
    }

    static func emptyAndFuturePeriodsStayEmpty() {
        let today = day(2024, 11, 24)
        let empty = InvestmentProfitCalendarData(book: InvestmentClosingPriceFixtures.book(), yearContaining: today, today: today)
        precondition(empty.months.count == 12 && empty.summary.gain == nil && empty.dailyGains.isEmpty)
        let future = InvestmentProfitCalendarData(book: fixture(from: today, through: today), yearContaining: day(2025, 1, 1), today: today)
        precondition(future.months.allSatisfy { $0.summary.expectedDays == 0 && $0.summary.gain == nil })
    }

    static func unfinishedTodayIsNotAHistoricalGap() {
        let first = day(2026, 11, 29), yesterday = day(2026, 11, 30), today = day(2026, 12, 1)
        var book = fixture(from: first, through: yesterday, gains: [first: 5, yesterday: 2])
        let data = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(data.months[11].summary.expectedDays == 0 && data.months[11].summary.missingDates.isEmpty,
                     "December 1 before its final snapshot is not a missing historical valuation")
        precondition(data.months[10].summary.gain == 7 && data.summary.gain == 7)
        precondition(data.dailyGains[today] == nil)
        book.dailySnapshots!.values.removeValue(forKey: yesterday)
        let missing = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(missing.summary.missingDates == [yesterday], "Yesterday remains a real gap; today does not")
        precondition(missing.months[11].summary.missingDays == 0)
        let second = day(2026, 12, 2)
        let nextDay = InvestmentProfitCalendarData(book: book, yearContaining: second, today: second)
        precondition(nextDay.months[11].summary.missingDates == [today], "An unfilled day becomes a gap only after it ends")
    }

    static func cashFlowsDoNotBecomeMonthlyProfit() throws {
        let first = day(2024, 1, 1), secondMonth = day(2024, 2, 1), today = day(2024, 2, 2)
        let account = InvestmentAccount(name: "现金流测试", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let stock = try book.register(.init(name: "测试股票", code: "600000", market: "XSHG", kind: .stock, currency: .cny))
        try book.post(.init(day: first, kind: .deposit, amount: 100), accountID: account.id)
        try book.post(.init(day: first, kind: .buy, assetID: stock, quantity: 10, price: 2), accountID: account.id)
        try book.post(.init(day: day(2024, 1, 20), kind: .withdrawal, amount: -50), accountID: account.id)
        try book.post(.init(day: secondMonth, kind: .deposit, amount: 200), accountID: account.id)
        var date = first
        while date <= today {
            book.addQuotes([.init(day: date, price: date < secondMonth ? 3 : 4, isDailyClose: true)], assetID: stock)
            date = InvestmentBook.addDays(1, to: date)
        }
        book.fx[.usd] = [.init(day: first, price: 1, isDailyClose: true)]
        book.dailySnapshots = book.makeDailySnapshots(through: today, rebuild: true)
        book.usesServerSnapshots = true
        let data = InvestmentProfitCalendarData(book: book, yearContaining: today, today: today)
        precondition(data.months[0].summary.gain == 10 && data.months[1].summary.gain == 10 && data.summary.gain == 20)
        precondition(data.dailyGains[day(2024, 1, 20)] == 0 && data.dailyGains[secondMonth] == 10,
                     "Deposits and withdrawals must not be mistaken for investment profit")
    }
}
