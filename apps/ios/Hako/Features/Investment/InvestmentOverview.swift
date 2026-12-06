import Charts
import SwiftUI

enum InvestmentRange: String, CaseIterable, Identifiable, Sendable {
    case week = "近1周", month = "近1月", quarter = "近3月", half = "近半年", year = "近1年", all = "全部"

    var id: Self { self }
    static let chart: [Self] = [.month, .quarter, .year, .all]
    static let watch: [Self] = [.week, .month, .quarter, .half, .year]

    func start(from date: Date, earliest: Date?) -> Date {
        let calendar = InvestmentBook.calendar
        switch self {
        case .week: return InvestmentBook.addDays(-7, to: date)
        case .month: return calendar.date(byAdding: .month, value: -1, to: date) ?? date
        case .quarter: return calendar.date(byAdding: .month, value: -3, to: date) ?? date
        case .half: return calendar.date(byAdding: .month, value: -6, to: date) ?? date
        case .year: return calendar.date(byAdding: .year, value: -1, to: date) ?? date
        case .all: return earliest ?? date
        }
    }
}

struct InvestmentOverview: View {
    let book: InvestmentBook
    let bookVersion: UUID
    let presentation: InvestmentPresentation
    var showsArchived = false
    var insuranceGainBasis: InvestmentInsuranceGainBasis = .cashValue
    var updateStatus: InvestmentRefreshStatus?
    var isUpdating = false
    var isLoading = false
    var loadError: String?
    var retry: () -> Void = {}
    let openAccount: (UUID) -> Void
    @State private var accountsExpanded = false
    @State private var trendLoading = true
    @State private var calendarLoading = true
    @State private var slowLoading = false

    private var today: Date { InvestmentBook.day() }

    var body: some View {
        InvestmentScroll {
            summary
            InvestmentPerformanceChart(book: book, bookVersion: bookVersion, initialLoading: isLoading,
                                       skeletonAnimated: loadError == nil, onLoadingChange: { trendLoading = $0 })
            InvestmentCard {
                if isLoading {
                    Text("账户资产与盈亏").font(.headline)
                    InvestmentLoadingReadout(animated: loadError == nil).padding(.vertical, 12)
                } else {
                    InvestmentAccountAnalysis(rows: presentation.accountAnalysis.filter { showsArchived || !$0.isArchived },
                                              day: presentation.confirmedDay ?? InvestmentBook.addDays(-1, to: today))
                }
            }
            InvestmentProfitCalendar(book: book, bookVersion: bookVersion, todayEstimate: presentation.dailyGain, initialLoading: isLoading,
                                      skeletonAnimated: loadError == nil, onLoadingChange: { calendarLoading = $0 })
        }
        .task(id: isLoading && loadError == nil) {
            slowLoading = false
            guard isLoading, loadError == nil else { return }
            // A one-shot presentation delay; it never schedules a refresh or API request.
            do { try await Task.sleep(for: .seconds(8)); try Task.checkCancellation() }
            catch { return }
            slowLoading = true
        }
    }

    private var accounts: some View {
        let rows = presentation.dailyAccountGains.filter { showsArchived || !$0.isArchived }
        return VStack(alignment: .leading, spacing: 9) {
            if rows.isEmpty {
                Text("暂无账户").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                Button { openAccount(row.id) } label: {
                    HStack(spacing: 10) {
                        Text(row.name + (row.isArchived ? " · 已归档" : ""))
                            .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(InvestmentText.money(row.gain, row.currency, signed: true))
                                .font(.subheadline.weight(.medium))
                            Text(InvestmentText.percent(row.rate)).font(.caption)
                        }.monospacedDigit().foregroundStyle(InvestmentTrendStyle.tint(row.gain))
                        InvestmentChevron()
                    }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if row.id != rows.last?.id { Divider() }
            }
            Text("按账户币种显示，按折合人民币盈亏从高到低排序。盈亏比例以昨日资产加当日净流入为基数。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var summary: some View {
        let current = presentation.total
        let dayGain = presentation.dailyGain
        let dollars = presentation.dollars
        let historicalGain = presentation.historicalGain(insuranceBasis: insuranceGainBasis)
        let status: InvestmentRefreshStatus? = isLoading ? .init(stage: "读取账本") :
            updateStatus ?? (trendLoading ? .init(stage: "更新投资趋势") : calendarLoading ? .init(stage: "汇总盈亏月历") : nil)
        return InvestmentCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("总资产 · CNY").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    InvestmentLoadingStatus(status: status, isUpdating: isUpdating, failed: isLoading && loadError != nil)
                }
                Text(InvestmentText.money(current?.value, .cny))
                    .font(.title2.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(InvestmentLoadingPlaceholder(isLoading: isLoading, width: 230, height: 25, animated: loadError == nil))
                Text("折合美元 · " + InvestmentText.money(dollars, .usd))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(InvestmentLoadingPlaceholder(isLoading: isLoading, width: 155, height: 10, animated: loadError == nil))
            }
            HStack {
                InvestmentMetric(title: "当日盈亏（暂估）", value: InvestmentText.money(dayGain, .cny, signed: true),
                                 color: InvestmentTrendStyle.tint(dayGain), loading: isLoading, loadingAnimated: loadError == nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 10)
                InvestmentMetric(title: "历史总盈亏", value: InvestmentText.money(historicalGain, .cny, signed: true),
                                 color: InvestmentTrendStyle.tint(historicalGain), loading: isLoading, loadingAnimated: loadError == nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if isLoading {
                Divider()
                if let error = loadError {
                    HStack(alignment: .center, spacing: 12) {
                        Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("重试", action: retry).font(.caption).frame(minHeight: 44)
                    }
                } else if slowLoading {
                    HStack {
                        Text("连接较慢，正在继续读取").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("重新读取", action: retry).font(.caption)
                    }.frame(minHeight: 44)
                } else {
                    HStack {
                        Text("账户当日盈亏").font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                        InvestmentSkeletonLine(width: 48, height: 9)
                        InvestmentChevron()
                    }.frame(minHeight: 44)
                }
            } else if !book.accounts.isEmpty {
                Divider()
                DisclosureGroup(isExpanded: $accountsExpanded) { accounts } label: {
                    HStack {
                        Text("账户当日盈亏").font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                        Text("\(book.visibleAccounts(showArchived: showsArchived).count)个账户").font(.caption).foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.tint(.primary)
            }
            if !isLoading && book.accounts.isEmpty {
                Divider()
                Text("在投资记账设置中添加账户，开始记录资产。")
                    .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
            } else if !isLoading && current == nil {
                Text("部分持仓缺少报价或外币汇率，暂无法汇总。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

}
