import SwiftUI

private let investmentCardInset: CGFloat = 15
private let investmentCardRadius: CGFloat = 14

enum InvestmentRoute {
    case settings
    case asset(UUID, UUID), trade(UUID, UUID, InvestmentEventKind), quote(UUID)
}

struct InvestmentView: View {
    private enum Tab: String, CaseIterable {
        case overview = "总览", accounts = "账户", watch = "关注", balance = "资产负债"

        var symbol: String {
            switch self {
            case .overview: "chart.line.uptrend.xyaxis"
            case .accounts: "wallet.bifold"
            case .watch: "star"
            case .balance: "scalemass"
            }
        }
    }

    @StateObject private var store = InvestmentStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Tab.overview
    @State private var selectedAccount: UUID?
    @State private var dailyGainAccount: UUID?
    @State private var showsAgent = false
    @State private var showsSettings = false
    @State private var showsWatchEditor = false
    @State private var showsBalanceAccounts = false
    @State private var hidesBalances = false

    var body: some View {
        VStack(spacing: 0) {
            if tab == .balance { balanceHeader }
            else { header }
            if !store.hasLoaded || tab == .overview {
                InvestmentOverview(book: store.book, bookVersion: store.bookVersion, presentation: store.presentation,
                                   showsArchived: store.showsArchived, insuranceGainBasis: store.insuranceGainBasis,
                                   updateStatus: store.loading ? .init(stage: "同步账本") : store.snapshotUpdateStatus ??
                                    (store.snapshotCalculationRunning ? .init(stage: "计算历史快照") : nil),
                                   isUpdating: store.updateRunning,
                                   isLoading: !store.hasLoaded, loadError: store.loading ? nil : store.loadError,
                                   retry: { Task { await store.refreshIfNeeded() } }) { id in
                    dailyGainAccount = id
                }
                .id(store.ledgerRevision)
                .refreshable { await store.refresh() }
            } else {
                switch tab {
                case .overview: EmptyView()
                case .accounts: accounts
                case .watch: watch
                case .balance:
                    InvestmentBalanceView(store: store, hidesAmounts: $hidesBalances)
                        .refreshable { await store.refresh() }
                }
            }
        }
        .background(HakoStyle.background)
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(HakoStyle.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showsAgent = true } label: {
                    Image(systemName: "bubble.left")
                }.accessibilityLabel("记账助手")
                Button { showsSettings = true } label: {
                    Image(systemName: "slider.horizontal.3")
                }.accessibilityLabel("投资记账设置")
            }
        }
        .sheet(isPresented: $showsAgent) {
            InvestmentAgentSheet(store: store, agent: .shared)
        }
        .sheet(isPresented: $showsSettings) {
            InvestmentDestination(store: store, route: .settings)
        }
        .navigationDestination(isPresented: $showsBalanceAccounts) {
            InvestmentBalanceAccountsView(store: store, hidesAmounts: hidesBalances)
        }
        .navigationDestination(item: $dailyGainAccount) { id in
            InvestmentDailyGainView(store: store, initialAccountID: id)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await InvestmentDiagnostics.run("进入投资记账并自动更新") {
                await store.refreshIfNeeded(checkUnconfirmedRates: true)
            }
            do { try await InvestmentAgentSession.shared.importSharedReplies() }
            catch { HakoLog.record(.investment, .warning, "分享会话尚未导入", detail: "分享记录已保留，打开助手历史时可重试。") }
        }
        .onChange(of: store.rateCurrencies) { _, currencies in
            guard scenePhase == .active else { return }
            Task { await store.refreshIfNeeded() }
        }
        .onChange(of: store.publicQuoteIDs) { _, assets in
            guard scenePhase == .active, !assets.isEmpty else { return }
            Task { await store.refreshIfNeeded() }
        }
        .onChange(of: store.visibleAccounts.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selectedAccount }) { selectedAccount = ids.first }
        }
    }

    private var header: some View {
        Text("投资记账").font(.system(size: 28, weight: .bold)).tracking(-0.7)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.system(size: 21))
                        Text(item.rawValue).font(.system(size: 11, weight: tab == item ? .semibold : .regular))
                    }
                    .foregroundStyle(tab == item ? HakoStyle.text : HakoStyle.muted)
                    .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12).padding(.top, 5)
        .background(HakoStyle.card.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
    }

    private var balanceHeader: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                Text("投资记账").font(.caption).foregroundStyle(.secondary)
                Text("资产负债").font(.title.bold()).tracking(-0.7)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            Button {
                showsBalanceAccounts = true
            } label: {
                Label("更新余额", systemImage: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(InvestmentBalanceStyle.accent)
            .disabled(store.loadError != nil)
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 2)
    }

    @ViewBuilder private var accounts: some View {
        if let selectedAccount, let account = store.book.account(selectedAccount) {
            accountTabs(selectedAccount)
            InvestmentAccountView(store: store, account: account).id(account.id)
                .refreshable { await store.refresh() }
        } else {
            InvestmentScroll {
                ContentUnavailableView("暂无投资账户", systemImage: "wallet.bifold",
                    description: Text(store.book.accounts.isEmpty ? "在投资记账设置中添加账户。" : "归档账户已隐藏，可在投资记账设置中打开显示。"))
            }
        }
    }

    private func accountTabs(_ selected: UUID) -> some View {
        let accounts = store.visibleAccounts
        let tabs = HakoUnderlineTabs(title: "资产账户", options: accounts.map(\.id),
                                    selection: Binding(get: { selected }, set: { selectedAccount = $0 })) { id in
            guard let item = store.book.account(id) else { return "" }
            var name = item.name + (item.isArchived ? " · 已归档" : "")
            if item.currency == .cny && accounts.contains(where: { $0.name == item.name && $0.currency == .usd }) {
                name += " " + item.currency.title
            }
            if accounts.contains(where: { $0.id != id && $0.name == item.name && $0.currency == item.currency }) {
                return name + " " + item.type.rawValue
            }
            return name
        }
        return Group {
            if accounts.count > 3 {
                ScrollView(.horizontal) { tabs.frame(minWidth: CGFloat(accounts.count) * 96) }
                    .scrollIndicators(.hidden)
            } else { tabs }
        }
        .padding(.horizontal, 20)
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, 20) }
    }

    private var watch: some View {
        InvestmentScroll {
            HStack {
                Text("关注列表").font(.headline)
                Spacer()
                Button { showsWatchEditor = true } label: { Label("添加关注", systemImage: "plus") }
                    .font(.subheadline)
            }
            ForEach(store.book.watched, id: \.self) { id in
                if let asset = store.book.asset(id) {
                    InvestmentLink(route: .quote(id)) {
                        watchRow(asset)
                    }.buttonStyle(.plain)
                }
            }
            if store.book.watched.isEmpty {
                ContentUnavailableView("暂无关注标的", systemImage: "star",
                                       description: Text("搜索标的并添加关注后，可查看报价和各周期涨跌幅。"))
            }
        }
        .refreshable { await store.refresh() }
        .sheet(isPresented: $showsWatchEditor) {
            InvestmentAssetEditor(store: store, accountID: nil)
        }
    }

    private func watchRow(_ asset: InvestmentAsset) -> some View {
        let latest = store.book.closingValuationBook(on: InvestmentBook.day()).positionQuote(for: asset, on: InvestmentBook.day(), requiresDailyPrices: true)
        return InvestmentCard {
            HStack {
                InvestmentTitle(asset.displayName, subtitle: asset.displayCode + " · " + asset.kindLabel)
                Spacer()
                if let latest {
                    VStack(alignment: .trailing) {
                        Text(InvestmentText.price(latest.price, asset.currency)).monospacedDigit()
                        Text(InvestmentText.quoteDetail(latest)).font(.caption2).foregroundStyle(.secondary)
                    }
                } else { Text("待报价").font(.caption).foregroundStyle(.secondary) }
                InvestmentChevron()
            }
            HStack(alignment: .top, spacing: 3) {
                ForEach(InvestmentRange.watch) { range in
                    let base = latest.flatMap { quote in
                        store.book.positionQuote(for: asset,
                            on: InvestmentBook.addDays(asset.usesUSEquityClose ? 1 : 0, to: range.start(from: quote.day, earliest: nil)),
                            requiresDailyPrices: true)
                    }
                    let change = latest.flatMap { quote in base.map { quote.price / $0.price - 1 } }
                    VStack(spacing: 4) {
                        Text(range.rawValue).foregroundStyle(.secondary)
                        Text(InvestmentText.percent(change)).foregroundStyle(InvestmentText.tint(change))
                            .monospacedDigit().minimumScaleFactor(0.72)
                    }.font(.caption2).frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct InvestmentAccountView: View {
    private static let sectionTitleFont: Font = .headline
    private enum AccountTab: String, CaseIterable { case details = "账户明细", charts = "图表分析", transactions = "交易记录" }

    private enum AccountSheet: Hashable, Identifiable {
        case cash(InvestmentEventKind), transfer, history, plans, addAsset
        var id: Self { self }
    }

    @ObservedObject var store: InvestmentStore
    let account: InvestmentAccount
    @State private var sheet: AccountSheet?
    @State private var cashExpanded = false
    @State private var accountTab = AccountTab.details
    private var book: InvestmentBook { store.book }

    var body: some View {
        InvestmentScroll {
            let prepared = store.presentation.accounts[account.id]
            if prepared?.ledger != nil {
                summary(prepared?.valuationLedger, valuation: prepared?.value)
            } else if let error = prepared?.error {
                InvestmentCard { Text(error).foregroundStyle(.secondary) }
            }
            HakoUnderlineTabs(title: "账户数据视图", options: AccountTab.allCases, selection: $accountTab) { $0.rawValue }
                .background(alignment: .bottom) { Divider() }
            switch accountTab {
            case .details:
                if let ledger = prepared?.ledger {
                    cash(ledger)
                    holdings(prepared?.valuationLedger)
                } else {
                    Button("查看并修改流水") { sheet = .history }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                }
            case .charts:
                if prepared?.ledger != nil {
                    InvestmentPerformanceChart(book: book, bookVersion: store.bookVersion, accountID: account.id)
                    InvestmentCard {
                        InvestmentCurrentAllocation(details: prepared?.allocation ?? [], currency: account.currency,
                                                    day: prepared?.valuationDay ?? InvestmentBook.addDays(-1, to: InvestmentBook.day()), overview: false)
                    }
                }
            case .transactions:
                InvestmentAccountTransactions(store: store, account: account,
                                              days: prepared?.transactions ?? [])
            }
        }
        .onChange(of: account.id) { accountTab = .details }
        .sheet(item: $sheet) { item in
            switch item {
            case .cash(let kind): InvestmentCashEditor(store: store, account: account, kind: kind)
            case .transfer: InvestmentTransferEditor(store: store, account: account)
            case .history: InvestmentCashHistory(store: store, accountID: account.id)
            case .plans: InvestmentPlansView(store: store, selectedAccount: account.id)
            case .addAsset: InvestmentAssetEditor(store: store, accountID: account.id)
            }
        }
    }

    private var preparedValuationDay: Date? { store.presentation.accounts[account.id]?.valuationDay }

    private func summary(_ ledger: InvestmentLedger?, valuation: InvestmentValuation?) -> some View {
        let currencies: [InvestmentCurrency] = switch account.currency {
        case .cny: [.usd]
        case .usd: [.cny]
        case .hkd: [.cny, .usd]
        }
        return InvestmentCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 8) {
                    Text("账户总资产")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, investmentCardInset)
                    Spacer(minLength: 0)
                    Text(account.type.rawValue)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12),
                                    in: UnevenRoundedRectangle(bottomLeadingRadius: 10, topTrailingRadius: investmentCardRadius))
                }
                .padding(.top, -investmentCardInset)
                .padding(.trailing, -investmentCardInset)
                Text(preparedValuationDay.map { "账户快照 · " + InvestmentText.date($0) } ?? "暂无完整账户快照")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(InvestmentText.money(valuation?.value, account.currency))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                ForEach(currencies) { currency in
                    let amount = store.presentation.accounts[account.id]?.convertedValues[currency]
                    Text("折合" + currency.title + " · " + InvestmentText.money(amount, currency))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }.accessibilityElement(children: .combine)
            HStack {
                InvestmentMetric(title: "历史总盈亏", value: InvestmentText.money(valuation?.gain, account.currency, signed: true),
                                 color: InvestmentTrendStyle.tint(valuation?.gain))
                Spacer(minLength: 10)
                InvestmentMetric(title: "持仓估值", value: InvestmentText.money(valuation.flatMap { value in ledger.map { value.value - $0.cash } }, account.currency))
            }
        }
    }

    private func cash(_ ledger: InvestmentLedger) -> some View {
        let plans = book.plans(for: account.id).filter(\.enabled)
        let balance = InvestmentText.money(ledger.cash, account.currency)
        return InvestmentCard {
            Button {
                cashExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text("现金管理").font(Self.sectionTitleFont)
                    Spacer(minLength: 0)
                    Text(balance)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityLabel("现金余额 \(balance)")
                    Image(systemName: cashExpanded ? "chevron.down" : "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(cashExpanded ? "已展开" : "已折叠")
            if cashExpanded {
                VStack(alignment: .leading, spacing: 9) {
                    Text("累计余额调整收益 " + InvestmentText.money(ledger.cashIncome, account.currency, signed: true))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        cashAction(.deposit, primary: true)
                        cashAction(.withdrawal)
                        cashAction(.adjustment)
                    }
                    Divider()
                    Button { sheet = .transfer } label: {
                        InvestmentPageRow(title: "划出资金", symbol: "arrow.left.arrow.right")
                    }.buttonStyle(.plain).disabled(book.visibleAccounts(showArchived: false).count < 2 || account.isArchived)
                    Divider()
                    Button { sheet = .history } label: {
                        InvestmentPageRow(title: "现金流水", symbol: "list.bullet.rectangle")
                    }.buttonStyle(.plain)
                    Divider()
                    Button { sheet = .plans } label: {
                        InvestmentPageRow(title: "定投管理", symbol: "calendar.badge.clock",
                            subtitle: "当前账户 · 转入 \(plans.filter { $0.assetID == nil }.count) 项 · 买入 \(plans.filter { $0.assetID != nil }.count) 项")
                    }.buttonStyle(.plain)
                }
                .padding(.top, 8)
            }
        }
    }

    private func cashAction(_ kind: InvestmentEventKind, primary: Bool = false) -> some View {
        Button { sheet = .cash(kind) } label: {
            Text(kind == .adjustment ? "调整余额" : kind.rawValue)
        }.buttonStyle(HakoActionButtonStyle(primary: primary))
            .disabled(account.isArchived)
    }

    private func holdings(_ ledger: InvestmentLedger?) -> some View {
        let positions = ledger?.positions ?? [:]
        let assets = (store.presentation.accounts[account.id]?.holdings ?? []).filter { asset in
            store.showsZeroPositions || positions[asset.id].map { !book.positionIsEmpty($0, assetID: asset.id) } == true
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("持仓").font(Self.sectionTitleFont)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { sheet = .addAsset } label: {
                    Label("录入资产", systemImage: "plus")
                        .labelStyle(.iconOnly)
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(account.isArchived)
            }
            InvestmentCard {
                if assets.isEmpty {
                    Text(ledger == nil ? "尚无完整账户快照，生成后显示持仓。" : positions.isEmpty ? "这个账户在快照日期只有现金。" : "零余额持仓已隐藏，可在设置中显示。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(assets) { asset in
                    if let position = positions[asset.id] {
                        let closedPosition = store.presentation.accounts[account.id]?.valuationLedger?.positions[asset.id]
                        let value = store.presentation.accounts[account.id]?.allocation.first { $0.id == asset.id.uuidString }?.value
                        let gain = closedPosition.flatMap { p in value.map { $0 - p.netCost + p.realized } }
                        let rate = closedPosition.flatMap { p in p.netCost > 0 ? value.map {
                            ($0 - p.netCost + (asset.kind == .insurance ? p.realized : 0)) / p.netCost
                        } : nil }
                        InvestmentLink(route: .asset(account.id, asset.id)) {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(asset.displayName)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(InvestmentText.money(value, account.currency))
                                            .layoutPriority(1)
                                    }.font(.subheadline.weight(.semibold))
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(asset.kind.usesBalance ? asset.kindLabel : asset.displayCode + " · " + asset.kindLabel)
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(InvestmentText.money(gain, account.currency, signed: true))
                                            .foregroundStyle(InvestmentText.tint(gain))
                                            .layoutPriority(1)
                                    }.font(.caption)
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(asset.kind.usesBalance ? "余额 " + InvestmentText.money(value, account.currency)
                                             : InvestmentText.number(position.quantity) + " " + asset.historyUnit)
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(InvestmentText.percent(rate))
                                            .foregroundStyle(InvestmentText.tint(rate))
                                            .accessibilityLabel("盈亏比例 " + InvestmentText.percent(rate))
                                            .layoutPriority(1)
                                    }.font(.caption)
                                }
                                .lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
                                InvestmentChevron()
                            }.frame(minHeight: 44).contentShape(Rectangle())
                                .accessibilityElement(children: .combine)
                        }.buttonStyle(.plain)
                        if asset.id != assets.last?.id { Divider() }
                    }
                }
            }
        }
    }
}

enum InvestmentText {
    static func number(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)))
    }
    static func money(_ value: Decimal?, _ currency: InvestmentCurrency, signed: Bool = false) -> String {
        guard let value else { return "—" }
        let prefix = signed && value > 0 ? "+" : ""
        return prefix + value.formatted(.currency(code: currency.rawValue))
    }
    static func price(_ value: Decimal, _ currency: InvestmentCurrency) -> String {
        number(value) + " " + currency.rawValue
    }
    static func percent(_ value: Decimal?) -> String {
        guard let value else { return "—" }
        return (value > 0 ? "+" : "") + value.formatted(.percent.precision(.fractionLength(2)))
    }
    static func tint(_ value: Decimal?) -> Color {
        guard let value, value != 0 else { return .primary }
        return InvestmentTrendStyle.tint(value)
    }
    static func date(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .numeric, time: .omitted)
        format.timeZone = InvestmentBook.calendar.timeZone
        return date.formatted(format)
    }
    static func quoteDetail(_ quote: InvestmentQuote) -> String {
        [date(quote.day), quote.source].compactMap { $0 }.joined(separator: " · ")
    }
}

struct InvestmentScroll<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(HakoStyle.background)
    }
}

struct InvestmentCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(investmentCardInset)
            .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: investmentCardRadius))
    }
}

struct InvestmentTitle: View {
    let title: String
    let subtitle: String
    init(_ title: String, subtitle: String = "") { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct InvestmentMetric: View {
    let title: String
    let value: String
    var color: Color = .primary
    var prominent = false
    var alignment: HorizontalAlignment = .leading
    var loading = false
    var loadingAnimated = true
    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(prominent ? .title2.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(color).monospacedDigit()
                .frame(maxWidth: loading ? .infinity : nil, alignment: .leading)
                .modifier(InvestmentLoadingPlaceholder(isLoading: loading, width: 112, height: prominent ? 24 : 17, animated: loadingAnimated))
        }.accessibilityElement(children: .combine)
    }
}

struct InvestmentChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
    }
}

struct InvestmentPageLink: View {
    let title: String
    let symbol: String
    var subtitle = ""
    let route: InvestmentRoute

    var body: some View {
        InvestmentLink(route: route) {
            InvestmentPageRow(title: title, symbol: symbol, subtitle: subtitle)
        }.buttonStyle(.plain)
    }
}

struct InvestmentPageRow: View {
    let title: String
    let symbol: String
    var subtitle = ""

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
            InvestmentTitle(title, subtitle: subtitle)
            Spacer(minLength: 0)
            InvestmentChevron()
        }.frame(minHeight: 44).contentShape(Rectangle())
    }
}
