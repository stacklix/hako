import Charts
import SwiftUI

private enum MihomoTrendStyle {
    static let download = HakoStyle.adaptive(0x007aff, 0x54a6ff)
    static let upload = HakoStyle.adaptive(0x248a3d, 0x32d74b)
    static let tcp = HakoStyle.adaptive(0x6554c0, 0xb09aff)
    static let udp = HakoStyle.adaptive(0xb6670c, 0xffb85c)
}

struct MihomoTrendView: View {
    let history: MihomoTrendHistory
    @Binding var paused: Bool
    let unavailable: Bool
    @State private var range = MihomoTrendRange.fiveMinutes
    @State private var showsRanges = false
    @State private var selectedTime: Date?
    private var samples: [MihomoTrendSample] { history.visible(range) }
    private var selected: MihomoTrendSample? {
        guard let selectedTime else { return samples.last }
        return samples.min { abs($0.time.timeIntervalSince(selectedTime)) < abs($1.time.timeIntervalSince(selectedTime)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(paused || unavailable ? Color.secondary : MihomoTrendStyle.upload).frame(width: 6, height: 6)
                    Text(paused ? "已暂停" : unavailable ? "连接中断" : samples.isEmpty ? "等待采样" : "实时采样")
                }.font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                rangeMenu
                Button(paused ? "继续" : "暂停") { paused.toggle(); showsRanges = false; selectedTime = nil }
                    .font(.caption).frame(minHeight: 44)
            }.zIndex(30)
            chartCard(traffic: true)
            chartCard(traffic: false)
            HStack(alignment: .firstTextBaseline) {
                Text(selectedTime == nil ? "轻点曲线查看同一时刻" : "查看 \(timeLabel(selected?.time)) 的采样")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                if selectedTime != nil {
                    Button("回到实时") { selectedTime = nil; showsRanges = false }.font(.caption).frame(minHeight: 44)
                }
            }
            Text("仅保留本次打开期间的采样；后台暂停，断线留空。速率按相邻快照计算。")
                .font(.caption2).foregroundStyle(.secondary)
            if let unknown = selected?.unknown, unknown > 0 {
                Text("另有 \(unknown) 条连接未提供 TCP／UDP 协议，未计入两条曲线。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .onChange(of: range) { _, _ in selectedTime = nil }
        .onChange(of: samples.first?.id) { _, _ in
            if let selectedTime, let first = samples.first, selectedTime < first.time { self.selectedTime = nil }
        }
        .onDisappear { showsRanges = false }
        .contentShape(Rectangle()).onTapGesture { showsRanges = false }
    }

    // Match the lightweight asset-overview picker; keep a custom menu rather than a system sheet.
    private var rangeMenu: some View {
        Button { showsRanges.toggle() } label: {
            HStack(spacing: 5) {
                Text(range.title)
                Image(systemName: "chevron.down").font(.caption2)
            }.font(.caption.weight(.medium)).frame(minHeight: 44)
        }
        .buttonStyle(.plain).foregroundStyle(MihomoTrendStyle.download)
        .accessibilityLabel("选择时间范围").accessibilityValue(range.title)
        .overlay(alignment: .topTrailing) {
            if showsRanges {
                VStack(spacing: 2) {
                    ForEach(MihomoTrendRange.allCases) { option in
                        Button { range = option; showsRanges = false } label: {
                            HStack(spacing: 12) {
                                Text(option.title); Spacer(minLength: 4)
                                if range == option { Image(systemName: "checkmark").font(.caption) }
                            }
                            .font(.subheadline).padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .foregroundStyle(range == option ? MihomoTrendStyle.download : Color.primary)
                            .background(range == option ? MihomoTrendStyle.download.opacity(0.08) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(range == option ? .isSelected : [])
                    }
                }.padding(5).frame(width: 174)
                    .background(HakoStyle.adaptive(0xffffff, 0x323237), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(HakoStyle.line, lineWidth: 1).allowsHitTesting(false) }
                    .shadow(color: .black.opacity(0.16), radius: 12, y: 6).offset(y: 49)
                    .accessibilityElement(children: .contain).accessibilityLabel("时间范围选项")
                    .accessibilityAction(.escape) { showsRanges = false }
            }
        }
    }

    private func chartCard(traffic: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(traffic ? "实时流量" : "活跃连接").font(.headline)
                Spacer(minLength: 8)
                Text((selectedTime == nil ? "当前 · " : "") + timeLabel(selected?.time))
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 12) {
                reading(traffic ? "下载" : "TCP", value: traffic ? selected?.download : selected.map { Double($0.tcp) },
                        color: traffic ? MihomoTrendStyle.download : MihomoTrendStyle.tcp, traffic: traffic)
                reading(traffic ? "上传" : "UDP", value: traffic ? selected?.upload : selected.map { Double($0.udp) },
                        color: traffic ? MihomoTrendStyle.upload : MihomoTrendStyle.udp, traffic: traffic, dashed: !traffic)
            }
            MihomoTrendChart(samples: samples, selection: $selectedTime, minutes: range.rawValue, traffic: traffic,
                             closeMenu: { if showsRanges { showsRanges = false; return true }; return false })
            if traffic, selected?.download == nil {
                Text(samples.isEmpty ? "等待新的连接快照…" : "等待连续快照计算速率…")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.mihomoCard()
    }

    private func reading(_ title: String, value: Double?, color: Color, traffic: Bool, dashed: Bool = false) -> some View {
        let formatted = value.map { traffic ? MihomoFormat.bytes($0) + "/s" : "\(Int($0)) 条" } ?? "—"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if dashed { HStack(spacing: 2) { Rectangle().frame(width: 4); Rectangle().frame(width: 4) }.frame(height: 2).foregroundStyle(color) }
                else { Rectangle().fill(color).frame(width: 12, height: 2) }
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Text(formatted).font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                .minimumScaleFactor(0.8).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func timeLabel(_ date: Date?) -> String { date?.formatted(date: .omitted, time: .standard) ?? "—" }
}

private struct MihomoTrendChart: View {
    let samples: [MihomoTrendSample]
    @Binding var selection: Date?
    let minutes: Int
    let traffic: Bool
    let closeMenu: () -> Bool
    private var maximum: Double {
        samples.reduce(0) { max($0, traffic ? max($1.download ?? 0, $1.upload ?? 0) : Double(max($1.tcp, $1.udp))) }
    }
    private var divisor: Double { traffic ? (maximum >= 1_048_576 ? 1_048_576 : 1024) : 1 }
    private var unit: String { traffic ? (divisor == 1024 ? "KB/s" : "MB/s") : "条" }
    private var end: Date { samples.last?.time ?? .now }
    private var start: Date { end.addingTimeInterval(-Double(minutes * 60)) }
    private var selected: MihomoTrendSample? {
        guard let selection else { return nil }
        return samples.min { abs($0.time.timeIntervalSince(selection)) < abs($1.time.timeIntervalSince(selection)) }
    }
    private func value(_ sample: MihomoTrendSample, second: Bool) -> Double? {
        traffic ? (second ? sample.upload : sample.download).map { $0 / divisor } : Double(second ? sample.udp : sample.tcp)
    }
    private func color(_ second: Bool) -> Color {
        traffic ? (second ? MihomoTrendStyle.upload : MihomoTrendStyle.download) : (second ? MihomoTrendStyle.udp : MihomoTrendStyle.tcp)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(unit).font(.caption2).foregroundStyle(.secondary)
            Chart {
                ForEach(samples) { sample in
                    if let first = value(sample, second: false) {
                        LineMark(x: .value("时间", sample.time), y: .value(unit, first),
                                 series: .value("连续区间", "first-\(traffic ? sample.rateSegment : sample.segment)"))
                            .foregroundStyle(color(false)).lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    if let second = value(sample, second: true) {
                        LineMark(x: .value("时间", sample.time), y: .value(unit, second),
                                 series: .value("连续区间", "second-\(traffic ? sample.rateSegment : sample.segment)"))
                            .foregroundStyle(color(true)).lineStyle(StrokeStyle(lineWidth: 2, dash: traffic ? [] : [5, 4]))
                    }
                }
                if let selected {
                    RuleMark(x: .value("时间", selected.time)).foregroundStyle(Color.secondary.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    if let first = value(selected, second: false) {
                        PointMark(x: .value("时间", selected.time), y: .value(unit, first)).foregroundStyle(color(false))
                    }
                    if let second = value(selected, second: true) {
                        PointMark(x: .value("时间", selected.time), y: .value(unit, second)).foregroundStyle(color(true))
                    }
                }
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...max(traffic ? 1 : 2, maximum / divisor * 1.15))
            .chartLegend(.hidden)
            .chartXAxis {
                AxisMarks(values: [start, start.addingTimeInterval(Double(minutes * 30)), end]) { axis in
                    if let date = axis.as(Date.self) {
                        AxisValueLabel { Text(date, format: minutes == 1 ? .dateTime.minute().second() : .dateTime.hour().minute()).font(.caption2) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { axis in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.secondary.opacity(0.25))
                    if let number = axis.as(Double.self), traffic || number.rounded() == number {
                        AxisValueLabel { Text(number.formatted(.number.precision(.fractionLength(0...1)))).font(.caption2) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let frame = geometry[anchor]
                        HakoChartInteraction { point, toggle in
                            if closeMenu() { return }
                            guard let date = proxy.value(atX: min(max(point.x, 0), frame.width), as: Date.self),
                                  let nearest = samples.min(by: { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }) else { return }
                            selection = toggle && selection == nearest.time ? nil : nearest.time
                        }.frame(width: max(0, frame.width), height: max(0, frame.height)).position(x: frame.midX, y: frame.midY)
                    }
                }
            }
            .frame(height: 170)
            .accessibilityLabel(traffic ? "上传和下载速率随时间变化，单位\(unit)" : "TCP 实线与 UDP 虚线连接数随时间变化，单位条")
            .accessibilityHint("点击或左右拖动查看同一时刻的数值，再次点击取消选择。")
        }
    }
}
