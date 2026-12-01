import Foundation

@main struct InvestmentCostAdjustmentTests {
    static let records = InvestmentServerRecords()
    static func day(_ value: String) -> Date { records.day.date(from: value)! }
    static func equal(_ value: Decimal?, _ expected: Decimal, _ message: String = "") {
        precondition(value.map { abs($0 - expected) < Decimal(string: "0.000000001")! } == true, message)
    }
    static func main() throws {
        for kind in [InvestmentKind.stock, .etf, .fund] {
            for cost in [Decimal(9), 0, -1, 11] { try adjustment(kind, cost: cost) }
        }
        try editsAndValidation()
        try multipleAdjustmentsAndSales()
        try foreignAndStockConnect()
        print("Cost adjustment: fixed quantity/cash, same-day gains and returns, zero/negative costs, next day without duplicates, edits/deletes and persistence passed")
    }

    static func fixture(_ kind: InvestmentKind = .stock) throws -> (InvestmentBook, UUID, UUID) {
        let first = day("2026-11-23")
        let account = InvestmentAccount(name: "校准", currency: .cny, type: kind == .fund ? .fundWealth : .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let code = kind == .stock ? "600036.SH" : kind == .etf ? "510300.SH" : "000001.OF"
        let id = try book.register(.init(name: "测试", code: code, market: kind == .fund ? "OF" : "SH", kind: kind, currency: .cny))
        try book.post(.init(day: first, kind: .opening, assetID: id, quantity: 100, price: 10), accountID: account.id)
        book.addQuotes((0..<4).map { .init(day: InvestmentBook.addDays($0, to: first), price: $0 < 2 ? 12 : 13, isDailyClose: true) }, assetID: id)
        book.fx[.usd] = [.init(day: first, price: 1, isDailyClose: true)]
        return (book, account.id, id)
    }


    static func adjustment(_ kind: InvestmentKind, cost: Decimal) throws {
        var (book, owner, id) = try fixture(kind)
        let date = day("2026-11-24"), next = InvestmentBook.addDays(1, to: date)
        try book.post(.init(day: date, kind: .costAdjustment, assetID: id, price: cost), accountID: owner, today: date)
        let ledger = try book.ledger(book.account(owner)!, through: date)
        equal(ledger.cash, 0); equal(ledger.positions[id]?.quantity, 100)
        equal(ledger.positions[id]?.realized, 0); equal(ledger.positions[id]?.netCost, 100 * cost)
        equal(book.dailyGains(from: date, through: next)[date], 1000 - 100 * cost)
        equal(book.dailyGains(from: date, through: next)[next], 100, "No repeated correction on the next day")
        equal(InvestmentPresentation(book: book, day: date).dailyAccountGains.first?.gain, 1000 - 100 * cost)
        let encoded = try records.encode(book, revision: 3)
        let row = encoded["investment_events"]!.first { $0["event_type"] == "cost_adjustment" }!
        precondition(row["quantity"] == "0" && row["amount"] == "0")
        let decoded = try records.decode(.init(generation: 0, revision: 3, tables: encoded))
        equal(try decoded.ledger(decoded.account(owner)!, through: date).positions[id]?.netCost, 100 * cost)
        book.dailySnapshots = book.makeDailySnapshots(through: next, rebuild: true)
        book.usesServerSnapshots = true
        let history = book.performanceHistory(accountID: owner, from: day("2026-11-23"), through: next)
        equal(history.samples.first { $0.day == date }?.rate, (1000 - 100 * cost) / 1200)
        equal(history.categories.first { $0.id == id.uuidString }?.detail(on: date)?.periodGain, 1000 - 100 * cost)
        equal(history.categories.first { $0.id == "cash" }?.detail(on: date)?.periodGain, 0)
        let calendar = InvestmentProfitCalendarData(book: book, yearContaining: date, today: next)
        equal(calendar.dailyGains[date], 1000 - 100 * cost)
    }

    static func editsAndValidation() throws {
        var (book, owner, id) = try fixture()
        let date = day("2026-11-24")
        var event = InvestmentEvent(day: date, kind: .costAdjustment, assetID: id, price: 9)
        do { try book.post(event, accountID: owner, today: InvestmentBook.addDays(1, to: date)); preconditionFailure("No backfill") } catch { }
        for invalid in [InvestmentEvent(day: date, kind: .costAdjustment, assetID: id, quantity: 1, price: 9),
                        .init(day: date, kind: .costAdjustment, assetID: id, amount: 1, price: 9),
                        .init(day: date, kind: .costAdjustment, assetID: id, price: 10),
                        .init(day: date, kind: .costAdjustment, assetID: id, price: Decimal(string: "1.23456")!)] {
            do { try book.post(invalid, accountID: owner, today: date); preconditionFailure("Invalid cost adjustment") } catch { }
        }
        try book.post(event, accountID: owner, today: date)
        event = book.account(owner)!.events.last!
        var changed = event; changed.price = 8
        try book.replaceEvent(event, with: changed, accountID: owner)
        equal(book.dailyGains(from: date, through: date)[date], 200)
        let current = book.account(owner)!.events.last!
        changed = current; changed.day = InvestmentBook.addDays(1, to: date)
        do { try book.replaceEvent(current, with: changed, accountID: owner); preconditionFailure("Date must stay fixed") } catch { }
        try book.deleteEvent(current, accountID: owner)
        equal(book.dailyGains(from: date, through: date)[date], 0)
        equal(try InvestmentPrecision.parseCost("-1.2345"), Decimal(string: "-1.2345")!)
        for text in ["--1", "1.23456", "NaN"] {
            do { _ = try InvestmentPrecision.parseCost(text); preconditionFailure("Invalid price") } catch { }
        }
        // A quote outage does not prevent changing cost; formal snapshots keep gaps.
        book.quotes = [:]; book.fx = [:]
        try book.post(.init(day: date, kind: .costAdjustment, assetID: id, price: 9), accountID: owner, today: date)
        precondition(book.value(book.account(owner)!, on: date, requiresDailyPrices: true) == nil)
        book.addQuotes([.init(day: date, price: 12, isDailyClose: true)], assetID: id)
        equal(book.value(book.account(owner)!, on: date, requiresDailyPrices: true)?.gain, 300)
    }

    static func multipleAdjustmentsAndSales() throws {
        var (book, owner, id) = try fixture()
        let date = day("2026-11-24")
        try book.post(.init(day: date, kind: .sell, assetID: id, quantity: 50, price: 12), accountID: owner)
        let cash = try book.ledger(book.account(owner)!, through: date).cash
        for price in [Decimal(9), 8] {
            try book.post(.init(day: date, kind: .costAdjustment, assetID: id, price: price), accountID: owner, today: date)
        }
        let ledger = try book.ledger(book.account(owner)!, through: date)
        equal(ledger.cash, cash); equal(ledger.positions[id]?.quantity, 50)
        equal(ledger.positions[id]?.netCost, 400)
        try book.post(.init(day: date, kind: .sell, assetID: id, quantity: 50, price: 12), accountID: owner)
        equal(try book.ledger(book.account(owner)!, through: date).positions[id]?.realized, 200)
        do { try book.post(.init(day: date, kind: .costAdjustment, assetID: id, price: 9), accountID: owner, today: date); preconditionFailure("No holding") } catch { }
    }

    static func foreignAndStockConnect() throws {
        let first = day("2026-11-23"), date = day("2026-11-24")
        for stockConnect in [false, true] {
            let account = InvestmentAccount(name: "外币", currency: stockConnect ? .cny : .usd, type: .securities)
            var book = InvestmentClosingPriceFixtures.book(accounts: [account])
            let id = try book.register(.init(name: "ETF", code: stockConnect ? "02800.HK" : "SPYM",
                market: stockConnect ? "HK_CONNECT" : "XNYS", kind: .etf, currency: stockConnect ? .hkd : .usd))
            try book.post(.init(day: first, kind: .opening, assetID: id, quantity: 100, price: 10,
                settledAmount: stockConnect ? 1000 : nil), accountID: account.id)
            book.addQuotes((-1..<3).map { .init(day: InvestmentBook.addDays($0, to: first), price: 12, isDailyClose: true) }, assetID: id)
            book.fx[.usd] = [.init(day: InvestmentBook.addDays(-1, to: first), price: 7, isDailyClose: true)]
            book.fx[.hkd] = [.init(day: InvestmentBook.addDays(-1, to: first), price: Decimal(string: "0.9")!, isDailyClose: true)]
            try book.post(.init(day: date, kind: .costAdjustment, assetID: id, price: 9), accountID: account.id, today: date)
            equal(book.dailyGains(from: date, through: date)[date], stockConnect ? 100 : 700)
            equal(InvestmentPresentation(book: book, day: date).dailyAccountGains.first?.gain, 100)
        }
    }
}
