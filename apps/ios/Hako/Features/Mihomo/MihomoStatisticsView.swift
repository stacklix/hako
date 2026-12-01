import SwiftUI

enum MihomoStatisticsSection: String, CaseIterable, Identifiable {
    case connections = "活跃连接", devices = "设备", domains = "域名流量"
    var id: Self { self }
}

struct MihomoTrafficSelection: Identifiable {
    let kind: MihomoTrafficKind
    let key: String
    var id: String { kind.rawValue + ":" + key }
}

struct MihomoStatisticsView: View {
    @ObservedObject var store: MihomoStore
    @Binding var section: MihomoStatisticsSection
    @Binding var filter: MihomoConnectionFilter
    let openDetail: (MihomoTrafficKind, String) -> Void
    @State private var scope = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("统计内容", selection: $section) {
                ForEach(MihomoStatisticsSection.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            switch section {
            case .connections: MihomoConnectionsView(store: store, filter: $filter, showScope: { scope = true })
            case .devices: summaries(.devices)
            case .domains: summaries(.domains)
            }
        }
        .onChange(of: section) { _, value in if value != .connections { filter = .init() } }
        .sheet(isPresented: $scope) {
            SettingsSheet(title: "统计范围") {
                VStack(alignment: .leading, spacing: 18) {
                    Text(MihomoTraffic.scope)
                    Text("设备按来源 IP 聚合，同一设备的多个 IP 会分开统计；接口未提供名称或 MAC 时不作猜测。可为 IP 添加本机备注。")
                    Text("今日、近 30 天及已结束连接的历史统计尚未接入，需要常驻服务持续采集。当前页面每 2 秒刷新活跃连接快照。")
                }.font(.subheadline).padding(24)
            }
        }
    }
    private func summaries(_ kind: MihomoTrafficKind) -> some View {
        let connections = kind == .domains ? store.connections.filter { filter.sourceIP == nil || MihomoTraffic.sourceIP($0) == filter.sourceIP } : store.connections
        let values = MihomoTraffic.summaries(connections, kind: kind)
        let known = values.filter { !$0.id.isEmpty }.count
        return VStack(alignment: .leading, spacing: 14) {
            if kind == .domains { MihomoSourceFilter(store: store, selection: $filter.sourceIP).mihomoCard() }
            HStack {
                Text(kind == .devices ? "\(known) 个来源 IP · 按当前连接流量排序" : "\(values.count) 个目标 · 按流量排序")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("统计范围") { scope = true }.font(.caption)
            }
            LazyVStack(spacing: 0) {
                ForEach(values) { value in
                    MihomoTrafficSummaryRow(store: store, value: value, kind: kind) { openDetail(kind, value.id) }
                        .padding(.vertical, 8)
                    if value.id != values.last?.id { Divider() }
                }
                if values.isEmpty { Text("暂无活跃连接数据").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20) }
            }.mihomoCard()
            Text(MihomoTraffic.scope).font(.footnote).foregroundStyle(.secondary)
            Text(kind == .devices ? "当前接口未提供设备名称时可添加本机备注；一个 IP 不保证对应一台物理设备。" : "没有 host 的连接按目标 IP 单独归类，不推测域名。")
                .font(.footnote).foregroundStyle(.secondary)
            if let time = store.updated["connections"] { Text("快照时间 " + time.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct MihomoTrafficRankingView: View {
    @ObservedObject var store: MihomoStore
    @Binding var kind: MihomoTrafficKind
    let openDetail: (MihomoTrafficKind, String) -> Void
    let showAll: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("当前连接流量排行").font(.headline); Spacer(); Button("全部 ›", action: showAll).font(.caption) }
            VStack(spacing: 12) {
                Picker("排行内容", selection: $kind) {
                    Text("设备").tag(MihomoTrafficKind.devices); Text("域名").tag(MihomoTrafficKind.domains)
                }.pickerStyle(.segmented)
                let values = Array(MihomoTraffic.summaries(store.connections, kind: kind).prefix(3))
                ForEach(Array(values.enumerated()), id: \.element.id) { index, value in
                    Button { openDetail(kind, value.id) } label: {
                        HStack(spacing: 10) {
                            Text("\(index + 1)").font(.caption).foregroundStyle(.secondary).frame(width: 14)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(kind == .devices ? store.deviceName(value.id) : value.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                Text("\(value.count) 条连接" + (kind == .domains ? " · \(value.sourceIPs.count) 个来源 IP" : "")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(MihomoFormat.bytes(value.total)).font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if value.id != values.last?.id { Divider() }
                }
                if values.isEmpty { Text("暂无活跃连接").font(.subheadline).foregroundStyle(.secondary) }
            }.mihomoCard()
            Text(MihomoTraffic.scope).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct MihomoTrafficSummaryRow: View {
    @ObservedObject var store: MihomoStore
    let value: MihomoTrafficSummary
    let kind: MihomoTrafficKind
    let action: () -> Void
    var body: some View {
        MihomoMenuRow(title: kind == .devices ? store.deviceName(value.id) : value.title,
            detail: details, action: action)
    }
    private var details: String {
        let context = kind == .devices && store.deviceName(value.id) != value.id && !value.id.isEmpty ? value.id + " · " : ""
        if kind == .domains { return "\(value.sourceIPs.count) 个来源 IP · \(value.count) 条连接 · \(MihomoFormat.bytes(value.total))" }
        return context + "\(value.count) 条连接 · ↓ \(MihomoFormat.bytes(value.download)) / ↑ \(MihomoFormat.bytes(value.upload))"
    }
}

struct MihomoTrafficDetailView: View {
    @ObservedObject var store: MihomoStore
    let selection: MihomoTrafficSelection
    let openConnections: (MihomoConnectionFilter) -> Void
    @State private var aliasEditor = false
    @Environment(\.scenePhase) private var phase
    private var filter: MihomoConnectionFilter {
        selection.kind == .devices ? .init(sourceIP: selection.key) : .init(domainID: selection.key)
    }
    private var connections: [MihomoJSON] { store.connections.filter { filter.matches($0) } }
    private var summary: MihomoTrafficSummary? { MihomoTraffic.summaries(connections, kind: selection.kind).first }
    private var title: String {
        if selection.kind == .devices { return store.deviceName(selection.key) }
        if let summary { return summary.title }
        if selection.key.hasPrefix("host:") { return String(selection.key.dropFirst(5)) }
        let ip = String(selection.key.dropFirst(3))
        return ip.isEmpty ? "未提供目标" : "未识别域名 · " + ip
    }
    private struct RefreshKey: Equatable { let phase: ScenePhase; let editing: Bool; let revision: UUID }
    var body: some View {
        SettingsSheet(title: selection.kind == .devices ? "设备详情" : "域名流量") {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(title).font(.headline).textSelection(.enabled)
                        if selection.kind == .devices {
                            Text("来源 IP · " + (selection.key.isEmpty ? "未提供" : selection.key)).font(.caption).foregroundStyle(.secondary)
                        }
                        LabeledContent("活跃连接", value: "\(connections.count)")
                        LabeledContent("下载", value: MihomoFormat.bytes(summary?.download ?? 0))
                        LabeledContent("上传", value: MihomoFormat.bytes(summary?.upload ?? 0))
                        if connections.isEmpty { Text("已不在最新活跃连接快照中，历史总量未采集。").font(.footnote).foregroundStyle(.secondary) }
                    }.mihomoCard()
                    if selection.kind == .devices { deviceDetails } else { domainDetails }
                    Button("查看对应连接") { openConnections(filter) }
                        .buttonStyle(HakoActionButtonStyle()).disabled(connections.isEmpty)
                    Text(MihomoTraffic.scope).font(.footnote).foregroundStyle(.secondary)
                    MihomoErrorBanner(store: store, tab: .connections)
                }.padding(20)
            }.background(MihomoStyle.background)
        }
        .sheet(isPresented: $aliasEditor) {
            MihomoDeviceAliasView(store: store, ip: selection.key, connectionID: store.connection?.id ?? "")
        }
        .task(id: RefreshKey(phase: phase, editing: aliasEditor, revision: store.revision)) {
            guard phase == .active, !aliasEditor else { return }
            while !Task.isCancelled {
                await store.refresh(.connections)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
    private var deviceDetails: some View {
        VStack(alignment: .leading, spacing: 14) {
            let macs = Set(connections.map { $0["metadata"]["sourceMAC"].text }.filter { !$0.isEmpty }).sorted()
            Text(macs.isEmpty ? "MAC：当前快照未提供" : "MAC：" + macs.joined(separator: "、")).font(.footnote).foregroundStyle(.secondary)
            Text("设备名称：当前接口未提供；备注仅存本机，不作为设备身份。").font(.footnote).foregroundStyle(.secondary)
            Button("编辑本机备注") { aliasEditor = true }.buttonStyle(HakoActionButtonStyle(primary: false)).disabled(selection.key.isEmpty)
            Text("当前访问目标").font(.headline)
            ForEach(MihomoTraffic.summaries(connections, kind: .domains)) { value in
                VStack(alignment: .leading, spacing: 6) {
                    Text(value.title).font(.subheadline).textSelection(.enabled)
                    Text("\(value.count) 条连接 · \(MihomoFormat.bytes(value.total))").font(.caption).foregroundStyle(.secondary)
                }.mihomoCard()
            }
        }
    }
    private var domainDetails: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("来源 IP").font(.headline)
            ForEach(MihomoTraffic.summaries(connections, kind: .devices)) { value in
                MihomoTrafficSummaryRow(store: store, value: value, kind: .devices) {
                    var next = filter; next.sourceIP = value.id; openConnections(next)
                }.mihomoCard()
            }
        }
    }
}

private struct MihomoDeviceAliasView: View {
    @ObservedObject var store: MihomoStore
    let ip: String
    let connectionID: String
    @State private var initial: String
    @State private var name: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    init(store: MihomoStore, ip: String, connectionID: String) {
        self.store = store; self.ip = ip; self.connectionID = connectionID
        let saved = store.devicePreferences.alias(connectionID: connectionID, ip: ip)
        _initial = State(initialValue: saved); _name = State(initialValue: saved)
    }
    var body: some View {
        SettingsSheet(title: "本机设备备注", hasChanges: name != initial,
            saveEnabled: store.devicePreferenceError == nil && name.count <= 80 && store.connection?.id == connectionID, onSave: save) {
            Form {
                Section { LabeledContent("来源 IP", value: ip) }
                Section { HakoFormTextInput(title: "设备备注", placeholder: "留空移除备注", text: $name) }
                if let error = error ?? store.devicePreferenceError {
                    Section { MihomoNotice(text: error, error: true); Button("重新读取备注") { store.loadDevicePreferences() } }
                }
                Section { Text("按当前实例和 IP 保存到钥匙串。IP 分配变化后，备注不会自动迁移到其他 IP。").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .onChange(of: store.devicePreferenceError) { old, new in
            if old != nil && new == nil {
                let saved = store.devicePreferences.alias(connectionID: connectionID, ip: ip)
                if name == initial { name = saved }
                initial = saved
            }
        }
    }
    private func save() {
        do { try store.saveDeviceAlias(name, ip: ip, connectionID: connectionID); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
