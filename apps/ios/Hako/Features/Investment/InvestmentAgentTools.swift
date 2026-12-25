import Foundation

/// Only successful lookups from this conversation may supply a new market identity.
/// The model receives a reference, never authority to write to the ledger.
@MainActor
final class InvestmentAgentTradeContext {
    private var snapshot: (session: UUID, generation: Int64, revision: Int64)?
    private var reads: [String: String] = [:]
    private var attempts: [String: String] = [:]
    private var turns = 0
    fileprivate var searches: [String: String] = [:]
    fileprivate var verified: [String: InvestmentAsset] = [:]

    func begin(_ base: InvestmentAgentSnapshot) {
        reads.removeAll()
        attempts.removeAll()
        turns += 1
        synchronize(base)
    }

    func synchronize(_ base: InvestmentAgentSnapshot) {
        if snapshot?.session != base.session || snapshot?.generation != base.generation ||
            snapshot?.revision != base.revision || turns > 4 {
            snapshot = (base.session, base.generation, base.revision)
            reads.removeAll()
            attempts.removeAll()
            searches.removeAll()
            verified.removeAll()
            turns = 1
        }
    }

    func read(_ args: [String: Any], base: InvestmentAgentSnapshot) throws -> String {
        let key = try InvestmentAgentTools.json(args)
        if let result = reads[key] { return result }
        let result = try InvestmentAgentTools.rows(args, base: base)
        reads[key] = result
        return result
    }

    func expanded(_ inputs: [InvestmentAgentAction], in book: InvestmentBook) throws -> [InvestmentAgentAction] {
        var actions: [InvestmentAgentAction] = []
        var setups = Set<String>()
        for var action in inputs {
            if action.kind == .addAsset, let code = action.text("symbol") {
                setups.insert(code.uppercased())
            }
            if action.kind == .addEvent, action.text("event_type") == "buy",
               let ref = action.text("asset_id"), UUID(uuidString: ref) == nil {
                let matches = verified.values.filter { asset in
                    asset.code.caseInsensitiveCompare(ref) == .orderedSame ||
                        (asset.currency == .cny && asset.mainlandSymbol?.base == ref)
                }
                if matches.count > 1 {
                    throw InvestmentError.invalid("标的有多个市场匹配，请核对交易所并使用唯一完整代码或已登记 ID。")
                }
                if let asset = matches.first {
                    let known = book.assets.values.filter { $0.matches(asset) }
                    let code = asset.code.uppercased()
                    if known.count == 1, let registered = known.first {
                        action.values["asset_id"] = registered.id.uuidString
                    } else {
                        guard !book.assets.values.contains(where: { $0.code.uppercased() == code }) else {
                            throw InvestmentError.invalid("账本有同码标的，请核对市场、币种和类型后选择唯一标的 ID。")
                        }
                        if setups.insert(code).inserted {
                            let identity = InvestmentEditorDraft.assetValues(asset, in: book)
                            actions.append(.init(kind: .addAsset, values: identity))
                        }
                        action.values["asset_id"] = asset.code
                    }
                }
            }
            actions.append(action)
        }
        guard actions.count <= 20 else { throw InvestmentError.invalid("含标的登记超过 20 项，请分批预览。") }
        return actions
    }

    func feedback(_ actions: [InvestmentAgentAction], forms: [[String: Any]], inspect: Bool) throws -> String? {
        let problems = forms.filter {
            ($0["missing"] as? [String])?.isEmpty == false || $0["validation_error"] != nil
        }
        guard !problems.isEmpty else {
            return inspect ? try InvestmentAgentTools.json(["forms": forms, "next_step": "参数齐全，直接用 preview 生成草稿。"]) : nil
        }
        let key = try InvestmentAgentTools.json(["actions": actions.map { action -> [String: String] in
            var row = action.values
            row["action"] = action.kind.rawValue
            return row
        }])
        let issue = try InvestmentAgentTools.json(["problems": problems.map { $0.filter {
            ["missing_keys", "validation_error"].contains($0.key)
        } }])
        let repeated = attempts.updateValue(issue, forKey: key) == issue
        let step = repeated
            ? "相同参数仍有相同问题。停止重复查询与核对，保留已知值，仅向用户一次询问仍无法确定的必填项或说明校验障碍。"
            : "按 missing_keys 和 validation_error 修正，先使用已有目录和查询结果。仍缺必填信息时一次问清。"
        return try InvestmentAgentTools.json(["status": "needs_clarification", "forms": forms,
                                               "repeated": repeated, "next_step": step])
    }
}

enum InvestmentAgentTools {
    static func json(_ value: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    static func rows(_ args: [String: Any], base: InvestmentAgentSnapshot) throws -> String {
        guard let section = args["section"] as? String else { throw InvestmentError.invalid("请选择查询范围。") }
        let account = try id(args, key: "account_id")
        let asset = try id(args, key: "asset_id")
        let record = try id(args, key: "id")
        let from = try day(args, key: "from")
        let through = try day(args, key: "through")
        if let from, let through, from > through { throw InvestmentError.invalid("起始日期不能晚于截止日期。") }
        let formatter = InvestmentBook.snapshotDateFormatter()
        let today = InvestmentBook.day()
        let asOf = through ?? today
        var values: [InvestmentServerRow]
        switch section {
        case "overview":
            let date = asOf == today ? today : base.book.lastCompleteSnapshotDay(through: asOf)
            var row = ["date": formatter.string(from: date ?? asOf)]
            for currency in [InvestmentCurrency.cny, .usd] {
                let valuation = asOf == today
                    ? base.book.portfolio(on: today, currency: currency)
                    : base.book.confirmedPortfolio(through: asOf, currency: currency)
                row["value_" + currency.rawValue] = decimal(valuation?.value)
                row["gain_" + currency.rawValue] = decimal(valuation?.gain)
            }
            row["status"] = row["value_CNY"] == nil ? "missing_valuation" : "available"
            values = [row]
        case "balance":
            let balance = base.book.balanceSnapshot(on: asOf, today: today)
            var row = ["date": formatter.string(from: asOf), "currency": "CNY"]
            row["assets"] = decimal(balance.assets)
            row["liabilities"] = decimal(balance.liabilities)
            row["net"] = decimal(balance.net)
            row["debt_ratio"] = decimal(balance.debtRatio)
            for category in InvestmentBalanceCategory.allCases { row[category.rawValue] = decimal(balance.amount(category)) }
            values = [row]
        case "holdings":
            let historical = asOf != today
            let pricing = historical ? base.book.closingValuationBook(on: asOf) : base.book
            values = []
            for item in base.book.accounts where account == nil || item.id.uuidString == account {
                let ledger = try base.book.ledger(item, through: asOf)
                values.append(["account_id": item.id.uuidString, "account": item.name, "cash": decimal(ledger.cash) ?? "0",
                               "currency": item.currency.rawValue])
                for id in ledger.positions.keys.sorted(by: { $0.uuidString < $1.uuidString }) where asset == nil || id.uuidString == asset {
                    guard let position = ledger.positions[id], let holding = base.book.asset(id), position.quantity != 0 else { continue }
                    var row = assetRow(holding)
                    row["account_id"] = item.id.uuidString
                    row["account"] = item.name
                    if holding.kind.usesBalance {
                        row["balance"] = decimal(position.depositBalance)
                    } else {
                        row["quantity"] = decimal(position.quantity)
                        let quote = pricing.positionQuote(for: holding, on: asOf, requiresDailyPrices: historical, position: position)
                        row["latest_quote"] = decimal(quote?.price)
                        row["quote_date"] = quote.map { formatter.string(from: $0.day) }
                    }
                    row["market_value"] = decimal(pricing.positionValue(position, asset: holding, on: asOf, requiresDailyPrices: historical))
                    row["value_currency"] = item.currency.rawValue
                    row["net_cost"] = decimal(position.netCost)
                    row["realized_gain"] = decimal(position.realized)
                    row["margin"] = decimal(position.margin)
                    values.append(row)
                }
            }
        default:
            guard let table = InvestmentAgentProposal.sections.first(where: { $0.name == section }) else {
                throw InvestmentError.invalid("未知的账簿查询范围。")
            }
            let dates = ["effective_date", "recorded_at", "snapshot_date", "valuation_date", "rate_date", "scheduled_date", "next_date"]
            let first = from.map(formatter.string(from:))
            let last = through.map(formatter.string(from:))
            let lower = first ?? ""
            let upper = last ?? "9999-12-31"
            func rowDay(_ row: InvestmentServerRow) -> String {
                for key in dates {
                    if let value = row[key] {
                        if key == "recorded_at" {
                            let timestamp = ISO8601DateFormatter()
                            timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                            if let date = timestamp.date(from: value) { return formatter.string(from: date) }
                        }
                        return String(value.prefix(10))
                    }
                }
                return ""
            }
            let filtered = (base.tables[section] ?? []).compactMap { row -> (InvestmentServerRow, String)? in
                let owner = row["account_id"] ?? row["balance_account_id"]
                    ?? (section == "investment_accounts" || section == "investment_balance_accounts" ? row["id"] : nil)
                let target = row["asset_id"] ?? (section == "investment_assets" ? row["id"] : nil)
                let key = row["id"] ?? row["event_id"] ?? row["instrument_id"]
                guard (account == nil || account == owner), (asset == nil || asset == target), (record == nil || record == key) else { return nil }
                let date = rowDay(row)
                guard (first == nil && last == nil) || (!date.isEmpty && date >= lower && date <= upper) else { return nil }
                return (row, date)
            }
            values = filtered.sorted { left, right in
                if left.1 != right.1 { return left.1 > right.1 }
                if section == "investment_events", let l = Int(left.0["sequence"] ?? ""), let r = Int(right.0["sequence"] ?? ""), l != r { return l > r }
                return table.key(left.0) < table.key(right.0)
            }.map { $0.0 }
        }
        if section == "investment_assets" {
            values = values.map { value in
                var row = value
                if let asset = row["id"].flatMap(UUID.init(uuidString:)).flatMap(base.book.asset) {
                    row["display_code"] = asset.displayCode
                    row["display_name"] = asset.displayName
                }
                return row
            }
        }
        let offset = min(max(args["offset"] as? Int ?? 0, 0), values.count)
        let limit = min(max(args["limit"] as? Int ?? 20, 1), 40)
        let end = min(offset + limit, values.count)
        var result: [String: Any] = ["section": section, "total": values.count, "rows": Array(values[offset..<end])]
        if end < values.count { result["next_offset"] = end }
        return try json(result)
    }

    @MainActor
    static func search(_ args: [String: Any], base: InvestmentAgentSnapshot, context: InvestmentAgentTradeContext,
                       lookup: (String, InvestmentKind, InvestmentCurrency, Bool) async throws -> [InvestmentAsset]) async throws -> String {
        guard let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), (1...100).contains(query.count),
              let kind = (args["asset_type"] as? String).flatMap({ InvestmentAgentAction.assetKinds[$0] }) else {
            throw InvestmentError.invalid("请提供标的代码或名称和类型。")
        }
        guard !kind.isManual else { throw InvestmentError.invalid("此类标的按名称登记，无需搜索行情。") }
        let connect = args["stock_connect"] as? Bool ?? false
        // Currency is an optional catalog filter. Let the provider validate the
        // search and return actual listings, never derive a currency from text.
        let currencies: [InvestmentCurrency]
        if let raw = args["currency"] {
            guard let code = raw as? String, let currency = InvestmentCurrency(rawValue: code) else {
                throw InvestmentError.invalid("不支持此目录币种。")
            }
            currencies = [currency]
        } else if connect {
            currencies = [.hkd]
        } else {
            currencies = InvestmentCurrency.allCases.filter { currency in
                InvestmentAccountType.available(in: currency).contains { $0.kinds(in: currency).contains(kind) }
            }
        }
        func cacheKey(_ text: String) throws -> String {
            try json(["query": text.uppercased(), "type": kind.rawValue,
                      "currencies": currencies.map(\.rawValue), "connect": connect])
        }
        let key = try cacheKey(query)
        if let cached = context.searches[key] { return cached }
        var catalog: [InvestmentAsset] = []
        var failures: [String] = []
        for currency in currencies {
            try Task.checkCancellation()
            do {
                catalog += try await lookup(query, kind, currency, connect)
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append(currency.rawValue) }
        }
        try Task.checkCancellation()
        if catalog.isEmpty && !failures.isEmpty { throw InvestmentError.invalid("暂时无法查询以下行情目录：" + failures.joined(separator: "、")) }
        let exact = catalog.filter { asset in
            asset.code.caseInsensitiveCompare(query) == .orderedSame ||
                (asset.currency == .cny && asset.mainlandSymbol?.base == query) ||
                asset.name.caseInsensitiveCompare(query) == .orderedSame
        }
        let unique = exact.count == 1 && failures.isEmpty ? exact.first : nil
        let ranked = unique.map { [$0] + catalog.filter { $0 != unique } } ?? catalog
        let values = ranked.prefix(20).map { asset in
            var row = assetRow(asset)
            let registered = base.book.assets.values.filter { $0.matches(asset) }
            row["id"] = registered.count == 1 ? registered.first?.id.uuidString : nil
            row["registration"] = registered.isEmpty ? "unregistered" : registered.count == 1 ? "registered" : "ambiguous"
            if unique == asset, registered.count == 1 {
                row["asset_id"] = row["id"]
            } else if unique == asset, registered.isEmpty, asset.kind.requiresCatalog,
                      !base.book.assets.values.contains(where: { $0.code.caseInsensitiveCompare(asset.code) == .orderedSame }) {
                row["asset_id"] = asset.code
            }
            return row
        }
        var result: [String: Any] = ["rows": values, "total": catalog.count, "query": query]
        if let asset = unique, let row = values.first, let ref = row["asset_id"] {
            result["match"] = row["registration"]
            result["asset_id"] = ref
            result["next_step"] = row["id"] != nil ? "使用返回的 asset_id，不要再次登记。"
                : "买入直接用返回的 asset_id 提交 add_event，预览会同时登记该标的。"
            if asset.kind.requiresCatalog { context.verified[asset.catalogKey] = asset }
        } else if let asset = unique, !asset.kind.requiresCatalog, values.first?["registration"] == "unregistered" {
            result["match"] = "unregistered"
            result["next_step"] = "核对合约方向及乘数，用 add_asset 和 add_event 一起预览。"
        } else {
            result["match"] = !failures.isEmpty ? "incomplete" : catalog.isEmpty ? "not_found" : "ambiguous"
            result["next_step"] = "请核对完整代码、市场、类别和币种。多个候选先请用户选择，不能猜测或手工登记。"
        }
        if !failures.isEmpty { result["unavailable_catalogs"] = failures }
        let output = try json(result)
        if failures.isEmpty && !catalog.isEmpty {
            context.searches[key] = output
            if let asset = unique, catalog.count == 1 {
                context.searches[try cacheKey(asset.code)] = output
            }
        }
        return output
    }

    private static func assetRow(_ asset: InvestmentAsset) -> InvestmentServerRow {
        var row = ["id": asset.id.uuidString, "name": asset.name, "display_name": asset.displayName,
         "symbol": asset.code, "display_code": asset.displayCode, "market": asset.market,
         "currency": asset.currency.rawValue, "asset_type": InvestmentAgentAction.assetKinds.first { $0.value == asset.kind }?.key ?? asset.kind.title,
         "multiplier": decimal(asset.multiplier) ?? "1"]
        row["side"] = InvestmentAgentAction.sides.first { $0.value == asset.contractSide }?.key
        return row
    }

    private static func decimal(_ value: Decimal?) -> String? { value.map { NSDecimalNumber(decimal: $0).stringValue } }

    private static func id(_ args: [String: Any], key: String) throws -> String? {
        guard let value = args[key] else { return nil }
        guard let text = value as? String, let id = UUID(uuidString: text) else { throw InvestmentError.invalid("请使用有效的记录 ID。") }
        return id.uuidString
    }

    private static func day(_ args: [String: Any], key: String) throws -> Date? {
        guard let value = args[key] else { return nil }
        let formatter = InvestmentBook.snapshotDateFormatter()
        guard let text = value as? String, let date = formatter.date(from: text), formatter.string(from: date) == text else {
            throw InvestmentError.invalid("日期应使用 YYYY-MM-DD 格式。")
        }
        return date
    }
}
