import SwiftUI

enum MihomoSection: String, CaseIterable, Identifiable {
    case overview = "概览", statistics = "流量统计", lines = "线路", configuration = "配置"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: return "chart.bar.xaxis"
        case .statistics: return "arrow.left.arrow.right"
        case .lines: return "point.3.connected.trianglepath.dotted"
        case .configuration: return "doc.text"
        }
    }
}

enum MihomoConfigurationSection: String, CaseIterable, Identifiable {
    case subscriptions = "订阅", routing = "分流", settings = "设置"
    var id: Self { self }
    var scope: MihomoTab {
        switch self { case .subscriptions: return .subscriptions; case .routing: return .routing; case .settings: return .more }
    }
}

struct MihomoView: View {
    @StateObject private var store = MihomoStore.shared
    @State private var section = MihomoSection.overview
    @State private var configurationSection = MihomoConfigurationSection.subscriptions
    @State private var statistic = MihomoStatisticsSection.trends
    @State private var filter = MihomoConnectionFilter()
    @State private var nodeGroup = ""
    @State private var lineSection = MihomoLineSection.groups
    @State private var settings = false
    @State private var action: MihomoAction?
    @State private var restartConfirmation = false
    @State private var relatedConnections: MihomoRelatedConnectionsSelection?
    @State private var page: MihomoPage?
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    private struct RefreshKey: Equatable { let revision: UUID; let scope: MihomoTab; let active: Bool }
    private var active: Bool { visible && phase == .active && !settings && page == nil && action == nil && relatedConnections == nil && !restartConfirmation && !store.busy }
    private var scope: MihomoTab {
        switch section {
        case .overview: return .overview
        case .statistics: return .connections
        case .lines: return .nodes
        case .configuration: return configurationSection.scope
        }
    }
    var body: some View {
        TabView(selection: $section) {
            ForEach(MihomoSection.allCases) { value in
                content(value).tabItem { Label(value.rawValue, systemImage: value.symbol) }.tag(value)
            }
        }
        .navigationTitle("Mihomo").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Mihomo 连接设置")
            }
        }
        .preferredColorScheme(store.configuration.appearance == "light" ? .light : store.configuration.appearance == "dark" ? .dark : nil)
        .onAppear { visible = true; store.load() }.onDisappear { visible = false }
        .onChange(of: section) { _, value in
            if value == .lines { nodeGroup = store.fallbackGroup ?? ""; lineSection = .groups }
        }
        .onChange(of: store.connection?.id) { _, _ in
            nodeGroup = ""; filter = .init(); statistic = .trends
            restartConfirmation = false
            relatedConnections = nil
        }
        .sheet(isPresented: $settings) { MihomoSettingsView(store: store) }
        .sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: scope) }
        .mihomoRestartConfirmation(store: store, isPresented: $restartConfirmation, tab: scope)
        .sheet(item: $page) { MihomoPageView(store: store, page: $0) }
        .sheet(item: $relatedConnections) { MihomoRelatedConnectionsView(store: store, selection: $0) }
        .task(id: RefreshKey(revision: store.revision, scope: scope, active: active)) {
            guard active else { return }
            repeat {
                await store.refresh(scope)
                if scope != .overview && scope != .connections { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            } while !Task.isCancelled
        }
    }
    @ViewBuilder private func content(_ value: MihomoSection) -> some View {
        if store.connection == nil {
            ContentUnavailableView {
                Label("连接你的 Mihomo", systemImage: "network")
            } description: {
                Text(store.configurationError ?? "通过右上角设置添加内核 API 和配置管理 API，开始管理远端服务。")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(value)
                    if let message = store.message { MihomoNotice(text: message) }
                    if let error = store.operationError { MihomoNotice(text: error, error: true) }
                    MihomoErrorBanner(store: store, tab: resourceScope(value))
                    switch value {
                    case .overview: overview
                    case .statistics:
                        MihomoStatisticsView(store: store, section: $statistic, filter: $filter, openConnections: { next in
                            relatedConnections = .init(filter: next, connectionID: store.connection?.id ?? "",
                                snapshots: store.connections.filter { next.matches($0) })
                        }, samplingActive: active && section == .statistics)
                    case .lines: MihomoNodesView(store: store, group: $nodeGroup, section: $lineSection)
                    case .configuration:
                        MihomoConfigurationView(store: store, section: $configurationSection,
                            openPage: { page = $0 }, perform: { action = $0 })
                    }
                }.padding(20)
            }.background(MihomoStyle.background).refreshable { await store.refresh(resourceScope(value)) }
        }
    }
    private func resourceScope(_ value: MihomoSection) -> MihomoTab {
        switch value {
        case .overview: return .overview
        case .statistics: return .connections
        case .lines: return .nodes
        case .configuration: return configurationSection.scope
        }
    }
    private func header(_ value: MihomoSection) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(value.rawValue).font(.largeTitle.bold())
                Text(store.connection?.name ?? "").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
    private var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label {
                        Text(store.data["kernel"]?["status"].text ?? "状态未读取")
                    } icon: {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(store.data["kernel"]?["status"].text == "running" ? Color.green : Color.secondary)
                    }.font(.caption)
                    Spacer()
                    Text(store.data["version"]?["version"].text ?? "—")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    MihomoKernelUptimeView(state: store.data["kernel"] ?? .null, active: active && section == .overview)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("重启内核", systemImage: "restart") { restartConfirmation = true }
                        .disabled(store.busy || store.data["kernel"] == nil)
                }.font(.caption)
                Text(store.routeTitle)
                    .font(.caption).foregroundStyle(.secondary)
            }
            MihomoTrafficView(store: store, active: active && section == .overview) {
                configurationSection = .routing; section = .configuration
            }
            HStack(spacing: 12) {
                MihomoOverviewCount(value: store.connections.count, title: "活跃连接") {
                    filter = .init(); statistic = .connections; section = .statistics
                }
                Divider()
                MihomoOverviewCount(value: Set(store.connections.map(MihomoTraffic.sourceIP).filter { !$0.isEmpty }).count, title: "来源 IP") {
                    statistic = .devices; section = .statistics
                }
            }.fixedSize(horizontal: false, vertical: true).mihomoCard()
            fallbackPolicy
            HStack {
                Text("当前配置").font(.headline); Spacer()
                Button("管理 ›") { configurationSection = .subscriptions; section = .configuration }.font(.caption)
            }
            if let profile = store.profiles.first(where: \.active) {
                MihomoSubscriptionQuota(store: store, profile: profile, showsName: true).mihomoCard()
            } else { MihomoNotice(text: "当前基础配置尚未读取。") }
        }
    }
    private var modeTitle: String {
        switch store.data["configs"]?["mode"].text { case "rule": return "规则"; case "global": return "全局代理"; case "direct": return "全部直连"; default: return "未读取" }
    }
    private var fallbackPolicy: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("兜底策略").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                if let target = store.fallbackTarget {
                    if store.fallbackGroup != nil {
                        MihomoMenuRow(title: target,
                            detail: "当前选择 · " + MihomoRouting.selectionPath(target, proxies: store.proxies).dropFirst().joined(separator: " → ").nonEmpty(or: "未提供单一节点")) {
                            nodeGroup = target; lineSection = .groups; section = .lines
                        }
                    } else { Text(target).font(.subheadline.weight(.medium)).textSelection(.enabled) }
                    Text(store.data["configs"]?["mode"].text == "rule" ? "MATCH · 未匹配其他规则的连接" : "当前为\(modeTitle)模式，兜底规则未参与分流")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(store.data["rules"] == nil ? "兜底规则尚未读取" : "未配置 MATCH 兜底规则")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }.mihomoCard()
        }
    }
}

private extension String {
    func nonEmpty(or fallback: String) -> String { isEmpty ? fallback : self }
}

private struct MihomoOverviewCount: View {
    let value: Int
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text("\(value)").font(.title3.weight(.semibold))
                Text(title).font(.caption)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
