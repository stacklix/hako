import Foundation

/// Keep only the last edit so changing the booking date recalculates the other field.
struct InvestmentCashInput: Equatable {
    enum Field { case amount, balance }
    var field: Field = .amount
    var text = ""

    struct Preview {
        var amount = ""
        var balance = ""
        var value: Decimal?
        var issue: String?
    }

    func preview(kind: InvestmentEventKind, current: Decimal?) -> Preview {
        var result = field == .amount ? Preview(amount: text) : Preview(balance: text)
        guard let current else {
            result.issue = "无法读取记账日现金余额。"
            return result
        }
        guard !text.isEmpty else { return result }
        let adjustment = kind == .adjustment
        let withdrawal = kind == .withdrawal
        do {
            let input = try InvestmentPrecision.parseInput(text, field: field == .balance || adjustment ? "余额" : "金额",
                                                           allowZero: field == .balance || adjustment,
                                                           preservesPrecision: field == .balance)
            if adjustment {
                guard input != current else { throw InvestmentError.invalid("调整后余额与原余额相同。") }
                result.value = input
                return result
            }
            switch field {
            case .amount:
                let balance = withdrawal ? current - input : current + input
                guard balance >= 0 else { throw InvestmentError.insufficientCash }
                result.balance = NSDecimalNumber(decimal: balance).stringValue
                result.value = input
            case .balance:
                let amount = withdrawal ? current - input : input - current
                guard amount > 0 else {
                    throw InvestmentError.invalid(withdrawal ? "转出后余额须低于原余额。" : "转入后余额须高于原余额。")
                }
                // Cash can carry fractional cents. Validate the actual posting without rounding it.
                let amountText = NSDecimalNumber(decimal: amount).stringValue
                result.value = try InvestmentPrecision.parseInput(amountText, field: withdrawal ? "转出金额" : "转入金额")
                result.amount = amountText
            }
        } catch {
            result.issue = error.localizedDescription
        }
        return result
    }
}

enum InvestmentFlow {
    enum Kind: String, CaseIterable, Identifiable {
        case all = "全部类型", buy = "买入", sell = "卖出", dividend = "分红", transfer = "转账"
        case deposit = "入金", withdrawal = "出金", income = "收益 / 利息", fees = "含交易费用"
        case shares = "送股", quantity = "数量调整", adjustment = "余额调整", cost = "成本价调整"
        case opening = "首次录入", margin = "保证金划转", settlement = "实际结算", insurance = "保单提取"
        var id: Self { self }

        func matches(_ event: InvestmentEvent) -> Bool {
            switch self {
            case .all: true
            case .buy: event.kind == .buy
            case .sell: event.kind == .sell
            case .dividend: event.kind == .dividend
            case .transfer: event.kind == .transferOut || event.kind == .transferIn
            case .deposit: event.kind == .deposit
            case .withdrawal: event.kind == .withdrawal
            case .income: event.kind == .income
            case .fees: (event.fee ?? 0) > 0
            case .shares: event.kind == .bonusShares
            case .quantity: event.kind == .stakingReward || event.kind == .spotAdjustment
            case .adjustment: event.kind == .adjustment
            case .cost: event.kind == .costAdjustment
            case .opening: event.kind == .opening
            case .margin: event.kind == .marginTransfer
            case .settlement: event.kind == .derivativeSettlement
            case .insurance: event.kind == .insuranceWithdrawal
            }
        }
    }

    enum Period: String, CaseIterable, Identifiable {
        case month = "本月", recent = "近30天", all = "全部时间", custom = "自定义"
        var id: Self { self }
    }

    struct Filter: Equatable {
        var accountID: UUID?
        var kind = Kind.all
        var period = Period.month
        var query = ""
        var start = InvestmentBook.calendar.dateInterval(of: .month, for: InvestmentBook.day())!.start
        var end = InvestmentBook.day()

        var isDefault: Bool { accountID == nil && kind == .all && period == .month && query.isEmpty }

        func includes(_ date: Date, today: Date) -> Bool {
            let day = InvestmentBook.day(date), today = InvestmentBook.day(today)
            switch period {
            case .all: return true
            case .month:
                let first = InvestmentBook.calendar.dateInterval(of: .month, for: today)!.start
                return day >= first && day <= today
            case .recent: return day >= InvestmentBook.addDays(-29, to: today) && day <= today
            case .custom: return day >= InvestmentBook.day(start) && day <= InvestmentBook.day(end)
            }
        }
    }

    struct Entry: Identifiable {
        struct ID: Hashable { let account: UUID; let event: UUID }
        var id: ID { .init(account: accountID, event: event.id) }
        let accountID: UUID
        let accountName: String
        let currency: InvestmentCurrency
        let isArchived: Bool
        let event: InvestmentEvent
        let title: String
        let asset: InvestmentAsset?
        let cashChange: Decimal?

        init(account: InvestmentAccount, transaction: InvestmentPresentation.Transaction, asset: InvestmentAsset?, cashKnown: Bool) {
            accountID = account.id
            accountName = account.name
            currency = account.currency
            isArchived = account.isArchived
            event = transaction.event
            title = transaction.title
            // Successful replay omits rows that do not move cash. Keep those
            // distinct from a failed replay or a future record, whose cash is unknown.
            cashChange = transaction.cashChange ?? (cashKnown ? 0 : nil)
            self.asset = asset
        }

        var accountLabel: String { accountName + " · " + currency.rawValue + (isArchived ? " · 已归档" : "") }
        var name: String { asset?.displayName ?? title }
        var badge: String {
            switch event.kind {
            case .buy: "买"
            case .sell: "卖"
            case .dividend: "分"
            case .bonusShares: "送"
            case .deposit: "入"
            case .withdrawal: "出"
            case .transferIn, .transferOut: "转"
            case .income: "息"
            case .opening: "初"
            case .adjustment, .spotAdjustment, .costAdjustment: "调"
            case .stakingReward: "奖"
            case .marginTransfer: "保"
            case .derivativeSettlement: "结"
            case .insuranceWithdrawal: "提"
            }
        }
    }

    struct Record: Identifiable {
        var id: Entry.ID { primary.id }
        let primary: Entry
        let counterpart: Entry?
        var day: Date { InvestmentBook.day(primary.event.day) }
        var name: String { counterpart == nil ? primary.name : "账户间划转" }
        var accountLabel: String {
            guard let counterpart else { return primary.accountLabel }
            return primary.accountLabel + " → " + counterpart.accountLabel
        }
        var isArchived: Bool { primary.isArchived || counterpart?.isArchived == true }
        var accountIDs: Set<UUID> { Set([primary.accountID] + (counterpart.map { [$0.accountID] } ?? [])) }

        func matches(_ filter: Filter, visibleAccounts: Set<UUID>, today: Date) -> Bool {
            guard !accountIDs.isDisjoint(with: visibleAccounts),
                  filter.accountID.map({ accountIDs.contains($0) }) ?? true,
                  filter.kind.matches(primary.event), filter.includes(day, today: today) else { return false }
            let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return [name, primary.title, primary.asset?.displayCode ?? "", accountLabel, primary.event.note ?? "", counterpart?.event.note ?? "",
                    counterpart?.title ?? ""].contains { $0.localizedStandardContains(query) }
        }

        func refreshed(book: InvestmentBook, presentation: InvestmentPresentation) -> Record? {
            guard let primary = InvestmentFlow.entry(accountID: primary.accountID, eventID: primary.event.id,
                                                     book: book, presentation: presentation) else { return nil }
            let other = counterpart.flatMap {
                InvestmentFlow.entry(accountID: $0.accountID, eventID: $0.event.id, book: book, presentation: presentation)
            }
            return Record(primary: primary, counterpart: other.flatMap { InvestmentFlow.paired(primary, $0) ? $0 : nil })
        }
    }

    struct Day: Identifiable {
        let id: Date
        var records: [Record]
    }

    // Consume the account presentation's replay results. Filtering never replays
    // ledgers, fetches quotes or converts currencies.
    static func records(book: InvestmentBook, presentation: InvestmentPresentation) -> [Record] {
        var entries: [Entry] = []
        var ranks: [Entry.ID: Int] = [:]
        var transfers: [UUID: [Entry]] = [:]
        for account in book.accounts {
            for day in presentation.accounts[account.id]?.transactions ?? [] {
                for transaction in day.records {
                    let known = presentation.accounts[account.id]?.ledger != nil && transaction.event.day <= presentation.day
                    let item = Entry(account: account, transaction: transaction, asset: book.asset(transaction.event.assetID), cashKnown: known)
                    ranks[item.id] = entries.count
                    entries.append(item)
                    if let transferID = item.event.transferID { transfers[transferID, default: []].append(item) }
                }
            }
        }
        var consumed: Set<Entry.ID> = []
        var result: [Record] = []
        for item in entries where !consumed.contains(item.id) {
            if let transferID = item.event.transferID, let pair = transfers[transferID], pair.count == 2,
               let other = pair.first(where: { $0.id != item.id }), paired(item, other) {
                let outgoing = item.event.kind == .transferOut ? item : other
                let incoming = item.event.kind == .transferIn ? item : other
                consumed.formUnion([outgoing.id, incoming.id])
                result.append(Record(primary: outgoing, counterpart: incoming))
            } else {
                consumed.insert(item.id)
                result.append(Record(primary: item, counterpart: nil))
            }
        }
        return result.sorted {
            if $0.day != $1.day { return $0.day > $1.day }
            return ranks[$0.id, default: 0] < ranks[$1.id, default: 0]
        }
    }

    static func days(_ records: [Record], filter: Filter, visibleAccounts: Set<UUID>,
                     today: Date = InvestmentBook.day()) -> [Day] {
        var days: [Day] = []
        for record in records where record.matches(filter, visibleAccounts: visibleAccounts, today: today) {
            if days.last?.id == record.day { days[days.count - 1].records.append(record) }
            else { days.append(Day(id: record.day, records: [record])) }
        }
        return days
    }

    private static func paired(_ a: Entry, _ b: Entry) -> Bool {
        a.accountID != b.accountID && a.event.transferID != nil && a.event.transferID == b.event.transferID
            && a.event.transferAccountID == b.accountID && b.event.transferAccountID == a.accountID
            && InvestmentBook.day(a.event.day) == InvestmentBook.day(b.event.day)
            && ((a.event.kind == .transferOut && b.event.kind == .transferIn)
                || (a.event.kind == .transferIn && b.event.kind == .transferOut))
            && (a.event.kind == .transferOut ? a.event.amount < 0 : a.event.amount > 0)
            && (b.event.kind == .transferOut ? b.event.amount < 0 : b.event.amount > 0)
    }

    private static func entry(accountID: UUID, eventID: UUID, book: InvestmentBook,
                              presentation: InvestmentPresentation) -> Entry? {
        guard let account = book.account(accountID),
              let transaction = presentation.accounts[accountID]?.transactions.lazy.flatMap(\.records)
                .first(where: { $0.id == eventID }) else { return nil }
        let known = presentation.accounts[accountID]?.ledger != nil && transaction.event.day <= presentation.day
        return Entry(account: account, transaction: transaction, asset: book.asset(transaction.event.assetID), cashKnown: known)
    }
}
