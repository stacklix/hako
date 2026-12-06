import SwiftUI
import Charts
import Combine

struct GlobalProxyTrafficView: View {
    @ObservedObject var store: GlobalProxyStore
    @State private var period = ProxyTrafficPeriod.session
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var total: ProxyTrafficTotal { store.traffic.total(period) }
    var body: some View {
        List {
            Section {
                Picker("统计范围", selection: $period) { ForEach(ProxyTrafficPeriod.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("总流量").font(.subheadline).foregroundStyle(.secondary)
                    Text(ProxyTrafficLedger.bytes(total.bytes.total)).font(.largeTitle.weight(.semibold)).monospacedDigit()
                    HStack {
                        value("上传", ProxyTrafficLedger.bytes(total.bytes.upload))
                        value("下载", ProxyTrafficLedger.bytes(total.bytes.download))
                    }
                }.padding(.vertical, 8)
                LabeledContent("连接时长", value: ProxyTrafficLedger.duration(total.seconds)).monospacedDigit()
            }
            Section(period == .session ? "实时速率 · 最近 60 秒" : "流量趋势") {
                if period == .session {
                    Chart(store.traffic.samples) { sample in
                        LineMark(x: .value("时间", sample.date), y: .value("速率", sample.upload), series: .value("方向", "上传"))
                            .foregroundStyle(by: .value("方向", "上传"))
                        LineMark(x: .value("时间", sample.date), y: .value("速率", sample.download), series: .value("方向", "下载"))
                            .foregroundStyle(by: .value("方向", "下载"))
                    }.chartForegroundStyleScale(["上传": Color.primary, "下载": Color.secondary])
                        .chartYAxis { AxisMarks(position: .leading) { tick in AxisGridLine(); AxisValueLabel { if let v = tick.as(Double.self) { Text(rateLabel(v)) } } } }
                        .frame(height: 180).accessibilityLabel("最近 60 秒上传和下载速率")
                } else {
                    Chart(chartBuckets, id: \.start) { bucket in
                        BarMark(x: .value("时间", bucket.start, unit: period == .today ? .hour : .day), y: .value("流量", bucket.total.bytes.upload))
                            .foregroundStyle(by: .value("方向", "上传"))
                        BarMark(x: .value("时间", bucket.start, unit: period == .today ? .hour : .day), y: .value("流量", bucket.total.bytes.download))
                            .foregroundStyle(by: .value("方向", "下载"))
                    }.chartForegroundStyleScale(["上传": Color.primary, "下载": Color.secondary])
                        .chartYAxis { AxisMarks(position: .leading) { tick in AxisGridLine(); AxisValueLabel { if let v = tick.as(Int64.self) { Text(ProxyTrafficLedger.bytes(v)) } } } }
                        .frame(height: 180).accessibilityLabel(period.rawValue + "上传和下载流量趋势")
                }
            }
            Section("入口流量") {
                breakdown("内网", total.local)
                breakdown("公网", total.publicServer)
            }
            Section {
                Text("仅统计经过 Hako VPN 的 IP 流量，包含协议开销，与运营商账单可能存在差异。内网和公网切换继续累计本次统计；手动断开后重新连接开始新的一次统计。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("流量统计").navigationBarTitleDisplayMode(.inline)
            .onReceive(timer) { _ in if scenePhase == .active { store.refresh() } }
    }
    private func rateLabel(_ value: Double) -> String { let rate = ProxyTrafficLedger.rate(value); return rate.0 + " " + rate.1 }
    private func value(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).foregroundStyle(.secondary); Text(value).monospacedDigit() }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func breakdown(_ title: String, _ bytes: ProxyByteCount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(title); Spacer(); Text(ProxyTrafficLedger.bytes(bytes.total)).monospacedDigit() }
            HStack { value("↑ 上传", ProxyTrafficLedger.bytes(bytes.upload)); value("↓ 下载", ProxyTrafficLedger.bytes(bytes.download)) }
        }.padding(.vertical, 5).alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private var chartBuckets: [ProxyTrafficBucket] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: period == .today ? .day : .month, for: Date()) else { return [] }
        let component: Calendar.Component = period == .today ? .hour : .day
        var cursor = interval.start, result: [ProxyTrafficBucket] = []
        while cursor < interval.end {
            guard let next = calendar.date(byAdding: component, value: 1, to: cursor) else { break }
            let total = store.traffic.buckets.filter { $0.start >= cursor && $0.start < next }.reduce(ProxyTrafficTotal()) { $0 + $1.total }
            result.append(ProxyTrafficBucket(start: cursor, total: total)); cursor = next
        }
        return result
    }
}
