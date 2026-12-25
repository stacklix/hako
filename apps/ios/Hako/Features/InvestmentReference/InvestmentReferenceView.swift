import Charts
import SwiftUI

struct InvestmentReferenceView: View {
    private enum Tab: String, CaseIterable {
        case home = "概览", market = "市场", watch = "自选", calendar = "日历", assistant = "数据助手"
        var icon: String {
            switch self { case .home: "chart.line.uptrend.xyaxis"; case .market: "chart.bar.xaxis"; case .watch: "star"; case .calendar: "calendar"; case .assistant: "sparkle.magnifyingglass" }
        }
    }
    @StateObject private var store = InvestmentReferenceStore.shared
    @StateObject private var monitor = FinanceMonitorStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var tab = Tab.home
    @State private var market = "A"
    @State private var showsSettings = false
    @State private var showsAdd = false
    @State private var sorting: ReferenceWatchOrder?
    @State private var selected: ReferenceWatch?
    @State private var history: ReferenceHistory?
    @State private var moreIndices = false
    @State private var watchTag: UUID?
    @State private var managesTags = false
    @State private var watchCycle = ReferenceHistoryRange.threeYears
    @State private var relatedOnly = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("金融数据").font(.system(size: 28, weight: .bold)).tracking(-0.7).fixedSize()
                Spacer()
                if store.isLoading { ProgressView().accessibilityLabel("正在更新金融数据") }
                if tab == .watch {
                    ViewThatFits(in: .horizontal) {
                        watchActions.fixedSize()
                        watchActions.labelStyle(.titleOnly).fixedSize()
                        watchActions.labelStyle(.iconOnly)
                    }
                }
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            if tab == .assistant {
                FinanceDataAssistantView(store: store)
            } else {
                ScrollViewReader { proxy in
                    ReferenceScreen {
                        if let issue = store.storageError { Text(issue).font(.caption).foregroundStyle(.red) }
                        switch tab {
                        case .home: home
                        case .market: markets
                        case .watch: watches
                        case .calendar: calendar
                        case .assistant: EmptyView()
                        }
                    }
                    .refreshable { await refresh(force: true) }
                    .sheet(item: $sorting) { original in
                        ReferenceWatchOrderSheet(store: store, original: original) {
                            proxy.scrollTo("watch-filters", anchor: .top)
                        }
                    }
                }
            }
        }
        .background(HakoStyle.background)
        .safeAreaInset(edge: .bottom, spacing: 0) { tabs }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(HakoStyle.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if tab != .assistant {
              ToolbarItem(placement: .topBarTrailing) {
                Button { monitor.openNotifications = true } label: {
                    Image(systemName: "tray.full").overlay(alignment: .topTrailing) {
                        if monitor.unreadCount > 0 { Circle().fill(.red).frame(width: 7, height: 7).offset(x: 4, y: -3) }
                    }
                }.accessibilityLabel("金融通知中心，\(monitor.unreadCount)条未读")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("金融数据设置")
            }
            }
        }
        .sheet(isPresented: $showsSettings) { ReferenceSettingsView(store: store) }
        .sheet(isPresented: $monitor.openNotifications) { FinanceNotificationCenter(monitor: monitor) }
        .sheet(isPresented: $showsAdd, onDismiss: {
            Task { await store.refreshWatch() }
        }) { ReferenceAddStockView(store: store, filter: $watchTag) }
        .sheet(isPresented: $managesTags) { ReferenceTagManager(store: store) }
        .onChange(of: store.watchTags.tags.map(\.id)) { _, ids in
            if let watchTag, !ids.contains(watchTag) { self.watchTag = nil }
        }
        .navigationDestination(item: $selected) { ReferenceStockDetail(store: store, item: $0, initialAnalysisRange: watchCycle) }
        .sheet(item: $history) { ReferenceHistoryDetail(store: store, item: $0) }
        .task(id: "\(tab.rawValue)|\(market)|\(scenePhase == .active)|\(monitor.scopeKey)") {
            if scenePhase == .active { await refresh(); await monitor.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .equityProvidersChanged)) { _ in
            store.credentialsChanged()
            Task { await store.refreshWatch() }
        }
        .onReceive(NotificationCenter.default.publisher(for: HakoTokenVault.didSave)) { _ in
            store.credentialsChanged(); Task { await refresh(force: true) }
        }
        .onChange(of: store.scopeKey) { _, _ in
            showsAdd = false; selected = nil; history = nil
            managesTags = false; watchTag = nil; sorting = nil
        }
        .alert("操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }

    private func refresh(force: Bool = false) async {
        if tab == .watch || tab == .calendar {
            await store.syncWatch()
            guard !Task.isCancelled else { return }
        }
        switch tab {
        case .home: await store.refreshHome(force: force)
        case .market: await store.refreshMarket(market, force: force)
        case .watch: await store.refreshWatch(force: force)
        case .calendar: await store.refreshCalendar(force: force)
        case .assistant: await store.activate()
        }
    }
    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 21))
                        Text(item.rawValue).font(.system(size: 11, weight: tab == item ? .semibold : .regular))
                    }.foregroundStyle(tab == item ? HakoStyle.text : HakoStyle.muted)
                        .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }.padding(.horizontal, 12).padding(.top, 5)
            .background(HakoStyle.card.ignoresSafeArea(edges: .bottom)).overlay(alignment: .top) { Divider() }
    }

    private var home: some View {
        Group {
            indexOverviewHeading("A 股指数")
            indexOverviewGrid(Array(ReferenceIndex.china.prefix(moreIndices ? 7 : 4)))
            Button(moreIndices ? "收起更多指数" : "更多指数 · 科创50 / 中证500 / 中证1000") { moreIndices.toggle() }
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            indexOverviewHeading("美股指数")
            indexOverviewGrid(ReferenceIndex.usa)
            heading("常用数据")
            VStack(spacing: 12) {
                treasuryRow(china: true)
                treasuryRow()
                overviewGrid {
                    metricTile(.gold, caption: "USD / 金衡盎司", changeField: "percent_change")
                    metricTile(.exchangeRate, caption: "CNY / USD")
                    metricTile(.vix, caption: "日终波动率指数", changeField: "pct_change")
                    metricTile(.domesticGold, caption: "人民币 / 克 · 日终")
                }
            }
            heading("国内宏观数据")
            ReferenceCard {
                HStack(alignment: .top, spacing: 16) {
                    historyStat(ReferenceFormatting.trillions(fromHundredMillion: store.value("moneySupply", "m2")), item: .domestic("moneySupply", "m2"))
                    historyStat(store.value("moneySupply", "m2_yoy"), item: .domestic("moneySupply", "m2_yoy"))
                }
                source("moneySupply")
                Divider().padding(.vertical, 10)
                HStack(alignment: .top, spacing: 16) {
                    historyStat(store.value("socialFinancing", "inc_month"), item: .domestic("socialFinancing", "inc_month"))
                    historyStat(store.value("socialFinancing", "stk_endval"), item: .domestic("socialFinancing", "stk_endval"))
                }
                source("socialFinancing")
                Divider().padding(.vertical, 10)
                if let loan = ReferenceLoan.latest(in: store.snapshots["newLoans"]) {
                    historyStat(loan.hundredMillion, item: .domestic("newLoans", "value"))
                    Text(ReferenceFormatting.date(loan.month) + " · 公布于 " + ReferenceFormatting.date(loan.releaseDate))
                        .font(.caption2).foregroundStyle(.secondary).padding(.top, 4)
                    if store.errors["newLoans"] != nil { Text("更新失败，显示缓存").font(.caption2).foregroundStyle(.orange) }
                } else {
                    historyStat(nil, item: .domestic("newLoans", "value"))
                    source("newLoans")
                }
                Divider().padding(.vertical, 10)
                HStack(alignment: .top, spacing: 16) {
                    historyStat(store.value("lpr", "1y"), item: .domestic("lpr", "1y"))
                    historyStat(store.value("lpr", "5y"), item: .domestic("lpr", "5y"))
                }
                source("lpr")
                Divider().padding(.vertical, 10)
                HStack(alignment: .top, spacing: 16) {
                    historyStat(store.value("cpi", "nt_yoy"), item: .domestic("cpi", "nt_yoy"))
                    historyStat(store.value("cpi", "nt_mom"), item: .domestic("cpi", "nt_mom"))
                }
                source("cpi")
                Text("M2、社融、人民币贷款及 CPI 显示统计月份，LPR 显示公布日期。人民币贷款只展示已公布值。")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
            }
            Button { tab = .calendar } label: { ReferencePageRow(title: "接下来关注", symbol: "calendar", subtitle: "宏观发布、A 股自选财报与分红日期") }.buttonStyle(.plain)
        }
    }
    private func indexOverviewHeading(_ title: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer(minLength: 8)
            Text("年初至今").font(.caption2).foregroundStyle(.secondary)
        }.padding(.top, 6)
    }
    private func overviewGrid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10, alignment: .top), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10, content: content)
    }
    private func overviewTile<Footer: View>(_ item: ReferenceHistory, @ViewBuilder footer: () -> Footer) -> some View {
        let value = store.value(item.base.id, item.field)
        return Button { history = item } label: {
            ReferenceCard {
                HStack(spacing: 4) {
                    Text(item.title).font(.subheadline.weight(.medium))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    ReferenceChevron()
                }
                Text(ReferenceFormatting.number(value, digits: item.digits)).font(.title2.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                footer()
            }.contentShape(RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("查看\(item.title)历史走势")
    }
    private func metricTile(_ item: ReferenceHistory, caption: String, changeField: String? = nil) -> some View {
        let id = item.base.id
        return overviewTile(item) {
            Text(caption).font(.caption).foregroundStyle(.secondary)
            if let changeField, let change = store.value(id, changeField) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        metricDate(id)
                        Spacer(minLength: 0)
                        delta(change).fontWeight(.semibold)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        metricDate(id)
                        delta(change).fontWeight(.semibold)
                    }
                }
            } else {
                metricDate(id)
            }
        }
    }
    private func indexOverviewGrid(_ entries: [ReferenceIndex]) -> some View {
        overviewGrid {
            ForEach(entries) { index in
                let yearReturn = store.indexReturns[index.id]?.first { $0.range == .yearToDate }?.value
                overviewTile(.index(index)) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("今年").font(.caption).foregroundStyle(.secondary)
                        delta(yearReturn).fontWeight(.semibold)
                    }
                    if store.errors[index.id] != nil || store.errors["history-" + index.id] != nil {
                        Text("更新失败，显示已缓存数据").font(.caption2).foregroundStyle(.orange)
                    }
                }
            }
        }
    }
    private func indexGrid(_ entries: [ReferenceIndex]) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(entries) { index in
                Button { history = .index(index) } label: {
                    ReferenceCard {
                        HStack(spacing: 12) {
                            Text(index.name).font(.subheadline.weight(.medium))
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 5) {
                                Text(ReferenceFormatting.number(store.value(index.id, "close"))).font(.title3.weight(.semibold)).monospacedDigit()
                                delta(store.value(index.id, "pct_chg"))
                            }.layoutPriority(1)
                            ReferenceChevron()
                        }.frame(minHeight: 44).contentShape(Rectangle())
                        ReferenceReturnPeriods(values: store.indexReturns[index.id])
                        if store.errors[index.id] != nil || store.errors["history-" + index.id] != nil {
                            Text("更新失败，显示已缓存数据").font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }.buttonStyle(.plain).accessibilityLabel("查看\(index.name)历史走势")
            }
        }
    }
    @ViewBuilder private func metric(_ title: String, id: String, field: String, unit: String, kind: String, digits: Int = 2, change: Double? = nil, target: ReferenceHistory? = nil) -> some View {
        if let target {
            Button { history = target } label: {
                metricCard(title, id: id, field: field, unit: unit, kind: kind, digits: digits, change: change, showsChevron: true)
            }.buttonStyle(.plain).accessibilityLabel("查看\(title)历史走势")
        } else { metricCard(title, id: id, field: field, unit: unit, kind: kind, digits: digits, change: change) }
    }
    private func metricCard(_ title: String, id: String, field: String, unit: String, kind: String, digits: Int, change: Double?, showsChevron: Bool = false) -> some View {
        ReferenceCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.subheadline.weight(.medium))
                    Text(kind).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(ReferenceFormatting.number(store.value(id, field), digits: digits) + (store.value(id, field) == nil ? "" : unit))
                        .font(.title3.weight(.semibold)).monospacedDigit()
                    if let change { delta(change) }
                }.layoutPriority(1)
                if showsChevron { ReferenceChevron() }
            }.frame(minHeight: 44).contentShape(Rectangle())
            metricDate(id)
        }
    }
    private func stat(_ title: String, _ number: Double?, suffix: String = "", signed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(ReferenceFormatting.number(number, signed: signed) + (number == nil ? "" : suffix)).font(.title3.weight(.semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func historyStat(_ number: Double?, item: ReferenceHistory) -> some View {
        Button { history = item } label: {
            HStack(alignment: .top, spacing: 4) {
                stat(item.title + (item.unit == "%" ? "" : " · " + item.unit), number, suffix: item.unit == "%" ? "%" : "", signed: item.field.contains("yoy") || item.field.contains("mom"))
                ReferenceChevron().padding(.top, 2)
            }.frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("查看\(item.title)历史走势")
    }
    private func treasuryRow(china: Bool = false) -> some View {
        let id = china ? "chinaYields" : "yields"
        return ReferenceCard {
            Text(china ? "中国国债" : "美国国债").font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                ForEach(china ? [1, 5, 10, 30] : [1, 2, 10, 30], id: \.self) { year in
                    Button { history = china ? .chinaTreasury(year) : .treasury(year) } label: {
                        VStack(spacing: 7) {
                            HStack(spacing: 4) { Text("\(year)年期").font(.caption).foregroundStyle(.secondary); ReferenceChevron() }
                            Text(ReferenceFormatting.number(store.value(id, "y\(year)")) + (store.value(id, "y\(year)") == nil ? "" : "%"))
                                .font(.headline).monospacedDigit()
                        }.frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("查看\(china ? "中国国债" : "美债")\(year)年期历史走势")
                }
            }
            metricDate(id)
        }
    }
    private func metricDate(_ id: String) -> some View {
        Text(store.status(id, showsSource: false)).font(.caption2)
            .foregroundStyle(store.errors[id] == nil ? Color.secondary : Color.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func source(_ id: String, zone: String? = nil) -> some View {
        Text(store.status(id, timeZone: zone)).font(.caption2).foregroundStyle(store.errors[id] == nil ? Color.secondary : Color.orange)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
    }
    private func delta(_ value: Double?, suffix: String = "%") -> some View {
        Text(ReferenceFormatting.number(value, signed: true) + (value == nil ? "" : suffix)).font(.caption).monospacedDigit()
            .foregroundStyle(value == nil || value == 0 ? Color.secondary : value! > 0 ? Color.green : Color.red)
    }
    private func heading(_ text: String) -> some View { Text(text).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6) }
    private func dataRow(_ title: String, value: String) -> some View {
        HStack(alignment: .top) { Text(title).font(.subheadline); Spacer(minLength: 12); Text(value).font(.subheadline).monospacedDigit().multilineTextAlignment(.trailing) }
    }

    private func transactionHistoryRow(_ target: ReferenceHistory) -> some View {
        return Button { history = target } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    dataRow(target.title, value: ReferenceFormatting.number(store.value(target.base.id, target.field).map { $0 * target.multiplier }) + " " + target.unit)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                source(target.base.id)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("查看" + target.title + "历史走势")
    }

    private var markets: some View {
        Group {
            Picker("市场", selection: $market) { Text("A 股").tag("A"); Text("美股").tag("US") }.pickerStyle(.segmented)
            indexGrid(market == "A" ? ReferenceIndex.china : ReferenceIndex.usa)
            if market == "A" {
                heading("交易数据")
                ReferenceCard {
                    transactionHistoryRow(.turnover("marketSH"))
                    Divider().padding(.vertical, 8)
                    transactionHistoryRow(.turnover("marketSZ"))
                    Divider().padding(.vertical, 8)
                    transactionHistoryRow(.marginBalance)
                }
                ReferenceCard {
                    Text("A 股已公布日线涨跌分布").font(.subheadline.weight(.semibold))
                    HStack { stat("上涨", store.value("breadth", "up"), suffix: " 家"); stat("平盘", store.value("breadth", "flat"), suffix: " 家"); stat("下跌", store.value("breadth", "down"), suffix: " 家") }
                    source("breadth")
                    Text("按接口当日有效股票日线统计；不含停牌等未返回日线的标的。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                heading("申万一级行业表现")
                ReferenceCard {
                    let industries = rankedIndustries
                    if industries.isEmpty { Text("暂无已公布的行业数据").foregroundStyle(.secondary) }
                    ForEach(Array(industries.prefix(8).enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().padding(.vertical, 5) }
                        HStack { Text(row["name"]?.text ?? row["ts_code"]?.text ?? "—"); Spacer(); delta(row["pct_change"]?.number) }
                    }
                    source("industries")
                    if store.errors["industryCatalog"] != nil { source("industryCatalog") }
                }
                heading("沪深300估值")
                ReferenceCard { HStack { stat("市盈率 TTM", store.value("valuation", "pe_ttm")); stat("市净率", store.value("valuation", "pb")) }; source("valuation") }
            } else {
                metric("VIX 波动率", id: "vix", field: "close", unit: "", kind: "日终数据", change: store.value("vix", "pct_change"), target: .vix)
                Text("美股全市场成交统计、行业排名与指数估值尚无可用授权数据。当前先展示三大指数与波动率。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var rankedIndustries: [ReferenceRow] {
        let codes = Set((store.snapshots["industryCatalog"]?.rows ?? []).compactMap { $0["index_code"]?.text })
        let day = store.snapshots["industries"]?.dataDate
        return (store.snapshots["industries"]?.rows ?? []).filter {
            $0["pct_change"]?.number != nil && $0["trade_date"]?.text == day && codes.contains($0["ts_code"]?.text ?? "")
        }.sorted { ($0["pct_change"]?.number ?? 0) > ($1["pct_change"]?.number ?? 0) }
    }

    private var visibleStocks: [ReferenceWatch] {
        store.watchTags.filtered(store.watch, by: watchTag)
    }

    private var watchActions: some View {
        HStack(spacing: 8) {
            Button {
                let tag = store.watchTags.tags.first { $0.id == watchTag }
                sorting = ReferenceWatchOrder(tag: tag, items: visibleStocks)
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(HakoStyle.card, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("股票排序")
            .disabled(visibleStocks.count < 2)
            Button { showsAdd = true } label: {
                Label("添加", systemImage: "plus").foregroundStyle(HakoStyle.link)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(HakoStyle.link.opacity(0.12), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(.plain).disabled(store.syncingWatch)
    }

    private var watches: some View {
        Group {
            ReferenceTagFilters(tags: store.watchTags.tags, selection: $watchTag, managesTags: $managesTags)
                .id("watch-filters")
            if let issue = store.watchError {
                Text(issue).font(.caption).foregroundStyle(.red)
            }
            let items = visibleStocks
            let dividendMembers = store.watchTags.highDividendMembers
            if items.isEmpty && !store.syncingWatch && store.watchError == nil {
                ContentUnavailableView {
                    Label(watchTag == nil ? "还没有自选股票" : "该标签下还没有股票", systemImage: watchTag == nil ? "star" : "tag")
                } description: {
                    Text(watchTag == nil ? "从 A 股、港股通或美股目录添加股票和 ETF。" : "添加股票，或在股票详情中选择此标签。")
                } actions: {
                    Button("添加") { showsAdd = true }
                }
            }
            ForEach(items) { item in
                let archive = store.cycles[item.quoteID]
                let cycle = archive?.fetchedAt == store.snapshots[item.history.id]?.fetchedAt ? archive?.summaries[watchCycle] : nil
                ReferenceCard {
                    Button { selected = item } label: {
                        HStack {
                            ReferenceTitle(item.displayName, subtitle: item.displaySubtitle)
                            Spacer()
                            if let cycle, !dynamicTypeSize.isAccessibilitySize {
                                CycleSparkline(cycle: cycle).frame(maxWidth: 100).frame(height: 38)
                                Spacer()
                            }
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(ReferenceFormatting.number(store.value(item.quoteID, "close"))).font(.title3.weight(.semibold)).monospacedDigit()
                                delta(store.value(item.quoteID, item.usesTushare ? "pct_chg" : "percent_change"))
                            }
                            ReferenceChevron()
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button { selected = item } label: {
                        ReferenceReturnPeriods(values: store.stockReturns[item.quoteID]).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                    HStack(spacing: 8) {
                        Menu {
                            Picker("自选列表周期", selection: $watchCycle) {
                                ForEach(ReferenceHistoryRange.cycles) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(watchCycle == .all ? "历史" : watchCycle.rawValue)
                                Image(systemName: "chevron.down").font(.caption2)
                            }.font(.caption.weight(.semibold)).foregroundStyle(HakoStyle.link)
                                .padding(6).background(HakoStyle.link.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                        }.accessibilityLabel("全部自选股的周期，\(watchCycle.rawValue)")
                        Button { selected = item } label: {
                            if let cycle {
                                CycleSummaryLine(cycle: cycle)
                            } else {
                                Text(store.cycleErrors[item.quoteID] ?? (store.loadingCycles.contains(item.quoteID) ? "正在加载历史…" : "暂无周期数据"))
                                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }.buttonStyle(.plain)
                    }
                    if dividendMembers.contains(item.id) { dividendLine(item) }
                    source(item.quoteID, zone: item.quoteZone)
                }
            }
            Text("周期同步切换，按前复权日收盘价计算。自选和标签按 Hako 账号同步，下拉可刷新。")
                .font(.caption).foregroundStyle(.secondary)
                .task(id: CycleListKey(range: watchCycle, dates: items.map { store.cycles[$0.quoteID]?.fetchedAt }, ids: items.map(\.id))) {
                    guard watchCycle == .tenYears || watchCycle == .all else { return }
                    for item in items {
                        guard !Task.isCancelled else { return }
                        await store.extendCycle(item, range: watchCycle)
                    }
                }
        }
    }

    private func dividendLine(_ item: ReferenceWatch) -> some View {
        let status = store.dividendStatus(for: item)
        let value = status.value.map { ReferenceFormatting.number($0) + "%" } ?? "—"
        let note = status.loading ? "更新中" : status.failed ? (status.value == nil ? "获取失败" : "缓存") : status.source
        return HStack(spacing: 6) {
            Text("股息率 TTM").foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
            Spacer(minLength: 0)
            Text(note).font(.caption2).foregroundStyle(status.failed ? Color.orange : Color.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("近 12 个月股息率，\(value)，\(note)")
    }

    private struct CycleListKey: Equatable {
        let range: ReferenceHistoryRange
        let dates: [Date?]
        let ids: [UUID]
    }
    private var calendar: some View {
        Group {
            Toggle("只看与自选有关的公司日程", isOn: $relatedOnly).font(.subheadline)
            Text("北京时间 · 未来21天内渠道已返回的日程；中国、美国各最多100条。")
                .font(.caption).foregroundStyle(.secondary)
            let events = ReferenceCalendar.events(snapshots: store.snapshots, watch: store.watch).filter { !relatedOnly || $0.related }
            if events.isEmpty { ContentUnavailableView("暂无已公布日程", systemImage: "calendar", description: Text("可以下拉更新；未确认日期的事件不会填入日历。")) }
            ForEach(events) { event in
                ReferenceCard {
                    HStack { Text(ReferenceFormatting.date(event.day)).font(.subheadline.weight(.semibold)); Spacer(); Text(event.time).font(.caption).foregroundStyle(.secondary) }
                    Text(event.title).font(.subheadline.weight(.semibold))
                    if !event.detail.isEmpty { Text(event.detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if !relatedOnly { source("macro-中国"); source("macro-美国") }
            Text("美股财报日历当前无接口权限。公司日程只展示 A 股自选已确认的披露或分红日期；预计披露日期会注明“预计”。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ReferenceSettingsView: View {
    @ObservedObject var store: InvestmentReferenceStore
    @State private var credentials = false
    @State private var caches = false
    @State private var monitors = false
    var body: some View {
        SettingsSheet(title: "金融数据设置") {
            Form {
                Section("价格监控") {
                    Button { monitors = true } label: { Label("监控与全部价位", systemImage: "checklist") }.hakoFormRow()
                }
                Section("本地数据") {
                    Button { caches = true } label: {
                        HStack { Label("缓存管理", systemImage: "internaldrive"); Spacer(); Text("\(store.snapshots.count)项").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                    }.hakoFormRow()
                    Text("单项行情只缓存最新一条，按有效期更新。股票和 ETF 的前复权历史独立缓存，新交易日重新校准。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                }
                Section("行情来源") { EquitySettingsButton() }
                Section("行情凭据") {
                    LabeledContent("长桥") { HakoCredentialStatus(key: "longbridge.app-key") }.hakoFormRow()
                    LabeledContent("Tushare Pro") { HakoCredentialStatus(key: "tushare.token") }.hakoFormRow()
                    LabeledContent("Twelve Data") { HakoCredentialStatus(key: "twelve-data.api-key") }.hakoFormRow()
                    Button("管理金融 API Token") { credentials = true }.hakoFormRow()
                    Text("与投资记账共用，保存后自动重新读取。Twelve Data 的调用额度也与投资记账共用。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                }
                Section("数据说明") {
                    Text("每项保留数据日期、统计月份与来源；国债、指数、估值以已公布日线为准。盘中报价与正式收盘数据分别显示。换算汇率只用于参考。")
                        .font(.subheadline).hakoFormRow()
                    Text("无权限的美股基本面、分红明细和财报日历不发起请求。中国国债使用已接通的公开收益率数据。")
                        .font(.subheadline).hakoFormRow()
                    Text("刷新失败保留上次成功数据并标记缓存。自选和标签按 Hako 账号同步。监控规则和金融通知保存在 Hako 服务器。")
                        .font(.subheadline).hakoFormRow()
                }
            }
        }.sheet(isPresented: $credentials) { HakoTokensView() }
            .sheet(isPresented: $caches) { ReferenceCacheManagementView(store: store) }
            .sheet(isPresented: $monitors) { FinanceMonitorManagementView(monitor: .shared) }
    }
}

private struct ReferenceCacheSummary: Identifiable, Sendable {
    let id: String
    let count: Int
    let bytes: Int
    let first: String
    let last: String
    let fetchedAt: Date
    var isHistory: Bool { ReferenceCacheIdentity.isHistory(id) }
    static func read(_ snapshots: [String: ReferenceSnapshot]) -> [Self] {
        snapshots.map { id, snapshot in
            let dates = snapshot.rows.compactMap { $0[snapshot.dateField]?.text }.sorted()
            return Self(id: id, count: snapshot.rows.count, bytes: (try? JSONEncoder().encode(snapshot).count) ?? 0,
                        first: dates.first ?? "", last: dates.last ?? "", fetchedAt: snapshot.fetchedAt)
        }.sorted { $0.id < $1.id }
    }
}

private struct ReferenceCacheManagementView: View {
    @ObservedObject var store: InvestmentReferenceStore
    @State private var entries: [ReferenceCacheSummary] = []
    @State private var clearing = false
    var body: some View {
        SettingsSheet(title: "缓存管理", isBusy: store.managingCache) {
            List {
                Section {
                    LabeledContent("全部缓存", value: "\(entries.count)项 · \(entries.reduce(0) { $0 + $1.count })条").hakoFormRow()
                    LabeledContent("数据大小", value: ByteCountFormatter.string(fromByteCount: Int64(entries.reduce(0) { $0 + $1.bytes }), countStyle: .file)).hakoFormRow()
                    Text("仅管理当前账号在本机的缓存。状态只保留最新值或当前批次，短期有效；重启时不读取已过期状态。历史走势长期保存，股票和 ETF 的前复权价格按交易日重新校准。清理后再次查看会重新下载。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    if let issue = store.storageError { Text(issue).foregroundStyle(.orange).hakoFormRow() }
                }
                ForEach([true, false], id: \.self) { history in
                    Section(history ? "长期历史走势" : "短期状态缓存") {
                        ForEach(entries.filter { $0.isHistory == history }) { entry in
                            NavigationLink {
                                ReferenceCacheRecordsView(store: store, id: entry.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(store.cacheTitle(entry.id)).foregroundStyle(.primary)
                                    Text("\(entry.count)条 · " + ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                    Text(entry.count == 1 ? ReferenceFormatting.date(entry.last) : ReferenceFormatting.date(entry.first) + " 至 " + ReferenceFormatting.date(entry.last))
                                    if let expiry = store.cacheExpiry(entry.id) {
                                        Text((expiry <= .now ? "已过期 · " : "有效至 ") + expiry.formatted(date: .numeric, time: .shortened))
                                    }
                                }.font(.subheadline)
                                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            }.hakoFormRow()
                        }
                    }
                }
                if entries.isEmpty { Text("暂无本地缓存").foregroundStyle(.secondary).hakoFormRow() }
                Section {
                    Button("清理全部缓存", role: .destructive) { clearing = true }
                        .disabled(store.snapshots.isEmpty || store.managingCache).hakoFormRow()
                }
            }.confirmationDialog("清理全部缓存？", isPresented: $clearing, titleVisibility: .visible) {
                Button("清理全部缓存", role: .destructive) { Task { await store.deleteCache(Set(store.snapshots.keys)) } }
            } message: { Text("将删除当前账号的全部本地行情和历史记录，自选及笔记会保留。") }
        }.task(id: store.cacheVersion) {
            let snapshot = store.snapshots
            let result = await Task.detached(priority: .utility) { ReferenceCacheSummary.read(snapshot) }.value
            guard !Task.isCancelled else { return }; entries = result
        }
    }
}

private struct ReferenceCacheRecordsView: View {
    @ObservedObject var store: InvestmentReferenceStore
    let id: String
    @State private var count = 100
    @State private var clearing = false
    @Environment(\.dismiss) private var dismiss
    private var snapshot: ReferenceSnapshot? { store.snapshots[id] }
    private var rows: [ReferenceRow] {
        guard let snapshot else { return [] }
        return snapshot.rows.sorted { ($0[snapshot.dateField]?.text ?? "") > ($1[snapshot.dateField]?.text ?? "") }
    }
    var body: some View {
        List {
            Section("缓存信息") {
                LabeledContent("记录数", value: "\(rows.count)条").hakoFormRow()
                LabeledContent("保存方式", value: ReferenceCacheIdentity.isHistory(id) ? (id.hasPrefix("history-watch-") ? "前复权 · 按交易日校准" : "长期历史 · 增量更新") : "短期状态 · 覆盖更新").hakoFormRow()
                if let expiry = store.cacheExpiry(id) {
                    LabeledContent("有效至", value: expiry.formatted(date: .numeric, time: .shortened)).hakoFormRow()
                }
                if let snapshot {
                    LabeledContent("最近检查", value: snapshot.fetchedAt.formatted(date: .numeric, time: .shortened)).hakoFormRow()
                }
                Text(id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).hakoFormRow()
                if let issue = store.storageError { Text(issue).foregroundStyle(.orange).hakoFormRow() }
            }
            Section("全部记录 · 按日期倒序") {
                ForEach(Array(rows.prefix(count).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(row.keys.sorted(), id: \.self) { field in
                            LabeledContent(field, value: display(row[field]!))
                                .font(.caption).textSelection(.enabled)
                        }
                    }.hakoFormRow()
                }
                if rows.count > count {
                    Button("继续显示（剩余\(rows.count - count)条）") { count += 100 }.hakoFormRow()
                }
            }
        }.navigationTitle(store.cacheTitle(id)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) { clearing = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("清理此项缓存").disabled(store.managingCache || snapshot == nil)
                }
            }.confirmationDialog("清理此项缓存？", isPresented: $clearing, titleVisibility: .visible) {
                Button("清理此项缓存", role: .destructive) {
                    Task { await store.deleteCache([id]); if store.snapshots[id] == nil { dismiss() } }
                }
            } message: { Text("再次查看这项数据时会重新下载，自选及笔记会保留。") }
    }
    private func display(_ value: ReferenceValue) -> String {
        if value == .null { return "—" }
        if let text = value.text { return text }
        if case .boolean(let flag) = value { return flag ? "true" : "false" }
        return (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "—"
    }
}

struct ReferenceAddStockView: View {
    @ObservedObject var store: InvestmentReferenceStore
    @Binding var filter: UUID?
    @State private var candidate: ReferenceCandidate?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var market = "A"
    @State private var hongKongETF = false
    @State private var results: [ReferenceCandidate] = []
    @State private var searching = false
    @State private var error: String?
    var body: some View {
        SettingsSheet(title: "添加自选", isBusy: store.syncingWatch) {
            Form {
                Section {
                    Picker("市场", selection: $market) { Text("A 股").tag("A"); Text("港股通").tag("HK"); Text("美股").tag("US") }.hakoFormRow()
                    if market == "HK" {
                        Picker("标的类型", selection: $hongKongETF) {
                            Text("股票").tag(false)
                            Text("ETF").tag(true)
                        }.hakoFormRow()
                    }
                    ReferenceField("名称或代码", text: $query)
                }
                Section("搜索结果") {
                    if searching { ProgressView("正在查询目录…").hakoFormRow() }
                    if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                    ForEach(results) { result in
                        let asset = result.market == "HK" && hongKongETF
                            ? ReferenceCandidate(name: result.name, symbol: result.symbol, market: "HK-ETF", exchange: result.exchange)
                            : result
                        let item = asset.watch()
                        let existing = store.watch.first { $0.matches(item) }
                        Button { candidate = asset } label: {
                            HStack {
                                ReferenceTitle(asset.name, subtitle: asset.symbol + " · " + asset.marketLabel)
                                Spacer()
                                if existing != nil { Text("已自选").font(.caption).foregroundStyle(.secondary) }
                                ReferenceChevron()
                            }.contentShape(Rectangle())
                        }
                        .disabled(store.syncingWatch).hakoFormRow()
                    }
                    if !query.isEmpty && !searching && results.isEmpty && error == nil { Text("未找到对应名称或代码").foregroundStyle(.secondary).hakoFormRow() }
                }
            }
        }.sheet(item: $candidate) { asset in
            let item = asset.watch()
            ReferenceTagSelection(store: store, candidate: asset, existing: store.watch.first { $0.matches(item) },
                                  filter: filter) { ids in
                if let filter, !ids.contains(filter) { self.filter = nil }
                candidate = nil
                dismiss()
            }
        }.task(id: query + "|" + market) {
            results = []; error = nil; searching = false
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            searching = true
            do {
                try await Task.sleep(for: .milliseconds(400))
                let values = try await store.search(query, market: market)
                try Task.checkCancellation(); results = values; searching = false
            } catch { if !Task.isCancelled { self.error = error.localizedDescription; searching = false } }
        }
    }
}

struct ReferenceHistoryDetail: View {
    @ObservedObject var store: InvestmentReferenceStore
    let item: ReferenceHistory
    var body: some View {
        SettingsSheet(title: item.title) {
            Form {
                if item.isPriceInstrument, item.watch == nil {
                    Section(item.base.id + " · " + item.unit) {
                        Text(ReferenceFormatting.number(store.value(item.base.id, "close")))
                            .font(.largeTitle.weight(.semibold)).monospacedDigit().hakoFormRow()
                        ReferenceReturnPeriods(values: store.indexReturns[item.base.id]).hakoFormRow()
                        Text(store.status(item.base.id, timeZone: item.zone))
                            .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    }
                }
                ReferenceHistoryContent(store: store, item: item)
            }
            .refreshable {
                await store.refresh(item.detailRequests, force: true)
            }
            .investmentTrendMenuOverlay()
        }
    }
}

private enum ReferenceHistoryChartTab: String {
    case price = "股价"
    case pe = "PE"
    case percentile = "PE百分位"
    case dividend = "股息率"
}

struct ReferenceHistoryContent: View {
    @ObservedObject var store: InvestmentReferenceStore
    let item: ReferenceHistory
    @State private var range: ReferenceHistoryRange
    @State private var showsRanges = false
    @State private var selectedDate: Date?
    @State private var series = ReferenceHistorySeries.empty
    @State private var preparing = false
    @State private var chartTab = ReferenceHistoryChartTab.pe
    @State private var analysisRange: ReferenceHistoryRange
    @State private var showsHelp = false
    init(store: InvestmentReferenceStore, item: ReferenceHistory, initialAnalysisRange: ReferenceHistoryRange = .threeYears) {
        self.store = store; self.item = item
        _range = State(initialValue: item.watch == nil ? item.defaultRange : .year)
        _analysisRange = State(initialValue: initialAnalysisRange)
        _chartTab = State(initialValue: item.watch == nil ? .pe : .price)
    }
    private var stockPrice: Bool { item.watch != nil && chartTab == .price }
    private var requestedCycle: ReferenceHistoryRange {
        ReferenceCycleArchive.requiredRange(chart: stockPrice ? range : .fiveYears, analysis: analysisRange)
    }
    private var archive: ReferenceCycleArchive? {
        guard let stock = item.watch, let result = store.cycles[stock.quoteID],
              result.fetchedAt == store.snapshots[query.id]?.fetchedAt else { return nil }
        return result
    }
    private var rangeOptions: [ReferenceHistoryRange] {
        stockPrice || item.watch == nil ? item.ranges : item.ranges.filter { $0 != .tenYears && $0 != .all }
    }
    private var query: ReferenceRequest { item.request() }
    private var points: [ReferenceHistoryPoint] { series.points }
    private var showsPEComparison: Bool { !series.comparison.isEmpty }
    private var selectionPoints: [ReferenceHistoryPoint] {
        switch chartTab {
        case .price: points
        case .pe: showsPEComparison ? series.comparison.map(\.point) : points
        case .percentile: series.percentilePrices.map(\.point)
        case .dividend: series.dividendPrices.map(\.point)
        }
    }
    private struct PreparationKey: Hashable {
        let scope: String
        let id: String
        let fetchedAt: Date?
        let quoteAt: Date?
        let valuationAt: Date?
        let percentileAt: Date?
        let dividendAt: Date?
        let paymentsAt: Date?
        let range: ReferenceHistoryRange
        let price: Bool
        let priceHistoryReady: Bool
        let yearStart: Date
    }
    private var preparationKey: PreparationKey {
        .init(scope: store.scopeKey, id: item.id, fetchedAt: store.snapshots[query.id]?.fetchedAt,
              quoteAt: store.snapshots[item.watch?.quoteID ?? item.base.id]?.fetchedAt,
              valuationAt: item.peRequest().flatMap { store.snapshots[$0.id]?.fetchedAt },
              percentileAt: item.percentileRequest().flatMap { store.snapshots[$0.id]?.fetchedAt },
              dividendAt: item.dividendRequest().flatMap { store.snapshots[$0.id]?.fetchedAt },
              paymentsAt: item.dividendPaymentsRequest.flatMap { store.snapshots[$0.id]?.fetchedAt }, range: range,
              price: stockPrice, priceHistoryReady: stockPrice && archive?.covers(range) == true,
              yearStart: ReferenceHistoryRange.yearToDate.start(endingAt: .now, marketTimeZone: item.base.dailyMarket?.zone))
    }
    private var focused: ReferenceHistoryPoint? {
        guard let selectedDate else { return latestPoint }
        return selectionPoints.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }
    private var latestPoint: ReferenceHistoryPoint? {
        series.latest
    }

    private func stockSummary(_ stock: ReferenceWatch) -> some View {
        Section {
            HStack(alignment: .center) {
                Text(ReferenceFormatting.number(store.value(stock.quoteID, "close")))
                    .font(.largeTitle.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.7)
                Spacer()
                if let percent = store.value(stock.quoteID, stock.usesTushare ? "pct_chg" : "percent_change") {
                    VStack(alignment: .trailing, spacing: 2) {
                        CyclePercentage(value: percent).font(.headline)
                        Text("当日涨跌幅").font(.caption).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
            }.hakoFormRow()
            ReferenceReturnPeriods(values: store.stockReturns[stock.quoteID]).hakoFormRow()
            Text(store.status(stock.quoteID, timeZone: stock.quoteZone, showsSource: true))
                .font(.caption).foregroundStyle(.secondary).hakoFormRow()
            if let current = store.watch.first(where: { $0.id == stock.id }) {
                ReferenceStockTagRow(store: store, stock: current).hakoFormRow()
            }
        } header: {
            Text([stock.displaySubtitle, stock.currency].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }

    var body: some View {
        Group {
                if let stock = item.watch { stockSummary(stock) }
                Section("历史走势 · " + item.unit) {
                    if item.percentileRequest() != nil { chartTabs.hakoFormRow() }
                    if item.watch != nil {
                        StockRangePicker(title: "时间范围", options: rangeOptions, selection: $range)
                    } else {
                        HStack {
                            Text("时间范围").font(.subheadline).foregroundStyle(.secondary)
                            Spacer()
                            InvestmentTrendMenu(title: "选择时间范围", options: rangeOptions, selection: $range, isExpanded: $showsRanges, usesOverlayHost: true) { $0.rawValue }
                        }.hakoFormRow().zIndex(showsRanges ? 40 : 0)
                    }
                    if let point = focused {
                        if item.isPriceInstrument { returnReadout(point).hakoFormRow() }
                        else { historyReadout(point).hakoFormRow() }
                    }
                    if chartTab == .pe, let point = comparisonFocus {
                        LabeledContent("PE TTM · " + ReferenceFormatting.date(point.point.period), value: ReferenceFormatting.number(point.pe) + " 倍")
                            .font(.subheadline).monospacedDigit().hakoFormRow()
                    }
                    if points.isEmpty {
                        if preparing || store.loading.contains(query.id) || loadingChartHistory {
                            ProgressView("正在准备历史数据").hakoFormRow()
                        } else if stockPrice, let stock = item.watch, archive?.covers(range) == false, let issue = store.cycleErrors[stock.quoteID] {
                            Text(issue).foregroundStyle(.orange).font(.caption).hakoFormRow()
                            Button("重新加载周期") { Task { await store.extendCycle(stock, range: range) } }.hakoFormRow()
                        } else { Text("所选范围暂无有效历史数据").foregroundStyle(.secondary).hakoFormRow() }
                    } else {
                        if chartTab == .dividend { dividendContent }
                        else if chartTab == .percentile { percentileContent }
                        else if chartTab == .pe && showsPEComparison { peChart.hakoFormRow() }
                        else { historyChart.hakoFormRow() }
                        if let first = selectionPoints.first, let last = selectionPoints.last {
                            Text(ReferenceFormatting.date(first.period) + " 至 " + ReferenceFormatting.date(last.period))
                                .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                        }
                    }
                    if let issue = store.errors[query.id] {
                        Text(issue).font(.caption).foregroundStyle(.orange).hakoFormRow()
                        Button("重新获取历史数据") { Task { await load(force: true) } }.hakoFormRow()
                    }
                    if item.isPriceInstrument && !stockPrice { peStatus }
                }
                .task(id: CycleRequest(id: item.id, fetchedAt: store.snapshots[query.id]?.fetchedAt, range: requestedCycle)) {
                    if let stock = item.watch { await store.extendCycle(stock, range: requestedCycle) }
                }
                .task(id: store.scopeKey) { await load() }
                .task(id: preparationKey) { await prepareSeries() }
                .onChange(of: range) { _, _ in selectedDate = nil; showsRanges = false }
                .onChange(of: chartTab) { _, _ in
                    selectedDate = nil; showsRanges = false
                    if !rangeOptions.contains(range) { range = .fiveYears }
                }
                .onChange(of: selectedDate) { _, _ in showsRanges = false }
                .onDisappear { showsRanges = false }
                .onReceive(NotificationCenter.default.publisher(for: HakoTokenVault.didSave)) { _ in Task { await load(force: true) } }
                if let stock = item.watch { cycleSection(stock) }
                if item.watch == nil, !points.isEmpty {
                    Section("历史数值 · " + item.unit) {
                        ForEach(series.recent) { point in
                            LabeledContent(ReferenceFormatting.date(point.period), value: ReferenceFormatting.number(point.value, digits: item.digits)).hakoFormRow()
                        }
                        if points.count > 60 { Text("列出最近60条，图表包含所选范围全部有效数据。")
                            .font(.caption).foregroundStyle(.secondary).hakoFormRow() }
                    }
                }
        }
    }
    private struct CycleRequest: Equatable {
        let id: String
        let fetchedAt: Date?
        let range: ReferenceHistoryRange
    }
    private var loadingChartHistory: Bool {
        guard stockPrice, let stock = item.watch, archive?.covers(range) == false else { return false }
        return store.loadingCycles.contains(stock.quoteID)
    }

    private func cycleSection(_ stock: ReferenceWatch) -> some View {
        Section {
            StockRangePicker(title: "分析周期", options: ReferenceHistoryRange.cycles, selection: $analysisRange)
            if let cycle = archive?.summaries[analysisRange] {
                HStack(alignment: .top, spacing: 12) {
                    CycleMetric(top: true, cycle: cycle)
                    Divider()
                    CycleMetric(top: false, cycle: cycle)
                }.padding(.vertical, 4).hakoFormRow()
                HStack(spacing: 14) {
                    Text("区间位置").fixedSize()
                    CyclePosition(percent: cycle.position)
                }.font(.subheadline).hakoFormRow()
            } else if store.loadingCycles.contains(stock.quoteID) || store.loading.contains(query.id) {
                ProgressView("正在计算高低点").font(.caption).hakoFormRow()
            } else if let issue = store.cycleErrors[stock.quoteID] {
                Text(issue).font(.caption).foregroundStyle(.orange).hakoFormRow()
                Button("重新加载分析周期") {
                    Task { await store.extendCycle(stock, range: analysisRange) }
                }.hakoFormRow()
            } else {
                Text("所选周期暂无有效收盘价").font(.caption).foregroundStyle(.secondary).hakoFormRow()
            }
            Button("指标说明", systemImage: "info.circle") { showsHelp = true }
                .font(.subheadline).foregroundStyle(.primary).hakoFormRow()
                .sheet(isPresented: $showsHelp) {
                    SettingsSheet(title: "指标说明") {
                        Form {
                            Section("周期高低点") {
                                Text("分析周期与走势图的时间范围独立。使用分析周期内前复权日收盘价的最高值和最低值。同价时取最近一次。历史以来按行情提供商可返回的最早数据计算。").hakoFormRow()
                            }
                            Section("高点回撤与低点反弹") {
                                Text("最新收盘价除以对应高点或低点后减 1。天数按两次收盘之间的自然日计算。").hakoFormRow()
                            }
                            Section("区间位置") {
                                Text("以最低价为 0%，最高价为 100%。高低点相同时不计算区间位置。").hakoFormRow()
                            }
                        }
                    }
                }
        } header: {
            HStack {
                Text("高低点分析")
                Spacer()
                Text("前复权收盘价").font(.caption)
            }
        }
    }

    private func load(force: Bool = false) async {
        await store.refresh(item.detailRequests, force: force)
    }
    @ViewBuilder private func returnReadout(_ point: ReferenceHistoryPoint) -> some View {
        let change = selectedDate == nil ? series.rangeReturn : latestPoint.flatMap { ReferenceHistoryComparison.percentage(latest: $0.value, selected: point.value) }
        let start = selectedDate == nil ? series.returnBaseline : point
        if stockPrice && selectedDate == nil {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                CyclePercentage(value: change).font(.title3.weight(.semibold))
                Text(range.rawValue + "涨跌幅")
                Spacer(minLength: 4)
                Text("前复权收盘价")
            }.font(.caption).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                CyclePercentage(value: change).font(.title2.weight(.semibold))
                Text(selectedDate == nil ? range.rawValue + "涨跌幅" : "选中至最新")
                    .font(.caption).foregroundStyle(.secondary)
                if let start, let latest = latestPoint {
                    Text(ReferenceFormatting.date(start.period) + " 至 " + ReferenceFormatting.date(latest.period))
                        .font(.caption).foregroundStyle(.secondary)
                    if selectedDate != nil {
                        Text(ReferenceFormatting.number(point.value, digits: item.digits) + " → " + ReferenceFormatting.number(latest.value, digits: item.digits) + " " + item.unit)
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }
    private func historyReadout(_ point: ReferenceHistoryPoint) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(ReferenceFormatting.number(point.value, digits: item.digits) + " " + item.unit)
                        .font(.title2.weight(.semibold)).monospacedDigit()
                    Text((selectedDate == nil ? "最新 · " : "选中 · ") + ReferenceFormatting.date(point.period))
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if selectedDate != nil, let latest = latestPoint {
                    let change = ReferenceHistoryComparison.percentage(latest: latest.value, selected: point.value)
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("最新较该点").font(.caption).foregroundStyle(.secondary)
                        Text(ReferenceFormatting.number(change, signed: true) + (change == nil ? "" : "%"))
                            .font(.title2.weight(.medium)).monospacedDigit().lineLimit(1)
                            .foregroundStyle(change == nil || change == 0 ? Color.secondary : change! > 0 ? Color.green : Color.red)
                    }
                }
            }
            if selectedDate != nil, let latest = latestPoint {
                Text("最新 " + ReferenceFormatting.number(latest.value, digits: item.digits) + " " + item.unit + " · " + ReferenceFormatting.date(latest.period))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if point.value <= 0 {
                    Text(point.value == 0 ? "选中值为 0，无法计算比例" : "以选中值的绝对值为基数")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    private func prepareSeries() async {
        preparing = true
        let key = preparationKey, item = item, range = range, snapshot = store.snapshots[query.id]
        if key.price {
            let source = archive
            series = .empty
            guard let source, key.priceHistoryReady else {
                preparing = false
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                ReferenceHistorySeries.price(source, range: range, zone: item.base.dailyMarket?.zone)
            }.value
            guard !Task.isCancelled, key == preparationKey else { return }
            series = result; preparing = false
            return
        }
        let quote = item.isPriceInstrument ? store.snapshots[item.watch?.quoteID ?? item.base.id] : nil
        let valuation = item.peRequest().flatMap { store.snapshots[$0.id] }
        let percentileValuation = item.percentileRequest().flatMap { store.snapshots[$0.id] }
        let dividendValuation = item.dividendRequest().flatMap { store.snapshots[$0.id] }
        let payments = item.dividendPaymentsRequest.flatMap { store.snapshots[$0.id] }
        let result = await Task.detached(priority: .userInitiated) {
            ReferenceHistorySeries.prepare(item, snapshot: snapshot, quote: quote, valuation: valuation, percentileValuation: percentileValuation, dividendValuation: dividendValuation, payments: payments, range: range)
        }.value
        guard !Task.isCancelled, key == preparationKey else { return }
        series = result; preparing = false
    }
    private var comparisonFocus: ReferencePEPoint? {
        guard selectedDate != nil else { return series.comparison.last }
        return series.comparison.first { $0.id == focused?.period }
    }
    @ViewBuilder private var peStatus: some View {
        if chartTab == .dividend {
            if let request = item.dividendRequest(), store.errors[request.id] != nil {
                Text(series.dividendPrices.isEmpty ? "股息率历史暂时无法获取" : "股息率更新失败，显示已缓存数据")
                    .font(.caption).foregroundStyle(.orange).hakoFormRow()
                Button("重新获取股息率历史") { Task { await store.refresh([request], force: true) } }.hakoFormRow()
            }
            if let request = item.dividendPaymentsRequest, store.errors[request.id] != nil {
                Text("派息记录暂时无法获取").font(.caption).foregroundStyle(.orange).hakoFormRow()
                Button("重新获取派息记录") { Task { await store.refresh([request], force: true) } }.hakoFormRow()
            }
        } else if chartTab == .percentile {
            percentileStatus
        } else if let request = item.peRequest(), store.errors[request.id] != nil {
            Text(series.comparison.isEmpty ? "PE 历史数据暂时无法获取" : "PE 更新失败，显示已缓存数据")
                .font(.caption).foregroundStyle(.orange).hakoFormRow()
            Button("重新获取 PE 历史") { Task { await store.refresh([request], force: true) } }.hakoFormRow()
        }
    }
    private var chartTabs: some View {
        HStack(alignment: .bottom, spacing: 12) {
            if item.watch != nil { chartTabButton(.price) }
            chartTabButton(.pe)
            chartTabButton(.percentile)
            chartTabButton(.dividend)
        }
    }
    private func chartTabButton(_ tab: ReferenceHistoryChartTab) -> some View {
        Button { chartTab = tab } label: {
            VStack(spacing: 9) {
                Text(tab.rawValue).font(.subheadline.weight(chartTab == tab ? .semibold : .regular))
                    .foregroundStyle(chartTab == tab ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(chartTab == tab ? Color.primary : Color.clear).frame(height: 2)
            }.padding(.top, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chartTab == tab ? .isSelected : [])
    }
    private var dividendFocus: ReferenceDividendPricePoint? {
        guard selectedDate != nil else { return series.dividendPrices.last }
        return series.dividendPrices.first { $0.id == focused?.period }
    }
    @ViewBuilder private var dividendContent: some View {
        if let focus = dividendFocus {
            LabeledContent("股息率 TTM · " + ReferenceFormatting.date(focus.id), value: ReferenceFormatting.number(focus.yield) + "%")
                .font(.subheadline).monospacedDigit().hakoFormRow()
        }
        if selectedDate != nil, let payment = series.dividendPayments.first(where: { $0.period == focused?.period }) {
            LabeledContent("派息 · " + ReferenceFormatting.date(payment.period), value: "每股税前 " + ReferenceFormatting.number(payment.perShare, digits: 4) + " " + item.unit)
                .font(.caption).monospacedDigit().hakoFormRow()
        }
        if series.dividendPrices.isEmpty {
            if preparing || item.dividendRequest().map({ store.loading.contains($0.id) }) == true {
                ProgressView("正在准备股息率历史").hakoFormRow()
            } else { Text("所选范围暂无有效股息率数据").foregroundStyle(.secondary).hakoFormRow() }
        } else { dividendChart.hakoFormRow() }
    }
    private var dividendChart: some View {
        let values = series.dividendPrices
        let minimum = values.map(\.point.value).min() ?? 0
        let maximum = values.map(\.point.value).max() ?? 1
        let padding = max((maximum - minimum) * 0.05, maximum * 0.01)
        let lower = max(0, minimum - padding), upper = maximum + padding
        let highestYield = values.map(\.yield).max() ?? 0
        let yieldUpper = highestYield > 0 ? highestYield * 1.05 : 1
        return VStack(spacing: 8) {
            HStack {
                Text("价格 · " + item.unit).foregroundStyle(.blue)
                Spacer()
                Text("股息率 TTM · %").foregroundStyle(.teal)
            }.font(.caption)
            Chart {
                ForEach(values) { value in
                    LineMark(x: .value("日期", value.point.date), y: .value("轴位置", (value.point.value - lower) / (upper - lower) * 100))
                        .foregroundStyle(by: .value("指标", "价格"))
                    LineMark(x: .value("日期", value.point.date), y: .value("轴位置", value.yield / yieldUpper * 100))
                        .foregroundStyle(by: .value("指标", "股息率 TTM"))
                    if values.count == 1 {
                        PointMark(x: .value("日期", value.point.date), y: .value("轴位置", (value.point.value - lower) / (upper - lower) * 100)).foregroundStyle(.blue)
                        PointMark(x: .value("日期", value.point.date), y: .value("轴位置", value.yield / yieldUpper * 100)).foregroundStyle(.teal)
                    }
                }
                ForEach(series.dividendPayments) { payment in
                    RuleMark(x: .value("派息日", payment.date))
                        .foregroundStyle(.orange.opacity(0.55)).lineStyle(.init(lineWidth: 0.8, dash: [3, 3]))
                        .annotation(position: .top) { Text("息").font(.caption2).foregroundStyle(.orange) }
                        .accessibilityLabel(ReferenceFormatting.date(payment.period) + "派息，每股税前" + ReferenceFormatting.number(payment.perShare, digits: 4) + item.unit)
                    if let point = payment.point {
                        PointMark(x: .value("派息日", payment.date), y: .value("轴位置", (point.value - lower) / (upper - lower) * 100))
                            .symbol(.diamond).symbolSize(48).foregroundStyle(by: .value("指标", "派息"))
                    }
                }
                if selectedDate != nil, let point = focused {
                    RuleMark(x: .value("选中日期", point.date)).foregroundStyle(.secondary)
                }
            }
            .chartForegroundStyleScale(["价格": Color.blue, "股息率 TTM": Color.teal, "派息": Color.orange])
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0.0, 25.0, 50.0, 75.0, 100.0]) { value in
                    AxisValueLabel { if let tick = value.as(Double.self) { Text(ReferenceFormatting.number(lower + tick / 100 * (upper - lower))) } }
                }
                AxisMarks(position: .trailing, values: [0.0, 25.0, 50.0, 75.0, 100.0]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let tick = value.as(Double.self) { Text(ReferenceFormatting.number(tick / 100 * yieldUpper) + "%") } }
                }
            }
            .chartOverlay { proxy in historyInteraction(proxy) }
            .frame(height: 230)
            .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
            .accessibilityLabel(item.title + "价格与近12月股息率对比，左轴价格，右轴股息率百分比")
        }
    }
    private var percentileFocus: ReferencePEPercentilePricePoint? {
        guard selectedDate != nil else { return series.percentilePrices.last }
        return series.percentilePrices.first { $0.id == focused?.period }
    }
    @ViewBuilder private var percentileContent: some View {
        if let focus = percentileFocus {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("PE TTM").font(.caption).foregroundStyle(.secondary)
                    Text(ReferenceFormatting.number(focus.sample.pe) + " 倍").monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 5) {
                    Text("近 5 年 PE 百分位").font(.caption).foregroundStyle(.secondary)
                    Text(ReferenceFormatting.number(focus.sample.percentile, digits: 1) + "%")
                        .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.purple)
                }
            }.hakoFormRow()
            Text("估值日期 · " + ReferenceFormatting.date(focus.id)).font(.caption).foregroundStyle(.secondary).hakoFormRow()
        } else if !series.percentilePrices.isEmpty {
            Text("该日期暂无有效 PE 百分位").font(.caption).foregroundStyle(.secondary).hakoFormRow()
        }
        if series.percentilePrices.isEmpty {
            if preparing || item.percentileRequest().map({ store.loading.contains($0.id) }) == true {
                ProgressView("正在准备 PE 百分位").hakoFormRow()
            } else { Text("所选范围暂无有效 PE 百分位数据").foregroundStyle(.secondary).hakoFormRow() }
        } else {
            percentileChart.hakoFormRow()

        }
    }
    @ViewBuilder private var percentileStatus: some View {
        if let request = item.percentileRequest(), store.errors[request.id] != nil {
            Text(series.percentilePrices.isEmpty ? "PE 百分位历史暂时无法获取" : "PE 百分位更新失败，显示已缓存数据")
                .font(.caption).foregroundStyle(.orange).hakoFormRow()
            Button("重新获取 PE 百分位历史") { Task { await store.refresh([request], force: true) } }.hakoFormRow()
        }
    }
    private var percentileChart: some View {
        let values = series.percentilePrices
        let minimum = values.map(\.point.value).min() ?? 0
        let maximum = values.map(\.point.value).max() ?? 1
        let padding = max((maximum - minimum) * 0.05, maximum * 0.01)
        let lower = minimum - padding, upper = maximum + padding
        return VStack(spacing: 8) {
            HStack {
                Text("价格 · " + item.unit).foregroundStyle(.blue)
                Spacer()
                Text("PE 百分位").foregroundStyle(.purple)
            }.font(.caption)
            Chart {
                ForEach(values) { value in
                    LineMark(x: .value("日期", value.point.date), y: .value("轴位置", (value.point.value - lower) / (upper - lower) * 100))
                        .foregroundStyle(by: .value("指标", "价格"))
                    LineMark(x: .value("日期", value.point.date), y: .value("轴位置", value.sample.percentile))
                        .foregroundStyle(by: .value("指标", "PE 百分位"))
                    if values.count == 1 {
                        PointMark(x: .value("日期", value.point.date), y: .value("轴位置", value.sample.percentile)).foregroundStyle(.purple)
                        PointMark(x: .value("日期", value.point.date), y: .value("轴位置", (value.point.value - lower) / (upper - lower) * 100)).foregroundStyle(.blue)
                    }
                }
                if selectedDate != nil, let point = focused {
                    RuleMark(x: .value("选中日期", point.date)).foregroundStyle(.secondary)
                }
            }
            .chartForegroundStyleScale(["价格": Color.blue, "PE 百分位": Color.purple])
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0.0, 25.0, 50.0, 75.0, 100.0]) { value in
                    AxisValueLabel { if let tick = value.as(Double.self) { Text(ReferenceFormatting.number(lower + tick / 100 * (upper - lower))) } }
                }
                AxisMarks(position: .trailing, values: [0.0, 25.0, 50.0, 75.0, 100.0]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let tick = value.as(Double.self) { Text(ReferenceFormatting.number(tick, digits: 0) + "%") } }
                }
            }
            .chartOverlay { proxy in historyInteraction(proxy) }
            .frame(height: 230)
            .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
            .accessibilityLabel(item.title + "价格与 PE 百分位对比，左轴价格，右轴百分比")
        }
    }
    private func historyInteraction(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame {
                let frame = geometry[anchor]
                HakoChartInteraction { location, _ in
                    let x = min(max(0, location.x), frame.width)
                    if let date = proxy.value(atX: x, as: Date.self) {
                        selectedDate = selectionPoints.min {
                            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                        }?.date
                    }
                }
                .frame(width: max(0, frame.width), height: max(0, frame.height))
                .position(x: frame.midX, y: frame.midY)
            }
        }
    }
    private var peChart: some View {
        Chart {
            ForEach(series.comparison) { point in
                LineMark(x: .value("日期", point.point.date), y: .value("起点为100", point.indexedPrice))
                    .foregroundStyle(by: .value("指标", "价格"))
                LineMark(x: .value("日期", point.point.date), y: .value("起点为100", point.indexedPE))
                    .foregroundStyle(by: .value("指标", "PE TTM"))
                if series.comparison.count == 1 {
                    PointMark(x: .value("日期", point.point.date), y: .value("起点为100", point.indexedPrice)).foregroundStyle(.blue)
                }
            }
            if selectedDate != nil, let point = comparisonFocus {
                RuleMark(x: .value("选中日期", point.point.date)).foregroundStyle(.secondary)
            }
        }
        .chartForegroundStyleScale(["价格": Color.blue, "PE TTM": Color.orange])
        .chartYScale(domain: .automatic(includesZero: false))
        .chartOverlay { proxy in historyInteraction(proxy) }
        .frame(height: 230)
        .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
        .accessibilityLabel(item.title + "价格与PE TTM对比，起点为100")
    }
    private var historyChart: some View {
        let singlePoint = points.count == 1
        return Chart {
            ForEach(points) { point in
                if item.bars {
                    BarMark(x: .value("统计月份", point.date, unit: .month), y: .value(item.unit, point.value)).foregroundStyle(.blue)
                } else {
                    LineMark(x: .value("日期", point.date), y: .value(item.unit, point.value))
                        .interpolationMethod(item.stepped ? .stepEnd : .linear).foregroundStyle(.blue)
                }
                if singlePoint { PointMark(x: .value("日期", point.date), y: .value(item.unit, point.value)).foregroundStyle(.blue) }
            }
            if item.bars { RuleMark(y: .value("零", 0)).foregroundStyle(.secondary.opacity(0.5)) }
            if stockPrice { cycleMarks }
            if selectedDate != nil, let point = focused {
                RuleMark(x: .value("选中日期", point.date)).foregroundStyle(.secondary)
                PointMark(x: .value("选中日期", point.date), y: .value(item.unit, point.value)).foregroundStyle(.blue)
            }
        }
        .chartYScale(domain: .automatic(includesZero: item.bars))
        .chartYScale(range: .plotDimension(startPadding: stockPrice ? 30 : 0, endPadding: stockPrice ? 30 : 0))
        .chartOverlay { proxy in historyInteraction(proxy) }
        .frame(height: 230)
        .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
        .accessibilityLabel(item.title + "历史走势，单位" + item.unit)
    }
    @ChartContentBuilder private var cycleMarks: some ChartContent {
        if let latest = series.latest {
            RuleMark(y: .value("最新收盘", latest.value)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(.blue.opacity(0.45))
        }
        if let topPoint = series.cycle?.high {
            PointMark(x: .value("高点日期", topPoint.date), y: .value("高点", topPoint.value))
                .foregroundStyle(.red)
                .annotation(position: .top, overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                    Text("高 " + ReferenceFormatting.number(topPoint.value)).font(.caption2.weight(.medium))
                }
        }
        if let bottomPoint = series.cycle?.low, bottomPoint != series.cycle?.high {
            PointMark(x: .value("低点日期", bottomPoint.date), y: .value("低点", bottomPoint.value))
                .foregroundStyle(.green)
                .annotation(position: .bottom, overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                    Text("低 " + ReferenceFormatting.number(bottomPoint.value)).font(.caption2.weight(.medium))
                }
        }
    }
}

struct ReferenceStockDetail: View {
    @ObservedObject var store: InvestmentReferenceStore
    let item: ReferenceWatch
    var initialAnalysisRange: ReferenceHistoryRange = .threeYears
    @Environment(\.dismiss) private var dismiss
    @StateObject private var monitor = FinanceMonitorStore.shared
    @State private var error: String?
    @State private var removing = false
    @State private var monitorSheet: FinanceMonitorStockSheet?
    var body: some View {
        Form {
            ReferenceHistoryContent(store: store, item: .stock(item), initialAnalysisRange: initialAnalysisRange)
            if item.market == "A" {
                Section("估值与业绩") {
                    detailRow("市盈率 TTM", id: "-valuation", key: "pe_ttm")
                    detailRow("市净率", id: "-valuation", key: "pb")
                    detailRow("近12月股息率 %", id: "-valuation", key: "dv_ttm")
                    Text(store.status(item.quoteID + "-valuation")).font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    detailRow("营业收入同比 %", id: "-financial", key: "or_yoy")
                    detailRow("净利润同比 %", id: "-financial", key: "netprofit_yoy")
                    Text(store.status(item.quoteID + "-financial")).font(.caption).foregroundStyle(.secondary).hakoFormRow()
                }
            } else if item.isETF {
                Section { Text("ETF 不使用个股 PE 口径，支持查看价格历史。")
                    .font(.caption).foregroundStyle(.secondary).hakoFormRow() }
            } else {
                Section { Text(item.marketGroup == "HK" ? "港股通支持查看报价与价格历史，暂未接入估值与业绩数据。" : "当前渠道未开放通用美股基本面权限，先展示报价与历史走势。")
                    .font(.caption).foregroundStyle(.secondary).hakoFormRow() }
            }
            FinanceMonitorStockSections(watch: item, monitor: monitor, sheet: $monitorSheet)
            if store.watch.contains(where: { $0.id == item.id }) {
                Section { Button("移出自选", role: .destructive) { removing = true }.disabled(store.syncingWatch).hakoFormRow() }
            }
            if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
        }
        .navigationTitle(item.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.syncWatch(); await store.refreshDetail(item, force: true); await monitor.refresh(force: true) }
        .task { await store.refreshDetail(item) }
        .task { await monitor.refresh() }
        .sheet(item: $monitorSheet) { sheet in
            switch sheet {
            case .rule(let rule): FinanceMonitorRuleEditor(monitor: monitor, initial: rule)
            case .event(let event): FinanceMonitorEventView(monitor: monitor, event: event)
            }
        }
        .confirmationDialog("将\(item.displayName)移出自选？", isPresented: $removing, titleVisibility: .visible) {
            Button("移出自选", role: .destructive) {
                Task {
                    do { try await store.remove(item); dismiss() }
                    catch is CancellationError { }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: {
            if !monitor.rules(for: item).isEmpty { Text("已设置的价格监控仍会继续，可在金融数据设置的监控管理中管理。") }
        }
    }
    private func detailRow(_ title: String, id: String, key: String) -> some View {
        LabeledContent(title, value: ReferenceFormatting.number(store.value(item.quoteID + id, key))).hakoFormRow()
    }
}
