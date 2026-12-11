import Foundation

@main struct InvestmentFlowTests {
    static func day(_ value: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = InvestmentBook.calendar
        formatter.timeZone = InvestmentBook.calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)!
    }

    static func main() throws {
        try pairedTransfersAndFilters()
        incompleteTransfersStayVisible()
        dateBoundaries()
        try notesRoundTripAndTransferEdits()
        print("Investment flow: cross-currency transfers, both-side account search, archive visibility, fees, non-cash records, refresh, stable order and date boundaries passed")
    }

    static func pairedTransfersAndFilters() throws {
        let today = day("2026-12-11"), yesterday = day("2026-12-10")
        let transferID = UUID()
        let stock = InvestmentAsset(name: "苹果", code: "AAPL", market: "US", kind: .stock, currency: .usd)
        var source = InvestmentAccount(name: "美股账户", currency: .usd, type: .securities)
        var target = InvestmentAccount(name: "人民币账户", currency: .cny, type: .securities)
        let out = InvestmentEvent(day: today, kind: .transferOut, amount: -100, transferAccountID: target.id, transferID: transferID)
        let incoming = InvestmentEvent(day: today, kind: .transferIn, amount: 710, transferAccountID: source.id, transferID: transferID)
        let buy = InvestmentEvent(day: yesterday, kind: .buy, assetID: stock.id, quantity: 10, price: 10, fee: 1)
        let shares = InvestmentEvent(day: today, kind: .bonusShares, assetID: stock.id, quantity: 1)
        let cost = InvestmentEvent(day: today, kind: .costAdjustment, assetID: stock.id, price: 8)
        source.events = [.init(day: yesterday, kind: .deposit, amount: 1000), buy, out, shares, cost]
        target.events = [incoming]
        var book = InvestmentBook(accounts: [target, source]) // Incoming may be encountered first.
        book.assets[stock.id] = stock
        let prepared = InvestmentPresentation(book: book, day: today)
        let records = InvestmentFlow.records(book: book, presentation: prepared)
        precondition(records.count == 5)
        let transfer = records.first { $0.counterpart != nil }!
        precondition(transfer.primary.event.id == out.id && transfer.primary.currency == .usd)
        precondition(transfer.primary.event.amount == -100 && transfer.counterpart?.event.amount == 710)
        precondition(transfer.counterpart?.currency == .cny && transfer.accountIDs == [source.id, target.id])
        precondition(records.map(\.day) == records.map(\.day).sorted(by: >))
        precondition(InvestmentFlow.records(book: book, presentation: prepared).map(\.id) == records.map(\.id))

        let visible = Set(book.accounts.map(\.id))
        func filtered(_ filter: InvestmentFlow.Filter, visible override: Set<UUID>? = nil) -> [InvestmentFlow.Record] {
            InvestmentFlow.days(records, filter: filter, visibleAccounts: override ?? visible, today: today).flatMap(\.records)
        }
        precondition(filtered(.init(accountID: target.id)).map(\.id) == [transfer.id])
        precondition(filtered(.init(kind: .transfer)).count == 1)
        precondition(filtered(.init(kind: .fees)).map { $0.primary.event.id } == [buy.id])
        precondition(filtered(.init(query: "aapl")).count == 3)
        precondition(filtered(.init(query: " 人民币账户 ")).count == 1)
        precondition(filtered(.init(query: "不存在")).isEmpty)
        precondition(filtered(.init(kind: .shares)).first?.primary.cashChange == 0, "Quantity-only records stay visible without implying cash income")
        precondition(filtered(.init(kind: .cost)).first?.primary.event.id == cost.id)
        precondition(filtered(.init(), visible: [target.id]).map(\.id) == [transfer.id], "A transfer is visible from either visible account")
        precondition(filtered(.init(), visible: []).isEmpty)

        book.accounts[1].archivedAt = today
        let archived = transfer.refreshed(book: book, presentation: InvestmentPresentation(book: book, day: today))!
        precondition(archived.isArchived && archived.primary.accountLabel.contains("已归档"))
        book.accounts[1].events.removeAll { $0.id == out.id }
        precondition(transfer.refreshed(book: book, presentation: InvestmentPresentation(book: book, day: today)) == nil)
    }

    static func incompleteTransfersStayVisible() {
        let today = day("2026-12-11"), transferID = UUID()
        var a = InvestmentAccount(name: "A", currency: .cny, type: .securities)
        var b = InvestmentAccount(name: "B", currency: .cny, type: .securities)
        a.events = [.init(day: today, kind: .transferOut, amount: -10, transferAccountID: b.id, transferID: transferID)]
        b.events = [.init(day: today, kind: .transferIn, amount: 10, transferAccountID: UUID(), transferID: transferID)]
        var book = InvestmentBook(accounts: [a,b])
        var records = InvestmentFlow.records(book: book, presentation: InvestmentPresentation(book: book, day: today))
        precondition(records.count == 2 && records.allSatisfy { $0.counterpart == nil }, "Never hide malformed reciprocal transfers")
        book.accounts[1].events[0].transferAccountID = a.id
        book.accounts[1].events[0].day = InvestmentBook.addDays(-1, to: today)
        records = InvestmentFlow.records(book: book, presentation: InvestmentPresentation(book: book, day: today))
        precondition(records.count == 2 && records.allSatisfy { $0.counterpart == nil }, "Different dates must not be merged")
        book.accounts[1].events = []
        records = InvestmentFlow.records(book: book, presentation: InvestmentPresentation(book: book, day: today))
        precondition(records.count == 1 && records[0].counterpart == nil)
    }

    static func dateBoundaries() {
        let today = day("2026-12-11")
        var filter = InvestmentFlow.Filter()
        precondition(filter.includes(day("2026-12-01"), today: today))
        precondition(!filter.includes(day("2026-11-30"), today: today))
        precondition(!filter.includes(day("2026-12-12"), today: today))
        filter.period = .recent
        precondition(filter.includes(day("2026-11-12"), today: today))
        precondition(!filter.includes(day("2026-11-11"), today: today))
        filter.period = .custom
        filter.start = day("2026-11-30").addingTimeInterval(3600)
        filter.end = today.addingTimeInterval(3600)
        precondition(filter.includes(day("2026-11-30"), today: today) && filter.includes(today, today: today))
        filter.start = day("2026-12-12")
        precondition(!filter.includes(today, today: today))
        filter.period = .all
        precondition(filter.includes(day("2025-01-01"), today: today))
    }

    static func notesRoundTripAndTransferEdits() throws {
        let today = day("2026-12-11")
        let a = InvestmentAccount(name: "证券", currency: .cny, type: .securities)
        let b = InvestmentAccount(name: "银行", currency: .cny, type: .deposits)
        var book = InvestmentBook(accounts: [a,b])
        try book.post(.init(day: today, kind: .deposit, amount: 1000, note: "原始入金"), accountID: a.id, today: today)
        let previous = book
        try book.transfer(from: a.id, to: b.id, amount: 100, remaining: 900, on: today)
        try book.annotateNewEvents(comparedTo: previous, note: "  定投资金\n第二行  ")
        let source = book.accounts[0].events.first { $0.kind == .transferOut }!
        precondition(source.note == "定投资金\n第二行" && book.accounts[0].events[0].note == "原始入金")
        precondition(book.accounts[1].events[0].note == source.note)
        let encoded = try InvestmentServerRecords().encode(book, revision: 1)
        let restored = try InvestmentServerRecords().decode(.init(generation: 1, revision: 1, tables: encoded))
        precondition(restored.accounts[0].events.map(\.note) == book.accounts[0].events.map(\.note))
        let presentation = InvestmentPresentation(book: book, day: today)
        let rows = InvestmentFlow.records(book: book, presentation: presentation)
        let result = InvestmentFlow.days(rows, filter: .init(query: "第二行"), visibleAccounts: [a.id,b.id], today: today)
        precondition(result.flatMap(\.records).count == 1, "Search must match a note without duplicating a transfer")
        var cleared = source; cleared.note = nil
        let before = book
        try book.replaceEvent(source, with: cleared, accountID: a.id, today: today)
        precondition(book.accounts[1].events[0].note == nil, "Clearing a merged transfer note must clear both sides")
        precondition(book.snapshotInputChange(comparedTo: before) == nil, "Note-only edits must not invalidate financial snapshots")
        let delta = InvestmentRecordChange.difference(changes: try InvestmentServerRecords().encode(book, revision: 1), current: encoded)
        let changed = delta["investment_events"]!.upserts
        precondition(changed.count == 2 && changed.allSatisfy { $0["note"] == "" }, "Clears must be explicit on the wire")
        var old = encoded
        old["investment_events"] = old["investment_events"]!.map { row in
            var value = row
            if value["id"] == previous.accounts[0].events[0].id.uuidString { value.removeValue(forKey: "note") }
            return value
        }
        var empty = old
        empty["investment_events"] = empty["investment_events"]!.map { row in
            var value = row
            if value["id"] == previous.accounts[0].events[0].id.uuidString { value["note"] = "" }
            return value
        }
        precondition(InvestmentRecordChange.difference(changes: empty, current: old).isEmpty, "Empty and absent notes must not resend unchanged records")
        do {
            try book.post(.init(day: today, kind: .deposit, amount: 1, note: String(repeating: "字", count: 6000)), accountID: a.id, today: today)
            preconditionFailure("Oversized UTF-8 notes must fail")
        } catch InvestmentError.invalid { }
    }
}
