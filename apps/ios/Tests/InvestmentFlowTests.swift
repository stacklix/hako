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
        try dailyExpenses()
        try budgets()
        expenseCalculation()
        try cashCalculation()
        try expenseCategories()
        tagStatistics()
        sameDayExpenseFilters()
        try pairedTransfersAndFilters()
        incompleteTransfersStayVisible()
        dateBoundaries()
        try notesRoundTripAndTransferEdits()
        print("Investment flow: cross-currency transfers, both-side account search, archive visibility, fees, non-cash records, refresh, stable order and date boundaries passed")
    }

    static func expenseCalculation() {
        var input = ExpenseCalculator()
        for (formula, expected) in [
            ("168.70+24×2", 21670), ("100+20*3", 16000), ("(100+20)*3", 36000),
            ("0.1+0.2", 30), ("1.005", 101), ("1/3*3", 100), ("1/3*0.015", 1),
            ("8÷4×2", 400), ("10-2-1", 700), ("2×(3+(4−1))", 1200),
            ("−(1+2)", -300), ("0.0049", 0), ("9999999.994", 999999999),
            ("10000000−0.01", 999999999), ("1/99999999999999/99999999999999", 0)
        ] {
            input = ExpenseCalculator()
            precondition(input.edit(formula) != nil)
            precondition(input.payableCents == (expected > 0 ? expected : nil), formula)
            precondition(input.settle() && input.expression == ExpenseCalculator.display(expected), formula)
        }
        for (formula, error) in [("1/0", ExpenseCalculator.Issue.zero), ("1+", .number),
                                 ("(2+3", .closing), ("2)", .opening), ("9999999.995", .limit),
                                 ("99999999999999*99999999999999*99999999999999", .precision)] {
            input = ExpenseCalculator()
            input.edit(formula)
            let original = input.expression
            precondition(!input.settle() && input.notice == error && input.payableCents == nil)
            precondition(input.expression == original)
        }
        input = ExpenseCalculator(cents: 21670)
        for key in ["÷", "2"] { input.edit(key) }
        precondition(input.settle() && input.expression == "108.35" && input.history == "216.70÷2")
        for key in ["+", "2", "×", "3"] { input.edit(key) }
        precondition(input.payableCents == 11435 && input.settle())
        input.edit("4")
        precondition(input.expression == "4" && input.history == nil)
        input.edit("+"); input.edit("×"); input.edit("."); input.edit("5")
        precondition(input.expression == "4×0.5" && input.payableCents == 200)
        precondition(input.edit(".") == nil && input.expression == "4×0.5")
        input.edit("", selection: NSRange(location: 1, length: 4))
        for key in ["(", "2", "+", "3", ")"] { input.edit(key) }
        precondition(input.expression == "4×(2+3)" && input.payableCents == 2000)
        precondition(input.edit("6", selection: NSRange(location: 3, length: 1)) == 4)
        precondition(input.payableCents == 3600)
        input.edit("")
        precondition(input.payableCents == nil)
        precondition(input.edit("1e3") == nil && input.edit(String(repeating: "1", count: 15)) == nil)
        precondition(input.edit(String(repeating: "+1", count: 40)) == nil)
        input = ExpenseCalculator()
        for key in ["1", "÷", "0"] { input.edit(key) }
        precondition(!input.settle())
        input.edit(""); input.edit("4")
        precondition(input.settle() && input.expression == "0.25")
        print("Expense calculator: precedence, exact rounding, continuation, limits, errors and selection edits passed")
    }

    static func cashCalculation() throws {
        let today = day("2026-12-11"), yesterday = day("2026-12-10")
        var account = InvestmentAccount(name: "现金", currency: .cny, type: .securities)
        account.events = [.init(day: yesterday, kind: .deposit, amount: 100),
                          .init(day: today, kind: .deposit, amount: 20)]
        var book = InvestmentBook(accounts: [account])
        let current = try book.ledger(account, through: today).cash
        let prior = try book.ledger(account, through: yesterday).cash
        let first = InvestmentCashInput(text: "10.50")
        let deposit = first.preview(kind: .deposit, current: current)
        precondition(deposit.amount == "10.50" && deposit.balance == "130.5")
        precondition(first.preview(kind: .deposit, current: prior).balance == "110.5")
        precondition(first.preview(kind: .withdrawal, current: current).balance == "109.5")
        let target = InvestmentCashInput(field: .balance, text: "130.50")
        let reversed = target.preview(kind: .deposit, current: current)
        precondition(reversed.balance == "130.50" && reversed.amount == "10.5" && reversed.value == deposit.value)
        precondition(target.preview(kind: .deposit, current: prior).amount == "30.5")
        let out = InvestmentCashInput(field: .balance, text: "99.99").preview(kind: .withdrawal, current: current)
        precondition(out.amount == "20.01" && out.value == Decimal(string: "20.01"))
        try book.post(.init(day: today, kind: .withdrawal, amount: -out.value!), accountID: account.id, today: today)
        let posted = try book.ledger(book.accounts[0], through: today)
        precondition(posted.cash == Decimal(string: out.balance))
        let zero = InvestmentCashInput(field: .balance, text: "0")
        precondition(zero.preview(kind: .withdrawal, current: current).value == current)
        precondition(InvestmentCashInput(text: "0").preview(kind: .adjustment, current: current).value == 0)
        precondition(InvestmentCashInput(text: "0.0001").preview(kind: .deposit, current: current).balance == "120.0001")
        for text in ["", "0", "-1", "1+1", "0.00001", "1.001", "1000000000001"] {
            let invalid = InvestmentCashInput(text: text).preview(kind: .deposit, current: current)
            precondition(invalid.value == nil && invalid.balance.isEmpty)
        }
        for (kind, text) in [(InvestmentEventKind.deposit, "119"), (.deposit, "120"), (.withdrawal, "121"),
                             (.withdrawal, "120"), (.withdrawal, "-1"), (.withdrawal, "1.001"), (.deposit, "")] {
            let invalid = InvestmentCashInput(field: .balance, text: text).preview(kind: kind, current: current)
            precondition(invalid.value == nil && invalid.amount.isEmpty)
        }
        precondition(InvestmentCashInput(text: "121").preview(kind: .withdrawal, current: current).value == nil)
        precondition(first.preview(kind: .deposit, current: nil).value == nil)
        print("Cash entries: two-way deposits and withdrawals, booking date, precision and validation passed")
    }

    static func budgets() throws {
        let plan = ExpenseBudget(total: 10000, categories: ["meal": 5000, "bus": 2000])
        let food = ExpenseLabel(id: "meal", name: "餐饮", color: .orange, icon: "meal")
        let bus = ExpenseLabel(id: "bus", name: "交通", color: .blue, icon: "transit")
        let entry = ExpenseEntry(day: "2024-02-01", clock: "12:00:00", cents: 4000, categoryID: "meal", tagIDs: ["a","b"], note: "")
        var month = ExpenseMonth(month: "2024-02", revision: 4, categories: [food, bus], tags: [], entries: [entry], budget: plan)
        precondition(month.breakdown.map(\.id) == ["meal", "bus"] && month.breakdown.last?.total == 0)
        precondition(month.monthlyUsage?.remaining == 6000 && plan.allocated == 7000)
        let meal = month.breakdown[0]
        precondition(month.categoryUsage(for: meal)?.ratio == 0.8)
        precondition(month.categoryUsage(for: month.breakdown[1])?.ratio == 0)
        var changed = month
        changed.budget?.categories["meal"] = nil
        precondition(changed.categoryUsage(for: meal) == nil && changed.monthlyUsage?.ratio == 0.4)
        changed.budget?.categories.removeAll()
        precondition(changed.breakdown.count == 1 && changed.categoryUsage(for: meal) == nil)
        changed.budget = nil
        precondition(changed.categoryUsage(for: meal) == nil && changed.monthlyUsage == nil)
        changed.budget = ExpenseBudget(categories: ["meal": 3200])
        precondition(changed.categoryUsage(for: meal)?.ratio == 1.25 && changed.monthlyUsage == nil)
        precondition(month.dailyAllowance(now: day("2024-02-01")) == 206)
        precondition(month.dailyAllowance(now: day("2024-02-29")) == 6000)
        precondition(month.dailyAllowance(now: day("2024-03-01")) == nil)
        precondition(ExpenseMonth.nextKey(day("2025-12-31")) == "2026-01")
        precondition(month.projectedUsage(category: "meal", replacing: [], adding: 1000)?.status == "已用完")
        precondition(month.projectedUsage(category: "meal", replacing: [], adding: 1200)?.status == "超支 ¥2.00")
        precondition(month.projectedUsage(category: "meal", replacing: [entry.id], adding: 1200)?.remaining == 3800)
        precondition(month.projectedUsage(category: "bus", replacing: [entry.id], adding: 1200)?.remaining == 800)
        precondition(month.projectedUsage(category: nil, replacing: [entry.id], adding: 1200)?.remaining == 8800)
        precondition(month.projectedUsage(category: "", replacing: [], adding: 500) == nil)
        month.budget?.total = 1
        precondition(month.dailyAllowance(now: day("2024-02-10")) == 0)
        let body = try ExpenseChange.saveBudget(plan).payload(revision: 4)
        let decoded = try JSONDecoder().decode(ExpenseBudget.self, from: JSONSerialization.data(withJSONObject: body["budget"]!))
        precondition(decoded == plan && body["action"] as? String == "saveBudget")
        let server = Data(#"{"month":"2026-01","revision":4,"categories":[],"tags":[],"entries":[],"budget":{"total":10000,"categories":{},"autoRepeat":true},"budgetSource":"2025-12"}"#.utf8)
        let read = try JSONDecoder().decode(ExpenseMonth.self, from: server)
        precondition(read.budgetSource == "2025-12" && read.budget?.total == 10000 && read.budget?.autoRepeat == true)
        print("Expense budgets: independent category limits, rollover, leap day, zero spend, edit projections and wire format passed")
    }

    static func dailyExpenses() throws {
        precondition(ExpenseEntry.parseAmount("15.60") == 1560 && ExpenseEntry.parseAmount("0.01") == 1)
        for text in ["", "-1", "0", "1.234", "1e2", "10000000", "3,000"] {
            precondition(ExpenseEntry.parseAmount(text) == nil)
        }
        let entry = ExpenseEntry(day: "2024-02-01", clock: "12:00:00", cents: 2900,
                                 categoryID: "meal", tagIDs: ["a", "b"], note: "午餐")
        let body = try ExpenseChange.save(entry).payload(revision: 7)
        precondition(body["action"] as? String == "saveEntry" && body["revision"] as? Int64 == 7)
        let row = body["entry"] as! [String: Any]
        precondition(row["cents"] as? Int == 2900 && row["tagIDs"] as? [String] == ["a", "b"])
        var other = entry
        other.id = "second"; other.categoryID = ""; other.day = "2024-02-02"
        let month = ExpenseMonth(month: "2024-02", revision: 8, categories: [], tags: [], entries: [entry, other])
        precondition(month.total == 5800 && month.dailyAverage(now: day("2024-02-04")) == 1450)
        precondition(month.dailyAverage(now: day("2024-03-01")) == 200)
        precondition(ExpenseMonth.days(for: month.entries, scope: .all).first?.id.date == other.day)
        let meals = month.breakdown.first { $0.id == "meal" }!
        precondition(ExpenseMonth.days(for: meals.items, scope: .category(meals.id)).count == 1 && meals.items == [entry])
        precondition(month.breakdown.count == 2 && month.category("").name == "未分类")
        precondition(ExpenseMonth.key(day("2024-03-01").addingTimeInterval(-1)) == "2024-02")
    }

    static func expenseCategories() throws {
        func ledger(_ revision: Int64, categories: [ExpenseLabel] = [], tags: [ExpenseLabel] = [],
                    entries: [ExpenseEntry] = []) -> ExpenseMonth {
            ExpenseMonth(month: "2026-01", revision: revision, categories: categories, tags: tags, entries: entries)
        }
        let defaults = ledger(0).initialCategories()!
        precondition(defaults.map(\.name) == [
            "日常餐饮", "日常交通", "居家生活", "住房物业", "车辆支出", "个人购物", "子女养育", "医疗健康",
            "教育培训", "软件服务", "休闲娱乐", "旅行度假", "探亲返乡", "人情往来", "工作支出", "其他支出"
        ])
        precondition(Set(defaults.map(\.id)).count == 16 && defaults.allSatisfy { UUID(uuidString: $0.id) != nil })
        precondition(defaults[5].icon == "shopping" && defaults[8].icon == "study")
        precondition(ledger(1).initialCategories()?.map(\.name) == defaults.map(\.name))
        let custom = ExpenseLabel(name: "自定义", color: ExpenseColor(0x09F4CB), icon: "gift")
        for revision: Int64 in [0, 1, 2] {
            precondition(ledger(revision, categories: [custom]).initialCategories() == nil)
        }
        precondition(ledger(1, categories: defaults).initialCategories() == nil)
        var edited = Array(defaults.dropLast())
        edited[0].name = "午餐"
        precondition(ledger(3, categories: edited).initialCategories() == nil)
        precondition(ledger(2).initialCategories() == nil && ledger(17).initialCategories() == nil)
        precondition(ledger(1, tags: [ExpenseLabel(name: "家庭", color: .blue, icon: "tag")]).initialCategories() == nil)
        let entry = ExpenseEntry(day: "2026-01-01", clock: "12:00", cents: 100, categoryID: "", tagIDs: [], note: "")
        precondition(ledger(1, entries: [entry]).initialCategories() == nil)
        let body = try ExpenseChange.addCategories(defaults).payload(revision: 0)
        precondition(body["action"] as? String == "addCategories" && body["revision"] as? Int64 == 0)
        let labels = body["categories"] as! [[String: Any]]
        precondition(labels.count == 16 && labels[0]["id"] as? String == defaults[0].id)

        precondition(labels[0]["color"] as? String == "#FF9500")
        let decoder = JSONDecoder()
        let mixed = try decoder.decode(ExpenseColor.self, from: Data("\"#a3B09F\"".utf8))
        precondition(mixed.hex == "#A3B09F")
        for invalid in ["0", "\"#FFF\"", "\"123456\"", "\"#00XXAA\"", "\"#FF950000\""] {
            precondition((try? decoder.decode(ExpenseColor.self, from: Data(invalid.utf8))) == nil)
        }
        let roundTrip = try decoder.decode(ExpenseLabel.self, from: JSONEncoder().encode(custom))
        precondition(roundTrip == custom)
        let saved = try ExpenseChange.saveLabel(custom).payload(revision: 2)
        precondition((saved["label"] as? [String: Any])?["color"] as? String == "#09F4CB")
        precondition(saved["action"] as? String == "saveCategory" && saved["target"] == nil)
        for target in [ExpenseLabel.unassigned.id, defaults[0].id] {
            let removed = try ExpenseChange.removeLabel(custom, target: target).payload(revision: 2)
            precondition(removed["action"] as? String == "deleteCategory")
            precondition(removed["id"] as? String == custom.id && removed["target"] as? String == target)
        }
        let tag = ExpenseLabel(name: "家庭", color: .blue, icon: "tag")
        let removed = try ExpenseChange.removeLabel(tag, target: "").payload(revision: 2)
        precondition(removed["action"] as? String == "deleteTag" && removed["target"] as? String == "")
    }

    static func tagStatistics() {
        let lunch = ExpenseEntry(day: "2024-02-01", clock: "12:00:00", cents: 2900,
                                 categoryID: "meal", tagIDs: ["family", "trip", "family"], note: "")
        let fuel = ExpenseEntry(day: "2024-02-02", clock: "11:00:00", cents: 5000,
                                categoryID: "car", tagIDs: ["trip"], note: "")
        let snack = ExpenseEntry(day: lunch.day, clock: "10:00:00", cents: 300,
                                 categoryID: "meal", tagIDs: [], note: "")
        let month = ExpenseMonth(month: "2024-02", revision: 1, categories: [], tags: [], entries: [fuel, lunch, snack])
        let groups = month.tagBreakdown
        precondition(month.total == 8200 && month.entries.count == 3)
        precondition(groups.map(\.id) == ["trip", "family", ExpenseLabel.untagged.id])
        precondition(groups.map(\.total) == [7900, 2900, 300])
        precondition(groups[0].items == [fuel, lunch] && groups[1].items == [lunch] && groups[2].items == [snack])
        let days = ExpenseMonth.days(for: groups[0].items, scope: .tag(groups[0].id))
        precondition(days.map(\.id.date) == [fuel.day, lunch.day] && days.map(\.total) == [5000, 2900])
        precondition(ExpenseMonth(month: "2024-03", revision: 1, categories: [], tags: [], entries: []).tagBreakdown.isEmpty)
    }

    static func sameDayExpenseFilters() {
        let subway = ExpenseEntry(day: "2026-12-18", clock: "23:47", cents: 5000,
                                  categoryID: "travel", tagIDs: ["subway"], note: "")
        let lesson = ExpenseEntry(day: subway.day, clock: "23:12", cents: 6000,
                                  categoryID: "study", tagIDs: ["english"], note: "")
        let month = ExpenseMonth(month: "2026-12", revision: 1, categories: [], tags: [], entries: [subway, lesson])
        let all = ExpenseMonth.days(for: month.entries, scope: .all)
        let tags = month.tagBreakdown.map { ExpenseMonth.days(for: $0.items, scope: .tag($0.id)) }
        let categories = month.breakdown.map { ExpenseMonth.days(for: $0.items, scope: .category($0.id)) }
        precondition(all.count == 1 && all[0].total == 11000 && all[0].items == [subway, lesson])
        for filtered in [tags, categories] {
            precondition(filtered.map(\.count) == [1, 1])
            precondition(filtered[0][0].items == [lesson] && filtered[0][0].total == 6000)
            precondition(filtered[1][0].items == [subway] && filtered[1][0].total == 5000)
        }
        let ids = (all + tags.flatMap { $0 } + categories.flatMap { $0 }).map(\.id)
        precondition(Set(ids).count == 5 && ids.allSatisfy { $0.date == subway.day })
        precondition(ExpenseMonth.DayID(scope: .tag(""), date: subway.day) !=
                     ExpenseMonth.DayID(scope: .category(""), date: subway.day))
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
