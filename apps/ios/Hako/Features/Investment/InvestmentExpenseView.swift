import SwiftUI

struct InvestmentExpenseView: View {
    let update: Int64?
    @StateObject private var store = InvestmentExpenseStore()
    @State private var mode = Mode.details
    @State private var filter: String?
    @State private var sheet: Page?
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .subheadline) private var tabsWidth: CGFloat = 216

    private enum Mode: String, CaseIterable {
        case details = "明细", categories = "分类统计", tags = "标签统计"
    }

    private enum Page: Identifiable {
        case month, labels, budget(ExpenseMonth), limit(ExpenseLabel, ExpenseMonth), entry(ExpenseEntry?)
        var id: String {
            switch self {
            case .month: "month"
            case .budget: "budget"
            case .limit(let category, _): "budget-" + category.id
            case .labels: "labels"
            case .entry(let entry): entry?.id ?? "new"
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if mode != .categories || filter == nil { header }
                if let error = store.loadError {
                    InvestmentCard {
                        Text(error).font(.subheadline)
                        Button("重新读取") { Task { await store.load(store.data?.month ?? ExpenseMonth.key()) } }
                    }
                }
                if let data = store.data {
                    if mode == .categories, let filter, let selected = data.breakdown.first(where: { $0.id == filter }) {
                        categoryDetail(selected, data: data)
                    } else {
                        ExpenseSummary(data: data) { sheet = .budget(data) }.disabled(store.busy)
                        controls(data.month)
                        if mode == .details {
                            details(data.entries, scope: .all, in: data)
                        } else if mode == .categories {
                            let groups = data.breakdown
                            if groups.isEmpty { empty }
                            else { ExpenseCategoryStats(data: data, groups: groups) { filter = $0 } }
                        } else if data.entries.isEmpty {
                            empty
                        } else if let selected = data.tagBreakdown.first(where: { $0.id == filter }) {
                            Button { self.filter = nil } label: {
                                Label(label(for: selected, in: data).name + " · " + ExpenseEntry.amount(selected.total),
                                      systemImage: "chevron.left").font(.subheadline)
                            }.buttonStyle(.plain)
                            details(selected.items, scope: .tag(selected.id), in: data)
                        } else {
                            tagStatistics(data.tagBreakdown, in: data)
                        }
                    }
                } else if store.busy {
                    ProgressView("读取支出…").frame(maxWidth: .infinity, minHeight: 180)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .id(mode == .categories ? filter : nil)
        .task(id: update) { await store.load(store.data?.month ?? ExpenseMonth.key()) }
        .refreshable { if !store.busy { await store.load(store.data?.month ?? ExpenseMonth.key()) } }
        .onChange(of: phase) { _, active in
            if active == .active, sheet == nil, !store.busy, let month = store.data?.month {
                Task { await store.load(month) }
            }
        }
        .onChange(of: mode) { filter = nil }
        .onChange(of: store.data?.month) {
            filter = nil
            if store.data == nil { sheet = nil }
        }
        .onChange(of: store.data?.revision) {
            guard let filter, let data = store.data else { return }
            let groups = mode == .tags ? data.tagBreakdown : data.breakdown
            if !groups.contains(where: { $0.id == filter }) { self.filter = nil }
        }
        .sheet(item: $sheet) { page in
            if let data = store.data {
                switch page {
                case .labels: ExpenseManager(store: store)
                case .budget(let data): ExpenseBudgetSettings(store: store, data: data)
                case .limit(let category, let data):
                    if let budget = data.budget {
                        ExpenseBudgetAmountEditor(data: data, budget: budget, category: category) { updated in
                            try await store.saveBudget(updated, for: data)
                        }
                    }
                case .entry(let entry):
                    ExpenseEditor(store: store, data: data, original: entry) {
                        if entry == nil { mode = .details; filter = nil }
                    }
                case .month:
                    ExpenseMonthPicker(month: data.month) { selected in
                        filter = nil
                        Task { await store.load(selected) }
                    }
                }
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom) { heading.fixedSize(); Spacer(); actions.fixedSize() }
            VStack(alignment: .leading) { heading; actions }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("投资记账").font(.caption).foregroundStyle(.secondary)
            Text("支出").font(.title.bold()).accessibilityAddTraits(.isHeader)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button { sheet = .labels } label: {
                Label("分类与标签", systemImage: "tag").font(.subheadline).frame(minHeight: 44)
            }
            if let data = store.data, data.month > ExpenseMonth.key() {
                Button("回到本月") { Task { await store.load(ExpenseMonth.key()) } }
                    .frame(minHeight: 44).foregroundStyle(.teal)
            } else {
                newEntry
            }
        }.buttonStyle(.plain).disabled(store.busy || store.data == nil)
    }

    private var newEntry: some View {
        Button { sheet = .entry(nil) } label: {
            Label("记一笔", systemImage: "plus").font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).frame(minHeight: 44)
                .foregroundStyle(HakoStyle.card).background(HakoStyle.text, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func controls(_ month: String) -> some View {
        let tabs = HakoUnderlineTabs(title: "支出视图", options: Mode.allCases, selection: $mode) { $0.rawValue }
        let picker = Button { sheet = .month } label: {
            HStack(spacing: 4) {
                Text(String(month.prefix(4)) + "年" + String(month.suffix(2)) + "月")
                Image(systemName: "chevron.down").font(.caption)
            }.font(.subheadline).frame(minHeight: 44)
        }.buttonStyle(.plain).disabled(store.busy)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                tabs.frame(width: tabsWidth)
                Spacer(minLength: 8)
                picker.fixedSize()
            }
            VStack(alignment: .trailing, spacing: 0) {
                picker
                tabs
            }
        }
    }

    private var empty: some View {
        ContentUnavailableView("这个月还没有支出记录", systemImage: "receipt")
    }

    @ViewBuilder private func categoryDetail(_ section: ExpenseMonth.Section, data: ExpenseMonth) -> some View {
        let item = data.category(section.id)
        let usage = data.categoryUsage(for: section)
        HStack {
            Button { filter = nil } label: { Label("支出", systemImage: "chevron.left") }.frame(minHeight: 44)
            Spacer()
            Text(item.name).font(.headline)
            Spacer()
            if !item.id.isEmpty && data.budget != nil {
                Button(usage == nil ? "设置预算" : "调整预算") { sheet = .limit(item, data) }
                    .frame(minHeight: 44).disabled(store.busy)
            }
        }.font(.subheadline)
        InvestmentCard {
            Text(data.monthTitle + " · 已支出").font(.subheadline).foregroundStyle(.secondary)
            Text(ExpenseEntry.amount(section.total)).font(.title.bold()).monospacedDigit()
            ExpenseCategoryProgress(usage: usage, count: section.items.count, detail: true)
        }
        details(section.items, scope: .category(item.id), in: data)
    }

    @ViewBuilder private func details(_ entries: [ExpenseEntry], scope: ExpenseMonth.DetailScope, in data: ExpenseMonth) -> some View {
        if entries.isEmpty { empty }
        ForEach(ExpenseMonth.days(for: entries, scope: scope)) { section in
            ExpenseDay(section: section, data: data) { sheet = .entry($0) }
                .disabled(store.busy)
        }
    }

    private func label(for section: ExpenseMonth.Section, in data: ExpenseMonth) -> ExpenseLabel {
        data.tags.first { $0.id == section.id } ?? .untagged
    }

    private func tagStatistics(_ groups: [ExpenseMonth.Section], in data: ExpenseMonth) -> some View {
        InvestmentCard {
            ForEach(groups) { section in
                let item = label(for: section, in: data)
                Button { filter = section.id } label: {
                    HStack(spacing: 12) {
                        ExpenseBadge(label: item)
                        Text(item.name).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(ExpenseEntry.amount(section.total)).font(.subheadline.weight(.semibold))
                            Text("\(section.items.count) 笔").font(.caption).foregroundStyle(.secondary)
                        }.monospacedDigit()
                        InvestmentChevron()
                    }.frame(minHeight: 50).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

private struct ExpenseDay: View {
    let section: ExpenseMonth.Day
    let data: ExpenseMonth
    let edit: (ExpenseEntry) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                let date = section.id.date
                if date == ExpenseMonth.dateKey(.now) { Text("今天").fontWeight(.semibold) }
                if date == ExpenseMonth.dateKey(InvestmentBook.addDays(-1, to: .now)) { Text("昨天").fontWeight(.semibold) }
                Text(String(date.suffix(5)).replacingOccurrences(of: "-", with: "月") + "日").foregroundStyle(.secondary)
                Spacer()
                Text("合计 " + ExpenseEntry.amount(section.total)).foregroundStyle(.secondary).monospacedDigit()
            }.font(.subheadline)
            InvestmentCard {
                ForEach(section.items) { entry in
                    if entry.id != section.items.first?.id { Divider() }
                    let category = data.category(entry.categoryID)
                    Button { edit(entry) } label: {
                        HStack(spacing: 11) {
                            ExpenseBadge(label: category)
                            VStack(alignment: .leading, spacing: 3) {
                                ExpenseChips {
                                    Text(entry.note.isEmpty ? category.name : entry.note)
                                        .font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                                    ForEach(data.tags.filter { entry.tagIDs.contains($0.id) }) { tag in
                                        Text(tag.name).font(.caption2).foregroundStyle(tag.badgeInk)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(tag.badgeFill, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                                Text((entry.note.isEmpty ? "" : category.name + " · ") + String(entry.clock.prefix(5)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text("−" + ExpenseEntry.amount(entry.cents)).monospacedDigit().font(.subheadline.weight(.semibold))
                                .layoutPriority(1)
                        }.frame(maxWidth: .infinity, minHeight: 49).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ExpenseMonthPicker: View {
    @Environment(\.dismiss) private var dismiss
    let month: String
    let select: (String) -> Void
    @State private var year: Int
    init(month: String, select: @escaping (String) -> Void) {
        self.month = month; self.select = select
        _year = State(initialValue: Int(month.prefix(4)) ?? InvestmentBook.calendar.component(.year, from: .now))
    }

    var body: some View {
        SettingsSheet(title: "选择月份", detents: [.medium, .large]) {
            InvestmentScroll {
                HStack {
                    Button { year -= 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        .disabled(year <= 1900).accessibilityLabel("上一年")
                    Spacer()
                    Text(String(year) + " 年").font(.headline)
                    Spacer()
                    Button { year += 1 } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                        .disabled(year >= Int(ExpenseMonth.nextKey().prefix(4))!).accessibilityLabel("下一年")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    ForEach(1...12, id: \.self) { number in
                        let key = String(format: "%04d-%02d", year, number)
                        Button { dismiss(); select(key) } label: {
                            Text("\(number) 月").frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(month == key ? HakoStyle.card : HakoStyle.text)
                                .background(month == key ? HakoStyle.text : HakoStyle.card, in: RoundedRectangle(cornerRadius: 10))
                        }.disabled(key > ExpenseMonth.nextKey())
                    }
                }
                Button("回到本月") { dismiss(); select(ExpenseMonth.key()) }.buttonStyle(HakoActionButtonStyle())
            }
        }
    }
}
