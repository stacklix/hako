import SwiftUI

struct InvestmentDailyGainView: View {
    private enum AccountTab: Hashable { case all, account(UUID) }

    @ObservedObject var store: InvestmentStore
    @State private var selection: AccountTab

    init(store: InvestmentStore, initialAccountID: UUID) {
        self.store = store
        _selection = State(initialValue: .account(initialAccountID))
    }

    private var accounts: [InvestmentPresentation.DailyAccountGain] {
        store.presentation.dailyAccountGains.filter { store.showsArchived || !$0.isArchived }
    }
    private var options: [AccountTab] { [.all] + accounts.map { .account($0.id) } }
    private var selected: InvestmentPresentation.DailyAccountGain? {
        guard case .account(let id) = selection else { return nil }
        return accounts.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(InvestmentText.date(store.presentation.day))
                Spacer()
                Text("今日暂估")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 3)
            tabs
            InvestmentScroll {
                if let selected {
                    accountSummary(selected)
                    assetDetails(selected)
                } else {
                    allSummary
                    allAccounts
                }
                Text("今日为盘中暂估，与首页账户当日盈亏一致。按北京时间归属日期；缺少必要估值时显示「—」。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .refreshable { await store.refresh() }
        }
        .background(HakoStyle.background)
        .navigationTitle("当日盈亏")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: options, initial: true) { _, available in
            if !available.contains(selection) { selection = .all }
        }
    }

    private var tabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HakoUnderlineTabs(title: "当日盈亏账户", options: options, selection: $selection) { tab in
                    switch tab {
                    case .all: "全部账户"
                    case .account(let id): accounts.first { $0.id == id }.map {
                        $0.name + ($0.isArchived ? " · 已归档" : "")
                    } ?? "账户"
                    }
                }
                .frame(minWidth: CGFloat(options.count) * 104)
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, tab in proxy.scrollTo(tab, anchor: .center) }
        }
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, 20) }
    }

    private var allSummary: some View {
        InvestmentCard {
            Text("全部账户当日盈亏 · CNY").font(.caption).foregroundStyle(.secondary)
            Text(InvestmentText.money(store.presentation.dailyGain, .cny, signed: true))
                .font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(InvestmentTrendStyle.tint(store.presentation.dailyGain))
            Text("统一折合人民币，包含汇率变动")
                .font(.caption2).foregroundStyle(.secondary)
            if !store.showsArchived && store.presentation.dailyAccountGains.contains(where: \.isArchived) {
                Text("总计包含已归档账户；下方列表按显示设置隐藏。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var allAccounts: some View {
        InvestmentCard {
            sectionHeader("账户明细", detail: "\(accounts.count)个账户")
            ForEach(accounts) { account in
                Button { selection = .account(account.id) } label: {
                    HStack(spacing: 10) {
                        Text(account.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        amount(account.gain, rate: account.rate, currency: account.currency)
                        InvestmentChevron()
                    }.frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if account.id != accounts.last?.id { Divider() }
            }
            if accounts.isEmpty { Text("暂无可显示的账户").font(.caption).foregroundStyle(.secondary) }
            Text("各账户按账户币种显示。点击账户查看标的明细。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func accountSummary(_ account: InvestmentPresentation.DailyAccountGain) -> some View {
        InvestmentCard {
            sectionHeader(account.name + " · 当日盈亏", detail: account.currency.rawValue)
            Text(InvestmentText.money(account.gain, account.currency, signed: true))
                .font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(InvestmentTrendStyle.tint(account.gain))
            Text(InvestmentText.percent(account.rate))
                .font(.subheadline).monospacedDigit().foregroundStyle(InvestmentTrendStyle.tint(account.gain))
            Divider()
            Text("\(account.assets.count)个标的" + (account.gain == nil ? " · 部分估值待补齐" : ""))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func assetDetails(_ account: InvestmentPresentation.DailyAccountGain) -> some View {
        InvestmentCard {
            sectionHeader("标的当日盈亏", detail: "盈亏 / 盈亏率")
            ForEach(account.assets) { asset in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(asset.name).font(.subheadline.weight(.medium))
                        Text([asset.code, asset.kindLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    amount(asset.gain, rate: asset.rate, currency: account.currency)
                }.frame(minHeight: 56).accessibilityElement(children: .combine)
                if asset.id != account.assets.last?.id { Divider() }
            }
            if let cash = account.cashGain, cash != 0 {
                if !account.assets.isEmpty { Divider() }
                HStack {
                    Text("现金收益及余额调整").font(.subheadline)
                    Spacer(minLength: 6)
                    Text(InvestmentText.money(cash, account.currency, signed: true))
                        .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(InvestmentTrendStyle.tint(cash))
                }.frame(minHeight: 44)
            } else if account.assets.isEmpty {
                Text(account.gain == nil ? "账户数据待补齐" : "今日暂无标的盈亏记录")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("按账户币种显示，包含今日已清仓标的。资金转入、转出及买卖本金不计入收益。标的盈亏率以昨日市值加今日买入投入为基数。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func sectionHeader(_ title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer(minLength: 6)
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func amount(_ gain: Decimal?, rate: Decimal?, currency: InvestmentCurrency) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(InvestmentText.money(gain, currency, signed: true)).font(.subheadline.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.75)
            Text(gain == nil ? "估值待补齐" : InvestmentText.percent(rate)).font(.caption)
        }.monospacedDigit().foregroundStyle(InvestmentTrendStyle.tint(gain))
    }
}
