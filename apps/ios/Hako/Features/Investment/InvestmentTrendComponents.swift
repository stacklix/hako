import SwiftUI

enum InvestmentTrendStyle {
    static let curve = InvestmentBalanceStyle.equity
    static let benchmark = HakoStyle.adaptive(0xad7725, 0xe6b968)
    static func tint(_ value: Decimal?) -> Color {
        guard let value, value != 0 else { return .secondary }
        return value > 0 ? HakoStyle.adaptive(0x147557, 0x76cbae) : HakoStyle.adaptive(0xaa3846, 0xf78891)
    }
    static func tile(_ value: Decimal) -> Color {
        value > 0 ? HakoStyle.adaptive(0x207555, 0x265440) : HakoStyle.adaptive(0xb74855, 0x68333e)
    }
    static func category(_ index: Int) -> Color {
        let colors: [Color] = [curve, HakoStyle.adaptive(0x7861c4, 0xb5a0ff), HakoStyle.adaptive(0x9b681e, 0xd7a65e),
                               InvestmentBalanceStyle.asset, HakoStyle.adaptive(0x3978a2, 0x86bce0)]
        return colors[index % colors.count]
    }
}

struct InvestmentChartTabs<Option: Hashable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    var body: some View {
        HStack(spacing: 14) {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    Text(label(option)).font(.caption.weight(selection == option ? .semibold : .regular))
                        .foregroundStyle(selection == option ? InvestmentBalanceStyle.accent : Color.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(selection == option ? InvestmentBalanceStyle.summary : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selection == option ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

struct InvestmentPerformanceTreemap: View {
    private struct Item {
        let id: String
        let name: String
        let gain: Decimal?
    }

    private let details: [Item]
    private let currency: InvestmentCurrency
    private let start: Date?
    private let end: Date
    private let overview: Bool
    @State private var selectedID: String?

    init(details: [InvestmentPerformanceDetail], currency: InvestmentCurrency, start: Date, end: Date, overview: Bool) {
        self.details = details.map { Item(id: $0.id, name: $0.name, gain: $0.periodGain) }
        self.currency = currency
        self.start = start
        self.end = end
        self.overview = overview
    }

    init(allocation: [InvestmentAllocationItem], currency: InvestmentCurrency, day: Date) {
        details = allocation.map { Item(id: $0.id, name: $0.name, gain: $0.gain) }
        self.currency = currency
        start = nil
        end = day
        overview = false
    }

    private var gainLabel: String { start == nil ? "累计盈亏" : "区间盈亏" }
    private var values: [(String, Decimal)] { details.compactMap { detail in detail.gain.map { (detail.id, $0) } } }
    private var selected: Item? {
        if let selectedID, let item = details.first(where: { $0.id == selectedID }),
           let gain = item.gain, gain != 0 { return item }
        return details.filter { ($0.gain ?? 0) != 0 }.max { abs($0.gain ?? 0) < abs($1.gain ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let start {
                Divider()
                Text(overview ? "区间账户盈亏" : "区间标的盈亏").font(.headline)
                Text(InvestmentText.date(start) + " — " + InvestmentText.date(end)).font(.caption2).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("累计盈亏热力图").font(.headline)
                    Spacer(minLength: 6)
                    Text(InvestmentText.date(end)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if values.contains(where: { $0.1 != 0 }) {
                GeometryReader { geometry in
                    let rectangles = InvestmentProfitRectangle.layout(values, width: Double(geometry.size.width), height: Double(geometry.size.height))
                    ZStack(alignment: .topLeading) {
                        ForEach(rectangles, id: \.id) { rectangle in
                            tile(rectangle).frame(width: CGFloat(max(0, rectangle.width - 2)), height: CGFloat(max(0, rectangle.height - 2)))
                                .offset(x: CGFloat(rectangle.x + 1), y: CGFloat(rectangle.y + 1))
                        }
                    }
                }.frame(height: 224)
                    .clipShape(RoundedRectangle(cornerRadius: start == nil ? 7 : 0))
            } else { Text(start == nil ? "暂无可展示的累计盈亏。" : "所选区间暂无可用盈亏。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100) }
            HStack(spacing: 12) {
                key("盈利", color: InvestmentTrendStyle.tint(1)); key("亏损", color: InvestmentTrendStyle.tint(-1))
                Spacer(minLength: 0)
                Text("面积按盈亏金额绝对值").font(.caption2).foregroundStyle(.secondary)
            }
            if let selected {
                Text(selected.name + " · " + gainLabel + " " + InvestmentText.money(selected.gain, currency, signed: true))
                    .font(.caption).foregroundStyle(InvestmentTrendStyle.tint(selected.gain)).monospacedDigit()
            }
            let zero = details.filter { $0.gain == 0 }.map(\.name)
            if start != nil, !zero.isEmpty { Text("本区间无盈亏：" + zero.joined(separator: "、")).font(.caption2).foregroundStyle(.secondary) }
            if details.contains(where: { $0.gain == nil }) {
                Text(start == nil ? "估值不完整的标的未计入面积。" : "部分项目缺少区间起点或期末估值，未计入面积。").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(.top, start == nil ? 0 : 5)
    }

    private func tile(_ rectangle: InvestmentProfitRectangle) -> some View {
        let name = details.first { $0.id == rectangle.id }?.name ?? ""
        let small = rectangle.width < 66 || rectangle.height < 38
        return Button { selectedID = rectangle.id } label: {
            VStack(spacing: 3) {
                Text(name).font(small ? .caption2 : .caption).lineLimit(1).truncationMode(.tail)
                if !small {
                    Text(InvestmentText.money(rectangle.amount, currency, signed: true)).font(.caption).monospacedDigit().lineLimit(1)
                }
            }.padding(5).frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(HakoStyle.adaptive(0xffffff, 0xf2f2f4)).background(InvestmentTrendStyle.tile(rectangle.amount))
                .overlay { if selectedID == rectangle.id { Rectangle().strokeBorder(Color.white, lineWidth: 2).padding(2) } }
                .clipped().contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .ignore)
            .accessibilityLabel(name + "，" + gainLabel + " " + InvestmentText.money(rectangle.amount, currency, signed: true))
            .accessibilityAddTraits(selectedID == rectangle.id ? .isSelected : [])
    }

    private func key(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7); Text(title).font(.caption2).foregroundStyle(.secondary) }
    }
}
