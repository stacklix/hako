import SwiftUI
import Charts

struct VLogsAnalysisChartView: View {
    let result: VLogsAnalysisResult
    let presentation: VLogsAnalysisPresentation
    @State private var data: Plot?
    @State private var error: String?
    @State private var selected: VLogsAnalysisResult.Axis?
    @State private var selectedAngle: Double?
    @State private var hidden: Set<String> = []
    private struct Work: Hashable { let result: UUID; let presentation: VLogsAnalysisPresentation }
    private struct Series: Identifiable { let id: String; let label: String }
    private struct Plot {
        let points: [VLogsAnalysisResult.Point]
        let segments: [VLogsAnalysisResult.Segment]
        let series: [Series]
        let omitted: Int
    }
    private let colors: [Color] = [.blue, .teal, .purple, .orange, .green, .indigo, .pink, .brown, .cyan, .mint]
    private var unit: VLogsAnalysisUnit { presentation.unit }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Text(error).font(.footnote).foregroundStyle(.orange).frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
            } else if let data {
                if data.points.isEmpty { Text("所选字段没有可绘制的数值。缺失值不会替换为 0，请查看表格或调整字段。").font(.footnote).foregroundStyle(.secondary) }
                else if presentation.chart == .pie { pie(data) }
                else { cartesian(data) }
                if data.omitted > 0 { Text("\(data.omitted) 行缺少所选横轴或数值，未绘制；表格保留全部行。").font(.caption2).foregroundStyle(.secondary) }
                HStack(alignment: .top) {
                    Text((presentation.x ?? "全部") + " → " + result.valueAxisTitle(presentation) + (presentation.groups.isEmpty ? "" : " · " + presentation.groups.joined(separator: ", ")))
                    Spacer(minLength: 0)
                    Text("单位：" + unit.rawValue).fixedSize(horizontal: true, vertical: false)
                }.font(.caption2).foregroundStyle(.secondary)
            } else { ProgressView("正在准备图表…").font(.caption).frame(maxWidth: .infinity, minHeight: 160) }
        }
        .task(id: Work(result: result.id, presentation: presentation)) { prepare() }
    }
    private func prepare() {
        selected = nil; selectedAngle = nil; hidden = []; error = nil
        do {
            let points = try result.points(presentation)
            let segments = presentation.chart == .pie ? try result.segments(points, presentation: presentation) : []
            var names: [String: String] = [:]
            for point in points { names[point.series] = point.seriesLabel }
            let series = names.keys.sorted().map { Series(id: $0, label: names[$0]!) }
            data = Plot(points: points, segments: segments, series: series, omitted: result.rows.count - points.count)
        } catch { data = nil; self.error = error.localizedDescription }
    }
    private func color(_ index: Int) -> Color { colors[index % colors.count] }
    private func cartesian(_ data: Plot) -> some View {
        let visible = data.points.filter { !hidden.contains($0.series) }
        let counts = Dictionary(grouping: visible, by: \.series).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 10) {
            Chart {
                ForEach(visible) { point in mark(point, single: counts[point.series] == 1) }
                if let selected {
                    switch selected {
                    case .time(let date): RuleMark(x: .value("选中时间", date)).foregroundStyle(.secondary.opacity(0.4))
                    case .number(let number): RuleMark(x: .value("选中数值", number)).foregroundStyle(.secondary.opacity(0.4))
                    case .category(let text): RuleMark(x: .value("选中分类", text)).foregroundStyle(.secondary.opacity(0.4))
                    }
                }
            }
            .chartForegroundStyleScale(domain: data.series.map(\.id), range: data.series.indices.map(color))
            .chartLegend(.hidden)
            .chartYAxisLabel(result.valueAxisTitle(presentation))
            .chartXAxisLabel(presentation.x ?? "分类")
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel { if let number = value.as(Double.self) { Text(unit.format(number)).font(.caption2) } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture { location in
                        guard let anchor = proxy.plotFrame else { return }
                        let frame = geometry[anchor]
                        guard frame.contains(location), let first = visible.first else { return }
                        let x = location.x - frame.minX
                        switch first.axis {
                        case .time:
                            if let date = proxy.value(atX: x, as: Date.self) {
                                selected = visible.min(by: { distance($0.axis, to: date.timeIntervalSince1970) < distance($1.axis, to: date.timeIntervalSince1970) })?.axis
                            }
                        case .number:
                            if let number = proxy.value(atX: x, as: Double.self) {
                                selected = visible.min(by: { distance($0.axis, to: number) < distance($1.axis, to: number) })?.axis
                            }
                        case .category:
                            if let category = proxy.value(atX: x, as: String.self) { selected = .category(category) }
                        }
                    }
                }
            }
            .frame(height: 220)
            .accessibilityLabel(presentation.displayTitle + "，" + (presentation.y ?? "数值") + "，\(data.series.count) 个系列")
            legend(data.series)
            if let selected {
                selection(visible.filter { $0.axis == selected })
            } else { Text("点选图表查看数值；点选图例显示或隐藏系列。").font(.caption2).foregroundStyle(.secondary) }
        }
    }
    @ChartContentBuilder private func mark(_ point: VLogsAnalysisResult.Point, single: Bool) -> some ChartContent {
        switch point.axis {
        case .time(let date):
            if presentation.chart == .bar {
                BarMark(x: .value(presentation.x ?? "时间", date), y: .value(presentation.y ?? "数值", point.value))
                    .position(by: .value("系列", point.series)).foregroundStyle(by: .value("系列", point.series))
            } else {
                LineMark(x: .value(presentation.x ?? "时间", date), y: .value(presentation.y ?? "数值", point.value))
                    .foregroundStyle(by: .value("系列", point.series)).lineStyle(StrokeStyle(lineWidth: 2, dash: point.previous ? [5, 3] : []))
                if single || selected == point.axis { PointMark(x: .value("时间", date), y: .value("数值", point.value)).foregroundStyle(by: .value("系列", point.series)) }
            }
        case .number(let number):
            if presentation.chart == .bar {
                BarMark(x: .value(presentation.x ?? "横轴", number), y: .value(presentation.y ?? "数值", point.value))
                    .position(by: .value("系列", point.series)).foregroundStyle(by: .value("系列", point.series))
            } else {
                LineMark(x: .value(presentation.x ?? "横轴", number), y: .value(presentation.y ?? "数值", point.value))
                    .foregroundStyle(by: .value("系列", point.series)).lineStyle(StrokeStyle(lineWidth: 2, dash: point.previous ? [5, 3] : []))
                if single || selected == point.axis { PointMark(x: .value("横轴", number), y: .value("数值", point.value)).foregroundStyle(by: .value("系列", point.series)) }
            }
        case .category(let text):
            if presentation.chart == .bar {
                BarMark(x: .value(presentation.x ?? "分类", text), y: .value(presentation.y ?? "数值", point.value))
                    .position(by: .value("系列", point.series)).foregroundStyle(by: .value("系列", point.series))
            } else {
                LineMark(x: .value(presentation.x ?? "分类", text), y: .value(presentation.y ?? "数值", point.value))
                    .foregroundStyle(by: .value("系列", point.series)).lineStyle(StrokeStyle(lineWidth: 2, dash: point.previous ? [5, 3] : []))
                if single || selected == point.axis { PointMark(x: .value("分类", text), y: .value("数值", point.value)).foregroundStyle(by: .value("系列", point.series)) }
            }
        }
    }
    private func distance(_ axis: VLogsAnalysisResult.Axis, to value: Double) -> Double {
        switch axis { case .time(let date): abs(date.timeIntervalSince1970 - value); case .number(let number): abs(number - value); case .category: .infinity }
    }
    private func legend(_ series: [Series]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(Array(series.enumerated()), id: \.element.id) { index, item in
                Button {
                    if hidden.contains(item.id) { hidden.remove(item.id) } else { hidden.insert(item.id) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Circle().fill(color(index)).frame(width: 6, height: 6)
                        Text(item.label).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }.opacity(hidden.contains(item.id) ? 0.35 : 1).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityLabel(item.label).accessibilityValue(hidden.contains(item.id) ? "已隐藏" : "显示中")
            }
        }
    }
    private func selection(_ points: [VLogsAnalysisResult.Point]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(points) { point in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(point.seriesLabel)
                        Text(point.originalTime?.formatted(date: .abbreviated, time: .shortened) ?? point.category).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(unit.format(point.value)).monospacedDigit()
                }.font(.caption2)
            }
        }.accessibilityElement(children: .combine)
    }
    private func pie(_ data: Plot) -> some View {
        let segments = data.segments
        let total = segments.reduce(0) { $0 + $1.value }
        let picked: VLogsAnalysisResult.Segment? = {
            guard let selectedAngle else { return nil }
            var cumulative = 0.0
            return segments.first { segment in cumulative += segment.value; return selectedAngle <= cumulative }
        }()
        return VStack(alignment: .leading, spacing: 10) {
            if segments.isEmpty { Text("环形图需要至少一个大于 0 的数值。").font(.footnote).foregroundStyle(.secondary) }
            else {
                Chart(segments) { segment in
                    SectorMark(angle: .value("数值", segment.value), innerRadius: .ratio(0.68), angularInset: 1)
                        .foregroundStyle(by: .value("分类", segment.id)).opacity(picked == nil || picked?.id == segment.id ? 1 : 0.45)
                }
                .chartForegroundStyleScale(domain: segments.map(\.id), range: segments.indices.map(color))
                .chartLegend(.hidden).chartAngleSelection(value: $selectedAngle)
                .chartBackground { _ in
                    VStack(spacing: 4) { Text("分类合计").font(.caption2).foregroundStyle(.secondary); Text(unit.format(total)).font(.headline).monospacedDigit() }
                        .frame(maxWidth: 150).allowsHitTesting(false)
                }
                .frame(height: 220).accessibilityLabel(presentation.displayTitle + "环形图")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                        Button {
                            selectedAngle = segments.prefix(index).reduce(0) { $0 + $1.value } + segment.value / 2
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Circle().fill(color(index)).frame(width: 6, height: 6)
                                Text(segment.label + " " + (segment.value / total * 100).formatted(.number.precision(.fractionLength(1))) + "%")
                                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }
                if let picked { Text(picked.label + " · " + unit.format(picked.value)).font(.caption2).monospacedDigit() }
                Text("按系列或分类" + presentation.reduction.rawValue + "；可在配置中调整汇总方式。").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
