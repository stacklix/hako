import SwiftUI

struct InvestmentFlowView: View {
    private enum Sheet: Identifiable {
        case create, details(InvestmentFlow.Record), entry(InvestmentFlowEntryRequest)
        var id: String {
            switch self {
            case .create: "create"
            case .details(let record): "details-" + record.primary.event.id.uuidString
            case .entry(let request): request.id.uuidString
            }
        }
    }

    @ObservedObject var store: InvestmentStore
    @State private var filter = InvestmentFlow.Filter()
    @State private var records: [InvestmentFlow.Record] = []
    @State private var preparedVersion: UUID?
    @State private var sheet: Sheet?
    @State private var nextEntry: InvestmentFlowEntryRequest?
    @State private var showsDates = false

    var body: some View {
        let days = InvestmentFlow.days(records, filter: filter, visibleAccounts: Set(store.visibleAccounts.map(\.id)))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                header
                HakoFormTextInput(title: "搜索流水", placeholder: "标的、代码、账户或备注", text: $filter.query, lineLimit: 1...1)
                    .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 11))
                filters
                metadata(count: days.reduce(0) { $0 + $1.records.count })
                if filter.period == .custom {
                    Button { showsDates = true } label: {
                        Label(InvestmentText.date(filter.start) + " 至 " + InvestmentText.date(filter.end), systemImage: "calendar")
                            .font(.caption).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
                if let error = store.loadError {
                    InvestmentCard {
                        Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                        Button("重新同步") { Task { await store.refresh() } }.disabled(store.loading)
                    }
                }
                if preparedVersion == nil {
                    ProgressView("正在整理流水…").frame(maxWidth: .infinity, minHeight: 100)
                } else if days.isEmpty {
                    empty
                } else {
                    ForEach(days) { day in
                        dayHeader(day)
                        InvestmentCard {
                            ForEach(Array(day.records.enumerated()), id: \.element.id) { index, record in
                                if index > 0 { Divider() }
                                Button { sheet = .details(record) } label: { InvestmentFlowRow(record: record) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    Text("已显示全部流水").font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshLedger() }
        .task(id: store.bookVersion) {
            let version = store.bookVersion, book = store.book, presentation = store.presentation
            let prepared = await Task.detached(priority: .userInitiated) {
                InvestmentFlow.records(book: book, presentation: presentation)
            }.value
            guard !Task.isCancelled, version == store.bookVersion else { return }
            records = prepared
            preparedVersion = version
        }
        .onChange(of: store.visibleAccounts.map(\.id)) { _, ids in
            if let id = filter.accountID, !ids.contains(id) { filter.accountID = nil }
        }
        .sheet(item: $sheet, onDismiss: {
            if let request = nextEntry { nextEntry = nil; sheet = .entry(request) }
        }) { item in
            switch item {
            case .create:
                InvestmentFlowEntryPicker(store: store, preferredAccountID: filter.accountID) { request in
                    filter = .init(period: .all)
                    nextEntry = request
                    sheet = nil
                }
            case .details(let record): InvestmentFlowDetails(store: store, original: record)
            case .entry(let request): InvestmentFlowEntryEditor(store: store, request: request)
            }
        }
        .sheet(isPresented: $showsDates) {
            InvestmentFlowDateFilter(start: filter.start, end: filter.end) { start, end in
                filter.start = start; filter.end = end; filter.period = .custom
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("流水").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("每一笔投资，都有迹可循").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { sheet = .create } label: { Label("记一笔", systemImage: "plus") }
                .font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(minHeight: 44)
                .background(HakoStyle.text, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(HakoStyle.card).buttonStyle(.plain)
                .disabled(store.saving || store.loadError != nil || !store.book.accounts.contains { !$0.isArchived })
        }
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { accountFilter; typeFilter; timeFilter }
            VStack(alignment: .leading, spacing: 8) { accountFilter; typeFilter; timeFilter }
        }
    }

    private var accountFilter: some View {
        Menu {
            Picker("账户", selection: $filter.accountID) {
                Text("全部账户").tag(nil as UUID?)
                ForEach(store.visibleAccounts) { account in
                    Text(account.name + " · " + account.currency.rawValue + (account.isArchived ? " · 已归档" : ""))
                        .tag(Optional(account.id))
                }
            }
        } label: {
            filterLabel(filter.accountID.flatMap { store.book.account($0)?.name } ?? "全部账户", active: filter.accountID != nil)
        }
        .accessibilityLabel("筛选账户")
    }

    private var typeFilter: some View {
        Menu {
            Picker("流水类型", selection: $filter.kind) {
                ForEach(InvestmentFlow.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: { filterLabel(filter.kind.rawValue, active: filter.kind != .all) }
            .accessibilityLabel("筛选流水类型")
    }

    private var timeFilter: some View {
        Menu {
            ForEach(InvestmentFlow.Period.allCases) { period in
                Button {
                    if period == .custom { showsDates = true }
                    else { filter.period = period }
                } label: {
                    if period == filter.period { Label(period.rawValue, systemImage: "checkmark") }
                    else { Text(period.rawValue) }
                }
            }
        } label: { filterLabel(filter.period.rawValue, active: filter.period != .month) }
            .accessibilityLabel("筛选时间范围")
    }

    private func filterLabel(_ title: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
        }
        .font(.caption).frame(maxWidth: .infinity, minHeight: 38).padding(.horizontal, 10)
        .foregroundStyle(active ? HakoStyle.card : HakoStyle.text)
        .background(active ? HakoStyle.text : HakoStyle.card, in: RoundedRectangle(cornerRadius: 9))
    }

    private func metadata(count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("共 \(count) 笔").monospacedDigit()
            if !filter.isDefault {
                Button { filter = InvestmentFlow.Filter() } label: { Text("清除筛选").underline() }
                    .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            Text("转账合并 · 原币种").multilineTextAlignment(.trailing)
        }.font(.caption2).foregroundStyle(.secondary)
    }

    private func dayHeader(_ day: InvestmentFlow.Day) -> some View {
        let today = InvestmentBook.day()
        let suffix = day.id == today ? " · 今天" : day.id == InvestmentBook.addDays(-1, to: today) ? " · 昨天" : ""
        return HStack {
            Text(InvestmentText.date(day.id) + suffix).accessibilityAddTraits(.isHeader)
            Spacer()
            Text("\(day.records.count) 笔").monospacedDigit()
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 3).padding(.top, 5)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(filter.isDefault ? "本月暂无流水" : "没有符合条件的流水", systemImage: "list.bullet.rectangle")
        } description: {
            Text(store.visibleAccounts.isEmpty ? "请先在投资记账设置中添加账户。" : "可调整账户、类型或时间范围，或记下第一笔交易。")
        } actions: {
            Button("查看全部时间") { filter = .init(period: .all) }
                .disabled(store.visibleAccounts.isEmpty)
        }
    }
}

private struct InvestmentFlowRow: View {
    let record: InvestmentFlow.Record
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            InvestmentFlowBadge(entry: record.primary)
            VStack(alignment: .leading, spacing: 5) {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(record.name).font(.subheadline.weight(.semibold))
                    Text(InvestmentFlowValue(record.primary).value).font(.subheadline).monospacedDigit()
                    Text(record.accountLabel).font(.caption).foregroundStyle(.secondary)
                    Text(record.counterpart == nil ? record.primary.title : "账户间转账").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(record.name).frame(maxWidth: .infinity, alignment: .leading)
                        Text(InvestmentFlowValue(record.primary).value).monospacedDigit().layoutPriority(1)
                    }.font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                    HStack(alignment: .top, spacing: 8) {
                        Text(record.accountLabel).frame(maxWidth: .infinity, alignment: .leading)
                        Text(record.counterpart == nil ? record.primary.title : "账户间转账")
                            .multilineTextAlignment(.trailing)
                    }.font(.caption2).foregroundStyle(.secondary)
                }
            }
            InvestmentChevron()
        }
        .frame(maxWidth: .infinity, minHeight: 52).padding(.vertical, 4).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct InvestmentFlowBadge: View {
    let entry: InvestmentFlow.Entry
    private var tint: Color {
        entry.event.kind == .buy ? .green : entry.event.kind == .sell ? .red : .secondary
    }
    var body: some View {
        Text(entry.badge).font(.caption.weight(.medium)).foregroundStyle(tint)
            .frame(width: 32, height: 32).background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

private struct InvestmentFlowValue {
    let value: String
    let label: String

    init(_ entry: InvestmentFlow.Entry) {
        let event = entry.event, asset = entry.asset
        switch event.kind {
        case .costAdjustment:
            value = InvestmentText.price(event.price, entry.currency); label = "调整后成本价"
        case .bonusShares, .stakingReward, .spotAdjustment:
            value = (event.quantity > 0 ? "+" : "") + Self.quantity(entry)
            label = "数量变动"
        case .adjustment where asset?.kind.usesBalance == true:
            value = InvestmentText.money(event.settledAmount, entry.currency); label = "调整后余额"
        case .opening:
            if asset?.kind.usesBalance == true || asset?.kind == .insurance || asset?.isStockConnect == true {
                value = InvestmentText.money(event.settledAmount ?? event.price, entry.currency); label = "录入金额"
            } else {
                value = Self.quantity(entry); label = "录入数量"
            }
        default:
            value = InvestmentText.money(entry.cashChange, entry.currency, signed: true)
            label = entry.cashChange == nil ? "现金变动待核对" : "现金变动"
        }
    }

    static func quantity(_ entry: InvestmentFlow.Entry) -> String {
        entry.event.quantity.formatted(.number.precision(.fractionLength(0...38)))
            + " " + (entry.asset?.historyUnit ?? "份")
    }
}

private struct InvestmentFlowDetails: View {
    @ObservedObject var store: InvestmentStore
    let original: InvestmentFlow.Record
    @State private var editing: InvestmentEvent?
    private var record: InvestmentFlow.Record? { original.refreshed(book: store.book, presentation: store.presentation) }

    var body: some View {
        SettingsSheet(title: "流水详情") {
            if let record {
                InvestmentScroll {
                    hero(record)
                    InvestmentCard {
                        detail("交易日期", InvestmentText.date(record.day))
                        Divider()
                        detail(record.counterpart == nil ? "所属账户" : "转出账户", record.primary.accountLabel)
                        if let other = record.counterpart {
                            Divider(); detail("转入账户", other.accountLabel)
                            Divider(); detail("转入金额", InvestmentText.money(other.event.amount, other.currency, signed: true))
                        }
                        Divider(); detail("流水类型", record.counterpart == nil ? record.primary.title : "账户间转账")
                        if let asset = record.primary.asset {
                            Divider(); detail("标的", asset.displayName)
                            if !asset.kind.usesBalance { Divider(); detail("标的代码", asset.displayCode) }
                        }
                        eventFields(record.primary)
                        Divider(); detail("备注", record.primary.event.note?.isEmpty == false ? record.primary.event.note! : "—")
                        if let other = record.counterpart, other.event.note != record.primary.event.note,
                           let note = other.event.note, !note.isEmpty {
                            Divider(); detail("转入账户备注", note)
                        }
                    }
                    if record.primary.cashChange == nil {
                        Label("账本尚未完成计算或流水存在异常，现金变动暂不可用。", systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if record.isArchived {
                        Text("已归档账户的流水仅供查阅；如需修改，请先在设置中撤销归档。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("编辑流水") { editing = record.primary.event }
                        .buttonStyle(HakoActionButtonStyle())
                        .disabled(record.isArchived || store.saving || store.loadError != nil)
                }
            } else {
                ContentUnavailableView("该笔流水已删除", systemImage: "doc.text.magnifyingglass")
            }
        }
        .sheet(item: $editing) { event in
            InvestmentEventEditor(store: store, accountID: original.primary.accountID, event: event)
                .environment(\.investmentWholeRowFocus, true)
        }
    }

    private func hero(_ record: InvestmentFlow.Record) -> some View {
        let summary = InvestmentFlowValue(record.primary)
        return VStack(spacing: 10) {
            InvestmentFlowBadge(entry: record.primary)
            Text(record.name).font(.headline)
            Text(summary.value).font(.title.bold()).monospacedDigit().minimumScaleFactor(0.7)
            Text(record.counterpart == nil ? summary.label : "转出账户现金变动").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 12)
    }

    @ViewBuilder private func eventFields(_ entry: InvestmentFlow.Entry) -> some View {
        let event = entry.event
        if event.quantity != 0 {
            Divider(); detail("数量", InvestmentFlowValue.quantity(entry))
        }
        if event.price != 0, let asset = entry.asset {
            Divider()
            detail(event.kind == .costAdjustment ? "调整后成本价" : asset.kind.usesUnitPrice ? "成交价" : "录入金额",
                   InvestmentText.number(event.price) + " " + store.book.quoteUnit(for: asset))
        }
        if let fee = event.fee {
            Divider(); detail("费用（已计入现金变动）", InvestmentText.money(fee, entry.currency))
        }
        if let balance = event.settledAmount {
            Divider(); detail(entry.asset?.isStockConnect == true ? "清算金额" : "记录余额", InvestmentText.money(balance, entry.currency))
        }
        if event.margin != 0 {
            Divider(); detail("保证金", InvestmentText.money(event.margin, entry.currency))
        }
        if [.transferOut, .transferIn].contains(event.kind), record?.counterpart == nil {
            Divider(); detail("划转状态", "缺少可合并的对应流水，请核对账户记录。")
        }
    }

    private func detail(_ name: String, _ value: String) -> some View {
        LabeledContent(name, value: value).font(.subheadline).padding(.vertical, 5)
    }
}

private struct InvestmentFlowDateFilter: View {
    @Environment(\.dismiss) private var dismiss
    @State var start: Date
    @State var end: Date
    let apply: (Date, Date) -> Void

    var body: some View {
        SettingsSheet(title: "自定义时间", saveEnabled: start <= end, onSave: {
            apply(InvestmentBook.day(start), InvestmentBook.day(end)); dismiss()
        }, saveAccessibilityLabel: "应用时间筛选") {
            Form {
                Section {
                    InvestmentDatePicker("开始日期", selection: $start, latest: InvestmentBook.day())
                    InvestmentDatePicker("结束日期", selection: $end, latest: InvestmentBook.day())
                }
                if start > end { Section { Text("开始日期不能晚于结束日期。").foregroundStyle(.red) } }
            }
        }
        .environment(\.calendar, InvestmentBook.calendar).environment(\.timeZone, InvestmentBook.calendar.timeZone)
    }
}
