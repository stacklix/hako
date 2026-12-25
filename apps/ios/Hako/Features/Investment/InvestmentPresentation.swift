import Foundation

enum InvestmentInsuranceGainBasis: String, CaseIterable, Identifiable {
    case cashValue = "按现金价值"
    case paidPremiums = "按已交保费"

    var id: Self { self }
}

protocol InvestmentAllocationRow: Identifiable {
    var name: String { get }
    var value: Decimal? { get }
    var gain: Decimal? { get }
    var colorIndex: Int { get }
    var isArchived: Bool { get }
    var gainRate: Decimal? { get }
}

extension InvestmentAllocationRow {
    func gainWeight(losses: Bool) -> Decimal? {
        gain.map { losses ? max(0, -$0) : max(0, $0) }
    }
}

struct InvestmentAllocationTotals {
    let assets: Decimal?
    let profits: Decimal?
    let losses: Decimal?

    init<Row: InvestmentAllocationRow>(_ rows: [Row]) {
        assets = rows.contains { $0.value == nil } ? nil : rows.reduce(0) { $0 + max(0, $1.value ?? 0) }
        let missingGain = rows.contains { $0.gain == nil }
        profits = missingGain ? nil : rows.reduce(0) { $0 + ($1.gainWeight(losses: false) ?? 0) }
        losses = missingGain ? nil : rows.reduce(0) { $0 + ($1.gainWeight(losses: true) ?? 0) }
    }

    func gainShare(_ gain: Decimal?) -> Decimal? {
        guard let gain, gain != 0, let total = gain < 0 ? losses : profits, total > 0 else { return nil }
        return abs(gain) / total
    }
}

struct InvestmentAllocationItem: InvestmentAllocationRow {
    let id: String
    let name: String
    let value: Decimal?
    let gain: Decimal?
    let colorIndex: Int
    var isArchived: Bool { false }
    var gainRate: Decimal? { nil }
}

// Prepared once per book change, away from the main actor. View interactions
// such as opening a sheet must not replay the ledger or sort holdings again.
struct InvestmentPresentation {
    static func rankHoldings(_ assets: [InvestmentAsset], values: [UUID: Decimal]) -> [InvestmentAsset] {
        return assets.sorted { lhs, rhs in
            switch (values[lhs.id], values[rhs.id]) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return (lhs.code, lhs.id.uuidString) < (rhs.code, rhs.id.uuidString)
            }
        }
    }

    struct AccountAnalysis: InvestmentAllocationRow {
        let id: UUID
        let name: String
        let isArchived: Bool
        let colorIndex: Int
        let valueCNY: Decimal?
        let gainCNY: Decimal?
        let gainRate: Decimal?

        var value: Decimal? { valueCNY }
        var gain: Decimal? { gainCNY }
    }
    struct DailyAccountGain: Identifiable {
        let id: UUID
        let name: String
        let currency: InvestmentCurrency
        let isArchived: Bool
        let gain: Decimal?
        let rate: Decimal?
        let gainCNY: Decimal?
        var assets: [DailyAssetGain] = []
        var cashGain: Decimal?
    }
    struct DailyAssetGain: Identifiable {
        let id: UUID
        let name: String
        let code: String
        let kindLabel: String
        let gain: Decimal?
        let rate: Decimal?
    }
    struct Account {
        var ledger: InvestmentLedger?
        var error: String?
        var value: InvestmentValuation?
        var holdingsTotal: Decimal?
        var valuationQuotes: [UUID: InvestmentQuote] = [:]
        var holdingValues: [UUID: Decimal] = [:]
        var convertedValues: [InvestmentCurrency: Decimal] = [:]
        var dailyGain: Decimal?
        var holdings: [InvestmentAsset] = []
        var allocation: [InvestmentAllocationItem] = []
        var transactions: [TransactionDay] = []
    }
    struct Transaction: Identifiable {
        var id: UUID { event.id }
        let event: InvestmentEvent
        let title: String
        let cashChange: Decimal?
    }
    struct TransactionDay: Identifiable {
        var id: Date { day }
        let day: Date
        var records: [Transaction]
    }
    let day: Date
    var accounts: [UUID: Account] = [:]
    var total: InvestmentValuation?
    var dollars: Decimal?
    var dailyGain: Decimal?
    var allocation: [InvestmentAllocationItem] = []
    var dailyAccountGains: [DailyAccountGain] = []
    var accountAnalysis: [AccountAnalysis] = []
    private var gainUsingInsurancePremiums: Decimal?

    func historicalGain(insuranceBasis: InvestmentInsuranceGainBasis) -> Decimal? {
        insuranceBasis == .paidPremiums ? gainUsingInsurancePremiums : total?.gain
    }

    init(book: InvestmentBook, day: Date = InvestmentBook.day()) {
        self.day = day
        var liveAccountGains: [UUID: Decimal] = [:]
        var dailyAssets: [UUID: [DailyAssetGain]] = [:]
        var dailyCashGains: [UUID: Decimal] = [:]
        for account in book.accounts {
            do {
                let ledger = try book.ledger(account, through: day, includeRows: true)
                let previousDay = InvestmentBook.addDays(-1, to: day)
                let previousLedger = try book.ledger(account, through: previousDay)
                let previous = book.value(previousLedger, on: previousDay, requiresDailyPrices: true,
                                          allowsProvisionalUSBaseline: day == InvestmentBook.day())
                dailyAssets[account.id] = Self.dailyAssetGains(book: book, account: account, ledger: ledger,
                                                             previous: previousLedger, on: day)
                dailyCashGains[account.id] = ledger.cashIncome - previousLedger.cashIncome
                let holdings = ledger.positions.keys.compactMap { book.asset($0) }
                var valuationQuotes: [UUID: InvestmentQuote] = [:]
                var holdingValues: [UUID: Decimal] = [:]
                for asset in holdings {
                    guard let position = ledger.positions[asset.id] else { continue }
                    holdingValues[asset.id] = book.positionValue(position, asset: asset, on: day)
                    if !asset.kind.usesBalance {
                        valuationQuotes[asset.id] = book.positionQuote(for: asset, on: day, requiresDailyPrices: false, position: position)
                    }
                }
                let holdingsTotal = holdingValues.count == ledger.positions.count ? holdingValues.values.reduce(Decimal.zero, +) : nil
                let current = holdingsTotal.map { holdings in
                    let equity = ledger.cash + holdings
                    return InvestmentValuation(value: equity, gain: equity - ledger.flows)
                }
                liveAccountGains[account.id] = current.flatMap { now in previous.map { now.gain - $0.gain } }
                let convertedValues = Dictionary(uniqueKeysWithValues: InvestmentCurrency.allCases.compactMap { currency in
                    current.flatMap { book.convert($0.value, from: account.currency, to: currency, on: day) }
                        .map { (currency, $0) }
                })
                let ordered = holdings.sorted { ($0.code, $0.id.uuidString) < ($1.code, $1.id.uuidString) }
                var allocation = ordered.enumerated().compactMap { index, asset -> InvestmentAllocationItem? in
                    guard let position = ledger.positions[asset.id] else { return nil }
                    let value = holdingValues[asset.id]
                    return InvestmentAllocationItem(id: asset.id.uuidString, name: asset.name, value: value,
                        gain: value.map { $0 - position.netCost + position.realized }, colorIndex: index)
                }
                // Dividends and sale proceeds are already attributed to their instruments.
                allocation.append(InvestmentAllocationItem(id: "cash", name: "现金", value: ledger.cash,
                                                           gain: ledger.cashIncome, colorIndex: ordered.count))
                accounts[account.id] = Account(ledger: ledger, value: current,
                    holdingsTotal: holdingsTotal, valuationQuotes: valuationQuotes, holdingValues: holdingValues,
                    convertedValues: convertedValues, dailyGain: nil,
                    holdings: Self.rankHoldings(holdings, values: holdingValues), allocation: allocation,
                    transactions: Self.transactionDays(account, book: book, cashRows: ledger.cashRows))
            } catch {
                accounts[account.id] = Account(error: error.localizedDescription,
                    transactions: Self.transactionDays(account, book: book, cashRows: []))
            }
        }
        dailyAccountGains = book.accounts.enumerated().map { index, account in
            let gain = liveAccountGains[account.id]
            let basis = accounts[account.id]?.value.flatMap { value in gain.map { value.value - $0 } }
            let rate = basis.flatMap { basis in basis > 0 ? gain.map { $0 / basis } : nil }
            return (index, DailyAccountGain(id: account.id, name: account.name, currency: account.currency,
                isArchived: account.isArchived, gain: gain, rate: rate,
                gainCNY: gain.flatMap { book.convert($0, from: account.currency, to: .cny, on: day) },
                assets: dailyAssets[account.id] ?? [], cashGain: dailyCashGains[account.id]))
        }.sorted { left, right in
            switch (left.1.gainCNY, right.1.gainCNY) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.0 < right.0
            }
        }.map(\.1)
        // Reuse the same native amounts for the portfolio, account rows and charts.
        let prepared = accounts
        func aggregate(_ currency: InvestmentCurrency) -> InvestmentValuation? {
            book.portfolio(on: day, currency: currency, requiresDailyPrices: false) { index in
                prepared[book.accounts[index].id]?.value
            }
        }
        total = aggregate(.cny)
        dollars = aggregate(.usd)?.value
        accountAnalysis = book.accounts.enumerated().map { index, account in
            let row = prepared[account.id]
            return AccountAnalysis(id: account.id, name: account.name, isArchived: account.isArchived,
                colorIndex: index, valueCNY: row?.convertedValues[.cny],
                gainCNY: row?.value.flatMap { book.convert($0.gain, from: account.currency, to: .cny, on: day) },
                gainRate: row?.value?.gainRate)
        }
        allocation = accountAnalysis.map { row in
            InvestmentAllocationItem(id: row.id.uuidString, name: row.name, value: row.valueCNY,
                                     gain: row.gainCNY, colorIndex: row.colorIndex)
        }
        dailyGain = day == InvestmentBook.day() ? book.provisionalDailyGain(on: day) : book.dailyGains(from: day, through: day)[day]
        gainUsingInsurancePremiums = total?.gain
        for account in book.accounts {
            guard let gain = gainUsingInsurancePremiums, let ledger = accounts[account.id]?.ledger else {
                gainUsingInsurancePremiums = nil
                break
            }
            var adjustment: Decimal = 0
            for (id, position) in ledger.positions where position.quantity > 0 {
                guard let asset = book.asset(id), asset.kind == .insurance else { continue }
                guard let cashValue = book.positionValue(position, asset: asset, on: day) else {
                    gainUsingInsurancePremiums = nil
                    break
                }
                // Active insurance net cost contains its paid premiums; withdrawals
                // remain realized cash income. Closed policies keep their actual gain.
                adjustment += position.netCost - cashValue
            }
            guard gainUsingInsurancePremiums != nil else { break }
            if adjustment != 0 {
                guard let rate = book.rateToCNY(account.currency, on: day) else {
                    gainUsingInsurancePremiums = nil
                    break
                }
                gainUsingInsurancePremiums = gain + adjustment * rate
            }
        }
    }

    private static func dailyAssetGains(book: InvestmentBook, account: InvestmentAccount,
                                        ledger: InvestmentLedger, previous: InvestmentLedger, on day: Date) -> [DailyAssetGain] {
        let previousDay = InvestmentBook.addDays(-1, to: day)
        let events = book.orderedEvents(account, through: day).filter { $0.day == day }
        let touched = Set(events.compactMap(\.assetID))
        let ids = Set(ledger.positions.keys).union(previous.positions.keys).union(touched)
        return ids.compactMap { id -> DailyAssetGain? in
            guard let asset = book.asset(id) else { return nil }
            let current = ledger.positions[id] ?? InvestmentPosition()
            let prior = previous.positions[id] ?? InvestmentPosition()
            guard current.quantity > 0 || prior.quantity > 0 || touched.contains(id) else { return nil }
            let currentValue = book.positionValue(current, asset: asset, on: day, requiresDailyPrices: day < InvestmentBook.day())
            let previousValue = book.positionValue(prior, asset: asset, on: previousDay, requiresDailyPrices: true,
                                                    allowsProvisionalUSBaseline: day == InvestmentBook.day())
            let gain = currentValue.flatMap { now in previousValue.map {
                (now - current.netCost + current.realized) - ($0 - prior.netCost + prior.realized)
            } }
            // A sale moves value into cash, so keep yesterday's exposure in the
            // denominator, including fully closed positions. Purchases add capital.
            let purchases = events.filter { $0.assetID == id && ($0.kind == .buy || $0.kind == .opening) }
                .reduce(Decimal.zero) { total, event in
                    let amount = asset.kind.usesBalance ? event.price : asset.kind.usesMargin ? event.margin * event.quantity :
                        asset.isStockConnect ? (event.settledAmount ?? 0) : event.price * event.quantity * asset.multiplier
                    return total + InvestmentPrecision.rounded(amount + (event.fee ?? 0))
                }
            let basis = previousValue.map { $0 + purchases }
            return DailyAssetGain(id: id, name: asset.name, code: asset.kind == .generic ? "" : asset.code, kindLabel: asset.kindLabel, gain: gain,
                                  rate: basis.flatMap { basis in basis > 0 ? gain.map { $0 / basis } : nil })
        }.sorted { left, right in
            switch (left.gain, right.gain) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.code == right.code ? left.id.uuidString < right.id.uuidString : left.code < right.code
            }
        }
    }

    private static func transactionDays(_ account: InvestmentAccount, book: InvestmentBook,
                                        cashRows: [InvestmentCashRow]) -> [TransactionDay] {
        let cash = Dictionary(cashRows.map { ($0.id, $0.change) }, uniquingKeysWith: { _, latest in latest })
        var groups: [TransactionDay] = []
        // Use the ledger's stable sequence in reverse, without limiting the list
        // to current holdings, chart dates or events that move cash.
        for event in book.orderedEvents(account, through: .distantFuture).reversed() {
            let record = Transaction(event: event, title: book.eventTitle(event, accountID: account.id),
                                     cashChange: cash[event.id])
            if groups.last?.day == event.day {
                groups[groups.count - 1].records.append(record)
            } else {
                groups.append(TransactionDay(day: event.day, records: [record]))
            }
        }
        return groups
    }
}

struct InvestmentPreparedWrite {
    let changes: InvestmentServerTables
    let delta: [String: InvestmentRecordChange]
    let through: String?
    let snapshotLogSummary: String

    init(draft: InvestmentBook, current: InvestmentBook, state: InvestmentServerState,
         dirtyFrom: String?, includeInputs: Bool, includeSnapshots: Bool,
         snapshotBatch: InvestmentSnapshotBatch? = nil) throws {
        let records = InvestmentServerRecords()
        if let batch = snapshotBatch {
            guard includeSnapshots, !includeInputs else { throw InvestmentError.invalid("快照分批提交不能包含原始流水。") }
            let selected = records.encodeSnapshotBatch(draft, revision: state.revision, batch: batch)
            through = batch.completedThrough.map(records.day.string(from:))
            try InvestmentWriteValidation.validate(generation: state.generation, revision: state.revision,
                dirtyFrom: dirtyFrom, through: through, changes: [batch.table: selected], current: state.tables)
            let replacement = InvestmentServerRecords.ordered((state.tables[batch.table] ?? []).filter { !batch.includes($0) } + selected)
            delta = InvestmentRecordChange.difference(changes: [batch.table: replacement], current: state.tables)
            changes = delta.isEmpty ? [:] : [batch.table: replacement]
            let account = batch.accountID.map { draft.account($0)?.name ?? $0.uuidString } ?? "总账"
            snapshotLogSummary = "仅提交快照结果；账户：" + account
                + "；日期范围：" + records.day.string(from: batch.window.lowerBound) + " 至 " + records.day.string(from: batch.window.upperBound)
                + "；写入 \(delta[batch.table]?.upserts.count ?? 0) 条，删除 \(delta[batch.table]?.deletes.count ?? 0) 条。"
            return
        }
        if includeInputs { try records.validateEventInputs(draft, comparedTo: current) }
        let old = try records.encode(records.decode(state), revision: state.revision)
        let next = try records.encode(draft, revision: state.revision)
        var changes: InvestmentServerTables = [:]
        for name in InvestmentServerRecords.names {
            let output = InvestmentServerRecords.snapshotTables.contains(name)
            guard output ? includeSnapshots : includeInputs else { continue }
            let replacement = next[name] ?? []
            let previous = output ? InvestmentServerRecords.ordered(state.tables[name] ?? []) : old[name] ?? []
            if replacement != previous || (output && dirtyFrom != state.dirtyFrom) { changes[name] = replacement }
        }
        through = includeSnapshots ? draft.dailySnapshots.map { records.day.string(from: $0.through) } : state.through
        try InvestmentWriteValidation.validate(generation: state.generation, revision: state.revision,
            dirtyFrom: dirtyFrom, through: through, changes: changes, current: state.tables)
        if includeInputs { try records.validateLedgers(next, comparedTo: old) }
        self.changes = changes
        delta = InvestmentRecordChange.difference(changes: changes, current: old)
        snapshotLogSummary = includeInputs ? InvestmentRecordChange.snapshotLogSummary(delta, previous: state.tables) : "仅提交快照结果。"
    }
}

struct InvestmentRecordChange: Codable {
    var upserts: [InvestmentServerRow]
    var deletes: [InvestmentServerRow]

    // Log identities and changed field names, never amounts or full row bodies.
    static func snapshotLogSummary(_ changes: [String: Self], previous: InvestmentServerTables) -> String {
        var lines: [String] = [], count = 0
        for table in changes.keys.sorted() where !InvestmentServerRecords.snapshotTables.contains(table) {
            guard let change = changes[table], let schema = InvestmentWriteValidation.schema[table] else { continue }
            let keys = schema.keys.split(separator: " ").map(String.init)
            func key(_ row: InvestmentServerRow) -> String { keys.map { row[$0] ?? "" }.joined(separator: "|") }
            let old = Dictionary((previous[table] ?? []).map { (key($0), $0) }, uniquingKeysWith: { _, last in last })
            for (row, deleting) in change.upserts.map({ ($0, false) }) + change.deletes.map({ ($0, true) }) {
                count += 1
                guard lines.count < 12 else { continue }
                let before = old[key(row)] ?? [:]
                let fields = deleting ? [] : Set(before.keys).union(row.keys).filter {
                    $0 != "revision" && before[$0] != row[$0]
                }.sorted()
                let identity = keys.map { $0 + "=" + (row[$0] ?? "无") }.joined(separator: ", ")
                let dates = ["effective_date", "valuation_date"].compactMap { field in
                    (row[field] ?? before[field]).map { field + "=" + $0 }
                }.joined(separator: ", ")
                lines.append(table + " [" + identity + "] " + (deleting ? "删除" : before.isEmpty ? "新增" : "修改")
                    + (dates.isEmpty ? "" : "；" + dates) + (fields.isEmpty ? "" : "；字段：" + fields.joined(separator: ", ")))
            }
        }
        if count > lines.count { lines.append("其余 \(count - lines.count) 条输入变化省略；按表统计见提交请求。") }
        return lines.isEmpty ? "未提交原始输入变化。" : lines.joined(separator: "\n")
    }

    static func difference(changes: InvestmentServerTables, current: InvestmentServerTables) -> [String: Self] {
        var result: [String: Self] = [:]
        for (table, next) in changes {
            guard let rule = InvestmentWriteValidation.schema[table] else { continue }
            let columns = rule.keys.split(separator: " ").map(String.init)
            func key(_ row: InvestmentServerRow) -> String { columns.map { row[$0] ?? "" }.joined(separator: "\0") }
            let previous = Dictionary((current[table] ?? []).map { (key($0), $0) }, uniquingKeysWith: { _, last in last })
            let available = Set(next.map(key))
            let upserts = next.filter { row in
                guard let old = previous[key(row)] else { return true }
                // Quote revisions are assigned by the server, not encoded from the book.
                func comparable(_ value: InvestmentServerRow) -> InvestmentServerRow {
                    value.filter { $0.key != "revision" && !(table == "investment_events" && $0.key == "note" && $0.value.isEmpty) }
                }
                return comparable(old) != comparable(row)
            }
            let deletes = (InvestmentServerRecords.sharedTables.contains(table) ? [] : (current[table] ?? [])).filter { !available.contains(key($0)) }.map { row in
                Dictionary(uniqueKeysWithValues: columns.compactMap { column in row[column].map { (column, $0) } })
            }
            if !upserts.isEmpty || !deletes.isEmpty { result[table] = Self(upserts: upserts, deletes: deletes) }
        }
        return result
    }
}

extension InvestmentServerState {
    var snapshotLogSummary: String {
        "输入版本：\(revision)；代次：\(generation)；快照截止：\(through ?? "无")；待重算起点：\(dirtyFrom ?? "无")；待重算账户：\(accountDirtyFrom.count) 个。"
    }
}

struct InvestmentDeltaResponse: Decodable {
    let generation: Int64
    let revision: Int64
    let dirtyFrom: String?
    let through: String?
    let changes: [String: InvestmentRecordChange]
    var reloadRequired = false
    var accountDirtyFrom: [String: String] = [:]

    func applying(to original: InvestmentServerState) throws -> InvestmentServerState {
        var state = original
        for (table, change) in changes {
            guard let rule = InvestmentWriteValidation.schema[table] else { throw InvestmentError.invalid("服务端返回未知账本表。") }
            let keys = rule.keys.split(separator: " ").map(String.init)
            func key(_ row: InvestmentServerRow) -> String { keys.map { row[$0] ?? "" }.joined(separator: "\0") }
            var rows = Dictionary((state.tables[table] ?? []).map { (key($0), $0) }, uniquingKeysWith: { _, last in last })
            for row in change.deletes { rows[key(row)] = nil }
            for row in change.upserts { rows[key(row)] = row }
            if InvestmentServerRecords.snapshotTables.contains(table) {
                state.tables[table] = rows.keys.sorted().compactMap { rows[$0] }
            } else {
                state.tables[table] = InvestmentServerRecords.ordered(Array(rows.values))
            }
        }
        state.generation = generation; state.revision = revision
        state.dirtyFrom = dirtyFrom; state.through = through
        state.accountDirtyFrom = accountDirtyFrom
        return state
    }
}

extension InvestmentBook {
    func snapshotCalculationStart(forMonthStarting day: Date) -> Date {
        // Recompute the preceding day's unrounded cumulative gain so the first
        // daily P&L in a month matches a single continuous calculation.
        max(earliest ?? day, Self.addDays(-1, to: day))
    }

    static func snapshotMonthEnd(containing day: Date) -> Date {
        let next = calendar.date(byAdding: .month, value: 1, to: calendar.dateInterval(of: .month, for: day)!.start)!
        return addDays(-1, to: next)
    }

    func snapshotBatchStart(state: InvestmentServerState, through end: Date, rebuild: Bool, now: Date = .now) -> Date? {
        let formatter = Self.snapshotDateFormatter()
        let existing = InvestmentServerRecords.snapshotTables.flatMap { state.tables[$0] ?? [] }
        let oldDates = existing.compactMap { $0["snapshot_date"].flatMap(formatter.date(from:)) }
        guard let earliest else { return oldDates.min() }
        let dirty = state.dirtyFrom.flatMap(formatter.date(from:))
        var start: Date?
        if rebuild {
            // Explicit recalculation revalidates every old complete row, even
            // when its computed revision still matches the source inputs.
            start = earliest
        } else {
            let next = snapshotStart(rebuild: false)
            let repair = firstHistoricalSnapshotGap(through: end, now: now, requireInputs: true)
            start = [dirty, next, repair].compactMap { $0 }.min()
        }
        let today = Self.day(now)
        if !rebuild, end >= today, needsClosingSnapshotUpdate(now: now) {
            start = min(start ?? today, today)
        }
        // Explicit rebuilds also remove obsolete derived rows before a ledger or
        // account's new start date; no source records are touched.
        if rebuild {
            for row in existing {
                guard let day = row["snapshot_date"].flatMap(formatter.date(from:)) else { continue }
                let first = row["account_id"].flatMap(UUID.init(uuidString:)).flatMap { account($0)?.earliest }
                let obsolete = row["account_id"] == nil ? day < earliest : first.map { day < $0 } ?? true
                if obsolete { start = min(start ?? day, day) }
            }
        }
        if !rebuild, let start, start > end { return nil }
        return start
    }

    func snapshotBatchAccountIDs(in window: ClosedRange<Date>, state: InvestmentServerState) -> [UUID] {
        var ids = accounts.filter { account in
            account.snapshotDay(on: window.lowerBound) == window.lowerBound &&
                account.earliest.map { $0 <= window.upperBound } == true
        }.map(\.id)
        let formatter = Self.snapshotDateFormatter()
        let old = (state.tables["investment_account_daily_snapshots"] ?? []).compactMap { row -> UUID? in
            guard let day = row["snapshot_date"].flatMap(formatter.date(from:)), window.contains(day) else { return nil }
            return row["account_id"].flatMap(UUID.init(uuidString:))
        }
        for id in Set(old).sorted(by: { $0.uuidString < $1.uuidString }) where !ids.contains(id) { ids.append(id) }
        return ids
    }
}
