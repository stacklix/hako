import SwiftUI

struct CyclePercentage: View {
    let value: Double?
    var body: some View {
        Text(ReferenceFormatting.number(value, signed: true) + (value == nil ? "" : "%"))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
            .foregroundStyle((value ?? 0) > 0 ? Color.green : (value ?? 0) < 0 ? Color.red : Color.secondary)
    }
}

struct CycleSummaryLine: View {
    let cycle: ReferenceCycle
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Text("高点回撤").foregroundStyle(.secondary)
                CyclePercentage(value: cycle.drawdown).fontWeight(.semibold)
                Spacer(minLength: 4)
                Text("低点反弹").foregroundStyle(.secondary)
                CyclePercentage(value: cycle.rebound).fontWeight(.semibold)
            }.fixedSize(horizontal: true, vertical: false)
            HStack {
                VStack { Text("高点回撤"); CyclePercentage(value: cycle.drawdown) }
                Spacer()
                VStack { Text("低点反弹"); CyclePercentage(value: cycle.rebound) }
            }
        }.font(.caption).frame(maxWidth: .infinity).contentShape(Rectangle())
    }
}

struct CycleSparkline: View {
    let cycle: ReferenceCycle
    var body: some View {
        Canvas { context, size in
            let span = cycle.latest.date.timeIntervalSince(cycle.first.date)
            let height = cycle.high.value - cycle.low.value
            func xy(_ p: ReferenceHistoryPoint) -> CGPoint {
                let x = span > 0 ? p.date.timeIntervalSince(cycle.first.date) / span : 0.5
                let y = height > 0 ? (cycle.high.value - p.value) / height : 0.5
                return CGPoint(x: 3 + x * max(0, size.width - 6), y: 3 + y * (size.height - 6))
            }
            var line = Path()
            line.addLines(cycle.spark.map(xy))
            context.stroke(line, with: .color(HakoStyle.link), lineWidth: 1.3)
            for point in [cycle.high, cycle.low] {
                let p = xy(point)
                let dot = Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
                context.fill(dot, with: .color(height == 0 ? .secondary : point == cycle.high ? .red : .green))
            }
        }.accessibilityHidden(true)
    }
}

struct CyclePosition: View {
    let percent: Double?
    var body: some View {
        HStack(spacing: 7) {
            if let percent {
                GeometryReader { proxy in
                    let width = max(0, proxy.size.width - 8) * percent / 100
                    ZStack(alignment: .leading) {
                        Capsule().fill(HakoStyle.line).frame(height: 4)
                        Capsule().fill(HakoStyle.link.opacity(0.45)).frame(width: width + 4, height: 4)
                        Circle().fill(HakoStyle.link).frame(width: 8, height: 8).offset(x: width)
                    }
                }.frame(height: 8)
            }
            Text(ReferenceFormatting.number(percent, digits: 1) + (percent == nil ? "" : "%"))
                .monospacedDigit().fixedSize()
        }.accessibilityElement(children: .combine)
    }
}

struct StockRangePicker: View {
    let title: String
    let options: [ReferenceHistoryRange]
    @Binding var selection: ReferenceHistoryRange

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options) { Text($0.rawValue).tag($0) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(selection.rawValue)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(HakoStyle.link)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(HakoStyle.link.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel(title).accessibilityValue(selection.rawValue)
        }.hakoFormRow()
    }
}

struct CycleMetric: View {
    let top: Bool
    let cycle: ReferenceCycle

    var body: some View {
        let point = top ? cycle.high : cycle.low
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Circle().fill(top ? Color.red : Color.green).frame(width: 7, height: 7)
                Text(top ? "高点" : "低点").foregroundStyle(.secondary)
            }.font(.caption)
            let days = ReferenceCycleArchive.calendar.dateComponents([.day], from: point.date, to: cycle.latest.date).day ?? 0
            Text(ReferenceFormatting.number(point.value)).font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(ReferenceFormatting.date(point.period)).font(.caption).foregroundStyle(.secondary)
            Text(days == 0 ? "最新收盘" : "距最新 \(days) 天").font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(top ? "回撤" : "反弹").font(.caption).fixedSize()
                    .foregroundStyle(.secondary)
                CyclePercentage(value: top ? cycle.drawdown : cycle.rebound).fontWeight(.semibold)
            }.font(.subheadline)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

struct ReferenceReturnPeriods: View {
    var values: [ReferenceIndexReturn]?
    var body: some View {
        HStack(spacing: 0) {
            ForEach(values ?? ReferenceIndexReturn.periods.map { .init(range: $0, value: nil) }) { period in
                VStack(spacing: 4) {
                    Text(period.label).font(.caption2).foregroundStyle(.secondary)
                    Text(ReferenceFormatting.number(period.value, signed: true) + (period.value == nil ? "" : "%"))
                        .font(.caption2.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
                        .foregroundStyle(period.value == nil || period.value == 0 ? Color.secondary : period.value! > 0 ? Color.green : Color.red)
                }.frame(maxWidth: .infinity)
            }
        }.padding(.horizontal, 2)
    }
}

struct ReferenceScreen<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }.padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .top)
        }.background(HakoStyle.background)
    }
}
struct ReferenceCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) { content }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(15).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
    }
}
struct ReferenceTitle: View {
    let title: String
    var subtitle = ""
    init(_ title: String, subtitle: String = "") { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
struct ReferenceChevron: View {
    var body: some View { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
}
struct ReferencePageRow: View {
    let title: String
    let symbol: String
    var subtitle = ""
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
            ReferenceTitle(title, subtitle: subtitle); Spacer(minLength: 0); ReferenceChevron()
        }.frame(minHeight: 44).contentShape(Rectangle())
    }
}
struct ReferenceField: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    @Binding var text: String
    var axis: Axis = .horizontal
    var keyboard: UIKeyboardType = .default
    @FocusState private var focused: Bool
    init(_ title: String, text: Binding<String>, axis: Axis = .horizontal, keyboard: UIKeyboardType = .default) {
        self.title = title; _text = text; self.axis = axis; self.keyboard = keyboard
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            TextField("", text: $text, axis: axis).keyboardType(keyboard).focused($focused).accessibilityLabel(title)
        }.padding(.vertical, 8).hakoFormRow().contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if isEnabled { focused = true } })
    }
}
