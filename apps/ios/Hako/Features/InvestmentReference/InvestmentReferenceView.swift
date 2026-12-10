import Charts
import SwiftUI

struct InvestmentReferenceView: View {
    private enum Tab: String, CaseIterable {
        case home = "概览", market = "市场", watch = "自选", calendar = "日历"
        var icon: String {
            switch self { case .home: "chart.line.uptrend.xyaxis"; case .market: "chart.bar.xaxis"; case .watch: "star"; case .calendar: "calendar" }
        }
    }
    @StateObject private var store = InvestmentReferenceStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Tab.home
    @State private var market = "A"
    @State private var showsSettings = false
    @State private var showsAdd = false
    @State private var selected: ReferenceWatch?
    @State private var history: ReferenceHistory?
    @State private var moreIndices = false
    @State private var watchMarket = "全部"
    @State private var relatedOnly = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("投资参考").font(.system(size: 28, weight: .bold)).tracking(-0.7)
                Spacer()
                if store.isLoading { ProgressView().accessibilityLabel("正在更新投资参考") }
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            ReferenceScreen {
                if let issue = store.storageError { Text(issue).font(.caption).foregroundStyle(.red) }
                switch tab {
                case .home: home
                case .market: markets
                case .watch: watches
                case .calendar: calendar
                }
            }.refreshable { await refresh(force: true) }
        }
        .background(HakoStyle.background)
        .safeAreaInset(edge: .bottom, spacing: 0) { tabs }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(HakoStyle.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("投资参考设置")
            }
        }
        .sheet(isPresented: $showsSettings) { ReferenceSettingsView(store: store) }
        .sheet(isPresented: $showsAdd) { ReferenceAddStockView(store: store) }
        .sheet(item: $selected) { ReferenceStockDetail(store: store, item: $0) }
        .sheet(item: $history) { ReferenceHistoryDetail(store: store, item: $0) }
        .task(id: "\(tab.rawValue)|\(market)|\(scenePhase == .active)|\(store.scopeKey)") {
            if scenePhase == .active { await refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: HakoTokenVault.didSave)) { _ in
            store.credentialsChanged(); Task { await refresh(force: true) }
        }
        .onChange(of: store.watch) { _, _ in
            Task { if tab == .watch { await store.refreshWatch() }; if tab == .calendar { await store.refreshCalendar() } }
        }
        .alert("操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }

    private func refresh(force: Bool = false) async {
        switch tab {
        case .home: await store.refreshHome(force: force)
        case .market: await store.refreshMarket(market, force: force)
        case .watch: await store.refreshWatch(force: force)
        case .calendar: await store.refreshCalendar(force: force)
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
            heading("A 股指数")
            indexGrid(Array(ReferenceIndex.china.prefix(moreIndices ? 7 : 4)))
            Button(moreIndices ? "收起更多指数" : "更多指数 · 科创50 / 中证500 / 中证1000") { moreIndices.toggle() }
                .font(.caption).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            heading("美股指数")
            indexGrid(ReferenceIndex.usa)
            heading("常用数据")
            VStack(spacing: 12) {
                treasuryRow(china: true)
                treasuryRow()
                metric("国际现货黄金", id: "gold", field: "close", unit: "", kind: "USD / 金衡盎司", change: store.value("gold", "percent_change"), target: .gold)
                metric("美元 / 在岸人民币", id: "USD/CNY", field: "rate", unit: "", kind: "CNY / USD", digits: 4, target: .exchangeRate)
                metric("VIX 波动率", id: "vix", field: "close", unit: "", kind: "日终波动率指数", change: store.value("vix", "pct_change"), target: .vix)
                metric("上海黄金 Au99.99", id: "domesticGold", field: "close", unit: "", kind: "人民币 / 克 · 日终", target: .domesticGold)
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
                        HStack(spacing: 4) {
                            ForEach(store.indexReturns[index.id] ?? ReferenceIndexReturn.periods.map { .init(months: $0.0, label: $0.1, value: nil) }) { period in
                                VStack(spacing: 4) {
                                    Text(period.label).font(.caption2).foregroundStyle(.secondary)
                                    Text(ReferenceFormatting.number(period.value, signed: true) + (period.value == nil ? "" : "%"))
                                        .font(.caption2.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
                                        .foregroundStyle(period.value == nil || period.value == 0 ? Color.secondary : period.value! > 0 ? Color.red : Color.green)
                                }.frame(maxWidth: .infinity)
                            }
                        }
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
            HStack { Text(china ? "中国国债" : "美国国债").font(.subheadline.weight(.medium)); Spacer(); Text(china ? "到期收益率" : "日终收益率").font(.caption).foregroundStyle(.secondary) }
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
            .foregroundStyle(value == nil || value == 0 ? Color.secondary : value! > 0 ? Color.red : Color.green)
    }
    private func heading(_ text: String) -> some View { Text(text).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6) }
    private func dataRow(_ title: String, value: String) -> some View {
        HStack(alignment: .top) { Text(title).font(.subheadline); Spacer(minLength: 12); Text(value).font(.subheadline).monospacedDigit().multilineTextAlignment(.trailing) }
    }

    private func turnoverRow(_ id: String) -> some View {
        let target = ReferenceHistory.turnover(id)
        return Button { history = target } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    dataRow(target.title, value: ReferenceFormatting.number(store.value(id, "amount")) + " 亿元")
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                source(id)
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
                    turnoverRow("marketSH")
                    Divider().padding(.vertical, 8)
                    turnoverRow("marketSZ")
                    Divider().padding(.vertical, 8)
                    dataRow("沪市融资融券余额", value: ReferenceFormatting.number(store.value("margin", "rzrqye").map { $0 / 1e8 }) + " 亿元")
                    source("margin")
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

    private var watches: some View {
        Group {
            HStack {
                Picker("自选分组", selection: $watchMarket) { Text("全部").tag("全部"); Text("A 股").tag("A"); Text("美股").tag("US") }.pickerStyle(.segmented)
                Button { showsAdd = true } label: { Image(systemName: "plus") }.frame(minWidth: 44, minHeight: 44).accessibilityLabel("添加自选股票")
            }
            let items = store.watch.filter { watchMarket == "全部" || $0.market == watchMarket }
            if items.isEmpty { ContentUnavailableView("还没有自选股票", systemImage: "star", description: Text("从 A 股或美股目录搜索，添加你想关注的公司。")) }
            ForEach(items) { item in
                Button { selected = item } label: {
                    ReferenceCard {
                        HStack {
                            ReferenceTitle(item.name, subtitle: item.symbol + " · " + item.currency)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(ReferenceFormatting.number(store.value(item.quoteID, "close"))).monospacedDigit()
                                if item.market == "US" { delta(store.value(item.quoteID, "percent_change")) }
                            }
                            ReferenceChevron()
                        }
                        source(item.quoteID, zone: item.market == "A" ? "北京时间" : "美东日期")
                    }
                }.buttonStyle(.plain)
            }
            Text("自选与观察笔记保存在本机，按当前 Hako 账号隔离；报价共用金融 API Token。")
                .font(.caption).foregroundStyle(.secondary)
        }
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
    var body: some View {
        SettingsSheet(title: "投资参考设置") {
            Form {
                Section("本地数据") {
                    Button { caches = true } label: {
                        HStack { Label("缓存管理", systemImage: "internaldrive"); Spacer(); Text("\(store.snapshots.count)项").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                    }.hakoFormRow()
                    Text("单项行情只缓存最新一条，按有效期更新。历史走势独立长期保存，只补充新增日期。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                }
                Section("行情凭据") {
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
                    Text("刷新失败保留上次成功数据并标记缓存。自选与笔记在当前设备保存，尚未跨设备同步。")
                        .font(.subheadline).hakoFormRow()
                }
            }
        }.sheet(isPresented: $credentials) { HakoTokensView() }
            .sheet(isPresented: $caches) { ReferenceCacheManagementView(store: store) }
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
                    Text("仅管理当前账号在本机的缓存。状态只保留最新值或当前批次，短期有效；重启时不读取已过期状态。历史走势长期保存并增量更新。清理后再次查看会重新下载。")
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
                LabeledContent("保存方式", value: ReferenceCacheIdentity.isHistory(id) ? "长期历史 · 增量更新" : "短期状态 · 覆盖更新").hakoFormRow()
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
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var market = "A"
    @State private var results: [ReferenceCandidate] = []
    @State private var searching = false
    @State private var error: String?
    var body: some View {
        SettingsSheet(title: "添加自选") {
            Form {
                Section {
                    Picker("股票市场", selection: $market) { Text("A 股").tag("A"); Text("美股").tag("US") }.hakoFormRow()
                    ReferenceField("名称或股票代码", text: $query)
                }
                Section("搜索结果") {
                    if searching { ProgressView("正在查询目录…").hakoFormRow() }
                    if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                    ForEach(results) { asset in
                        Button {
                            do { try store.add(asset); dismiss() } catch { self.error = error.localizedDescription }
                        } label: { ReferenceTitle(asset.name, subtitle: asset.symbol + " · " + asset.market) }.hakoFormRow()
                    }
                    if !query.isEmpty && !searching && results.isEmpty && error == nil { Text("未找到对应市场的股票").foregroundStyle(.secondary).hakoFormRow() }
                }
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
    @State private var range = ReferenceHistoryRange.year
    @State private var selectedDate: Date?
    @State private var series = ReferenceHistorySeries.empty
    @State private var preparing = false
    private var query: ReferenceRequest { item.request() }
    private var points: [ReferenceHistoryPoint] { series.points }
    private struct PreparationKey: Hashable {
        let scope: String
        let id: String
        let fetchedAt: Date?
        let range: ReferenceHistoryRange
    }
    private var preparationKey: PreparationKey {
        .init(scope: store.scopeKey, id: item.id, fetchedAt: store.snapshots[query.id]?.fetchedAt, range: range)
    }
    private var focused: ReferenceHistoryPoint? {
        guard let selectedDate else { return points.last }
        return points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    var body: some View {
        SettingsSheet(title: item.title) {
            Form {
                Section("历史走势 · " + item.unit) {
                    Picker("时间范围", selection: $range) {
                        ForEach(item.ranges) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).hakoFormRow()
                    if let point = focused {
                        historyReadout(point).hakoFormRow()
                    }
                    if points.isEmpty {
                        if preparing || store.loading.contains(query.id) { ProgressView("正在准备历史数据").hakoFormRow() }
                        else { Text("所选范围暂无有效历史数据").foregroundStyle(.secondary).hakoFormRow() }
                    } else {
                        historyChart.hakoFormRow()
                        VStack(alignment: .leading, spacing: 6) {
                            Text("拖动选择日期").font(.caption).foregroundStyle(.secondary)
                            Slider(value: selectionIndex, in: 0...Double(max(points.count - 1, 1)), step: 1, onEditingChanged: { editing in
                                if editing && selectedDate == nil { selectedDate = points.last?.date }
                            }) { Text("选择历史日期") }
                                .disabled(points.count < 2)
                                .accessibilityValue(focused.map { ReferenceFormatting.date($0.period) + "，" + ReferenceFormatting.number($0.value, digits: item.digits) + item.unit } ?? "暂无数据")
                        }.hakoFormRow()
                        Text("点击或拖动曲线选点，查看最新值相比该点的涨跌幅。范围按最新数据日期回溯，缺失值不补零。")
                            .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                        if let first = points.first, let last = points.last {
                            Text(ReferenceFormatting.date(first.period) + " 至 " + ReferenceFormatting.date(last.period) + " · \(points.count)条" + (item.monthly ? "月度数据" : "数据"))
                                .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                        }
                    }
                    Text(store.status(query.id, timeZone: item.zone.isEmpty ? nil : item.zone))
                        .font(.caption).foregroundStyle(store.errors[query.id] == nil ? Color.secondary : Color.orange).hakoFormRow()
                    if item.base.id == "newLoans" {
                        Text("按统计月份绘图，只使用已公布的新增人民币贷款；预测值及前值不计入。")
                            .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    }
                    if item.base.vendor == .twelve {
                        Text("按接口日线日期展示。首页显示当前报价，历史图展示日线收盘值；当天数据可能尚未收盘。")
                            .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    }
                    if store.errors[query.id] != nil {
                        Button("重新获取历史数据") { Task { await load(force: true) } }.hakoFormRow()
                    }
                }
                if !points.isEmpty {
                    Section("历史数值 · " + item.unit) {
                        ForEach(series.recent) { point in
                            LabeledContent(ReferenceFormatting.date(point.period), value: ReferenceFormatting.number(point.value, digits: item.digits)).hakoFormRow()
                        }
                        if points.count > 60 { Text("列出最近60条，图表包含所选范围全部有效数据。")
                            .font(.caption).foregroundStyle(.secondary).hakoFormRow() }
                    }
                }
            }.refreshable { await load(force: true) }
        }
        .task(id: store.scopeKey) { await load() }
        .task(id: preparationKey) { await prepareSeries() }
        .onChange(of: range) { _, _ in selectedDate = nil }
        .onReceive(NotificationCenter.default.publisher(for: HakoTokenVault.didSave)) { _ in Task { await load(force: true) } }
    }
    private func load(force: Bool = false) async { await store.refresh([query], force: force) }
    private var selectionIndex: Binding<Double> {
        Binding(get: {
            guard let point = focused, let index = points.firstIndex(where: { $0.id == point.id }) else { return Double(max(points.count - 1, 0)) }
            return Double(index)
        }, set: { value in
            let index = Int(value.rounded())
            if points.indices.contains(index) { selectedDate = points[index].date }
        })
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
                if selectedDate != nil, let latest = points.last {
                    let change = ReferenceHistoryComparison.percentage(latest: latest.value, selected: point.value)
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("最新较该点").font(.caption).foregroundStyle(.secondary)
                        Text(ReferenceFormatting.number(change, signed: true) + (change == nil ? "" : "%"))
                            .font(.title2.weight(.medium)).monospacedDigit().lineLimit(1)
                            .foregroundStyle(change == nil || change == 0 ? Color.secondary : change! > 0 ? Color.red : Color.green)
                    }
                }
            }
            if selectedDate != nil, let latest = points.last {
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
        let result = await Task.detached(priority: .userInitiated) {
            ReferenceHistorySeries.prepare(item, snapshot: snapshot, range: range)
        }.value
        guard !Task.isCancelled, key == preparationKey else { return }
        series = result; preparing = false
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
            if selectedDate != nil, let point = focused {
                RuleMark(x: .value("选中日期", point.date)).foregroundStyle(.secondary)
                PointMark(x: .value("选中日期", point.date), y: .value(item.unit, point.value)).foregroundStyle(.blue)
            }
        }
        .chartYScale(domain: .automatic(includesZero: item.bars))
        .chartXSelection(value: $selectedDate)
        .chartGesture { proxy in
            DragGesture(minimumDistance: 0)
                .onChanged { value in proxy.selectXValue(at: value.location.x) }
        }
        .frame(height: 230)
        .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
        .accessibilityLabel(item.title + "历史走势，单位" + item.unit)
    }
}

struct ReferenceStockDetail: View {
    @ObservedObject var store: InvestmentReferenceStore
    let item: ReferenceWatch
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var target = ""
    @State private var error: String?
    @State private var saved = false
    @State private var removing = false
    private var changed: Bool {
        let current = store.watch.first { $0.id == item.id } ?? item
        return current.note != note || current.target != target
    }
    var body: some View {
        SettingsSheet(title: item.name, hasChanges: changed, saveEnabled: changed, onSave: save, saveAccessibilityLabel: "保存观察笔记") {
            Form {
                Section(item.symbol + " · " + item.currency) {
                    Text(ReferenceFormatting.number(store.value(item.quoteID, "close"))).font(.largeTitle.weight(.semibold)).monospacedDigit().hakoFormRow()
                    Text(store.status(item.quoteID, timeZone: item.market == "A" ? "北京时间" : "美东日期")).font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    if item.market == "US", let percent = store.value(item.quoteID, "percent_change") {
                        LabeledContent("涨跌幅", value: ReferenceFormatting.number(percent, signed: true) + "%").hakoFormRow()
                    }
                }
                Section("近期走势") {
                    let points = chartPoints
                    if points.isEmpty { Text("暂无有效历史价格").foregroundStyle(.secondary).hakoFormRow() }
                    else {
                        Chart(points) { point in LineMark(x: .value("日期", point.date), y: .value("价格", point.price)) }
                            .chartYScale(domain: .automatic(includesZero: false)).frame(height: 180)
                            .accessibilityLabel("\(item.name)近期价格，币种\(item.currency)").hakoFormRow()
                    }
                    Text(store.status(item.history.id) + "；当日数据可能为盘中暂估。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                }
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
                } else {
                    Section { Text("当前渠道未开放通用美股基本面权限，先展示报价与历史走势。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow() }
                }
                Section("我的观察") {
                    ReferenceField("观察价 · " + item.currency, text: $target, keyboard: .decimalPad)
                    ReferenceField("关注理由", text: $note, axis: .vertical)
                    if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                    if saved { Text("观察已保存到本机").foregroundStyle(.secondary).hakoFormRow() }
                }
                Section { Button("移出自选", role: .destructive) { removing = true }.hakoFormRow() }
            }.refreshable { await store.refreshDetail(item, force: true) }
        }
        .task { let current = store.watch.first { $0.id == item.id } ?? item; note = current.note; target = current.target; await store.refreshDetail(item) }
        .confirmationDialog("将\(item.name)移出自选？", isPresented: $removing, titleVisibility: .visible) {
            Button("移出自选", role: .destructive) { do { try store.remove(item.id); dismiss() } catch { self.error = error.localizedDescription } }
        }
    }
    private func detailRow(_ title: String, id: String, key: String) -> some View {
        LabeledContent(title, value: ReferenceFormatting.number(store.value(item.quoteID + id, key))).hakoFormRow()
    }
    private func save() {
        do { try store.observe(item.id, note: note, target: target); saved = true; error = nil }
        catch { self.error = error.localizedDescription }
    }
    private struct Point: Identifiable { let date: Date; let price: Double; var id: Date { date } }
    private var chartPoints: [Point] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = item.market == "A" ? "yyyyMMdd" : "yyyy-MM-dd"
        let rows = store.snapshots[item.history.id]?.rows ?? []
        return rows.compactMap { row -> Point? in
            guard let text = row[item.history.dateField]?.text, let date = f.date(from: text), let price = row["close"]?.number, price > 0 else { return nil }
            return Point(date: date, price: price)
        }.sorted { $0.date < $1.date }
    }
}
