import Charts
import SwiftUI

struct InvestmentAccountAnalysis<Row: InvestmentAllocationRow>: View {
    let rows: [Row]
    let day: Date
    private let currency: InvestmentCurrency
    private let overview: Bool
    private let totals: InvestmentAllocationTotals

    init(rows: [Row], day: Date, accountCurrency: InvestmentCurrency? = nil) {
        self.rows = rows
        self.day = day
        currency = accountCurrency ?? .cny
        overview = accountCurrency == nil
        let sums = InvestmentAllocationTotals(rows)
        totals = sums
        _showsLosses = State(initialValue: accountCurrency != nil && sums.profits == 0 && (sums.losses ?? 0) > 0)
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsLosses = false
    @State private var selectedID: Row.ID?

    private var assets: [Row] { rows.filter { ($0.value ?? 0) > 0 } }
    private var gains: [Row] { rows.filter { ($0.gainWeight(losses: showsLosses) ?? 0) > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(overview ? "账户资产与盈亏" : "持仓资产与盈亏").font(.headline)
                Spacer(minLength: 6)
                Text(InvestmentText.date(day)).font(.caption2).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text(overview ? "暂无账户" : "暂无持仓或现金").font(.subheadline).foregroundStyle(.secondary)
            } else {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 16) { charts; legend }
                } else {
                    HStack(alignment: overview ? .center : .top, spacing: 14) { charts.frame(width: 112); legend }
                }
                Text(overview ? "统一折合人民币，饼图按所选金额计算占比。" : "累计盈亏含已清仓标的。盈利和亏损分别计算占比。")
                    .font(.caption2).foregroundStyle(.secondary)
                if rows.contains(where: { ($0.value ?? 0) < 0 }) {
                    Text("负值资产未计入资产占比。").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: rows.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
    }

    private var charts: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                Text(overview ? "资产占比" : "投资总额占比").font(.caption.weight(.medium))
                Text("当前资产 · " + currency.rawValue).font(.caption2).foregroundStyle(.secondary).frame(minHeight: 30)
                pie(assets, incomplete: totals.assets == nil, losses: nil)
            }
            VStack(spacing: 8) {
                Text("盈亏占比").font(.caption.weight(.medium))
                gainSwitch
                pie(gains, incomplete: totals.profits == nil, losses: showsLosses)
            }
        }
    }

    private var gainSwitch: some View {
        HStack(spacing: 2) {
            mode("盈利", losses: false)
            mode("亏损", losses: true)
        }
        .padding(2).background(HakoStyle.adaptive(0xeeedf2, 0x2d2c32), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain).accessibilityLabel("盈亏饼图显示方式")
    }

    private func mode(_ title: String, losses: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { showsLosses = losses }
        } label: {
            Text(title).font(.caption.weight(showsLosses == losses ? .semibold : .regular))
                .foregroundStyle(showsLosses == losses ? InvestmentBalanceStyle.accent : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(showsLosses == losses ? InvestmentBalanceStyle.summary : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(showsLosses == losses ? .isSelected : [])
            .accessibilityHint("仅切换盈亏饼图，明细保持不变")
    }

    @ViewBuilder private func pie(_ items: [Row], incomplete: Bool,
                                  losses: Bool?) -> some View {
        if incomplete {
            Text("估值不完整").font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 112)
        } else if items.isEmpty {
            Text(losses == nil ? "暂无正值资产" : losses == true ? "暂无亏损" : "暂无盈利")
                .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 112)
        } else {
            let hasSelection = items.contains { $0.id == selectedID }
            Chart(items) { row in
                let amount = losses == nil ? row.value : row.gainWeight(losses: losses == true)
                let highlighted = !hasSelection || selectedID == row.id
                SectorMark(angle: .value("金额", NSDecimalNumber(decimal: amount ?? 0).doubleValue),
                           innerRadius: .ratio(0.65), outerRadius: .ratio(highlighted ? 1 : 0.92))
                    .foregroundStyle(color(row)).opacity(highlighted ? 1 : 0.25)
                    .accessibilityLabel(row.name)
                    .accessibilityValue(InvestmentText.money(amount, currency))
            }
            .chartLegend(.hidden).frame(height: 112)
            .accessibilityLabel(losses == nil ? "资产占比" : losses == true ? "累计亏损占比" : "累计盈利占比")
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedID = selectedID == row.id ? nil : row.id
                        if !overview, selectedID != nil, let gain = row.gain, gain != 0 {
                            showsLosses = gain < 0
                        }
                    }
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(color(row)).frame(width: 7, height: 7).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.name + (row.isArchived ? " · 已归档" : ""))
                                .font(.caption.weight(selectedID == row.id ? .semibold : .regular))
                                .foregroundStyle(selectedID == row.id ? InvestmentBalanceStyle.accent : Color.primary)
                            Text("资产 " + InvestmentText.money(row.value, currency) + " · " + assetShare(row))
                                .foregroundStyle(.secondary)
                            Text(gainDescription(row))
                                .foregroundStyle(InvestmentTrendStyle.tint(row.gain))
                        }.font(.caption2).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 9).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selectedID == row.id ? .isSelected : [])
                    .accessibilityHint(selectedID == row.id ? "再次点击取消高亮" : "高亮饼图中的对应扇区")
                if row.id != rows.last?.id { Divider() }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func assetShare(_ row: Row) -> String {
        guard let value = row.value, value >= 0, let assetTotal = totals.assets, assetTotal > 0 else { return "—" }
        return (value / assetTotal).formatted(.percent.precision(.fractionLength(1)))
    }

    private func gainDescription(_ row: Row) -> String {
        let amount = InvestmentText.money(row.gain, currency, signed: true)
        if overview { return "盈亏 " + amount + " · " + InvestmentText.percent(row.gainRate) }
        guard let gain = row.gain, let share = totals.gainShare(gain) else { return "盈亏 " + amount }
        let label = gain < 0 ? "亏损 " : "盈利 "
        return label + amount + " · " + share.formatted(.percent.precision(.fractionLength(1)))
    }

    private func color(_ row: Row) -> Color {
        let extra = [HakoStyle.adaptive(0x637cb5, 0x849bdf), HakoStyle.adaptive(0x8b72ad, 0xa28dc9),
                     HakoStyle.adaptive(0x9c824b, 0xcfb181)]
        let index = row.colorIndex % 8
        return index < 5 ? InvestmentTrendStyle.category(index) : extra[index - 5]
    }
}
