import SwiftUI

struct ExpenseCategoryStats: View {
    let data: ExpenseMonth
    let groups: [ExpenseMonth.Section]
    let select: (String) -> Void

    var body: some View {
        let budgets = groups.compactMap { data.categoryUsage(for: $0) }
        let exceeded = budgets.filter(\.over).count
        VStack(alignment: .leading, spacing: 10) {
            ExpenseChips {
                Text("按支出金额排序 · \(data.entries.count) 笔")
                if !budgets.isEmpty {
                    Text("分类预算 \(budgets.count) 项")
                    if exceeded > 0 { Text("\(exceeded) 项超支").foregroundStyle(.red) }
                }
            }.font(.caption).foregroundStyle(.secondary)
            InvestmentCard {
                ForEach(groups) { group in
                    if group.id != groups.first?.id { Divider() }
                    let item = data.category(group.id)
                    let usage = data.categoryUsage(for: group)
                    Button { select(group.id) } label: {
                        HStack(alignment: usage == nil ? .center : .top, spacing: 10) {
                            ExpenseBadge(label: item)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(item.name)
                                    Spacer()
                                    Text(ExpenseEntry.amount(group.total))
                                }.font(.subheadline.weight(.semibold))
                                ExpenseCategoryProgress(usage: usage, count: group.items.count)
                            }.monospacedDigit()
                            InvestmentChevron()
                        }
                        .frame(minHeight: 50).contentShape(Rectangle()).multilineTextAlignment(.leading)
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

private extension ExpenseBudgetUsage {
    var percentage: String { ratio.formatted(.percent.precision(.fractionLength(0...1))) }

    var bar: some View {
        ProgressView(value: min(1, ratio)).tint(tint).accessibilityHidden(true)
    }

    var tint: Color {
        if over { return HakoStyle.adaptive(0xc83440, 0xff777b) }
        if ratio >= 0.8 { return HakoStyle.adaptive(0xa95000, 0xffb34f) }
        return HakoStyle.adaptive(0x097453, 0x60deaf)
    }
}

struct ExpenseBudgetHint: View {
    let title: String
    let usage: ExpenseBudgetUsage

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(usage.status).fontWeight(.medium).foregroundStyle(usage.tint)
        }.font(.caption).monospacedDigit()
    }
}

struct ExpenseCategoryProgress: View {
    let usage: ExpenseBudgetUsage?
    let count: Int
    var detail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let entries = Text("\(count) 笔")
            if let usage {
                HStack {
                    if detail { Text("分类预算 " + ExpenseEntry.amount(usage.limit)) }
                    else { entries }
                    Spacer()
                    HStack(spacing: 4) {
                        Text("分类预算已用")
                        Text(usage.percentage).fontWeight(.semibold).foregroundStyle(usage.tint)
                    }
                }
                usage.bar
                HStack {
                    if detail { entries }
                    else { Text("预算 " + ExpenseEntry.amount(usage.limit)) }
                    Spacer()
                    Text(usage.status).fontWeight(.medium).foregroundStyle(usage.tint)
                }
            } else {
                entries
            }
        }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
}

struct ExpenseMonthlyProgress: View {
    let usage: ExpenseBudgetUsage

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(usage.over ? "已超预算 " + ExpenseEntry.amount(-usage.remaining) :
                     "剩余预算 " + ExpenseEntry.amount(usage.remaining))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(usage.over ? usage.tint : HakoStyle.text)
                Spacer()
                Text("已用 " + usage.percentage).foregroundStyle(.secondary)
            }.font(.caption).monospacedDigit()
            usage.bar
        }
    }
}

struct ExpenseBudgetSettings: View {
    @ObservedObject var store: InvestmentExpenseStore
    let data: ExpenseMonth
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ExpenseBudget
    @State private var choosing = false
    @State private var selected: ExpenseLabel?
    @State private var editing: Target?
    @State private var clearing = false
    @State private var error: String?

    private struct Target: Identifiable {
        let category: ExpenseLabel?
        var id: String { category?.id ?? "" }
    }

    init(store: InvestmentExpenseStore, data: ExpenseMonth) {
        self.store = store
        self.data = data
        _draft = State(initialValue: data.budget ?? ExpenseBudget())
    }

    private var available: [ExpenseLabel] {
        data.categories.filter { draft.categories[$0.id] == nil }
    }

    var body: some View {
        SettingsSheet(title: "设置预算", hasChanges: data.budget != nil && draft != data.budget,
                      isBusy: store.busy, saveEnabled: draft != data.budget && data.budget != nil,
                      onSave: save, saveInProgress: store.busy, saveAccessibilityLabel: "保存预算") {
            InvestmentScroll {
                Label(data.monthTitle, systemImage: "calendar").frame(maxWidth: .infinity).font(.headline)
                if data.budget == nil {
                    Text("请先更新至 Sora 0.20.1 或更高版本，再下拉刷新支出。")
                } else {
                    InvestmentCard {
                        Button { editing = Target(category: nil) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("月总预算（人民币）").font(.subheadline).foregroundStyle(.secondary)
                                    Text(draft.total > 0 ? ExpenseEntry.amount(draft.total) : "未设置")
                                        .font(.title.bold()).monospacedDigit()
                                }
                                Spacer()
                                InvestmentChevron()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    categories
                    cycle
                    if draft.configured {
                        Button("清除该月预算", role: .destructive) { clearing = true }
                            .buttonStyle(HakoActionButtonStyle(destructive: true))
                    }
                }
            }
            .disabled(store.busy)
            .hakoDeleteConfirmation(Text("清除\(data.monthTitle)预算？"), isPresented: $clearing,
                                    message: Text("将移除月总预算和分类预算，支出记录会保留。点击右上角保存后生效。")) {
                draft = ExpenseBudget(autoRepeat: false)
            }
            .sheet(isPresented: $choosing, onDismiss: {
                if let selected { editing = Target(category: selected); self.selected = nil }
            }) {
                SettingsSheet(title: "选择预算分类", detents: [.medium, .large]) {
                    InvestmentScroll {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74))], spacing: 14) {
                            ForEach(available) { item in
                                Button { selected = item; choosing = false } label: {
                                    VStack {
                                        ExpenseBadge(label: item)
                                        Text(item.name).font(.caption)
                                    }.frame(maxWidth: .infinity).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .sheet(item: $editing) { target in
                ExpenseBudgetAmountEditor(data: data, budget: draft, category: target.category) { updated in
                    draft = updated
                }
            }
            .alert("预算未保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("分类预算").font(.headline)
            InvestmentCard {
                ForEach(data.categories.filter { draft.categories[$0.id] != nil }) { item in
                    Button { editing = Target(category: item) } label: {
                        HStack {
                            ExpenseBadge(label: item)
                            Text(item.name)
                            Spacer()
                            Text(ExpenseEntry.amount(draft.categories[item.id] ?? 0)).monospacedDigit()
                            InvestmentChevron()
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if !available.isEmpty && draft.categories.count < 128 {
                    Button { choosing = true } label: {
                        Label("添加分类预算", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
                    }.foregroundStyle(.teal)
                } else if draft.categories.isEmpty {
                    Text("请先在「分类与标签」中创建分类。").foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("已分配 " + ExpenseEntry.amount(draft.allocated))
                Spacer()
                if draft.total > 0 {
                    let amount = draft.total - draft.allocated
                    Text((amount < 0 ? "超出总预算 " : "未分配 ") + ExpenseEntry.amount(abs(amount)))
                        .foregroundStyle(amount < 0 ? Color.orange : Color.secondary)
                }
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var cycle: some View {
        if data.month >= ExpenseMonth.key() {
            Text("预算周期").font(.headline)
            InvestmentCard {
                Toggle("每月自动沿用", isOn: $draft.autoRepeat).frame(minHeight: 44)
            }
            Text("下个月沿用此月的预算额度，剩余金额不结转。已单独设置的月份不受影响。")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("仅修改所选月份的预算，不影响其他月份。").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func save() {
        Task {
            do { try await store.saveBudget(draft, for: data); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct ExpenseBudgetAmountEditor: View {
    let data: ExpenseMonth
    let budget: ExpenseBudget
    let category: ExpenseLabel?
    let commit: (ExpenseBudget) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var calculator: ExpenseCalculator
    @State private var focused = false
    @State private var removing = false
    @State private var busy = false
    @State private var error: String?
    private let initial: String
    private let spent: Int

    init(data: ExpenseMonth, budget: ExpenseBudget, category: ExpenseLabel?,
         commit: @escaping (ExpenseBudget) async throws -> Void) {
        self.data = data
        self.budget = budget
        self.category = category
        self.commit = commit
        let limit = category.map { budget.categories[$0.id] ?? 0 } ?? budget.total
        let input = ExpenseCalculator(cents: limit > 0 ? limit : nil)
        _calculator = State(initialValue: input)
        initial = input.expression
        spent = category.map { item in data.breakdown.first { $0.id == item.id }?.total ?? 0 } ?? data.total
    }

    private var title: String { (category?.name ?? "月总") + "预算" }

    var body: some View {
        SettingsSheet(title: title, hasChanges: calculator.expression != initial,
                      isBusy: busy, saveEnabled: calculator.payableCents != nil,
                      onSave: { if let cents = calculator.payableCents { save(cents) } },
                      saveInProgress: busy, saveAccessibilityLabel: "确认预算金额") {
            InvestmentScroll {
                ExpenseAmountInput(title: "预算金额（人民币）", calculator: $calculator, amountFocused: $focused)
                if let usage = ExpenseBudgetUsage(calculator.payableCents, spent: spent) {
                    ExpenseBudgetHint(title: "设置后", usage: usage)
                } else {
                    Text("请输入大于零的预算金额。").font(.caption).foregroundStyle(.secondary)
                }
                Text(data.monthTitle + " · " + (category?.name ?? "全部支出") + "已用 " + ExpenseEntry.amount(spent))
                    .font(.subheadline).foregroundStyle(.secondary)
                if !initial.isEmpty {
                    Button("移除此项预算", role: .destructive) { focused = false; removing = true }
                        .buttonStyle(HakoActionButtonStyle(destructive: true))
                }
            }
            .disabled(busy)
            .task { focused = true }
            .hakoDeleteConfirmation(Text("移除\(title)？"), isPresented: $removing,
                                    message: Text("支出记录会保留。")) { save(0) }
            .alert("预算未保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func save(_ cents: Int) {
        guard !busy else { return }
        busy = true
        focused = false
        var updated = budget
        if let category { updated.categories[category.id] = cents > 0 ? cents : nil }
        else { updated.total = cents }
        Task {
            defer { busy = false }
            do { try await commit(updated); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}
