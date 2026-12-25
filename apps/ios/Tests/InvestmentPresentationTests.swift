import Foundation

private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func read(_ url: URL) throws -> Data {
        lock.lock(); count += 1; lock.unlock()
        return try Data(contentsOf: url)
    }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@main struct InvestmentPresentationTests {
    static func main() async throws {
        try serverResponseFailuresExplainRecovery()
        snapshotLogsDescribeChangesWithoutAmounts()
        sharedMarketRemovalDoesNotDeletePublicRecords()
        try insuranceGainBasisOnlyChangesOverviewGain()
        try allocationUsesLatestQuotes()
        holdingValueOrder()
        try dailyAccountGainRanking()
        try dailyAssetGainBreakdown()
        try dailyAssetGainCurrencies()
        try accountAnalysisUsesCurrentValuation()
        try accountTransactionsIncludeAllHistory()
        try currentTransactionsDoNotReplaceSnapshot()
        try quotesUpdateBeforeSnapshots()
        let today = InvestmentBook.day()
        let yesterday = InvestmentBook.addDays(-1, to: today)
        var book = InvestmentClosingPriceFixtures.book()
        for index in 0..<6 {
            var account = InvestmentAccount(name: "账户\(index)", currency: .cny, type: .securities)
            let asset = InvestmentAsset(name: "持仓\(index)", code: String(format: "%06d.SZ", index + 1),
                                        market: "XSHE", kind: .stock, currency: .cny)
            book.assets[asset.id] = asset
            account.events = (0..<200).map { _ in .init(day: yesterday, kind: .deposit, amount: 1) }
            account.events.append(.init(day: yesterday, kind: .opening, assetID: asset.id, quantity: 10, price: 1))
            book.accounts.append(account)
            book.addQuotes([.init(day: yesterday, price: 1, isDailyClose: true),
                            .init(day: today, price: 2, isDailyClose: true)], assetID: asset.id)
        }
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true)]
        book.dailySnapshots = book.makeDailySnapshots(through: yesterday, rebuild: true)
        let start = Date()
        for _ in 0..<10 {
            for account in book.accounts {
                _ = try book.ledger(account)
                _ = book.value(account)
            }
            _ = book.portfolio(on: today)
            _ = book.portfolio(on: today, currency: .usd)
            _ = book.dailyGains(from: today, through: today)
        }
        let repeated = Date().timeIntervalSince(start)
        let preparedStart = Date()
        let prepared = InvestmentPresentation(book: book, day: today)
        let preparation = Date().timeIntervalSince(preparedStart)
        for account in book.accounts {
            let ledger = try book.ledger(account)
            precondition(prepared.accounts[account.id]?.ledger?.cash == ledger.cash)
            precondition(prepared.accounts[account.id]?.value?.value == book.value(account, on: today)?.value)
            precondition(prepared.accounts[account.id]?.holdings.map(\.id)
                         == book.sortedHoldingAssets(in: ledger, showsZeroPositions: true).map(\.id))
        }
        precondition(prepared.total?.value == book.portfolio(on: today)?.value)
        precondition(prepared.dollars == book.portfolio(on: today, currency: .usd)?.value)
        precondition(prepared.dailyGain == book.provisionalDailyGain(on: today))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = InvestmentDiskCache(directory: directory)
        let records = InvestmentServerRecords()
        let tables = try records.encode(book, revision: 1)
        let state = InvestmentClosingPriceFixtures.state(generation: 1, revision: 1, tables: tables)
        try await cache.save(state, scope: "presentation")
        let first = book.assets.values.first!
        try await cache.saveHistory(scope: "presentation", asset: first, start: yesterday, end: today, today: today,
                                    quotes: [.init(day: today, price: 999, isDailyClose: true)])
        let counter = ReadCounter()
        let reader = InvestmentDiskCache(directory: directory, readFile: { try counter.read($0) })
        let restored = try await reader.restoredBook(scope: "presentation")!
        precondition(counter.value == 1, "Startup must read/decode the whole cache only once, regardless of holding count")
        precondition(restored.book.quote(first.id)?.price == 2, "Confirmed quotes must take precedence over supplemental disk history")
        precondition(restored.book.accounts.count == book.accounts.count && restored.state.generation == 1)
        let missing = try await reader.restoredBook(scope: "other-account")
        precondition(missing == nil, "A cache from another account must never be installed")
        let rates = InvestmentDataCategory.rates.rows(in: state)
        try await cache.remove(scope: "presentation", category: .rates, rows: rates)
        let incomplete = try await reader.restoredBook(scope: "presentation")
        precondition(incomplete == nil, "An intentionally incomplete cache must reach the server")

        var changed = book
        let account = changed.accounts[0]
        try changed.post(.init(day: today, kind: .deposit, amount: 5), accountID: account.id)
        let write = try InvestmentPreparedWrite(draft: changed, current: book, state: state,
                                                dirtyFrom: records.day.string(from: today), includeInputs: true, includeSnapshots: false)
        precondition(write.changes["investment_events"]?.count == book.accounts.flatMap(\.events).count + 1)
        precondition(write.changes.keys.allSatisfy { !InvestmentServerRecords.snapshotTables.contains($0) })
        precondition(write.delta["investment_events"]?.upserts.count == 1 && write.delta["investment_events"]?.deletes.isEmpty == true,
                     "Adding one trade must submit one row, not the table's other 1,200 events")
        let response = InvestmentDeltaResponse(generation: state.generation + 1, revision: state.revision + 1,
            dirtyFrom: records.day.string(from: today), through: state.through, changes: write.delta)
        let confirmed = try response.applying(to: state)
        precondition(confirmed.tables["investment_events"]?.count == state.tables["investment_events"]!.count + 1)
        precondition(confirmed.tables["investment_accounts"] == state.tables["investment_accounts"],
                     "A delta response must preserve all unaffected tables and records")
        let encodedResponse = try JSONSerialization.data(withJSONObject: ["generation": 2, "revision": 3,
            "dirtyFrom": NSNull(), "through": NSNull(), "changes": [:], "reloadRequired": true, "accountDirtyFrom": [:]])
        let reloadResponse = try JSONDecoder().decode(InvestmentDeltaResponse.self, from: encodedResponse)
        precondition(reloadResponse.reloadRequired,
                     "Independent market updates must trigger a cache reload after the ledger is confirmed")
        let originalEvents = state.tables["investment_events"]!
        let removedID = originalEvents[0]["id"]!
        let deletion = InvestmentRecordChange.difference(changes: ["investment_events": originalEvents.filter { $0["id"] != removedID }], current: state.tables)
        precondition(deletion["investment_events"]?.upserts.isEmpty == true
                     && deletion["investment_events"]?.deletes == [["id": removedID]], "Deletes must send primary keys only")
        let price: InvestmentServerRow = ["instrument_id":"instrument", "session_date":"2026-11-25", "price_type":"close", "source":"external", "price":"100"]
        var serverPrice = price; serverPrice["revision"] = "12"
        precondition(InvestmentRecordChange.difference(changes: ["market_daily_prices":[price]], current: ["market_daily_prices":[serverPrice]]).isEmpty,
                     "Server-owned quote revisions must not cause unchanged quotes to be resent")
        let next = InvestmentPresentation(book: changed)
        precondition(next.accounts[account.id]?.ledger?.cash == prepared.accounts[account.id]!.ledger!.cash + 5,
                     "The prepared account must reflect the confirmed write before the editor is dismissed")
        print(String(format: "Presentation: 1,206 events, 10 repeated renders %.3fs; one background preparation %.3fs", repeated, preparation))
        print("Presentation/cache/write: valuation parity, holdings order, one cache read, scope isolation, invalidation and prepared save data passed")
    }

    static func serverResponseFailuresExplainRecovery() throws {
        let base: [String: Any] = ["generation": 1, "revision": 2, "tables": [:]]
        func failure(_ value: Any, delta: Bool = false) throws -> InvestmentServerResponseError {
            let data = try JSONSerialization.data(withJSONObject: value)
            do {
                if delta { _ = try InvestmentServerPayload.decode(InvestmentDeltaResponse.self, from: data) }
                else { _ = try InvestmentServerPayload.decode(InvestmentServerState.self, from: data) }
                preconditionFailure("Invalid server payload must not be accepted as an empty ledger")
            } catch let error as InvestmentServerResponseError { return error }
        }
        let oldServer = try failure(base)
        precondition(oldServer.localizedDescription.contains("升级并重启 Hako 服务端"))
        precondition(oldServer.localizedDescription.contains("重启") && oldServer.localizedDescription.contains("重试"))
        precondition(oldServer.diagnosticDescription.contains("accountDirtyFrom"))
        precondition((oldServer as NSError).userInfo[NSUnderlyingErrorKey] != nil)
        let oldDelta = try failure(["generation": 1, "revision": 2, "changes": [:], "reloadRequired": false], delta: true)
        precondition(oldDelta.localizedDescription == oldServer.localizedDescription)
        var nullScope = base; nullScope["accountDirtyFrom"] = NSNull()
        let nullError = try failure(nullScope)
        precondition(nullError.localizedDescription.contains("数据不完整"))
        var wrongType = base; wrongType["accountDirtyFrom"] = "invalid"
        let malformed = try failure(wrongType)
        precondition(malformed.localizedDescription.contains("格式异常") && !malformed.localizedDescription.contains("升级"))
        var missingLedger = base; missingLedger["accountDirtyFrom"] = [:]; missingLedger.removeValue(forKey: "tables")
        let incomplete = try failure(missingLedger)
        precondition(incomplete.localizedDescription.contains("数据不完整"))
        var valid = base; valid["accountDirtyFrom"] = [:]
        let decoded = try InvestmentServerPayload.decode(InvestmentServerState.self, from: JSONSerialization.data(withJSONObject: valid))
        precondition(decoded.generation == 1 && decoded.accountDirtyFrom.isEmpty)
        print("Investment response errors: explicit server upgrade action, null/missing fields, malformed types, delta responses and original diagnostics passed")
    }

    static func quotesUpdateBeforeSnapshots() throws {
        let today = InvestmentBook.day(), yesterday = InvestmentBook.addDays(-1, to: today)
        let account = InvestmentAccount(name: "收盘后", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let asset = try book.register(.init(name: "ETF", code: "510300.SH", market: "SH", kind: .etf, currency: .cny))
        try book.post(.init(day: yesterday, kind: .opening, assetID: asset, quantity: 10, price: 10), accountID: account.id)
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true), .init(day: today, price: 8, isDailyClose: false)]
        book.addQuotes([.init(day: yesterday, price: 10, isDailyClose: true), .init(day: today, price: 12, isDailyClose: false)], assetID: asset)
        book.dailySnapshots = book.makeDailySnapshots(through: yesterday, rebuild: true)
        book.addQuotes([.init(day: today, price: 12, isDailyClose: true)], assetID: asset)
        let before = InvestmentPresentation(book: book)
        precondition(before.accounts[account.id]?.value?.value == 120)
        precondition(before.accounts[account.id]?.valuationQuotes[asset]?.day == today)
        precondition(before.accounts[account.id]?.convertedValues[.usd] == 15)
        precondition(book.dailySnapshots?.accountValues?[account.id]?[yesterday]?.holdings == 100)
        let afterClose = InvestmentBook.calendar.date(bySettingHour: 16, minute: 1, second: 0, of: today)!
        book.dailySnapshots = book.makeClosingSnapshots(through: today, rebuild: false, now: afterClose)
        let after = InvestmentPresentation(book: book)
        precondition(after.accounts[account.id]?.value?.value == 120 && after.accounts[account.id]?.value?.gain == 20)
        precondition(after.accounts[account.id]?.valuationQuotes[asset]?.day == today)
        precondition(after.accounts[account.id]?.convertedValues[.usd] == 15)
        book.dailySnapshots = nil
        let missing = InvestmentPresentation(book: book).accounts[account.id]!
        precondition(missing.value?.value == 120 && missing.holdingsTotal == 120 && missing.valuationQuotes[asset]?.price == 12,
                     "Today's amounts must not require a complete snapshot")
    }

    static func currentTransactionsDoNotReplaceSnapshot() throws {
        let today = InvestmentBook.day(), yesterday = InvestmentBook.addDays(-1, to: today)
        let owner = InvestmentAccount(name: "加密套利", currency: .usd, type: .crypto)
        var book = InvestmentClosingPriceFixtures.book(accounts: [owner])
        let balance = try book.register(.init(name: "HTX资产", code: "HTX", market: "", kind: .generic, currency: .usd))
        let spot = try book.register(.init(name: "TRON", code: "TRX", market: "", kind: .crypto, currency: .usd))
        try book.post(.init(day: yesterday, kind: .opening, assetID: balance, quantity: 1, price: 3900), accountID: owner.id)
        try book.post(.init(day: yesterday, kind: .opening, assetID: spot, quantity: 100, price: 2), accountID: owner.id)
        book.addQuotes([.init(day: yesterday, price: 2, isDailyClose: true),
                        .init(day: today, price: 9, isDailyClose: false)], assetID: spot)
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true)]
        book.dailySnapshots = book.makeDailySnapshots(through: yesterday, rebuild: true)
        let historicalValue = book.dailySnapshots?.accountValues?[owner.id]?[yesterday]?.holdings
        try book.adjustSpotBalance(assetID: spot, accountID: owner.id, balance: 120, on: today)
        let adjusted = InvestmentPresentation(book: book, day: today).accounts[owner.id]!
        precondition(adjusted.holdingsTotal == 4980 && adjusted.value?.value == adjusted.holdingsTotal,
                     "With zero cash, the account total must match the updated spot and balance rows")
        precondition(adjusted.value?.gain == 880 && adjusted.convertedValues[.cny] == 4980 * 7)
        try book.adjustAssetBalance(assetID: balance, accountID: owner.id, balance: 4000, on: today)
        try book.post(.init(day: today, kind: .deposit, amount: 50), accountID: owner.id)
        book.accounts[0].events.append(.init(day: InvestmentBook.addDays(1, to: today), kind: .deposit, amount: 999))
        func check(_ expectedBalance: Decimal) {
            let prepared = InvestmentPresentation(book: book, day: today)
            let row = prepared.accounts[owner.id]!
            precondition(row.ledger?.positions[balance]?.depositBalance == expectedBalance)
            precondition(row.holdingValues[balance] == expectedBalance)
            precondition(row.ledger?.positions[spot]?.quantity == 120 && row.holdingValues[spot] == 1080,
                         "Current units use the latest spot price")
            precondition(row.holdings.first?.id == (expectedBalance == 0 ? spot : balance))
            let holdings = expectedBalance + 1080
            let equity = holdings + 50
            precondition(row.ledger?.cash == 50, "Future transactions must not affect current balances")
            precondition(row.holdingsTotal == holdings && row.value?.value == equity)
            precondition(row.value?.gain == holdings - 4100, "Deposits change equity but not earnings")
            precondition(row.convertedValues[.cny] == equity * 7)
            precondition(row.allocation.first { $0.id == balance.uuidString }?.value == expectedBalance)
            precondition(row.allocation.first { $0.id == spot.uuidString }?.value == 1080)
            precondition(row.allocation.first { $0.id == "cash" }?.value == 50)
            precondition(row.allocation.compactMap(\.value).reduce(0, +) == equity)
            precondition(prepared.allocation.first { $0.id == owner.id.uuidString }?.value == equity * 7)
            precondition(prepared.total?.value == equity * 7 && prepared.dollars == equity)
            precondition(prepared.accountAnalysis.first?.valueCNY == prepared.total?.value)
            precondition(prepared.accountAnalysis.first?.gainCNY == (holdings - 4100) * 7)
            precondition(book.balanceSnapshot(on: today).investment == prepared.total?.value)
            precondition(book.currentBalance(on: today, investment: prepared.total?.value).assets == equity * 7)
            precondition(book.dailySnapshots?.accountValues?[owner.id]?[yesterday]?.holdings == historicalValue,
                         "Current transaction display must not rewrite the historical snapshot")
        }
        check(4000)
        try book.adjustAssetBalance(assetID: balance, accountID: owner.id, balance: 0, on: today)
        check(0)
        book.quotes[spot] = nil
        let missing = InvestmentPresentation(book: book, day: today).accounts[owner.id]!
        precondition(missing.ledger?.positions[spot]?.quantity == 120 && missing.holdingValues[spot] == nil)
        precondition(missing.value == nil && missing.holdingsTotal == nil && missing.convertedValues.isEmpty,
                     "Missing prices must not silently restore the old total or drop an open position")
        precondition(missing.allocation.first { $0.id == spot.uuidString }?.value == nil)
        // Missing snapshots must remain distinct from the operational cash balance.
        book.dailySnapshots = nil
        let noSnapshot = InvestmentPresentation(book: book, day: today).accounts[owner.id]!
        precondition(noSnapshot.value == nil && noSnapshot.holdings.contains { $0.id == spot })
        precondition(noSnapshot.holdingValues[spot] == nil && noSnapshot.holdingValues[balance] == 0)
        precondition(noSnapshot.ledger?.cash == 50)
        try book.adjustSpotBalance(assetID: spot, accountID: owner.id, balance: 0, on: today)
        let cleared = InvestmentPresentation(book: book, day: today).accounts[owner.id]!
        precondition(cleared.ledger?.positions[spot]?.quantity == 0 && cleared.holdingValues[spot] == 0)
        precondition(cleared.holdingsTotal == 0 && cleared.value?.value == 50 && cleared.value?.gain == -4100)
        try book.adjustAssetBalance(assetID: balance, accountID: owner.id, balance: 500, on: today)
        let balanceOnly = InvestmentPresentation(book: book, day: today).accounts[owner.id]!
        precondition(balanceOnly.holdingsTotal == 500 && balanceOnly.value?.value == 550,
                     "Cash and recorded balances need no market quote or prior close")
    }

    static func snapshotLogsDescribeChangesWithoutAmounts() {
        let before: InvestmentServerRow = ["instrument_id": "ETF:US:QQQM:USD", "session_date": "2026-12-02",
            "valuation_date": "2026-12-03", "price_type": "close", "price": "123.4567", "source": "old", "is_final": "1"]
        var after = before
        after["source"] = "new-private-provider"
        let deleted: InvestmentServerRow = ["id": "event-one"]
        let changes: [String: InvestmentRecordChange] = [
            "market_daily_prices": .init(upserts: [after], deletes: []),
            "investment_events": .init(upserts: [], deletes: [deleted])]
        let summary = InvestmentRecordChange.snapshotLogSummary(changes, previous: [
            "market_daily_prices": [before],
            "investment_events": [["id": "event-one", "effective_date": "2026-12-02", "amount": "987654.32"]]])
        for text in ["QQQM", "2026-12-02", "valuation_date=2026-12-03", "字段：source", "删除", "event-one"] {
            precondition(summary.contains(text), "Missing searchable input identity: " + text)
        }
        for value in ["123.4567", "987654.32", "new-private-provider"] { precondition(!summary.contains(value)) }
        let bounded = InvestmentRecordChange.snapshotLogSummary(["investment_events": .init(
            upserts: (0..<30).map { ["id": "event-\($0)", "effective_date": "2026-12-02"] }, deletes: [])], previous: [:])
        precondition(bounded.split(separator: "\n").count == 13 && bounded.contains("其余 18 条"))
        let state = InvestmentClosingPriceFixtures.state(generation: 3, revision: 1100,
            dirtyFrom: "2026-12-02", through: "2026-12-04", tables: [:])
        precondition(state.snapshotLogSummary.contains("1100") && state.snapshotLogSummary.contains("2026-12-02"))
    }

    static func accountTransactionsIncludeAllHistory() throws {
        let today = InvestmentBook.day()
        let earlier = InvestmentBook.addDays(-10, to: today)
        var book = InvestmentClosingPriceFixtures.book()
        let asset = InvestmentAsset(name: "已清仓", code: "600000.SH", market: "XSHG", kind: .stock, currency: .cny)
        book.assets[asset.id] = asset
        let opening = InvestmentEvent(day: earlier, kind: .opening, assetID: asset.id, quantity: 10, price: 2)
        let deposit = InvestmentEvent(day: today, kind: .deposit, amount: 50)
        let buy = InvestmentEvent(day: today, kind: .buy, assetID: asset.id, quantity: 5, price: 2)
        let bonus = InvestmentEvent(day: today, kind: .bonusShares, assetID: asset.id, quantity: 1)
        let sell = InvestmentEvent(day: today, kind: .sell, assetID: asset.id, quantity: 16, price: 3)
        // A backfilled funding event keeps the same stable order used by the ledger.
        let owner = InvestmentAccount(name: "当前账户", currency: .cny,
            events: [opening, buy, bonus, sell, deposit], type: .securities)
        let other = InvestmentAccount(name: "其他账户", currency: .cny,
            events: [.init(day: today, kind: .deposit, amount: 999)], type: .securities)
        let empty = InvestmentAccount(name: "空账户", currency: .cny, type: .securities)
        book.accounts = [owner, other, empty]
        let prepared = InvestmentPresentation(book: book, day: today)
        let account = prepared.accounts[owner.id]!
        let groups = account.transactions
        precondition(groups.map(\.day) == [today, earlier])
        precondition(groups.flatMap(\.records).map(\.id) == [sell.id, bonus.id, buy.id, deposit.id, opening.id],
                     "The account list must retain the ledger's stable same-day sequence in reverse")
        precondition(account.ledger?.positions[asset.id]?.quantity == 0,
                     "The fixture must really be a fully closed holding")
        precondition(groups.last?.records.first?.event == opening,
                     "Opening records and closed assets must remain in the account history")
        precondition(groups[0].records.first?.cashChange == 48)
        precondition(groups[0].records.first(where: { $0.id == buy.id })?.cashChange == -10)
        precondition(groups[0].records.first(where: { $0.id == bonus.id })?.event.quantity == 1,
                     "Non-cash share events must not be dropped by using only cash rows")
        precondition(prepared.accounts[other.id]?.transactions.flatMap(\.records).map(\.id) == other.events.map(\.id),
                     "Changing accounts must never show another account's transactions")
        precondition(prepared.accounts[empty.id]?.transactions.isEmpty == true)
        var deleted = book
        deleted.accounts[0].events.removeAll { $0.id == bonus.id }
        precondition(InvestmentPresentation(book: deleted, day: today).accounts[owner.id]?
            .transactions.flatMap(\.records).contains(where: { $0.id == bonus.id }) == false)
    }

    static func dailyAssetGainBreakdown() throws {
        let today = InvestmentBook.day(), yesterday = InvestmentBook.addDays(-1, to: today)
        let owner = InvestmentAccount(name: "当日明细", currency: .cny, type: .securities)
        let other = InvestmentAccount(name: "同标的不同账户", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [owner, other])
        func asset(_ code: String) throws -> UUID {
            try book.register(.init(name: code, code: code, market: "XSHG", kind: .stock, currency: .cny))
        }
        let sold = try asset("600001"), held = try asset("600002"), bought = try asset("600003")
        let old = try asset("600004"), missing = try asset("600005")
        try book.post(.init(day: yesterday, kind: .deposit, amount: 1000), accountID: owner.id)
        for (id, quantity, price) in [(sold, Decimal(10), Decimal(10)), (held, 5, 20), (old, 1, 10)] {
            try book.post(.init(day: yesterday, kind: .opening, assetID: id, quantity: quantity, price: price), accountID: owner.id)
        }
        try book.post(.init(day: yesterday, kind: .sell, assetID: old, quantity: 1, price: 10), accountID: owner.id)
        try book.post(.init(day: yesterday, kind: .opening, assetID: held, quantity: 2, price: 20), accountID: other.id)
        try book.post(.init(day: today, kind: .deposit, amount: 100), accountID: owner.id)
        try book.post(.init(day: today, kind: .withdrawal, amount: -50), accountID: owner.id)
        try book.post(.init(day: today, kind: .sell, assetID: sold, quantity: 10, price: 15, fee: 2), accountID: owner.id)
        try book.post(.init(day: today, kind: .dividend, assetID: sold, amount: 3), accountID: owner.id)
        try book.post(.init(day: today, kind: .costAdjustment, assetID: held, price: 18), accountID: owner.id)
        try book.post(.init(day: today, kind: .dividend, assetID: held, amount: 2), accountID: owner.id)
        try book.post(.init(day: today, kind: .buy, assetID: bought, quantity: 2, price: 5, fee: 1), accountID: owner.id)
        try book.post(.init(day: today, kind: .adjustment, amount: 4), accountID: owner.id)
        book.addQuotes([.init(day: yesterday, price: 12, isDailyClose: true)], assetID: sold)
        book.addQuotes([.init(day: yesterday, price: 20, isDailyClose: true), .init(day: today, price: 22, isDailyClose: false)], assetID: held)
        book.addQuotes([.init(day: today, price: 6, isDailyClose: false)], assetID: bought)
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true)]
        let before = try InvestmentServerRecords().encode(book, revision: 1)
        let prepared = InvestmentPresentation(book: book, day: today)
        let row = prepared.dailyAccountGains.first { $0.id == owner.id }!
        precondition(row.assets.map(\.id) == [sold, held, bought], "Sort per-asset gains and exclude previously closed positions")
        precondition(row.assets.map(\.gain) == [31, 22, 1], "Include sale fees, dividends, cost corrections and today's purchases")
        precondition(row.assets[0].rate == Decimal(31) / 120, "Fully closed assets retain yesterday's exposure for the return rate")
        precondition(row.assets[2].rate == Decimal(1) / 11, "A new buy uses its cash investment including fees")
        precondition(row.cashGain == 4 && row.gain == 58)
        let allocation = prepared.accounts[owner.id]!.allocation
        let gains = Dictionary(uniqueKeysWithValues: allocation.map { ($0.id, $0.gain!) })
        precondition(gains[sold.uuidString] == 51 && gains[held.uuidString] == 22)
        precondition(gains[bought.uuidString] == 1 && gains["cash"] == 4)
        precondition(gains.values.reduce(0, +) == prepared.accounts[owner.id]?.value?.gain,
                     "Cumulative allocation includes closed positions and counts each dividend once")
        precondition(prepared.accounts[other.id]?.allocation.first { $0.id == held.uuidString }?.gain == 4)
        let totals = InvestmentAllocationTotals(allocation)
        precondition(totals.profits == 78 && totals.losses == 0 && totals.gainShare(51) == Decimal(51) / 78)
        precondition(totals.gainShare(0) == nil)
        precondition(row.assets.compactMap(\.gain).reduce(0, +) + row.cashGain! == row.gain)
        let otherRow = prepared.dailyAccountGains.first { $0.id == other.id }!
        precondition(otherRow.assets.count == 1 && otherRow.assets[0].gain == 4, "Keep the same instrument's account positions separate")
        precondition(prepared.accounts[owner.id]?.dailyGain == nil, "The new estimates must not change confirmed account valuations")
        let after = try InvestmentServerRecords().encode(book, revision: 1)
        precondition(after == before)

        try book.post(.init(day: yesterday, kind: .opening, assetID: missing, quantity: 1, price: 10), accountID: owner.id)
        book.addQuotes([.init(day: today, price: 11, isDailyClose: false)], assetID: missing)
        let partial = InvestmentPresentation(book: book, day: today).dailyAccountGains.first { $0.id == owner.id }!
        precondition(partial.gain == nil && partial.assets.first { $0.id == missing }?.gain == nil)
        precondition(partial.assets.first { $0.id == held }?.gain == 22 && partial.assets.first { $0.id == sold }?.gain == 31,
                     "A missing baseline leaves a gap without hiding other known gains")

        book.addQuotes([.init(day: yesterday, price: 10, isDailyClose: true)], assetID: missing)
        let repaired = InvestmentPresentation(book: book, day: today).dailyAccountGains.first { $0.id == owner.id }!
        precondition(repaired.gain == 59 && repaired.assets.first { $0.id == missing }?.gain == 1)
        let tomorrow = InvestmentBook.addDays(1, to: today)
        book.addQuotes([.init(day: today, price: 22, isDailyClose: true)], assetID: held)
        book.addQuotes([.init(day: today, price: 6, isDailyClose: true)], assetID: bought)
        book.addQuotes([.init(day: today, price: 11, isDailyClose: true)], assetID: missing)
        let next = InvestmentPresentation(book: book, day: tomorrow).dailyAccountGains.first { $0.id == owner.id }!
        precondition(!next.assets.contains { $0.id == sold } && next.assets.allSatisfy { $0.gain == 0 },
                     "Closed assets disappear the next day and yesterday's gains must not repeat")
    }

    static func dailyAssetGainCurrencies() throws {
        let today = InvestmentBook.day(), yesterday = InvestmentBook.addDays(-1, to: today)
        let earlier = InvestmentBook.addDays(-4, to: today)
        let usd = InvestmentAccount(name: "美股", currency: .usd, type: .securities)
        let cny = InvestmentAccount(name: "港股通", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [usd, cny])
        for (symbol, kind, price) in [("QQQM", InvestmentKind.etf, Decimal(110)), ("AAPL", .stock, 90)] {
            let id = try book.register(.init(name: symbol, code: symbol, market: "XNAS", kind: kind, currency: .usd))
            try book.post(.init(day: earlier, kind: .opening, assetID: id, quantity: 1, price: 100), accountID: usd.id)
            let session = book.requiredClosingSession(for: book.asset(id)!, on: yesterday)!
            book.addQuotes([.init(day: session, price: 100, isDailyClose: true),
                            .init(day: today, price: price, isDailyClose: false)], assetID: id)
        }
        let hk = try book.register(.init(name: "港股", code: "00700.HK", market: InvestmentAsset.stockConnectMarket, kind: .stock, currency: .hkd))
        try book.post(.init(day: earlier, kind: .opening, assetID: hk, quantity: 10, price: 100, settledAmount: 1000), accountID: cny.id)
        book.addQuotes([.init(day: yesterday, price: 100, isDailyClose: true),
                        .init(day: today, price: 110, isDailyClose: false)], assetID: hk)
        book.fx[.usd] = [.init(day: earlier, price: 7, isDailyClose: true)]
        book.fx[.hkd] = [.init(day: earlier, price: 1, isDailyClose: true), .init(day: today, price: Decimal(string: "0.9")!, isDailyClose: false)]
        let view = InvestmentPresentation(book: book, day: today)
        let us = view.dailyAccountGains.first { $0.id == usd.id }!
        precondition(us.currency == .usd && us.gain == 0 && us.assets.map(\.gain) == [10, -10],
                     "US stock and ETF gains must use the market's required baseline session and retain USD")
        let connect = view.dailyAccountGains.first { $0.id == cny.id }!
        precondition(connect.currency == .cny && connect.gain == -10 && connect.assets.first?.gain == -10,
                     "Stock Connect per-asset estimates must settle in CNY including HKD conversion")
        precondition(connect.assets.first?.kindLabel.contains("港股通") == true)
    }

    static func dailyAccountGainRanking() throws {
        let today = InvestmentBook.day()
        let yesterday = InvestmentBook.addDays(-1, to: today)
        var book = InvestmentClosingPriceFixtures.book()
        func add(_ name: String, currency: InvestmentCurrency = .cny, gain: Decimal?, deposit: Decimal = 0) throws -> UUID {
            let type: InvestmentAccountType = currency == .cny ? .fundWealth : currency == .usd ? .crypto : .insurance
            let kind: InvestmentKind = currency == .cny ? .fund : currency == .usd ? .crypto : .insurance
            let code = currency == .cny ? String(format: "%06d.OF", book.accounts.count + 1) : "ASSET\(book.accounts.count)"
            let account = InvestmentAccount(name: name, currency: currency, type: type)
            book.accounts.append(account)
            let id = try book.register(.init(name: name, code: code, market: "", kind: kind, currency: currency))
            try book.post(.init(day: yesterday, kind: .opening, assetID: id, quantity: 1, price: 100), accountID: account.id)
            if deposit > 0 { try book.post(.init(day: today, kind: .deposit, amount: deposit), accountID: account.id) }
            if let gain {
                book.addQuotes([.init(day: yesterday, price: 100, isDailyClose: true),
                                .init(day: today, price: 100 + gain, isDailyClose: true)], assetID: id)
            }
            return account.id
        }
        let local = try add("本币盈利", gain: 10, deposit: 50)
        let foreign = try add("外币盈利", currency: .usd, gain: 3)
        let loss = try add("亏损", gain: -5)
        let tie = try add("同额盈利", gain: 10)
        let missing = try add("缺少报价", gain: nil)
        let missingFX = try add("缺少汇率", currency: .hkd, gain: 99)
        let empty = InvestmentAccount(name: "空账户", currency: .cny, type: .securities)
        book.accounts.append(empty)
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true)]
        let prepared = InvestmentPresentation(book: book, day: today)
        let rows = prepared.dailyAccountGains
        for row in rows where !row.assets.isEmpty {
            precondition(row.assets.count == 1 && row.assets[0].gain == row.gain,
                         "Single-asset funds, crypto and insurance must agree with their native account gains")
        }
        precondition(rows.map(\.id) == [foreign, local, tie, empty.id, loss, missing, missingFX],
                     "Rank converted signed gains, keep ties and unavailable values in account order")
        let localRow = rows.first { $0.id == local }!
        precondition(localRow.gain == 10 && localRow.rate == Decimal(10) / 150,
                     "Today's deposit changes the return basis, never the gain")
        let foreignRow = rows.first { $0.id == foreign }!
        precondition(foreignRow.gain == 3 && foreignRow.gainCNY == 21 && foreignRow.rate == Decimal(3) / 100)
        precondition(rows.first { $0.id == loss }?.rate == Decimal(-5) / 100)
        precondition(rows.first { $0.id == empty.id }?.gain == 0 && rows.first { $0.id == empty.id }?.rate == nil)
        precondition(rows.first { $0.id == missing }?.gain == nil && rows.first { $0.id == missing }?.rate == nil)
        precondition(rows.first { $0.id == missingFX }?.gain == 99 && rows.first { $0.id == missingFX }?.gainCNY == nil)
        for row in rows { precondition(prepared.accounts[row.id]?.dailyGain == nil, "Live daily estimates must stay out of account detail valuations") }
    }

    static func accountAnalysisUsesCurrentValuation() throws {
        let today = InvestmentBook.day()
        let yesterday = InvestmentBook.addDays(-1, to: today)
        var book = InvestmentClosingPriceFixtures.book()
        func add(_ name: String, currency: InvestmentCurrency, price: Decimal) throws -> UUID {
            let account = InvestmentAccount(name: name, currency: currency, type: .securities)
            book.accounts.append(account)
            let code = currency == .usd ? "TEST" : "000001.SZ"
            let asset = try book.register(.init(name: name, code: code, market: currency == .usd ? "XNAS" : "XSHE",
                                                kind: .stock, currency: currency))
            try book.post(.init(day: yesterday, kind: .opening, assetID: asset, quantity: 10, price: 10), accountID: account.id)
            book.addQuotes([.init(day: currency == .usd ? InvestmentBook.addDays(-2, to: today) : yesterday,
                                  price: price, isDailyClose: true),
                            .init(day: today, price: price, isDailyClose: false)], assetID: asset)
            return account.id
        }
        let profit = try add("美元盈利", currency: .usd, price: 12)
        let loss = try add("人民币亏损", currency: .cny, price: 8)
        let empty = InvestmentAccount(name: "空账户", currency: .cny, type: .securities)
        book.accounts.append(empty)
        book.accounts[1].archivedAt = today
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true), .init(day: today, price: 7, isDailyClose: false)]
        book.dailySnapshots = book.makeDailySnapshots(through: yesterday, rebuild: true)
        let original = try InvestmentServerRecords().encode(book, revision: 1)
        let view = InvestmentPresentation(book: book, day: today)
        let rows = view.accountAnalysis
        precondition(rows.map(\.id) == [profit, loss, empty.id], "Keep account order and color identity")
        precondition(rows.map(\.colorIndex) == [0, 1, 2] && rows[1].isArchived)
        precondition(rows[0].valueCNY == 840 && rows[0].gainCNY == 140 && rows[0].gainRate == Decimal(20) / 100)
        precondition(rows[1].valueCNY == 80 && rows[1].gainCNY == -20 && rows[1].gainRate == Decimal(-20) / 100)
        precondition(rows[0].gainWeight(losses: false) == 140 && rows[0].gainWeight(losses: true) == 0)
        precondition(rows[1].gainWeight(losses: false) == 0 && rows[1].gainWeight(losses: true) == 20)
        let totals = InvestmentAllocationTotals(rows)
        precondition(totals.gainShare(140) == 1 && totals.gainShare(-20) == 1)
        precondition(rows[2].valueCNY == 0 && rows[2].gainCNY == 0 && rows[2].gainRate == nil)
        precondition(rows[2].gainWeight(losses: true) == 0 && rows[2].gainWeight(losses: false) == 0,
                     "An empty ledger has zero assets and no contribution to the pie")
        for row in rows {
            precondition(row.valueCNY == view.allocation.first { $0.id == row.id.uuidString }?.value)
        }
        let after = try InvestmentServerRecords().encode(book, revision: 1)
        precondition(after == original, "Analysis must not alter saved data")
        book.fx = [:]
        let missing = InvestmentPresentation(book: book, day: today).accountAnalysis[0]
        precondition(missing.valueCNY == nil && missing.gainCNY == nil && missing.gainWeight(losses: false) == nil,
                     "Missing FX must remain unknown, never become zero or part of a pie")
        precondition(missing.gainRate == Decimal(20) / 100, "Native return rate does not depend on conversion availability")
    }

    static func sharedMarketRemovalDoesNotDeletePublicRecords() {
        let quote: InvestmentServerRow = ["instrument_id": "ETF:US:QQQM:USD", "session_date": "2026-11-20", "price_type": "close", "source": "one", "price": "100"]
        let delta = InvestmentRecordChange.difference(changes: ["market_daily_prices": [], "investment_assets": []],
            current: ["market_daily_prices": [quote], "investment_assets": [["id": "position"]]])
        precondition(delta["market_daily_prices"] == nil && delta["investment_assets"]?.deletes == [["id": "position"]],
            "Removing a private position must keep the public history available to other ledgers")
        var updated = quote; updated["source"] = "two"; updated["price"] = "101"
        let changed = InvestmentRecordChange.difference(changes: ["market_daily_prices": [updated]], current: ["market_daily_prices": [quote]])
        precondition(changed["market_daily_prices"]?.upserts == [updated] && changed["market_daily_prices"]?.deletes.isEmpty == true,
            "Changing provider is an update to the same observation")
    }

    static func insuranceGainBasisOnlyChangesOverviewGain() throws {
        let today = InvestmentBook.day()
        let yesterday = InvestmentBook.addDays(-1, to: today)
        let records = InvestmentServerRecords()
        func check(_ input: InvestmentBook, cashValueGain: Decimal?, premiumGain: Decimal?) throws {
            var book = input
            book.dailySnapshots = book.makeDailySnapshots(through: today, rebuild: true)
            let stored = try records.encode(book, revision: 1)
            let value = book.portfolio(on: today)?.value
            let daily = book.provisionalDailyGain(on: today)
            let view = InvestmentPresentation(book: book, day: today)
            precondition(view.historicalGain(insuranceBasis: .cashValue) == cashValueGain)
            precondition(view.historicalGain(insuranceBasis: .paidPremiums) == premiumGain)
            precondition(view.total?.gain == cashValueGain && view.total?.value == value && view.dailyGain == daily,
                         "Changing the overview gain basis must not change asset totals or daily gain")
            let after = try records.encode(book, revision: 1)
            precondition(after == stored,
                         "Display calculations must not alter events, valuations, rates or saved snapshots")
            for account in book.accounts {
                precondition(view.accounts[account.id]?.value?.gain == book.value(account, on: today)?.gain,
                             "Account summaries keep their original cash-value basis")
            }
        }
        for currency in [InvestmentCurrency.cny, .hkd] {
            let owner = InvestmentAccount(name: "保险", currency: currency, type: .insurance)
            var book = InvestmentClosingPriceFixtures.book(accounts: [owner])
            let rate: Decimal = currency == .cny ? 1 : Decimal(string: "0.9")!
            if currency == .hkd { book.fx[.hkd] = [.init(day: yesterday, price: rate, isDailyClose: true)] }
            let id = try book.register(.init(name: "保单", code: "POLICY", market: "", kind: .insurance, currency: currency))
            try book.post(.init(day: yesterday, kind: .opening, assetID: id, quantity: 1, price: 10_000), accountID: owner.id)
            try check(book, cashValueGain: -10_000 * rate, premiumGain: 0)
            book.addQuotes([.init(day: yesterday, price: 8_000)], assetID: id)
            try check(book, cashValueGain: -2_000 * rate, premiumGain: 0)
            try book.post(.init(day: today, kind: .deposit, amount: 5_000), accountID: owner.id)
            try book.post(.init(day: today, kind: .buy, assetID: id, quantity: 1, price: 5_000), accountID: owner.id)
            try check(book, cashValueGain: -7_000 * rate, premiumGain: 0)
            try book.post(.init(day: today, kind: .insuranceWithdrawal, assetID: id, amount: 2_000, settledAmount: 6_000), accountID: owner.id)
            try check(book, cashValueGain: -7_000 * rate, premiumGain: 2_000 * rate)
            try book.post(.init(day: today, kind: .sell, assetID: id, quantity: 1, price: 6_000), accountID: owner.id)
            try check(book, cashValueGain: -7_000 * rate, premiumGain: -7_000 * rate)
            if currency == .hkd {
                book.fx = [:]
                try check(book, cashValueGain: nil, premiumGain: nil)
            }
        }
        let owner = InvestmentAccount(name: "证券", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [owner])
        let id = try book.register(.init(name: "股票", code: "000001.SZ", market: "XSHE", kind: .stock, currency: .cny))
        try book.post(.init(day: yesterday, kind: .opening, assetID: id, quantity: 10, price: 10), accountID: owner.id)
        book.addQuotes([.init(day: yesterday, price: 20, isDailyClose: true)], assetID: id)
        try check(book, cashValueGain: 100, premiumGain: 100)
        let insurer = InvestmentAccount(name: "保险", currency: .cny, type: .insurance)
        book.accounts.append(insurer)
        let policy = try book.register(.init(name: "保单", code: "POLICY", market: "", kind: .insurance, currency: .cny))
        try book.post(.init(day: yesterday, kind: .opening, assetID: policy, quantity: 1, price: 10_000), accountID: insurer.id)
        book.addQuotes([.init(day: yesterday, price: 8_000)], assetID: policy)
        try check(book, cashValueGain: -1_900, premiumGain: 100)
        book.quotes[id] = nil
        try check(book, cashValueGain: nil, premiumGain: nil)
        try check(InvestmentClosingPriceFixtures.book(), cashValueGain: 0, premiumGain: 0)
    }

    static func holdingValueOrder() {
        let assets = ["01", "02", "03", "04", "05"].map {
            InvestmentAsset(name: $0, code: $0, market: "XSHE", kind: .etf, currency: .cny)
        }
        let amounts: [Decimal?] = [nil, 743, 26419.40, 743, 0]
        let values = Dictionary(uniqueKeysWithValues: zip(assets, amounts).map { ($0.id, $1) }).compactMapValues { $0 }
        let sorted = InvestmentPresentation.rankHoldings(assets.reversed(), values: values)
        precondition(sorted.map(\.code) == ["03", "02", "04", "05", "01"])
    }

    static func allocationUsesLatestQuotes() throws {
        let today = InvestmentBook.day()
        let yesterday = InvestmentBook.addDays(-1, to: today)
        let owner = InvestmentAccount(name: "证券", currency: .cny, type: .securities)
        let foreign = InvestmentAccount(name: "美元", currency: .usd, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [owner, foreign])
        let id = try book.register(.init(name: "股票", code: "000001.SZ", market: "XSHE", kind: .stock, currency: .cny))
        try book.post(.init(day: yesterday, kind: .opening, assetID: id, quantity: 2, price: 10), accountID: owner.id)
        try book.post(.init(day: yesterday, kind: .deposit, amount: 20), accountID: owner.id)
        try book.post(.init(day: yesterday, kind: .deposit, amount: 10), accountID: foreign.id)
        book.addQuotes([.init(day: yesterday, price: 10, isDailyClose: true),
                        .init(day: today, price: 20, isDailyClose: false)], assetID: id)
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true),
                         .init(day: today, price: 8, isDailyClose: false)]
        book.dailySnapshots = book.makeDailySnapshots(through: yesterday, rebuild: true)
        let current = InvestmentPresentation(book: book, day: today)
        precondition(current.day == today)
        precondition(current.allocation.first { $0.id == owner.id.uuidString }?.value == 60)
        precondition(current.allocation.first { $0.id == foreign.id.uuidString }?.value == 80,
                     "Allocation uses the latest available FX")
        let holdings = current.accounts[owner.id]!.allocation
        precondition(holdings.first { $0.id == id.uuidString }?.value == 40 && holdings.first { $0.id == "cash" }?.value == 20)
        precondition(holdings.compactMap(\.value).reduce(0, +) == current.accounts[owner.id]?.value?.value)
        precondition(book.value(book.accounts[0], on: yesterday)?.value == 40,
                     "Historical trend values remain distinct from current allocation")
        book.addQuotes([.init(day: today, price: 30, isDailyClose: false)], assetID: id)
        let refreshed = InvestmentPresentation(book: book, day: today)
        precondition(refreshed.allocation.first { $0.id == owner.id.uuidString }?.value == 80)
        precondition(refreshed.accountAnalysis.compactMap(\.valueCNY).reduce(0, +) == refreshed.total?.value)
        precondition(refreshed.total?.value == 160 && refreshed.dollars == 20)
        book.quotes[id] = nil
        book.fx[.usd] = nil
        let missing = InvestmentPresentation(book: book, day: today)
        precondition(missing.allocation.first { $0.id == owner.id.uuidString }?.value == nil,
                     "A saved snapshot cannot fill a missing current price")
        precondition(missing.allocation.first { $0.id == foreign.id.uuidString }?.value == nil,
                     "A missing conversion rate must not become zero")
        precondition(missing.accounts[owner.id]?.allocation.first { $0.id == id.uuidString }?.value == nil)
        let incomplete = InvestmentAllocationTotals(missing.accounts[owner.id]!.allocation)
        precondition(incomplete.assets == nil && incomplete.profits == nil && incomplete.losses == nil)
        precondition(missing.accounts[owner.id]?.allocation.first { $0.id == "cash" }?.value == 20)
    }
}
