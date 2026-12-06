import SwiftUI

enum VLogsTab: String, CaseIterable, Identifiable {
    case overview = "概览", search = "检索", analysis = "分析", favorites = "收藏"
    var id: Self { self }
    var symbol: String { switch self { case .overview: "chart.bar.xaxis"; case .search: "magnifyingglass"; case .analysis: "chart.xyaxis.line"; case .favorites: "star" } }
}

struct VictoriaLogsView: View {
    @StateObject private var store = VLogsStore()
    @StateObject private var analysis = VLogsAnalysisStore()
    @StateObject private var agent = VLogsAgentSession()
    @Environment(\.scenePhase) private var phase
    @State private var tab = VLogsTab.overview
    @State private var settings = false
    @State private var showsAgent = false
    @State private var detail: VLogsRecord?
    @State private var input = ""
    @FocusState private var inputFocused: Bool
    @State private var savingFavorite = false
    @State private var savingAnalysis = false
    @State private var favoriteName = ""
    @State private var refreshID = UUID()
    @State private var visible = false
    @State private var moreTask: Task<Void, Never>?
    private struct Work: Hashable { let revision: UUID; let query: VLogsQuery; let tab: VLogsTab; let active: Bool; let live: Bool; let refresh: UUID; let searchRevision: UUID; let step: Int }
    private var active: Bool { visible && phase == .active && !settings && !showsAgent && detail == nil }
    private var work: Work { Work(revision: store.revision, query: store.query, tab: tab, active: active, live: store.live, refresh: refreshID, searchRevision: store.searchRevision, step: store.timelineStep) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if store.connection == nil {
                    ContentUnavailableView("连接日志平台", systemImage: "text.alignleft", description: Text("统一查看各个来源的日志，检索请求并定位异常。"))
                    Button("配置日志连接") { settings = true }.buttonStyle(HakoActionButtonStyle())
                } else {
                    if let error = store.error, tab != .analysis { notice(error) }
                    switch tab {
                    case .overview: overview
                    case .search: search
                    case .analysis: if let connection = store.connection { VLogsAnalysisView(store: analysis, connection: connection) }
                    case .favorites: favorites
                    }
                    if store.loading && (tab == .overview || tab == .search) { ProgressView("正在查询…").font(.footnote).frame(maxWidth: .infinity) }
                    if let date = tab == .overview ? store.updated : tab == .search ? store.resultsUpdated : nil {
                        Text("\(date.formatted(date: .omitted, time: .standard)) 更新 · \(store.routeTitle)" + (tab == .search ? (store.live ? " · 5 秒自动刷新" : store.searchPaused ? " · 已暂停" : "") : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = store.configurationError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                    Button("重新读取配置") { store.load() }
                }
            }.padding(20)
        }
        .background(Color(.systemGroupedBackground)).navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: openAgent) { Image(systemName: "bubble.left") }
                    .accessibilityLabel("日志助手").disabled(store.connection == nil)
                Button { settings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("日志平台连接设置")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
        .sheet(isPresented: $settings) { VLogsSettingsView(store: store) }
        .sheet(isPresented: $showsAgent) {
            VLogsAgentSheet(agent: agent, store: store, analysis: analysis) { result in
                if result.kind == .analysis {
                    do {
                        if let chart = try result.chartResult() { analysis.show(chart, presentation: result.presentation); tab = .analysis }
                    } catch { store.error = error.localizedDescription }
                } else {
                    store.live = false; store.query = result.query; input = store.query.input
                    store.requestSearch(); tab = .search
                }
                showsAgent = false
            }
        }
        .sheet(isPresented: $savingAnalysis) { VLogsAnalysisFavoriteEditor(store: analysis) }
        .sheet(item: $detail) { record in VLogsDetailView(store: store, record: record, isQueryResult: store.query.usesLogsQL) { field, value in store.filter(field: field, value: value); input = store.query.input; tab = .search; detail = nil } }
        .alert("收藏当前查询", isPresented: $savingFavorite) {
            TextField("收藏名称", text: $favoriteName)
            Button("取消", role: .cancel) { }
            Button("保存") { do { try store.favorite(name: favoriteName) } catch { store.error = error.localizedDescription } }
        } message: { Text("保存来源、筛选条件和时间范围，不保存日志内容。") }
        .onAppear { store.load(); analysis.load(); input = store.query.input; visible = true }
        .onDisappear { visible = false; store.live = false; moreTask?.cancel(); analysis.cancel() }
        .onChange(of: store.query.usesLogsQL) { _, _ in input = store.query.input }
        .onChange(of: active) { _, value in if !value { store.live = false; moreTask?.cancel(); analysis.cancel() } }
        .onChange(of: tab) { _, value in if value != .analysis { analysis.cancel() } }
        .onChange(of: store.revision) { _, _ in analysis.connectionChanged(); showsAgent = false; agent.invalidateConnection() }
        .task(id: work) {
            guard active, tab == .overview || tab == .search else { return }
            if tab == .search { await store.searchLoop() }
            else { await store.refresh(search: false) }
        }
        .refreshable {
            if tab == .analysis, let connection = store.connection { analysis.run(connection: connection) }
            else { store.requestSearch(); refreshID = UUID() }
        }
    }
    private func openAgent() {
        guard let connection = store.connection else { return }
        let context: VLogsAgentContext
        if tab == .analysis {
            var request = analysis.result?.request ?? analysis.request
            if !request.usesQueryTime, let window = analysis.result?.window { request.fixedWindow = window }
            context = .init(query: VLogsQuery(range: request.range, logsQL: request.logsQL.isEmpty ? "*" : request.logsQL,
                fixedWindow: analysis.result?.window ?? request.fixedWindow, grouping: store.configuration.grouping), analysis: request.logsQL.isEmpty ? nil : request)
        } else if tab == .search {
            var query = store.searchSnapshot?.query ?? store.query
            if let snapshot = store.searchSnapshot { query.fixedWindow = snapshot.window }
            context = .init(query: query)
        } else { context = .init(query: store.overviewQuery()) }
        agent.connect(connection, revision: store.revision, initial: context)
        showsAgent = true
    }
    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("VICTORIALOGS").font(.caption2.weight(.semibold)).tracking(1.5).foregroundStyle(.blue)
                Text(tab == .overview ? "日志" : tab == .search ? "日志检索" : tab == .analysis ? "日志分析" : "收藏查询").font(.largeTitle.bold())
                if tab != .analysis {
                    Text(tab == .overview ? "集中查看，快速定位。" : tab == .search ? (store.query.usesLogsQL ? "直接输入 LogsQL 查询" : "搜索内容与请求路径") : "把常用排查路径留在手边。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if store.connection != nil && (tab == .overview || tab == .search && !store.query.usesLogsQL) {
                VLogsSourceButton(sources: store.sources, selected: store.query.sources, title: store.query.sourceLabel) { store.setSource($0) }
            }
            if tab == .search, store.connection != nil {
                Button { applyInput(); favoriteName = ""; savingFavorite = true } label: { Image(systemName: "star") }.accessibilityLabel("收藏当前查询")
            }
            if tab == .analysis, store.connection != nil {
                Button { savingAnalysis = true } label: { Image(systemName: "star") }
                    .accessibilityLabel("收藏当前分析")
            }
        }
    }
    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(VLogsTab.allCases) { value in
                Button { store.live = false; tab = value } label: {
                    VStack(spacing: 5) { Image(systemName: value.symbol).font(.system(size: 20)); Text(value.rawValue).font(.caption2) }
                        .foregroundStyle(tab == value ? Color.blue : Color.secondary).frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.plain).accessibilityAddTraits(tab == value ? .isSelected : [])
            }
        }.background(Color(.secondarySystemGroupedBackground)).overlay(alignment: .top) { Divider() }
    }
    private var overview: some View {
        VLogsOverviewView(store: store, active: active)
    }
    private var rangePicker: some View {
        VLogsDropdown(title: "时间范围", valueText: store.query.range.title,
                      options: VLogsRange.allCases.map { .init(value: $0, title: $0.title) },
                      selection: Binding(get: { store.query.range }, set: { store.setRange($0) }))
    }
    private var search: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(store.query.usesLogsQL ? "LogsQL 查询语句" : "搜索内容与路径")
                            .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 6).contentShape(Rectangle()).onTapGesture { inputFocused = true }
                        Button(store.query.usesLogsQL ? "关键词搜索" : "LogsQL", action: switchInputMode).font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(store.query.usesLogsQL ? "例如 server:=\"ecs\"" : "搜索内容、路径…", text: $input, axis: .vertical)
                            .font(store.query.usesLogsQL ? .subheadline.monospaced() : .subheadline)
                            .lineLimit(1...6).focused($inputFocused).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.search).onSubmit(submit)
                            .accessibilityLabel(store.query.usesLogsQL ? "LogsQL 查询语句" : "搜索内容或请求路径")
                    }.padding(.vertical, 3).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { inputFocused = true })
                }.padding(12)
                Button("查询", action: submit).font(.caption).padding(12)
            }.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { HStack(spacing: 12) { rangePicker; liveToggle }; Spacer(minLength: 8); searchActions }
                VStack(alignment: .leading, spacing: 0) {
                    HStack { rangePicker; liveToggle; Spacer(minLength: 0) }
                    HStack { Spacer(minLength: 0); searchActions }
                }
            }
            if !store.query.usesLogsQL && !store.query.editableFilters.activeKeys.isEmpty { VLogsFilterChips(store: store) }
            if store.query.usesLogsQL {
                HStack(alignment: .top) {
                    Text("完整 LogsQL 语句 · 时间范围仍生效").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Link("语法", destination: URL(string: "https://docs.victoriametrics.com/victorialogs/logsql/")!)
                }.font(.caption2)
            }
            if let window = store.query.fixedWindow {
                HStack(alignment: .top, spacing: 10) {
                    Text(window.title).font(.caption2).monospacedDigit()
                    Spacer(minLength: 0)
                    Button { store.query.fixedWindow = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("清除固定时间窗口")
                }.foregroundStyle(.blue).padding(10).background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            VLogsSearchTimelineView(store: store, active: active)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("查询结果").font(.headline)
                    Text(resultsCount).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 4)
                if store.live { Text("同步更新中").font(.caption2).foregroundStyle(.secondary) }
            }
            LazyVStack(spacing: 0) {
                ForEach(store.records) { record in
                    Button { store.live = false; detail = record } label: {
                        if store.query.usesLogsQL { VLogsFieldsRow(record: record) }
                        else { VLogsRecordRow(record: record, grouping: store.grouping) }
                    }.buttonStyle(.plain)
                    Divider()
                }
            }
            if store.records.isEmpty && !store.loading && store.error == nil {
                ContentUnavailableView("没有查询结果", systemImage: "text.magnifyingglass", description: Text("尝试调整搜索条件或时间范围。"))
            }
            if store.hasMore && !store.live {
                Button { moreTask = Task { await store.more() } } label: { if store.loadingMore { ProgressView() } else { Text("加载更多") } }.buttonStyle(HakoActionButtonStyle(primary: false)).disabled(store.loadingMore)
            }
        }
    }
    private var resultsCount: String {
        let loaded = "\(store.records.count) 条已加载"
        guard store.searchSnapshot?.query == store.query, let total = store.timeline?.total else { return loaded }
        return loaded + " · 共 " + total.formatted() + " 条"
    }
    private var searchActions: some View {
        HStack(spacing: 13) {
            if !store.query.usesLogsQL { VLogsFilterButton(store: store) }
            Button("重置") {
                if store.query.usesLogsQL { input = "*"; store.query.logsQL = "*"; store.requestSearch() }
                else { input = ""; store.resetFilters() }
                refreshID = UUID()
            }.font(.system(size: 12)).frame(minHeight: 40)
        }.fixedSize(horizontal: true, vertical: false)
    }
    private var liveToggle: some View {
        Button {
            if store.live { store.live = false }
            else { applyInput(); store.query.fixedWindow = nil; store.live = true }
        } label: {
            Label("实时", systemImage: store.live ? "checkmark.square.fill" : "square")
                .font(.system(size: 12)).foregroundStyle(store.live ? Color.accentColor : Color.secondary)
                .frame(minWidth: 44, minHeight: 40).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("图表与日志列表实时刷新")
            .accessibilityAddTraits(store.live ? .isSelected : []).accessibilityValue(store.live ? "已勾选，每 5 秒刷新" : "未勾选")
    }
    private func applyInput() {
        if store.query.usesLogsQL { store.query.logsQL = input }
        else { store.query.keyword = input }
    }
    private func switchInputMode() {
        var next = store.query
        if next.usesLogsQL { next.logsQL = nil }
        else {
            next.keyword = input
            do { next.logsQL = try next.validatedExpression() }
            catch { store.error = error.localizedDescription; return }
        }
        store.query = next; input = next.input
    }
    private func submit() { store.requestSearch(); applyInput(); refreshID = UUID() }
    private var favorites: some View {
        VStack(alignment: .leading, spacing: 14) {
            favoritePreset("服务端异常", status: "5xx"); favoritePreset("未授权访问", status: "401")
            if !analysis.favorites.isEmpty { Text("分析收藏").font(.headline) }
            ForEach(analysis.favorites) { favorite in
                HStack {
                    Button {
                        analysis.open(favorite); tab = .analysis
                        if let connection = store.connection { analysis.run(connection: connection) }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(favorite.name, systemImage: "chart.xyaxis.line")
                            Text(favorite.presentation.chart.rawValue + " · " + (favorite.request.fixedWindow == nil ? favorite.request.range.title : "固定时间范围") + " · " + favorite.request.comparison.title)
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                    Button(role: .destructive) { do { try analysis.removeFavorite(favorite.id) } catch { store.error = error.localizedDescription } }
                    label: { Image(systemName: "trash") }.accessibilityLabel("删除分析收藏 \(favorite.name)")
                }.vlogsPanel()
            }
            if let error = analysis.configurationError {
                Text(error).font(.footnote).foregroundStyle(.orange)
                Button("重新读取分析收藏") { analysis.load() }
            }
            if !store.configuration.favorites.isEmpty { Text("日志查询收藏").font(.headline) }
            ForEach(store.configuration.favorites) { favorite in
                HStack {
                    Button { store.query = favorite.query; input = favorite.query.input; tab = .search } label: {
                        VStack(alignment: .leading, spacing: 5) { Text(favorite.name); Text(favorite.query.scopeLabel + " · " + favorite.query.range.title).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                    Button(role: .destructive) { do { try store.removeFavorite(favorite.id) } catch { store.error = error.localizedDescription } } label: { Image(systemName: "trash") }.accessibilityLabel("删除收藏 \(favorite.name)")
                }.vlogsPanel()
            }
            Text("收藏保存在此设备的钥匙串中。全部来源会包含后续新接入的来源。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func favoritePreset(_ title: String, status: String) -> some View {
        Button { store.query = VLogsQuery(status: status); input = ""; tab = .search } label: {
            HStack { Image(systemName: "star"); Text(title); Spacer(); Text("最近 24 小时").font(.caption).foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption2) }.vlogsPanel()
        }.buttonStyle(.plain)
    }
    private func notice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 7) { Text(message).font(.footnote).foregroundStyle(.orange); Button("重新查询") { store.requestSearch(); refreshID = UUID() }.font(.footnote) }
    }
}

extension View {
    func vlogsPanel() -> some View { padding(16).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16)) }
}

struct VLogsFieldsRow: View {
    let record: VLogsRecord
    private var keys: [String] { Array(record.fields.keys.sorted().prefix(5)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(keys, id: \.self) { key in
                VStack(alignment: .leading, spacing: 3) {
                    Text(key).font(.caption2).foregroundStyle(.secondary)
                    Text(record[key].isEmpty ? "（空）" : record[key])
                        .font(.caption.monospaced()).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Text(record.fields.count > keys.count ? "另有 \(record.fields.count - keys.count) 个字段 · 查看详情" : "查看详情")
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
            }.font(.caption2).foregroundStyle(.secondary)
        }.padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct VLogsRecordRow: View {
    let record: VLogsRecord
    let grouping: VLogsGrouping
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(record.source).foregroundStyle(.blue)
                Text(record.time?.formatted(date: .omitted, time: .standard) ?? record["_time"]).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(record["level"].isEmpty ? "未知级别" : record["level"].uppercased()).foregroundStyle(record["level"] == "error" ? Color.red : Color.secondary)
            }.font(.caption2)
            HStack(alignment: .firstTextBaseline) {
                if !record["request.method"].isEmpty { Text(record["request.method"]).foregroundStyle(.secondary) }
                Text(record["request.uri"].isEmpty ? record.message : record["request.uri"]).lineLimit(3)
                Spacer(minLength: 4)
                if !record["status"].isEmpty { Text(record["status"]).foregroundStyle((Int(record["status"]) ?? 0) >= 500 ? Color.red : Color.primary) }
            }.font(.subheadline)
            HStack { Text(record.group(using: grouping).label).lineLimit(1).truncationMode(.middle); Spacer(); Text(VLogsFormat.milliseconds(record["duration"])); Image(systemName: "chevron.right") }.font(.caption2).foregroundStyle(.secondary)
        }.padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}
