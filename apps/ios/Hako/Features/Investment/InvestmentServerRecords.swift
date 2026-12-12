import Foundation

typealias InvestmentServerRow = [String: String]
typealias InvestmentServerTables = [String: [InvestmentServerRow]]

enum InvestmentServerPayload {
    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do { return try JSONDecoder().decode(type, from: data) }
        catch let error as DecodingError { throw InvestmentServerResponseError(underlying: error) }
    }
}

struct InvestmentServerResponseError: LocalizedError, CustomNSError {
    let underlying: DecodingError

    private var missingAccountScope: Bool {
        switch underlying {
        case .keyNotFound(let key, let context):
            return key.stringValue == "accountDirtyFrom" && context.codingPath.isEmpty
        default: return false
        }
    }

    var errorDescription: String? {
        if missingAccountScope {
            return "服务端尚未提供新版投资账本数据。请先升级并重启 Hako 服务端，然后重试。"
        }
        switch underlying {
        case .keyNotFound, .valueNotFound:
            return "服务端返回的投资账本数据不完整。请重试；若仍失败，请检查服务端版本和运行日志。"
        default:
            return "服务端返回的投资账本数据格式异常，暂时无法读取。请重试；若仍失败，请检查服务端运行日志。"
        }
    }

    var diagnosticDescription: String { String(describing: underlying) }
    static var errorDomain: String { "Hako.Investment.Response" }
    var errorCode: Int { missingAccountScope ? 1 : 2 }
    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: errorDescription ?? "投资账本读取失败。", NSUnderlyingErrorKey: underlying]
    }
}

struct InvestmentServerState: Codable {
	var calendars: [InvestmentTradingCalendar]? = nil
    var generation: Int64
    var revision: Int64
    var dirtyFrom: String?
    var through: String?
    var tables: InvestmentServerTables
    var accountDirtyFrom: [String: String] = [:]
}

// Only one account (or the portfolio total) for one calendar month is committed
// at a time. The cutoff is a checkpoint of fully committed portfolio months.
struct InvestmentSnapshotBatch: Sendable {
    let window: ClosedRange<Date>
    let accountID: UUID?
    let completedThrough: Date?
    private let firstDay: String
    private let lastDay: String

    init(window: ClosedRange<Date>, accountID: UUID?, completedThrough: Date?) {
        self.window = window
        self.accountID = accountID
        self.completedThrough = completedThrough
        let formatter = InvestmentBook.snapshotDateFormatter()
        firstDay = formatter.string(from: window.lowerBound)
        lastDay = formatter.string(from: window.upperBound)
    }

    var table: String { accountID == nil ? "investment_daily_snapshots" : "investment_account_daily_snapshots" }

    func includes(_ row: InvestmentServerRow) -> Bool {
        guard let day = row["snapshot_date"], day >= firstDay, day <= lastDay else { return false }
        return accountID.map { row["account_id"] == $0.uuidString } ?? true
    }
}

struct InvestmentServerRecords {
    let day = InvestmentBook.snapshotDateFormatter()
    private let timestamp: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()
    static let snapshotTables: Set<String> = [
        "investment_daily_snapshots", "investment_account_daily_snapshots"
    ]
    static let sharedTables: Set<String> = ["market_instruments", "market_derivative_specs", "market_daily_prices", "market_daily_fx"]
    static let names = [
        "market_instruments", "market_derivative_specs", "investment_accounts", "investment_assets",
        "investment_events", "investment_derivative_event_details", "investment_plans", "investment_plan_runs",
        "investment_watchlist", "market_daily_prices", "market_daily_fx", "investment_manual_prices",
        "investment_daily_snapshots", "investment_account_daily_snapshots", "investment_balance_accounts",
        "investment_balance_records"
    ]
    private static let accountTypes: [InvestmentAccountType: String] = [
        .securities: "securities", .fundWealth: "fund_wealth", .futures: "futures",
        .deposits: "deposits", .crypto: "crypto", .insurance: "insurance"
    ]
    private static let kinds: [InvestmentKind: String] = [
        .stock: "stock", .etf: "etf", .fund: "fund", .future: "future", .crypto: "crypto",
        .generic: "generic", .insurance: "insurance", .wealth: "wealth",
        .deposit: "deposit", .certificate: "certificate"
    ]
    private static let eventTypes: [InvestmentEventKind: String] = [
        .deposit: "deposit", .withdrawal: "withdrawal", .adjustment: "adjustment", .opening: "opening",
        .buy: "buy", .sell: "sell", .transferOut: "transfer_out", .transferIn: "transfer_in", .income: "income",
        .dividend: "dividend", .bonusShares: "bonus_shares", .stakingReward: "staking_reward",
        .insuranceWithdrawal: "insurance_withdrawal", .costAdjustment: "cost_adjustment",
        .spotAdjustment: "spot_adjustment", .marginTransfer: "derivative_margin",
        .derivativeSettlement: "derivative_settlement"
    ]
    private static let categories: [InvestmentBalanceCategory: String] = [
        .cash: "cash", .fixed: "fixed", .receivables: "receivables", .liabilities: "liabilities"
    ]

    private func invalid(_ field: String) -> InvestmentError { .invalid("投资服务端记录无效（\(field)）。") }
    private func required(_ row: InvestmentServerRow, _ key: String) throws -> String {
        guard let value = row[key] else { throw invalid(key) }
        return value
    }
    private func uuid(_ row: InvestmentServerRow, _ key: String) throws -> UUID {
        guard let value = UUID(uuidString: try required(row, key)) else { throw invalid(key) }
        return value
    }
    private func date(_ row: InvestmentServerRow, _ key: String) throws -> Date {
        guard let value = day.date(from: try required(row, key)) else { throw invalid(key) }
        return value
    }
    private func decimal(_ value: String?) -> Decimal? {
        value.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
    }
    private func string(_ value: Decimal?, exchangeRate: Bool = false, unitPrice: Bool = false) -> String? {
        value.map { InvestmentPrecision.string($0, exchangeRate: exchangeRate, unitPrice: unitPrice) }
    }
    private func currency(_ row: InvestmentServerRow, _ key: String) throws -> InvestmentCurrency {
        guard let value = InvestmentCurrency(rawValue: try required(row, key)) else { throw invalid(key) }
        return value
    }
    private func ordering(_ row: InvestmentServerRow, _ key: String = "sort_order") -> Int { Int(row[key] ?? "") ?? 0 }

    private func planSchedule(_ row: InvestmentServerRow) throws -> InvestmentPlanSchedule {
        guard let frequency = InvestmentPlanFrequency(rawValue: try required(row, "frequency")),
              let day = Int(try required(row, "schedule_day")) else { throw invalid("schedule") }
        return try InvestmentPlanSchedule(frequency: frequency, day: day)
    }

    func encode(_ book: InvestmentBook, revision: Int64) throws -> InvestmentServerTables {
        var result = Dictionary(uniqueKeysWithValues: Self.names.map { ($0, [InvestmentServerRow]()) })
        let assets = book.assets.values.sorted { $0.id.uuidString < $1.id.uuidString }
        let quotedAssets = assets.filter { ![.insurance, .wealth, .deposit, .certificate, .generic].contains($0.kind) }
        let byInstrument = Dictionary(grouping: quotedAssets) { $0.marketInstrument.id }
        var instrumentIDs: [UUID: String] = [:]
        var priceTypes: [UUID: String] = [:]
        for (id, group) in byInstrument {
            guard let asset = group.first, let kind = Self.kinds[asset.kind] else { throw invalid("asset_type") }
            guard group.allSatisfy({ $0.multiplier == asset.multiplier }) else { throw invalid("contract_multiplier") }
            let identity = asset.marketInstrument
            let priceType = asset.kind == .fund ? "nav" : "close"
            for item in group {
                instrumentIDs[item.id] = id
                priceTypes[item.id] = priceType
            }
            result["market_instruments", default: []].append([
                "id": id, "asset_type": kind, "symbol": identity.symbol, "exchange": identity.exchange, "name": asset.name,
                "quote_currency": asset.currency.rawValue, "price_type": priceType
            ])
            if asset.kind.usesMargin {
                result["market_derivative_specs", default: []].append([
                    "instrument_id": id, "contract_multiplier": string(asset.multiplier)!
                ])
            }
        }
        var publicPrices: [String: InvestmentServerRow] = [:]
        for asset in assets {
            guard let kind = Self.kinds[asset.kind] else { throw invalid("asset_type") }
            var row = ["id": asset.id.uuidString, "asset_type": kind, "name": asset.name, "symbol": asset.code,
                       "quote_currency": asset.currency.rawValue, "settlement_unit": book.settlementUnit(for: asset)]
            row["instrument_id"] = instrumentIDs[asset.id]
            row["exchange"] = asset.market
            row["position_side"] = asset.contractSide.map { $0 == .short ? "short" : "long" }
            row["annual_rate"] = string(asset.depositTerms?.annualRate)
            row["maturity_date"] = asset.depositTerms.map { day.string(from: $0.maturity) }
            result["investment_assets", default: []].append(row)
            for quote in book.quotes[asset.id] ?? [] {
                let date = day.string(from: quote.day)
                let source = quote.source ?? ""
                if let instrument = instrumentIDs[asset.id], source != "手动录入" {
                    let priceType = priceTypes[asset.id] ?? "close"
                    let key = [instrument, date, priceType].joined(separator: "|")
                    var price = ["instrument_id": instrument, "session_date": date, "source": source,
                                 "price_type": priceType, "price": string(quote.price, unitPrice: true)!]
                    let close = asset.usesUSEquityClose ? InvestmentBook.usEquityClose(on: quote.day) : quote.day
                    price["valuation_date"] = day.string(from: close)
                    if asset.usesUSEquityClose { price["closed_at_utc"] = timestamp.string(from: close) }
                    price["is_final"] = quote.isDailyClose.map { $0 ? "1" : "0" }
                    if publicPrices[key]?["is_final"] != "1" || price["is_final"] == "1" { publicPrices[key] = price }
                } else {
                    var manual = ["asset_id": asset.id.uuidString, "valuation_date": date,
                                  "value": string(quote.price)!, "source": source]
                    manual["is_final"] = quote.isDailyClose.map { $0 ? "1" : "0" }
                    result["investment_manual_prices", default: []].append(manual)
                }
            }
        }
        result["market_daily_prices"] = publicPrices.keys.sorted().compactMap { publicPrices[$0] }
        for (offset, account) in book.accounts.enumerated() {
            var row = [
                "id": account.id.uuidString, "name": account.name, "currency": account.currency.rawValue,
                "account_type": Self.accountTypes[account.type]!, "sort_order": String(offset)
            ]
            row["archived_at"] = account.archivedAt.map(timestamp.string(from:))
            result["investment_accounts", default: []].append(row)
            for (index, event) in account.events.enumerated() {
                let (row, details) = encode(event, accountID: account.id, offset: index, asset: book.asset(event.assetID))
                result["investment_events", default: []].append(row)
                if let details { result["investment_derivative_event_details", default: []].append(details) }
            }
        }
        for (offset, plan) in book.plans.enumerated() {
            var row = ["id": plan.id.uuidString, "account_id": plan.accountID.uuidString,
                       "amount": string(plan.amount)!, "frequency": plan.schedule.frequency.rawValue,
                       "schedule_day": String(plan.schedule.day),
                       "next_date": day.string(from: plan.nextDay), "enabled": plan.enabled ? "1" : "0", "sort_order": String(offset)]
            row["asset_id"] = plan.assetID?.uuidString
            row["last_result"] = plan.lastResult
            result["investment_plans", default: []].append(row)
        }
        for run in book.planRuns where book.plans.contains(where: { $0.id == run.planID }) {
            var row = ["plan_id": run.planID.uuidString, "scheduled_date": day.string(from: run.day), "status": run.status]
            row["event_id"] = run.eventID?.uuidString
            row["result_detail"] = run.detail
            row["executed_at"] = run.executedAt.map(timestamp.string(from:))
            result["investment_plan_runs", default: []].append(row)
        }
        for (offset, id) in book.watched.enumerated() {
            var row = ["asset_id": id.uuidString, "sort_order": String(offset)]
            row["instrument_id"] = instrumentIDs[id]
            result["investment_watchlist", default: []].append(row)
        }
        for (currency, quotes) in book.fx.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            for quote in quotes {
                var row = ["rate_date": day.string(from: quote.day), "base_currency": currency.rawValue,
                           "quote_currency": "CNY", "rate": string(quote.price, exchangeRate: true)!, "source": quote.source ?? ""]
                row["is_final"] = quote.isDailyClose.map { $0 ? "1" : "0" }
                result["market_daily_fx", default: []].append(row)
            }
        }
        encodeSnapshots(book, revision: revision, into: &result)
        for (offset, account) in (book.balanceSheet?.accounts ?? []).enumerated() {
            guard let category = Self.categories[account.category] else { throw invalid("category") }
            result["investment_balance_accounts", default: []].append([
                "id": account.id.uuidString, "name": account.name, "category": category, "currency": "CNY", "sort_order": String(offset)
            ])
            for record in account.records {
                result["investment_balance_records", default: []].append([
                    "id": record.id.uuidString, "balance_account_id": account.id.uuidString,
                    "recorded_at": timestamp.string(from: record.recordedAt), "amount": string(record.amount)!
                ])
            }
        }
        return result.mapValues(Self.ordered)
    }

    func validateEventInputs(_ book: InvestmentBook, comparedTo previous: InvestmentBook) throws {
        let old = Dictionary(uniqueKeysWithValues: previous.accounts.flatMap(\.events).map { ($0.id, $0) })
        for event in book.accounts.flatMap(\.events) {
            let before = old[event.id]
            if event.quantity != before?.quantity, [.opening, .buy, .sell].contains(event.kind),
               let asset = book.asset(event.assetID), asset.kind.quantityInputScale(in: asset.currency) == 3 {
                try asset.kind.validateTradeQuantity(event.quantity, currency: asset.currency)
            }
            let fields: [(String, Decimal?, Decimal?)] = [
                ("金额", event.amount, before?.amount), ("成交价格", event.price, before?.price),
                ("交易费用", event.fee, before?.fee), ("清算金额或余额", event.settledAmount, before?.settledAmount),
                ("保证金", event.margin, before?.margin)
            ]
            for (field, value, oldValue) in fields {
                if let value, value != oldValue {
                    try InvestmentPrecision.validateInput(value, field: field,
                        rule: field == "成交价格" ? .price(for: book.asset(event.assetID)?.kind) : .amount)
                }
            }
        }
    }

    // Replay the serialized values before sending: field normalization must not
    // turn a valid draft into an invalid persisted ledger. Unchanged accounts
    // do not prevent another account's records from being corrected.
    func validateLedgers(_ tables: InvestmentServerTables, comparedTo previous: InvestmentServerTables) throws {
        let book = try decode(.init(generation: 0, revision: 0, tables: tables))
        let oldBook = try decode(.init(generation: 0, revision: 0, tables: previous))
        let oldEvents = Dictionary(grouping: previous["investment_events"] ?? []) { $0["account_id"] ?? "" }
        let newEvents = Dictionary(grouping: tables["investment_events"] ?? []) { $0["account_id"] ?? "" }
        let oldDetails = previous["investment_derivative_event_details"] ?? []
        let newDetails = tables["investment_derivative_event_details"] ?? []
        let changedAssets = Set(book.assets.values.filter { oldBook.asset($0.id) != $0 }.map { $0.id.uuidString })
        let annotations: Set<String> = ["note", "version", "created_at", "updated_at"]
        func financial(_ rows: [InvestmentServerRow]) -> [InvestmentServerRow] {
            rows.map { $0.filter { !annotations.contains($0.key) } }
        }
        for account in book.accounts {
            let id = account.id.uuidString
            let events = newEvents[id] ?? []
            let eventIDs = Set(events.compactMap { $0["id"] })
            let detailsChanged = oldDetails.filter { eventIDs.contains($0["event_id"] ?? "") }
                != newDetails.filter { eventIDs.contains($0["event_id"] ?? "") }
            let accountChanged = (tables["investment_accounts"] ?? []).first { $0["id"] == id }
                != (previous["investment_accounts"] ?? []).first { $0["id"] == id }
            guard accountChanged || financial(events) != financial(oldEvents[id] ?? []) || detailsChanged
                || events.contains(where: { changedAssets.contains($0["asset_id"] ?? "") }) else { continue }
            _ = try book.ledger(account, validatingBalances: true)
        }
    }

    static func ordered(_ rows: [InvestmentServerRow]) -> [InvestmentServerRow] {
        rows.sorted { first, second in
            let lhs = first.sorted { $0.key < $1.key }.map { $0.key + "\0" + $0.value }
            let rhs = second.sorted { $0.key < $1.key }.map { $0.key + "\0" + $0.value }
            return lhs.lexicographicallyPrecedes(rhs)
        }
    }

    private func encode(_ event: InvestmentEvent, accountID: UUID, offset: Int, asset: InvestmentAsset?)
        -> (InvestmentServerRow, InvestmentServerRow?) {
        let derivative = asset?.kind.usesMargin == true
        let trade = derivative && (event.kind == .buy || event.kind == .sell)
        var row = ["id": event.id.uuidString, "account_id": accountID.uuidString, "sequence": String(offset),
                   "effective_date": day.string(from: event.day),
                   "event_type": trade ? "derivative_trade" : Self.eventTypes[event.kind]!]
        row["asset_id"] = event.assetID?.uuidString
        row["amount"] = string(event.amount)
        // Units are source data, not currency amounts: 0.058 BTC must stay 0.058.
        row["quantity"] = NSDecimalNumber(decimal: event.quantity).stringValue
        row["unit_price"] = string(event.price, unitPrice: asset?.kind.usesUnitPrice == true)
        row["fee"] = string(event.fee)
        row["settled_amount"] = string(event.settledAmount)
        row["transfer_id"] = event.transferID?.uuidString
        row["transfer_account_id"] = event.transferAccountID?.uuidString
        row["note"] = event.note ?? ""
        row["version"] = String(event.version ?? 1)
        row["created_at"] = event.createdAt.map(timestamp.string(from:))
        row["updated_at"] = event.updatedAt.map(timestamp.string(from:))
        guard derivative else { return (row, nil) }
        var detail = ["event_id": event.id.uuidString]
        let side = asset?.contractSide == .short ? "short" : "long"
        if trade { detail["trade_action"] = (event.kind == .buy ? "open_" : "close_") + side }
        else { detail["position_side"] = side }
        let margin = asset?.kind == .future && event.kind == .buy ? event.margin * event.quantity : event.margin
        detail["margin_delta"] = string(event.kind == .marginTransfer ? event.amount : margin)

        return (row, detail)
    }

    func encodeSnapshotBatch(_ book: InvestmentBook, revision: Int64,
                             batch: InvestmentSnapshotBatch) -> [InvestmentServerRow] {
        guard let snapshots = book.dailySnapshots else { return [] }
        if let id = batch.accountID {
            guard let first = book.account(id)?.earliest else { return [] }
            return (snapshots.accountValues?[id] ?? [:]).sorted { $0.key < $1.key }.compactMap { date, value in
                guard date >= first, date <= snapshots.through, batch.window.contains(date) else { return nil }
                var row = ["account_id": id.uuidString, "snapshot_date": day.string(from: date),
                           "cash_native": string(value.cash)!, "status": value.holdings == nil ? "partial" : "complete"]
                row["holdings_native"] = string(value.holdings)
                row["gain_native"] = string(value.gain)
                encodeExactAccount(value, into: &row)
                return row
            }
        }
        guard let first = book.earliest else { return [] }
        var date = max(first, batch.window.lowerBound)
        let end = min(snapshots.through, batch.window.upperBound)
        var result: [InvestmentServerRow] = []
        while date <= end {
            let value = snapshots.values[date]
            var row = ["snapshot_date": day.string(from: date), "computed_revision": String(revision),
                       "status": value == nil ? "missing" : (value?.valueUSD == nil ? "partial" : "complete")]
            row["total_cny"] = string(value?.value)
            row["total_usd"] = string(value?.valueUSD)
            row["cumulative_gain_cny"] = string(value?.gain)
            let previous: Decimal? = date == first ? 0 : snapshots.values[InvestmentBook.addDays(-1, to: date)]?.gain
            if let current = value?.gain, let previous { row["daily_gain_cny"] = string(current - previous) }
            result.append(row)
            date = InvestmentBook.addDays(1, to: date)
        }
        return result
    }

    private func encodeSnapshots(_ book: InvestmentBook, revision: Int64, into result: inout InvestmentServerTables) {
        guard let snapshots = book.dailySnapshots, let first = book.earliest, first <= snapshots.through else { return }
        var date = first
        while date <= snapshots.through {
            let value = snapshots.values[date]
            var row = ["snapshot_date": day.string(from: date), "computed_revision": String(revision),
                       "status": value == nil ? "missing" : (value?.valueUSD == nil ? "partial" : "complete")]
            row["total_cny"] = string(value?.value)
            row["total_usd"] = string(value?.valueUSD)
            row["cumulative_gain_cny"] = string(value?.gain)
            let previous: Decimal? = date == first ? 0 : snapshots.values[InvestmentBook.addDays(-1, to: date)]?.gain
            if let current = value?.gain, let previous {
                row["daily_gain_cny"] = string(current - previous)
            }
            result["investment_daily_snapshots", default: []].append(row)
            date = InvestmentBook.addDays(1, to: date)
        }
        for (id, history) in (snapshots.accountValues ?? [:]).sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let first = book.account(id)?.earliest else { continue }
            for (date, value) in history.sorted(by: { $0.key < $1.key }) where date >= first && date <= snapshots.through {
                var row = ["account_id": id.uuidString, "snapshot_date": day.string(from: date),
                           "cash_native": string(value.cash)!, "status": value.holdings == nil ? "partial" : "complete"]
                row["holdings_native"] = string(value.holdings)
                row["gain_native"] = string(value.gain)
                encodeExactAccount(value, into: &row)
                result["investment_account_daily_snapshots", default: []].append(row)
            }
        }
    }

    func decode(_ state: InvestmentServerState) throws -> InvestmentBook {
        func records(_ table: String) -> [InvestmentServerRow] { state.tables[table] ?? [] }
        var book = InvestmentBook()
        book.usesServerSnapshots = true
        let instruments = Dictionary(grouping: records("market_instruments")) { $0["id"] ?? "" }
        let specs = Dictionary(grouping: records("market_derivative_specs")) { $0["instrument_id"] ?? "" }
        let prices = Dictionary(grouping: records("market_daily_prices")) { $0["instrument_id"] ?? "" }
        let manual = Dictionary(grouping: records("investment_manual_prices")) { $0["asset_id"] ?? "" }
        for row in records("investment_assets") {
            let id = try uuid(row, "id")
            let kind = try mapped(Self.kinds, row, "asset_type")
            let instrument = row["instrument_id"].flatMap { instruments[$0]?.first }
            let spec = row["instrument_id"].flatMap { specs[$0]?.first }
            var asset = try InvestmentAsset(id: id, name: required(row, "name"),
                code: row["symbol"] ?? instrument?["symbol"] ?? "", market: row["exchange"] ?? instrument?["exchange"] ?? "",
                kind: kind, currency: currency(row, "quote_currency"), multiplier: decimal(spec?["contract_multiplier"]) ?? 1,
                contractSide: row["position_side"].map { $0 == "short" ? .short : .long })
            asset.instrumentID = row["instrument_id"]

            if let rate = decimal(row["annual_rate"]), let maturity = row["maturity_date"].flatMap(day.date(from:)) {
                asset.depositTerms = InvestmentDepositTerms(annualRate: rate, maturity: maturity)
            }
            book.assets[id] = asset
            let priceType = kind == .fund ? "nav" : "close"
            let quoted = try Self.marketOrder((prices[row["instrument_id"] ?? ""] ?? []).filter { $0["price_type"] == priceType })
                .map { try quote($0, day: "session_date", value: "price") }
            let edited = try (manual[id.uuidString] ?? []).map { try quote($0, day: "valuation_date", value: "value") }
            if !quoted.isEmpty || !edited.isEmpty {
                book.quotes[id] = InvestmentBook.merge(quoted, edited, allowZero: kind == .insurance)
            }
        }

        let events = Dictionary(grouping: records("investment_events")) { $0["account_id"] ?? "" }
        let details = Dictionary(grouping: records("investment_derivative_event_details")) { $0["event_id"] ?? "" }
        for row in records("investment_accounts").sorted(by: { ordering($0) < ordering($1) }) {
            let id = try uuid(row, "id")
            let entries = try (events[id.uuidString] ?? []).sorted { ordering($0, "sequence") < ordering($1, "sequence") }
                .map { try event($0, detail: details[$0["id"] ?? ""]?.first, book: book) }
            let archivedAt = row["archived_at"].flatMap(timestamp.date(from:))
            if row["archived_at"] != nil && archivedAt == nil { throw invalid("archived_at") }
            let account = try InvestmentAccount(id: id, name: required(row, "name"), currency: currency(row, "currency"),
                                                events: entries, type: mapped(Self.accountTypes, row, "account_type"),
                                                archivedAt: archivedAt)
            book.accounts.append(account)
        }
        for row in records("investment_plans").sorted(by: { ordering($0) < ordering($1) }) {
            book.plans.append(try InvestmentPlan(id: uuid(row, "id"), accountID: uuid(row, "account_id"),
                assetID: row["asset_id"].flatMap(UUID.init(uuidString:)), amount: decimal(row["amount"]) ?? 0,
                schedule: planSchedule(row), nextDay: date(row, "next_date"),
                enabled: row["enabled"] == "1", lastResult: row["last_result"]))
        }
        book.planRuns = try records("investment_plan_runs").map { row in
            try InvestmentPlanRun(planID: uuid(row, "plan_id"), day: date(row, "scheduled_date"),
                status: required(row, "status"), eventID: row["event_id"].flatMap(UUID.init(uuidString:)),
                executedAt: row["executed_at"].flatMap(timestamp.date(from:)), detail: row["result_detail"])
        }
        book.watched = try records("investment_watchlist").sorted { ordering($0) < ordering($1) }.map { try uuid($0, "asset_id") }
        for row in Self.marketOrder(records("market_daily_fx")) {
            let base = try currency(row, "base_currency")
            book.fx[base, default: []].append(try quote(row, day: "rate_date", value: "rate"))
        }
        book.fx = book.fx.mapValues { InvestmentBook.merge([], $0) }

        book = try updatingSnapshots(state, in: book)
        let balance = Dictionary(grouping: records("investment_balance_records")) { $0["balance_account_id"] ?? "" }
        let balanceAccounts = try records("investment_balance_accounts").sorted { ordering($0) < ordering($1) }.map { row in
            let id = try uuid(row, "id")
            let entries = try (balance[id.uuidString] ?? []).map {
                guard let stamp = $0["recorded_at"].flatMap(timestamp.date(from:)), let amount = decimal($0["amount"]) else {
                    throw invalid("recorded_at")
                }
                return try InvestmentBalanceRecord(id: uuid($0, "id"), recordedAt: stamp, amount: amount)
            }
            return try InvestmentBalanceAccount(id: id, name: required(row, "name"), category: mapped(Self.categories, row, "category"), records: entries)
        }
        if !balanceAccounts.isEmpty {
            book.balanceSheet = InvestmentBalanceLedger(accounts: balanceAccounts)
        }
        return book
    }

    // Snapshot-only confirmations cannot change source records. Reuse the already
    // decoded inputs instead of reparsing thousands of prices and FX observations.
    func updatingSnapshots(_ state: InvestmentServerState, in source: InvestmentBook) throws -> InvestmentBook {
        var book = source
        book.tradingCalendars = state.calendars ?? []
        book.usesServerSnapshots = true
        book.dailySnapshots = nil
        let hasAccountRows = !(state.tables["investment_account_daily_snapshots"] ?? []).isEmpty
        let cutoff = state.through.flatMap(day.date(from:)) ?? (hasAccountRows ? book.earliest.map { InvestmentBook.addDays(-1, to: $0) } : nil)
        if let through = cutoff {
            var values: [Date: InvestmentValuation] = [:]
            var accountValues: [UUID: [Date: InvestmentAccountDay]] = [:]
            for row in (state.tables["investment_daily_snapshots"] ?? []) {
                guard row["status"] != "missing", let total = decimal(row["total_cny"]), let gain = decimal(row["cumulative_gain_cny"]),
                      try date(row, "snapshot_date") <= through else { continue }
                values[try date(row, "snapshot_date")] = InvestmentValuation(value: total, gain: gain, valueUSD: decimal(row["total_usd"]))
            }
            for row in (state.tables["investment_account_daily_snapshots"] ?? []) {
                guard let cash = decimal(row["cash_native_raw"] ?? row["cash_native"]) else { continue }
                let id = try uuid(row, "account_id")
                accountValues[id, default: [:]][try date(row, "snapshot_date")] = InvestmentAccountDay(
                    cash: cash, holdings: row["status"] == "complete" ? decimal(row["holdings_native_raw"] ?? row["holdings_native"]) : nil,
                    gain: row["status"] == "complete" ? decimal(row["gain_native_raw"] ?? row["gain_native"]) : nil,
                    exact: row["cash_native_raw"] != nil)
            }
            book.dailySnapshots = InvestmentDailySnapshots(through: through, values: values, hasUSD: true, accountValues: accountValues)
        }
        if let dirty = state.dirtyFrom.flatMap(day.date(from:)), var snapshots = book.dailySnapshots {
            snapshots.through = min(snapshots.through, InvestmentBook.addDays(-1, to: dirty))
            snapshots.values = snapshots.values.filter { $0.key < dirty }
            for (id, first) in state.accountDirtyFrom {
                guard let id = UUID(uuidString: id), let first = day.date(from: first) else { continue }
                let retained = snapshots.accountValues?[id]?.filter { $0.key < first }
                snapshots.accountValues?[id] = retained
            }
            book.dailySnapshots = snapshots
        }
        return book
    }

    private func encodeExactAccount(_ value: InvestmentAccountDay, into row: inout InvestmentServerRow) {
        guard value.exact == true else { return }
        row["cash_native_raw"] = NSDecimalNumber(decimal: value.cash).stringValue
        row["holdings_native_raw"] = value.holdings.map { NSDecimalNumber(decimal: $0).stringValue }
        row["gain_native_raw"] = value.gain.map { NSDecimalNumber(decimal: $0).stringValue }
    }

    private func mapped<T>(_ map: [T: String], _ row: InvestmentServerRow, _ field: String) throws -> T {
        let value = try required(row, field)
        guard let key = map.first(where: { $0.value == value })?.key else { throw invalid(field) }
        return key
    }

    func sharedQuotes(for asset: InvestmentAsset, in state: InvestmentServerState) throws -> [InvestmentQuote] {
        let priceType = asset.kind == .fund ? "nav" : "close"
        let rows = (state.tables["market_daily_prices"] ?? []).filter {
            $0["instrument_id"] == asset.marketInstrument.id && $0["price_type"] == priceType
        }
        return InvestmentBook.merge([], try Self.marketOrder(rows).map { try quote($0, day: "session_date", value: "price") })
    }

    private static func marketOrder(_ rows: [InvestmentServerRow]) -> [InvestmentServerRow] {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        let dated = rows.map { row in
            let value = row["closed_at_utc"] ?? row["available_at_utc"] ?? ""
            return (row, fractional.date(from: value) ?? standard.date(from: value) ?? .distantPast)
        }
        return dated.sorted {
            let left = $0.0["is_final"] ?? "0", right = $1.0["is_final"] ?? "0"
            if left != right { return left < right }
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            return ($0.0["source"] ?? "") < ($1.0["source"] ?? "")
        }.map { $0.0 }
    }

    private func quote(_ row: InvestmentServerRow, day key: String, value: String) throws -> InvestmentQuote {
        guard let amount = decimal(row[value]) else { throw invalid(value) }
        let source = row["source"].flatMap { $0.isEmpty ? nil : $0 }
        return try InvestmentQuote(day: date(row, key), price: amount, source: source,
                                   isDailyClose: row["is_final"].map { $0 == "1" })
    }

    private func event(_ row: InvestmentServerRow, detail: InvestmentServerRow?, book: InvestmentBook) throws -> InvestmentEvent {
        let kind: InvestmentEventKind
        if row["event_type"] == "derivative_trade" {
            switch detail?["trade_action"] {
            case "open_long", "open_short": kind = .buy
            case "close_long", "close_short": kind = .sell
            default: throw invalid("trade_action")
            }
        } else { kind = try mapped(Self.eventTypes, row, "event_type") }
        let id = row["asset_id"].flatMap(UUID.init(uuidString:))
        let quantity = decimal(row["quantity"]) ?? 0
        var margin = decimal(detail?["margin_delta"]) ?? 0
        if kind == .buy, book.asset(id)?.kind == .future, quantity > 0 { margin /= quantity }
        var value = try InvestmentEvent(id: uuid(row, "id"), day: date(row, "effective_date"), kind: kind, assetID: id,
            amount: decimal(row["amount"]) ?? 0, quantity: quantity, price: decimal(row["unit_price"]) ?? 0,
            margin: margin, settledAmount: decimal(row["settled_amount"]), fee: decimal(row["fee"]),
            transferAccountID: row["transfer_account_id"].flatMap(UUID.init(uuidString:)),
            transferID: row["transfer_id"].flatMap(UUID.init(uuidString:)), note: row["note"].flatMap { $0.isEmpty ? nil : $0 })
        value.version = Int(row["version"] ?? "")
        value.createdAt = row["created_at"].flatMap(timestamp.date(from:))
        value.updatedAt = row["updated_at"].flatMap(timestamp.date(from:))
        return value
    }
}
