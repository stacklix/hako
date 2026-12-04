import SwiftUI
import Charts

struct ECSNetworkSections: View {
    let snapshot: ECSSnapshot?
    let monitor: [ECSMonitorPoint]
    @Binding var monitorRange: ECSMonitorRange
    let monitorLoading: Bool
    let monitorError: String?
    let onSelectConnection: (ECSConnectionDirection, ECSSnapshot) -> Void
    @State private var listenersExpanded = false
    @State private var showingDownload = true
    @State private var showingUpload = true
    @State private var chartEnd = ECSMonitorRange.minuteBoundary()

    private var selectedInterface: ECSInterface? {
        snapshot?.interfaces?.first { $0.name == "eth0" }
    }
    var body: some View {
        Group {
            summary
            trend
            listeners(snapshot?.sockets ?? [])
            interfaceDetails
        }
        .onChange(of: monitor.last?.time, initial: true) { _, _ in
            chartEnd = ECSMonitorRange.minuteBoundary()
        }
    }

    private var summary: some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                let up = ECSNetworkRate(selectedInterface?.sendRate)
                let down = ECSNetworkRate(selectedInterface?.receiveRate)
                ECSNetworkMetric(title: "上行", value: up.value, unit: up.unit)
                ECSNetworkMetric(title: "下行", value: down.value, unit: down.unit)
                ForEach([ECSConnectionDirection.outgoing, .incoming]) { direction in
                    Button {
                        if let snapshot { onSelectConnection(direction, snapshot) }
                    } label: {
                        ECSNetworkMetric(title: direction.title,
                            value: direction.count(snapshot?.socketSummary).map { $0.formatted() } ?? "—", unit: "个")
                    }
                    .buttonStyle(.plain)
                    .disabled(snapshot == nil)
                    .accessibilityLabel(direction.title)
                    .accessibilityValue(direction.count(snapshot?.socketSummary).map { "\($0) 个" } ?? "暂无数据")
                    .accessibilityHint("打开\(direction.title)详情")
                }
            }.padding(.vertical, 6)
            LabeledContent("流量网卡", value: "eth0")
        } header: { Text("网络概况") } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text("流量为 eth0 约 1 秒采样；连接数为采样时仍保持的 TCP 连接，包含可读取的容器网络、本机内部及代理连接，不是累计网站请求数。点连接数查看详情。")
                if let unknown = snapshot?.socketSummary?.unknown, unknown > 0 {
                    Text("另有 \(unknown) 个连接无法区分方向。").foregroundStyle(.orange)
                }
            }
        }
    }

    private func listeners(_ sockets: [ECSSocket]) -> some View {
        let ports = ECSListeningPort.grouped(sockets)
        return Section {
            DisclosureGroup(isExpanded: $listenersExpanded) {
                ForEach(ports) { port in
                    NavigationLink { ECSListeningPortDetails(port: port) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(port.name).font(.system(.headline, design: .monospaced))
                                Spacer()
                                Text(port.protocolName.uppercased()).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(port.processes).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }.padding(.vertical, 3)
                    }
                }
                if snapshot?.sockets == nil { Text("—").foregroundStyle(.secondary) }
                else if ports.isEmpty { Text("当前没有监听端口。").foregroundStyle(.secondary) }
                if let total = snapshot?.totalListeningPorts, ports.count < total {
                    Text("共 \(total) 个监听端口，本次返回 \(ports.count) 个，详情地址也可能不完整。")
                        .font(.caption).foregroundStyle(.orange)
                } else if snapshot?.truncated == true {
                    Text("快照结果已截断，端口的监听地址可能不完整。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } label: {
                HStack {
                    Text("监听端口")
                    Spacer()
                    Text(snapshot?.sockets == nil ? "—" : "\(snapshot?.totalListeningPorts ?? ports.count)")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
        } footer: {
            Text("仅显示主机网络的监听端口，不包含容器内部端口。点击查看监听 IP 和进程；监听不代表公网可达。UDP 展示已绑定的端口。")
        }
    }

    private var trend: some View {
        let timeDomain = chartEnd.addingTimeInterval(-monitorRange.duration)...chartEnd
        let peakRate = monitor.reduce(0.0) { peak, point in
            max(peak, point.sendBytesPerSecond ?? 0, point.receiveBytesPerSecond ?? 0)
        }
        return Section("实例内网") {
            Picker("时间范围", selection: $monitorRange) {
                ForEach(ECSMonitorRange.allCases, id: \.self) { range in
                    Text("最近 \(range.rawValue) 小时").tag(range)
                }
            }.pickerStyle(.menu)
            if monitorLoading {
                ProgressView("正在读取监控数据…")
            } else {
                Chart {
                    // Keep the axes present when both series are hidden.
                    PointMark(x: .value("时间", chartEnd), y: .value("KiB/s", 0.0))
                        .foregroundStyle(Color.clear)
                        .accessibilityHidden(true)
                    if showingUpload {
                        trafficSeries("上行", color: .green, rate: \.sendBytesPerSecond, layer: 0)
                    }
                    if showingDownload {
                        trafficSeries("下行", color: .blue, rate: \.receiveBytesPerSecond, layer: 1)
                    }
                }
                .chartXScale(domain: timeDomain)
                .chartYScale(domain: 0...max(1, peakRate / 1024))
                .chartYAxisLabel("KiB/s")
                .frame(height: 175)
                .overlay {
                    if !showingDownload && !showingUpload {
                        Text("点按图例显示下行或上行。").font(.caption).foregroundStyle(.secondary)
                    } else if !monitor.contains(where: {
                        (showingUpload && $0.sendBytesPerSecond != nil) ||
                        (showingDownload && $0.receiveBytesPerSecond != nil)
                    }) {
                        Text("暂无数据").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 20) {
                trafficLegend("下行", color: .blue, isVisible: $showingDownload)
                trafficLegend("上行", color: .green, isVisible: $showingUpload)
            }
            if let monitorError {
                Label(monitorError, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
            if let last = monitor.last {
                Text("监控时间：\(last.time.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("阿里云实例内网 1 分钟均值，与上方网卡短时采样的范围和时段不同。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func trafficLegend(_ title: String, color: Color, isVisible: Binding<Bool>) -> some View {
        let visible = isVisible.wrappedValue
        return Button {
            isVisible.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: visible ? "circle.fill" : "circle")
                    .font(.caption2)
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(title).foregroundStyle(visible ? .primary : .secondary)
            }
            .font(.subheadline)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityValue(visible ? "已显示" : "已隐藏")
        .accessibilityHint("切换对应曲线")
    }

    private func trafficSeries(_ title: String, color: Color, rate: KeyPath<ECSMonitorPoint, Double?>,
                               layer: Double) -> some ChartContent {
        let points = monitor.filter { $0[keyPath: rate] != nil }
        return ForEach(points) { point in
            if let value = point[keyPath: rate] {
                if points.count == 1 {
                    PointMark(x: .value("时间", point.time), y: .value(title, value / 1024))
                        .foregroundStyle(color).zIndex(layer)
                } else {
                    LineMark(x: .value("时间", point.time), y: .value(title, value / 1024),
                             series: .value("方向", title))
                        .foregroundStyle(color).zIndex(layer)
                }
            }
        }
    }

    private var interfaceDetails: some View {
        Section("网卡 · eth0") {
            DisclosureGroup("累计流量与丢包") {
                LabeledContent("累计上行", value: selectedInterface.map { ECSFormat.bytes($0.send) } ?? "—")
                LabeledContent("累计下行", value: selectedInterface.map { ECSFormat.bytes($0.receive) } ?? "—")
                LabeledContent("接收 / 发送丢包", value: selectedInterface.map { "\(Int64($0.receiveDrops)) / \(Int64($0.sendDrops))" } ?? "—")
                Text("来自系统网卡计数，重建网卡或重启可能重置。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

}

private struct ECSNetworkMetric: View {
    let title: String
    let value: String
    let unit: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(.primary)
            Text(unit.isEmpty ? " " : unit).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ECSListeningPortDetails: View {
    let port: ECSListeningPort
    var body: some View {
        List {
            Section("端口") {
                LabeledContent("端口", value: port.name)
                LabeledContent("协议", value: port.protocolName.uppercased())
            }
            Section("监听地址 · \(port.sockets.count)") {
                ForEach(port.sockets) { socket in
                    VStack(alignment: .leading, spacing: 6) {
                        if let endpoint = ECSSocketEndpoint(socket.local) {
                            HakoAdaptiveValueRow(title: endpoint.family, value: endpoint.address)
                        } else { Text(socket.local).font(.body.monospaced()).lineLimit(nil).fixedSize(horizontal: false, vertical: true) }
                        if let namespace = socket.namespace { Text(namespace == "host" ? "主机网络" : "容器 / 独立网络 · " + namespace).font(.caption).foregroundStyle(.secondary) }
                        if let name = socket.process { Text(name).font(.subheadline) }
                        if let pid = socket.pid { Text("PID \(pid)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }.navigationTitle("\(port.protocolName.uppercased()) \(port.name)").textSelection(.enabled)
    }
}

struct ECSNetworkConnectionSelection: Hashable {
    private let id = UUID()
    let direction: ECSConnectionDirection
    let snapshot: ECSSnapshot
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct ECSNetworkConnectionsView: View {
    let direction: ECSConnectionDirection
    let snapshot: ECSSnapshot
    private var rows: [ECSSocket] { direction.sockets(snapshot.sockets ?? []) }
    var body: some View {
        List {
            Section {
                LabeledContent("已建立 TCP 连接", value: direction.count(snapshot.socketSummary)?.formatted() ?? "—")
                if let error = snapshot.socketError { Text(error).font(.footnote).foregroundStyle(.orange) }
                Text("按各网络命名空间的监听地址与端口推断方向；监听已关闭或复用源端口时可能误判。代理两侧分别计数，不代表独立访客数。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("快照：\(Date(timeIntervalSince1970: snapshot.time).formatted(date: .abbreviated, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("连接详情 · \(rows.count)") {
                ForEach(rows) { socket in
                    NavigationLink { ECSNetworkSocketDetails(socket: socket) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(socket.peer).font(.subheadline.monospaced()).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            Text([socket.process, socket.pid.map { "PID \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            Text("本机 \(socket.local)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if rows.isEmpty { Text("本次返回记录中没有此类连接。").foregroundStyle(.secondary) }
                if snapshot.truncated == true {
                    Text("连接总数在截断前统计，列表仅展示本次返回的部分记录。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }.navigationTitle(direction.title)
    }
}

private struct ECSNetworkSocketDetails: View {
    let socket: ECSSocket
    var body: some View {
        List {
            Section("连接信息") {
                LabeledContent("协议", value: socket.protocolName.uppercased())
                LabeledContent("状态", value: socket.state)
                HakoAdaptiveValueRow(title: "本机", value: socket.local)
                HakoAdaptiveValueRow(title: "对端", value: socket.peer)
                if let namespace = socket.namespace { LabeledContent("网络命名空间", value: namespace == "host" ? "主机" : namespace) }
                if let name = socket.process { LabeledContent("进程", value: name) }
                if let pid = socket.pid { LabeledContent("PID", value: String(pid)) }
            }
        }.textSelection(.enabled).navigationTitle("连接详情")
    }
}
