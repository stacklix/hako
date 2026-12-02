import SwiftUI
import Charts

struct VLogsSearchTimelineView: View {
    @ObservedObject var store: VLogsStore
    let active: Bool
    @State private var grouping = VLogsTimelineGrouping.none
    @State private var selectedTime: Date?
    private var effectiveStep: Int { store.timelineStep }
    var body: some View {
        Group {
            if let snapshot = store.searchSnapshot, snapshot.query == store.query {
                if snapshot.supportsTimeline { timelinePanel(snapshot) }
                else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("日志分布").font(.system(size: 15, weight: .semibold))
                        Text("当前查询结果没有有效的 _time 日志时间字段，无法显示时间分布。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).vlogsPanel()
                }
            } else if store.loading {
                ProgressView("正在准备查询分布…").font(.caption).frame(maxWidth: .infinity, minHeight: 80).vlogsPanel()
            }
        }
        .onChange(of: store.searchRevision) { _, _ in selectedTime = nil }
    }
    private func timelinePanel(_ snapshot: VLogsSearchSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("日志分布").font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 8)
                if store.timelineLoading { ProgressView().controlSize(.small) }
                else if let total = store.timeline?.total { Text(total.formatted() + " 条匹配").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit() }
            }
            HStack {
                HStack(spacing: 5) {
                    Text("粒度").foregroundStyle(.secondary)
                    VLogsDropdown(title: "分布粒度", valueText: VLogsRange.stepTitle(effectiveStep), options: store.query.range.timelineSteps.map { .init(value: $0, title: VLogsRange.stepTitle($0)) }, selection: Binding(get: { effectiveStep }, set: { store.setTimelineStep($0) }))
                }
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Text("分组").foregroundStyle(.secondary)
                    VLogsDropdown(title: "分布分组", valueText: grouping.rawValue, options: VLogsTimelineGrouping.allCases.map { .init(value: $0, title: $0.rawValue) }, selection: $grouping)
                }
            }.font(.system(size: 11))
            if let error = store.timelineError {
                Text(error).font(.footnote).foregroundStyle(.orange)
                Button("重新读取分布") { store.requestSearch() }.font(.caption)
            } else if let timeline = store.timeline, let points = try? timeline.points(grouping: grouping), let bars = try? VLogsTimeline.bars(points) {
                distribution(points, bars: bars, window: timeline.window, snapshot: snapshot)
            } else { ProgressView("正在读取时间分布…").font(.caption).frame(maxWidth: .infinity, minHeight: 145) }
        }.vlogsPanel()
    }
    private func distribution(_ points: [VLogsTimeline.Point], bars: [VLogsTimeline.Bar], window: VLogsWindow, snapshot: VLogsSearchSnapshot) -> some View {
        let series = Array(Set(points.filter { $0.count > 0 }.map(\.series))).sorted()
        let selected = selectedTime.flatMap { time in points.first { $0.start <= time && time < $0.end } }
        let selectedCount = points.filter { $0.bucket == selected?.bucket }.reduce(Int64(0)) { $0 + $1.count }
        return VStack(alignment: .leading, spacing: 8) {
            Chart(bars) { bar in
                let point = bar.point
                RectangleMark(xStart: .value("起点", bar.start), xEnd: .value("终点", bar.end),
                              yStart: .value("基线", bar.lower), yEnd: .value("日志条数", bar.upper))
                    .foregroundStyle(by: .value("分组", point.series))
                    .opacity(selected == nil || selected?.bucket == point.bucket ? 1 : 0.55)
                    .accessibilityLabel(point.start.formatted(date: .omitted, time: .standard) + " " + point.series)
                    .accessibilityValue("\(point.count) 条")
            }
            .chartXScale(domain: window.start...window.end)
            .chartYScale(domain: .automatic(includesZero: true))
            .chartForegroundStyleScale(domain: series.isEmpty ? ["全部日志"] : series, range: (series.isEmpty ? ["全部日志"] : series).map(color))
            .chartLegend(.hidden)
            .chartXAxis {
                AxisMarks(values: [window.start, window.start.addingTimeInterval(window.end.timeIntervalSince(window.start) / 2), window.end]) { _ in
                    if window.end.timeIntervalSince(window.start) > 86400 { AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits)).font(.system(size: 11)) }
                    else { AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)).font(.system(size: 11)) }
                }
            }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in AxisGridLine().foregroundStyle(.secondary.opacity(0.15)); AxisValueLabel().font(.caption2) } }
            .chartYAxisLabel("条")
            .chartXSelection(value: $selectedTime)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture { location in
                        guard let anchor = proxy.plotFrame else { return }
                        let frame = geometry[anchor]
                        guard frame.contains(location) else { return }
                        selectedTime = proxy.value(atX: location.x - frame.minX, as: Date.self)
                    }
                }
            }
            .frame(height: 145)
            if grouping != .none {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(series, id: \.self) { name in HStack(spacing: 4) { Circle().fill(color(name)).frame(width: 5, height: 5); Text(name).font(.caption2).foregroundStyle(.secondary).lineLimit(2) } }
                }
            }
            if let selected {
                ViewThatFits(in: .horizontal) {
                    HStack { selectionLabel(selected, count: selectedCount); Spacer(minLength: 4); drillButton(selected, snapshot: snapshot) }
                    VStack(alignment: .leading, spacing: 4) { selectionLabel(selected, count: selectedCount); drillButton(selected, snapshot: snapshot) }
                }
            } else { HStack { Text("点选柱子缩小时间范围"); Spacer(minLength: 4); Text(store.live ? "5 秒自动刷新" : "全部匹配日志") }.font(.caption2).foregroundStyle(.secondary) }
        }
    }
    private func selectionLabel(_ point: VLogsTimeline.Point, count: Int64) -> some View {
        Text(point.start.formatted(date: .omitted, time: .standard) + "–" + point.end.formatted(date: .omitted, time: .standard) + " · \(count) 条").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
    }
    private func drillButton(_ point: VLogsTimeline.Point, snapshot: VLogsSearchSnapshot) -> some View {
        Button("只看此时段 →") { store.narrowSearch(to: .init(start: point.start, end: point.end), snapshot: snapshot) }.font(.caption2)
    }
    private func color(_ series: String) -> Color {
        if grouping == .none { return .blue }
        if grouping == .status {
            switch series { case "2xx": return .blue; case "101 升级": return .teal; case "4xx": return .orange; case "5xx": return .red; default: return .secondary }
        }
        let colors: [Color] = [.blue, .teal, .purple, .orange, .green, .indigo, .pink]
        let hash = series.utf8.reduce(0) { ($0 * 31 + Int($1)) % 1009 }
        return colors[hash % colors.count]
    }
}
