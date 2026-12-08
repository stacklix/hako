import SwiftUI

struct MihomoConnectionsView: View {
    @ObservedObject var store: MihomoStore
    @Binding var filter: MihomoConnectionFilter
    let showScope: () -> Void
    @State private var selected: MihomoConnectionDetail?
    @State private var action: MihomoAction?
    private var values: [MihomoJSON] {
        store.connections.filter { filter.matches($0, alias: store.deviceName(MihomoTraffic.sourceIP($0))) }
    }
    var body: some View {
        let connections = values
        let total = store.connections.count
        VStack(alignment: .leading, spacing: 18) {
            MihomoSearchField(title: "搜索目标、设备 IP 或策略", placeholder: "搜索当前连接", text: $filter.search)
            VStack(spacing: 12) {
                MihomoSourceFilter(store: store, selection: $filter.sourceIP)
                Divider()
                MihomoMenuField(title: "访问线路", value: filter.route.rawValue, selection: $filter.route) {
                    ForEach(MihomoConnectionRoute.allCases) { Text($0.rawValue).tag($0) }
                }
                if filter.domainID != nil {
                    Button("清除域名筛选") { filter.domainID = nil }.font(.caption)
                }
            }.font(.subheadline).mihomoCard()
            HStack {
                Text("\(connections.count) / \(total) 条活跃连接 · 每 2 秒刷新").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("统计范围", action: showScope).font(.caption)
            }
            LazyVStack(spacing: 0) {
                ForEach(Array(connections.enumerated()), id: \.offset) { _, value in
                    MihomoMenuRow(title: MihomoConnectionDisplay.target(value),
                        detail: MihomoConnectionDisplay.summary(value, sourceName: store.deviceName(MihomoTraffic.sourceIP(value)))) {
                        selected = MihomoConnectionDetail(value: value)
                    }.padding(.vertical, 8)
                    if value["id"].text != connections.last?["id"].text { Divider() }
                }
                if connections.isEmpty { Text("暂无匹配的连接").foregroundStyle(.secondary).padding(.vertical, 20) }
            }.mihomoCard()
            Button("断开当前实例全部连接", role: .destructive) { action = .disconnect(nil) }
                .font(.caption).disabled(store.busy || store.connections.isEmpty)
            Text("断开全部将关闭当前实例的所有连接，包括被筛选隐藏的连接。").font(.footnote).foregroundStyle(.secondary)
            if let time = store.updated["connections"] { Text("快照时间 " + time.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary) }
        }
        .sheet(item: $selected) { value in
            MihomoConnectionDetailView(store: store, initial: value)
        }
        .sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: .connections) }
    }
}

struct MihomoRelatedConnectionsSelection: Identifiable {
    let id = UUID()
    let filter: MihomoConnectionFilter
    let connectionID: String
    let snapshots: [MihomoJSON]
}

struct MihomoRelatedConnectionsView: View {
    @ObservedObject var store: MihomoStore
    let selection: MihomoRelatedConnectionsSelection
    @State private var action: MihomoAction?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    private struct RefreshKey: Equatable { let active: Bool; let revision: UUID }

    var body: some View {
        let current = store.connections.filter { selection.filter.matches($0) }
        let activeIDs = Set(current.map { $0["id"].text })
        let values = current + selection.snapshots.filter { !activeIDs.contains($0["id"].text) }
        SettingsSheet(title: "对应连接") {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let domain = selection.filter.domainID {
                            Text(domain.hasPrefix("host:") ? String(domain.dropFirst(5)) : "目标 IP · " + String(domain.dropFirst(3)))
                                .font(.headline).textSelection(.enabled)
                        }
                        if let ip = selection.filter.sourceIP {
                            Text("来源设备 · " + store.deviceName(ip)).font(.subheadline).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(current.count) 条活跃连接 · 每 2 秒刷新").font(.caption).foregroundStyle(.secondary)
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(values.map { MihomoConnectionDetail(value: $0) }) { detail in
                            VStack(alignment: .leading, spacing: 14) {
                                MihomoConnectionInformation(value: detail.value, exists: activeIDs.contains(detail.id))
                                Button("断开此连接", role: .destructive) { action = .disconnect(detail.id) }
                                    .buttonStyle(HakoActionButtonStyle(destructive: true))
                                    .disabled(store.busy || !activeIDs.contains(detail.id))
                            }.mihomoCard()
                        }
                    }
                    if values.isEmpty { Text("暂无对应连接").foregroundStyle(.secondary) }
                    Text(MihomoTraffic.scope).font(.footnote).foregroundStyle(.secondary)
                    if let error = store.operationError { MihomoNotice(text: error, error: true) }
                    if let message = store.message { MihomoNotice(text: message) }
                    MihomoErrorBanner(store: store, tab: .connections)
                }.padding(20)
            }.background(MihomoStyle.background)
        }
        .sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: .connections) }
        .onChange(of: store.connection?.id) { _, id in if id != selection.connectionID { dismiss() } }
        .task(id: RefreshKey(active: phase == .active && action == nil && !store.busy, revision: store.revision)) {
            guard phase == .active, action == nil, !store.busy else { return }
            while !Task.isCancelled {
                await store.refresh(.connections)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}

struct MihomoConnectionDetail: Identifiable {
    let value: MihomoJSON
    var id: String { value["id"].text }
    static func host(_ value: MihomoJSON) -> String {
        MihomoConnectionDisplay.target(value, includesPort: true)
    }
}

struct MihomoSourceFilter: View {
    @ObservedObject var store: MihomoStore
    @Binding var selection: String?
    var body: some View {
        MihomoMenuField(title: "来源设备", value: selection.map(store.deviceName) ?? "全部来源 IP", selection: $selection) {
            Text("全部来源 IP").tag(String?.none)
            ForEach(Array(Set(store.connections.map(MihomoTraffic.sourceIP)).union(selection.map { [$0] } ?? [])).sorted(), id: \.self) { ip in
                Text(store.deviceName(ip)).tag(Optional(ip))
            }
        }
    }
}

struct MihomoConnectionDetailView: View {
    @ObservedObject var store: MihomoStore
    let initial: MihomoConnectionDetail
    @State private var action: MihomoAction?
    @Environment(\.scenePhase) private var phase
    private var current: MihomoJSON { store.connections.first { $0["id"].text == initial.id } ?? initial.value }
    private var exists: Bool { store.connections.contains { $0["id"].text == initial.id } }
    var body: some View {
        SettingsSheet(title: "连接详情") {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MihomoConnectionInformation(value: current, exists: exists).mihomoCard()
                    Button("断开此连接", role: .destructive) { action = .disconnect(initial.id) }
                        .buttonStyle(HakoActionButtonStyle(destructive: true)).disabled(store.busy || !exists)
                    if let error = store.operationError { MihomoNotice(text: error, error: true) }
                    if let message = store.message { MihomoNotice(text: message) }
                }.padding(20)
            }.background(MihomoStyle.background)
        }
        .sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: .connections) }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await store.refresh(.connections)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}

private struct MihomoConnectionInformation: View {
    let value: MihomoJSON
    let exists: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("目标", MihomoConnectionDetail.host(value))
            row("来源设备", value["metadata"]["sourceIP"].text + ":" + value["metadata"]["sourcePort"].text)
            row("网络", value["metadata"]["network"].text)
            row("进程", value["metadata"]["process"].text)
            row("代理链（内核顺序）", (value["chains"].array ?? []).map(\.text).joined(separator: " → "))
            row("命中规则", value["rule"].text + " " + value["rulePayload"].text)
            row("开始时间", value["start"].text)
            row("下载", MihomoFormat.bytes(value["download"].number ?? 0))
            row("上传", MihomoFormat.bytes(value["upload"].number ?? 0))
            row("状态", exists ? "活跃" : "已不在最新连接快照中")
        }
    }
    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.isEmpty ? "未提供" : value).font(.subheadline).textSelection(.enabled)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
    }
}
