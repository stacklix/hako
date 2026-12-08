import SwiftUI

enum MihomoStatisticsSection: String, CaseIterable, Identifiable {
    case trends = "实时趋势", connections = "活跃连接", devices = "设备", domains = "域名"
    var id: Self { self }
}

struct MihomoStatisticsView: View {
    @ObservedObject var store: MihomoStore
    @Binding var section: MihomoStatisticsSection
    @Binding var filter: MihomoConnectionFilter
    let openConnections: (MihomoConnectionFilter) -> Void
    var samplingActive = false
    @State private var scope = false
    @State private var aliasSelection: MihomoDeviceAliasSelection?
    @State private var history = MihomoTrendHistory()
    @State private var paused = false
    @State private var expandedDomainID: String?
    @State private var expandedDeviceID: String?
    private var sampling: Bool { samplingActive && section == .trends && !paused }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("统计内容", selection: $section) {
                ForEach(MihomoStatisticsSection.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            switch section {
            case .trends: MihomoTrendView(history: history, paused: $paused,
                unavailable: store.errors["connections"] != nil || store.errors["route"] != nil)
            case .connections: MihomoConnectionsView(store: store, filter: $filter, showScope: { scope = true })
            case .devices: summaries(.devices)
            case .domains: summaries(.domains)
            }
        }
        .onChange(of: section) { _, value in if value != .connections { filter = .init() } }
        .onChange(of: sampling) { _, _ in history.interrupt() }
        .onChange(of: store.connection?.id) { _, _ in
            history = .init(); paused = false; expandedDomainID = nil; expandedDeviceID = nil
        }
        .onChange(of: filter.sourceIP) { _, _ in expandedDomainID = nil }
        .onChange(of: store.updated["connections"]) { _, time in
            guard sampling, let time, let snapshot = store.data["connections"] else { return }
            history.append(snapshot, at: time, uptime: ProcessInfo.processInfo.systemUptime)
        }
        .onChange(of: store.errors["connections"]) { _, error in if error != nil { history.interrupt() } }
        .onChange(of: store.errors["route"]) { _, error in if error != nil { history.interrupt() } }
        .sheet(item: $aliasSelection) { selection in
            MihomoDeviceAliasView(store: store, ip: selection.ip, connectionID: selection.connectionID)
        }
        .sheet(isPresented: $scope) {
            SettingsSheet(title: "统计范围") {
                VStack(alignment: .leading, spacing: 18) {
                    Text(MihomoTraffic.scope)
                    Text("设备按来源 IP 聚合，同一设备的多个 IP 会分开统计；接口未提供名称时不作猜测。可为 IP 添加本机备注。")
                    Text("今日、近 30 天及已结束连接的历史统计尚未接入，需要常驻服务持续采集。当前页面每 2 秒刷新活跃连接快照。")
                }.font(.subheadline).padding(24)
            }
        }
    }
    private func summaries(_ kind: MihomoTrafficKind) -> some View {
        let connections = kind == .domains ? store.connections.filter { filter.sourceIP == nil || MihomoTraffic.sourceIP($0) == filter.sourceIP } : store.connections
        let values = MihomoTraffic.summaries(connections, kind: kind)
        let grouped = Dictionary(grouping: connections, by: {
            kind == .domains ? MihomoTraffic.domain($0).id : MihomoTraffic.sourceIP($0)
        })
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
                    if kind == .domains {
                        MihomoDomainSummaryRow(store: store, value: value,
                            connections: grouped[value.id] ?? [], sourceIP: filter.sourceIP,
                            expanded: expandedDomainID == value.id,
                            toggle: { expandedDomainID = expandedDomainID == value.id ? nil : value.id },
                            openConnections: openConnections)
                            .padding(.vertical, 8)
                    } else {
                        MihomoDeviceSummaryRow(store: store, value: value,
                            connections: grouped[value.id] ?? [], expanded: expandedDeviceID == value.id,
                            toggle: { expandedDeviceID = expandedDeviceID == value.id ? nil : value.id },
                            openConnections: openConnections) {
                                aliasSelection = .init(ip: value.id, connectionID: store.connection?.id ?? "")
                            }.padding(.vertical, 8)
                    }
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

private struct MihomoDomainSummaryRow: View {
    @ObservedObject var store: MihomoStore
    let value: MihomoTrafficSummary
    let connections: [MihomoJSON]
    let sourceIP: String?
    let expanded: Bool
    let toggle: () -> Void
    let openConnections: (MihomoConnectionFilter) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MihomoMenuRow(title: value.title,
                detail: "\(value.sourceIPs.count) 个来源 IP · \(value.count) 条连接 · \(MihomoFormat.bytes(value.total))",
                symbol: expanded ? "chevron.up" : "chevron.down") {
                    toggle()
                }
                .accessibilityValue(expanded ? "已展开" : "已收起")
                .accessibilityHint(expanded ? "轻点收起域名流量详情" : "轻点展开域名流量详情")
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    LabeledContent("下载", value: MihomoFormat.bytes(value.download))
                    LabeledContent("上传", value: MihomoFormat.bytes(value.upload))
                    Divider()
                    Text("来源 IP").font(.subheadline.weight(.medium))
                    ForEach(MihomoTraffic.summaries(connections, kind: .devices)) { source in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(store.deviceName(source.id)).font(.subheadline).textSelection(.enabled)
                            if !source.id.isEmpty && store.deviceName(source.id) != source.id {
                                Text(source.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Text("\(source.count) 条连接 · ↓ \(MihomoFormat.bytes(source.download)) / ↑ \(MihomoFormat.bytes(source.upload))")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("查看对应连接") {
                        openConnections(.init(sourceIP: sourceIP, domainID: value.id))
                    }.buttonStyle(HakoActionButtonStyle(primary: false))
                }.mihomoExpandedDetails()
            }
        }
    }
}

private struct MihomoDeviceSummaryRow: View {
    @ObservedObject var store: MihomoStore
    let value: MihomoTrafficSummary
    let connections: [MihomoJSON]
    let expanded: Bool
    let toggle: () -> Void
    let openConnections: (MihomoConnectionFilter) -> Void
    let editAlias: () -> Void

    private var details: String {
        let context = !value.id.isEmpty && store.deviceName(value.id) != value.id ? value.id + " · " : ""
        return context + "\(value.count) 条连接 · ↓ \(MihomoFormat.bytes(value.download)) / ↑ \(MihomoFormat.bytes(value.upload))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MihomoMenuRow(title: store.deviceName(value.id), detail: details,
                symbol: expanded ? "chevron.up" : "chevron.down") {
                    toggle()
                }
                .accessibilityValue(expanded ? "已展开" : "已收起")
                .accessibilityHint(expanded ? "轻点收起设备流量详情" : "轻点展开设备流量详情")
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    LabeledContent("来源 IP", value: value.id.isEmpty ? "未提供" : value.id).textSelection(.enabled)
                    LabeledContent("下载", value: MihomoFormat.bytes(value.download))
                    LabeledContent("上传", value: MihomoFormat.bytes(value.upload))
                    Button("编辑本机备注", action: editAlias)
                        .buttonStyle(HakoActionButtonStyle(primary: false)).disabled(value.id.isEmpty)
                    Divider()
                    Text("当前访问目标").font(.subheadline.weight(.medium))
                    ForEach(MihomoTraffic.summaries(connections, kind: .domains)) { target in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(target.title).font(.subheadline).textSelection(.enabled)
                            Text("\(target.count) 条连接 · ↓ \(MihomoFormat.bytes(target.download)) / ↑ \(MihomoFormat.bytes(target.upload))")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("查看对应连接") {
                        openConnections(.init(sourceIP: value.id))
                    }.buttonStyle(HakoActionButtonStyle(primary: false))
                }.mihomoExpandedDetails()
            }
        }
    }
}

private extension View {
    func mihomoExpandedDetails() -> some View {
        font(.subheadline).padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HakoStyle.adaptive(0xf1f1f5, 0x343438), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct MihomoDeviceAliasSelection: Identifiable {
    let ip: String
    let connectionID: String
    var id: String { connectionID + ":" + ip }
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
                Section { HakoAdaptiveValueRow(title: "来源 IP", value: ip) }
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
