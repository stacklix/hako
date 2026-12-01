import SwiftUI

enum VLogsTab: String, CaseIterable, Identifiable {
    case overview = "概览", search = "检索", favorites = "收藏"
    var id: Self { self }
    var symbol: String { switch self { case .overview: "chart.bar.xaxis"; case .search: "magnifyingglass"; case .favorites: "star" } }
}

struct VictoriaLogsView: View {
    @StateObject private var store = VLogsStore()
    @Environment(\.scenePhase) private var phase
    @State private var tab = VLogsTab.overview
    @State private var settings = false
    @State private var detail: VLogsRecord?
    @State private var input = ""
    @FocusState private var inputFocused: Bool
    @State private var savingFavorite = false
    @State private var favoriteName = ""
    @State private var refreshID = UUID()
    @State private var visible = false
    @State private var moreTask: Task<Void, Never>?
    private struct Work: Hashable { let revision: UUID; let query: VLogsQuery; let tab: VLogsTab; let active: Bool; let live: Bool; let refresh: UUID }
    private var active: Bool { visible && phase == .active && !settings && detail == nil }
    private var work: Work { Work(revision: store.revision, query: store.query, tab: tab, active: active, live: store.live, refresh: refreshID) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if store.connection == nil {
                    ContentUnavailableView("连接日志平台", systemImage: "text.alignleft", description: Text("统一查看各个来源的日志，检索请求并定位异常。"))
                    Button("配置日志连接") { settings = true }.buttonStyle(HakoActionButtonStyle())
                } else {
                    if let error = store.error { notice(error) }
                    switch tab {
                    case .overview: overview
                    case .search: search
                    case .favorites: favorites
                    }
                    if store.loading { ProgressView("正在查询…").font(.footnote).frame(maxWidth: .infinity) }
                    if let date = tab == .overview ? store.updated : store.resultsUpdated {
                        Text("\(date.formatted(date: .omitted, time: .standard)) 更新 · \(store.routeTitle)")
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
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("日志平台连接设置")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
        .sheet(isPresented: $settings) { VLogsSettingsView(store: store) }
        .sheet(item: $detail) { record in VLogsDetailView(store: store, record: record, isQueryResult: store.query.usesLogsQL) { field, value in store.filter(field: field, value: value); input = store.query.input; tab = .search; detail = nil } }
        .alert("收藏当前查询", isPresented: $savingFavorite) {
            TextField("收藏名称", text: $favoriteName)
            Button("取消", role: .cancel) { }
            Button("保存") { do { try store.favorite(name: favoriteName) } catch { store.error = error.localizedDescription } }
        } message: { Text("保存来源、筛选条件和时间范围，不保存日志内容。") }
        .onAppear { store.load(); input = store.query.input; visible = true }
        .onDisappear { visible = false; store.live = false; moreTask?.cancel() }
        .onChange(of: store.query.usesLogsQL) { _, _ in input = store.query.input }
        .onChange(of: active) { _, value in if !value { store.live = false; moreTask?.cancel() } }
        .task(id: work) {
            guard active, tab != .favorites else { return }
            if store.live { await store.follow() }
            else if tab == .overview || !store.showingLiveResults { await store.refresh(search: tab == .search) }
        }
        .refreshable { store.prepareHistorical(); refreshID = UUID() }
    }
    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("VICTORIALOGS").font(.caption2.weight(.semibold)).tracking(1.5).foregroundStyle(.blue)
                Text(tab == .overview ? "日志" : tab == .search ? "日志检索" : "收藏查询").font(.largeTitle.bold())
                Text(tab == .overview ? "集中查看，快速定位。" : tab == .search ? (store.query.usesLogsQL ? "直接输入 LogsQL 查询" : "搜索内容与请求路径") : "把常用排查路径留在手边。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if store.connection != nil && tab != .favorites && !(tab == .search && store.query.usesLogsQL) {
                VLogsSourceButton(sources: store.sources, selected: store.query.sources, title: store.query.sourceLabel) { store.setSources($0) }
            }
            if tab == .search, store.connection != nil {
                Button { applyInput(); favoriteName = ""; savingFavorite = true } label: { Image(systemName: "star") }.accessibilityLabel("收藏当前查询")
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
        VLogsOverviewView(store: store, active: active) { input = store.query.input; tab = .search }
    }
    private var rangePicker: some View {
        VLogsDropdown(title: "时间范围", valueText: store.query.range.title,
                      options: VLogsRange.allCases.map { .init(value: $0, title: $0.title) },
                      selection: Binding(get: { store.query.range }, set: { store.setRange($0) }))
    }
    private var search: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(store.query.usesLogsQL ? "LogsQL 查询语句" : "搜索内容与路径").font(.caption).foregroundStyle(.secondary)
                        TextField(store.query.usesLogsQL ? "例如 server:=\"ecs\"" : "搜索内容、路径…", text: $input, axis: .vertical)
                            .font(store.query.usesLogsQL ? .subheadline.monospaced() : .body)
                            .lineLimit(1...6).focused($inputFocused).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.search).onSubmit(submit)
                            .accessibilityLabel(store.query.usesLogsQL ? "LogsQL 查询语句" : "搜索内容或请求路径")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { inputFocused = true })
                Button("查询", action: submit).font(.caption).padding(12)
            }.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            if store.query.usesLogsQL {
                HStack(alignment: .top) {
                    Text("完整 LogsQL 语句 · 时间范围仍生效").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Link("语法", destination: URL(string: "https://docs.victoriametrics.com/victorialogs/logsql/")!)
                }.font(.caption2)
            } else {
                HStack {
                    groupPicker
                    VLogsDropdown<String?>(title: "状态码", valueText: store.query.status.map { $0 == "5xx" ? "5xx 错误" : $0.isEmpty ? "未知状态" : $0 } ?? "全部状态",
                                           options: [.init(value: nil, title: "全部状态"), .init(value: "5xx", title: "5xx 错误")] + store.statuses.filter { $0.value != "5xx" }.map { .init(value: $0.value, title: $0.value.isEmpty ? "未知状态" : $0.value) },
                                           selection: $store.query.status, maxLabelWidth: 72)
                    facetPicker("级别", values: store.levels, selection: $store.query.level)
                }.font(.caption)
            }
            ViewThatFits(in: .horizontal) {
                HStack { rangePicker; Spacer(minLength: 12); queryActions }
                VStack(alignment: .leading, spacing: 8) {
                    rangePicker
                    HStack { Spacer(minLength: 0); queryActions }
                }
            }
            if let window = store.query.fixedWindow {
                HStack(alignment: .top, spacing: 10) {
                    Text(window.title).font(.caption2).monospacedDigit()
                    Spacer(minLength: 0)
                    Button { store.query.fixedWindow = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清除固定时间窗口")
                }.foregroundStyle(.blue).padding(10).background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            if let stream = store.query.streamID {
                HStack { Text("日志流 " + stream).font(.caption2.monospaced()).lineLimit(2); Spacer(minLength: 0); Button { store.query.streamID = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("清除日志流筛选") }
                    .foregroundStyle(.secondary)
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) { Text(store.live ? "实时日志" : "查询结果").font(.headline); Text("\(store.records.count) 条已加载").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button {
                    if store.live { store.live = false }
                    else { applyInput(); store.query.fixedWindow = nil; store.live = true }
                } label: {
                    Label("实时", systemImage: store.live ? "checkmark.square.fill" : "square")
                        .font(.caption)
                        .foregroundStyle(store.live ? Color.accentColor : Color.secondary)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(store.loading)
                .accessibilityLabel("实时日志")
                .accessibilityAddTraits(store.live ? .isSelected : [])
                .accessibilityValue(store.live ? "已勾选" : "未勾选")
            }
            if store.query.usesLogsQL {
                Text("实时需保留 _time，不支持 stats、sort、limit 等管道；这类语句请点“查询”。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if store.showingLiveResults { Text("\(store.live ? "跟随新日志" : "实时已暂停") · 仅保留最近 1000 条 / 4 MiB；已移出 \(store.liveDiscarded) 条").font(.caption).foregroundStyle(.secondary) }
            LazyVStack(spacing: 0) {
                ForEach(store.records) { record in
                    Button { store.live = false; detail = record } label: {
                        if store.query.usesLogsQL { VLogsFieldsRow(record: record) }
                        else { VLogsRecordRow(record: record) }
                    }.buttonStyle(.plain)
                    Divider()
                }
            }
            if store.records.isEmpty && !store.loading && store.error == nil {
                ContentUnavailableView(store.live ? "等待新日志" : "没有查询结果", systemImage: "text.magnifyingglass", description: Text(store.live ? "实时接口会延迟数秒返回新日志。" : store.query.usesLogsQL ? "尝试调整 LogsQL 语句或时间范围。" : "尝试调整来源、时间范围或筛选条件。"))
            }
            if store.hasMore && !store.live { Button { moreTask = Task { await store.more() } } label: { if store.loadingMore { ProgressView() } else { Text("加载更多") } }.buttonStyle(HakoActionButtonStyle(primary: false)).disabled(store.loadingMore) }
        }
    }
    private func facetPicker(_ title: String, values: [VLogsFacet], selection: Binding<String?>) -> some View {
        VLogsDropdown<String?>(title: title, valueText: selection.wrappedValue.map { $0.isEmpty ? "未标注" + title : $0 } ?? "全部" + title,
                               options: [.init(value: nil, title: "全部" + title)] + values.map { .init(value: $0.value, title: $0.label) },
                               selection: selection, maxLabelWidth: 72)
    }
    private var groupPicker: some View {
        VLogsDropdown<String?>(title: store.query.groupTitle + "筛选",
                               valueText: store.query.domain.map { $0.isEmpty ? "未标注域名" : $0 } ?? store.query.service.map { $0.isEmpty ? "未标注服务" : $0 } ?? "全部" + store.query.groupTitle,
                               options: [.init(value: nil, title: "全部" + store.query.groupTitle)] + store.groups.map { .init(value: $0.id, title: $0.label + ($0.kind == .domain ? " · 域名" : " · 服务")) },
                               selection: Binding(get: { store.query.groupSelection }, set: { id in store.selectGroup(store.groups.first { $0.id == id }) }), maxLabelWidth: 96)
    }
    private var queryActions: some View {
        HStack(spacing: 12) {
            Button(store.query.usesLogsQL ? "关键词搜索" : "LogsQL 查询", action: switchInputMode)
                .accessibilityLabel(store.query.usesLogsQL ? "切换为关键词搜索" : "切换为 LogsQL 查询")
            Button("重置") {
                if store.query.usesLogsQL { input = "*"; store.query.logsQL = "*"; store.prepareHistorical() }
                else { input = ""; store.resetFilters() }
            }
        }.font(.caption).lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
    private func applyInput() {
        if store.query.usesLogsQL { store.query.logsQL = input }
        else { store.query.keyword = input }
    }
    private func switchInputMode() {
        store.prepareHistorical()
        var next = store.query
        if next.usesLogsQL { next.logsQL = nil }
        else { next.keyword = input; next.logsQL = next.expression }
        store.query = next; input = next.input
    }
    private func submit() { store.prepareHistorical(); applyInput(); refreshID = UUID() }
    private var favorites: some View {
        VStack(alignment: .leading, spacing: 14) {
            favoritePreset("服务端异常", status: "5xx"); favoritePreset("未授权访问", status: "401")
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
        VStack(alignment: .leading, spacing: 7) { Text(message).font(.footnote).foregroundStyle(.orange); Button("重新查询") { store.prepareHistorical(); refreshID = UUID() }.font(.footnote) }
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
            HStack { Text(record.group.label).lineLimit(1).truncationMode(.middle); Spacer(); Text(VLogsFormat.milliseconds(record["duration"])); Image(systemName: "chevron.right") }.font(.caption2).foregroundStyle(.secondary)
        }.padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}
