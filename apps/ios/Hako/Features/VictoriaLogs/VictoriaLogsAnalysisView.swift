import SwiftUI

struct VLogsAnalysisView: View {
    @ObservedObject var store: VLogsAnalysisStore
    let connection: VLogsConnection
    @FocusState private var queryFocused: Bool
    @State private var configuring = false
    @State private var selectingWindow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { rangePicker; Spacer(minLength: 12); comparisonPicker }
                VStack(alignment: .leading, spacing: 6) { rangePicker; comparisonPicker }
            }
            if let window = store.request.fixedWindow {
                Text(window.title).font(.caption2).foregroundStyle(.secondary)
            }
            queryEditor
            if let error = store.configurationError {
                Text(error).font(.footnote).foregroundStyle(.orange)
                Button("重新读取分析收藏") { store.load() }.font(.caption)
            }
            if let error = store.error { Text(error).font(.footnote).foregroundStyle(.orange) }
            if store.loading {
                HStack(spacing: 7) { ProgressView().controlSize(.small); Text(store.result == nil ? "正在查询…" : "正在查询 · 当前展示上次结果") }.font(.caption).foregroundStyle(.secondary)
            } else if store.isStale {
                Text("查询条件已修改 · 当前显示上次成功结果").font(.caption2).foregroundStyle(.secondary)
            }
            if let result = store.result {
                resultPanel(result)
                HStack(alignment: .top) {
                    Text("\(result.rows.count) 行 · \(result.columns.count) 个字段 · \(result.duration.formatted(.number.precision(.fractionLength(2)))) 秒")
                        .foregroundStyle(.secondary).monospacedDigit()
                    Spacer(minLength: 8)
                    if store.presentation.chart != .table { Button("查看数据 →") { store.presentation.chart = .table } }
                }.font(.caption2)
                Text(result.updated.formatted(date: .omitted, time: .standard) + " 更新 · " + result.routeTitle)
                    .font(.caption2).foregroundStyle(.secondary)
            } else if !store.loading {
                ContentUnavailableView("编写查询开始分析", systemImage: "chart.xyaxis.line",
                                       description: Text("输入 LogsQL 或选择示例。图表根据返回的时间、数值和分组字段生成。"))
            }
        }
        .sheet(isPresented: $configuring) {
            if let result = store.result { VLogsAnalysisConfigurationView(result: result, initial: store.presentation) { store.presentation = $0 } }
        }
        .sheet(isPresented: $selectingWindow) {
            VLogsAnalysisWindowView(initial: store.request.fixedWindow ?? VLogsWindow(range: store.request.range)) { store.request.fixedWindow = $0 }
        }
    }
    private var rangePicker: some View {
        Menu {
            ForEach(VLogsRange.allCases) { range in
                Button(range.title) { store.request.range = range; store.request.fixedWindow = nil }
            }
            Divider()
            Button("今天") {
                let now = Date.now
                store.request.fixedWindow = VLogsWindow(start: Calendar.current.startOfDay(for: now), end: now)
            }
            Button("昨天") {
                let end = Calendar.current.startOfDay(for: .now)
                if let start = Calendar.current.date(byAdding: .day, value: -1, to: end) { store.request.fixedWindow = VLogsWindow(start: start, end: end) }
            }
            Button("自定义时间…") { selectingWindow = true }
        } label: {
            HStack(spacing: 5) { Text("时间范围").foregroundStyle(.secondary); Text(store.request.fixedWindow == nil ? store.request.range.title : "自定义"); Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)) }
                .font(.caption).foregroundStyle(.primary).padding(.vertical, 6)
        }.accessibilityLabel("分析时间范围")
    }
    private var comparisonPicker: some View {
        VLogsDropdown(title: "对比", valueText: store.request.comparison.title,
                      options: VLogsAnalysisComparison.allCases.map { .init(value: $0, title: $0.title) },
                      selection: $store.request.comparison, showsTitle: true)
    }
    private var queryEditor: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("LogsQL 查询").font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Menu("示例") {
                        ForEach(VLogsAnalysisExample.allCases) { example in
                            Button(example.rawValue) {
                                store.request.logsQL = example.query
                                store.request.comparison = example == .days ? .previousDay : .none
                                run()
                            }
                        }
                    }.font(.caption)
                }
                TextField("输入 LogsQL 查询…", text: $store.request.logsQL, axis: .vertical)
                    .font(.subheadline.monospaced()).lineLimit(1...).focused($queryFocused)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("LogsQL 查询语句")
                    .padding(.vertical, 3)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background { Color.clear.contentShape(Rectangle()).onTapGesture { queryFocused = true } }
            HStack(spacing: 10) {
                Text("时间范围随上方选择生效").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(action: run) { Label("查询", systemImage: "play") }
                    .buttonStyle(HakoActionButtonStyle()).fixedSize(horizontal: true, vertical: false)
                    .disabled(store.loading || store.request.logsQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("运行 LogsQL 分析查询")
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
    private func run() { queryFocused = false; store.run(connection: connection) }
    private func resultPanel(_ result: VLogsAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.displayTitle).font(.headline)
                    if let y = store.presentation.y {
                        Text(y + (store.presentation.groups.isEmpty ? "" : " · 按 " + store.presentation.groups.joined(separator: ", ") + " 分组"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button { configuring = true } label: { Label("配置", systemImage: "slider.horizontal.3") }.font(.caption)
                    .disabled(result.rows.isEmpty || store.loading)
            }
            if result.rows.isEmpty {
                Text("当前时间范围没有返回数据，请调整查询或时间范围。")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100)
            } else {
                Picker("图表类型", selection: $store.presentation.chart) {
                    ForEach(VLogsAnalysisChart.allCases) { type in Text(type.rawValue).tag(type) }
                }.pickerStyle(.segmented)
                if store.presentation.chart == .table { VLogsAnalysisTableView(result: result) }
                else { VLogsAnalysisChartView(result: result, presentation: store.presentation) }
            }
            if result.comparisonWindow != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前：" + result.window.title)
                    Text(result.request.comparison.title + "：" + result.comparisonWindow!.title)
                    Text("时间轴按相同时刻对齐；表格保留原始时间。")
                }.font(.caption2).foregroundStyle(.secondary)
            }
        }.vlogsPanel()
    }
}

private enum VLogsAnalysisExample: String, CaseIterable, Identifiable {
    case services = "服务对比", domains = "域名对比", days = "同域名两天对比", bytes = "传输流量", status = "状态码分布"
    var id: Self { self }
    var query: String {
        switch self {
        case .services: "* | stats by (_time:1h, service) count() as events"
        case .domains: "request.host:in(\"a.example.com\", \"b.example.com\") | stats by (_time:1h, request.host) count() as requests"
        case .days: "request.host:=\"a.example.com\" | stats by (_time:1h) count() as requests"
        case .bytes: "* | stats by (_time:1h, service) sum(body_bytes_sent) as bytes"
        case .status: "* | stats by (status) count() as requests"
        }
    }
}

private struct VLogsAnalysisWindowView: View {
    let initial: VLogsWindow
    let save: (VLogsWindow) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    init(initial: VLogsWindow, save: @escaping (VLogsWindow) -> Void) {
        self.initial = initial; self.save = save; _start = State(initialValue: initial.start); _end = State(initialValue: initial.end)
    }
    var body: some View {
        SettingsSheet(title: "分析时间范围", hasChanges: start != initial.start || end != initial.end,
                      saveEnabled: start < end, onSave: { save(VLogsWindow(start: start, end: end)); dismiss() }) {
            Form {
                Section {
                    DatePicker("开始时间", selection: $start).vlogsSeparator()
                    DatePicker("结束时间", selection: $end).vlogsSeparator()
                } footer: { Text("结束时间不包含在查询范围内。使用设备当前时区，前一天按日历日期计算。") }
                if start >= end { Section { Text("开始时间必须早于结束时间。").foregroundStyle(.orange) } }
            }
        }
    }
}

private struct VLogsAnalysisConfigurationView: View {
    let result: VLogsAnalysisResult
    let initial: VLogsAnalysisPresentation
    let save: (VLogsAnalysisPresentation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: VLogsAnalysisPresentation
    init(result: VLogsAnalysisResult, initial: VLogsAnalysisPresentation, save: @escaping (VLogsAnalysisPresentation) -> Void) {
        self.result = result; self.initial = initial; self.save = save; _draft = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: "图表配置", hasChanges: draft != initial, onSave: { save(draft); dismiss() }) {
            Form {
                Section {
                    HakoFormTextInput(title: "图表标题", placeholder: "查询结果", text: $draft.title)
                    Picker("横轴 / 分类字段", selection: $draft.x) {
                        Text("无（单值）").tag(String?.none)
                        ForEach(result.columns.filter { $0.name != draft.y }) { column in Text(column.name).tag(Optional(column.name)) }
                    }.vlogsSeparator()
                    Picker("数值字段", selection: $draft.y) {
                        Text("未选择").tag(String?.none)
                        ForEach(result.numericFields, id: \.self) { name in Text(name).tag(Optional(name)) }
                    }.vlogsSeparator()
                    Picker("数值单位", selection: $draft.unit) { ForEach(VLogsAnalysisUnit.allCases) { Text($0.rawValue).tag($0) } }.vlogsSeparator()
                } footer: { Text("横轴、数值和分组来自本次查询结果。修改显示方式无需重新查询。百分比单位使用 0–100 数值，不自动乘以 100。") }
                Section("系列分组") {
                    ForEach(result.columns.filter { $0.name != draft.x && $0.name != draft.y }) { column in
                        Toggle(column.name, isOn: Binding(get: { draft.groups.contains(column.name) }, set: { enabled in
                            if enabled { draft.groups.append(column.name) } else { draft.groups.removeAll { $0 == column.name } }
                        })).vlogsSeparator()
                    }
                    if result.columns.filter({ $0.name != draft.x && $0.name != draft.y }).isEmpty { Text("没有其他分组字段").foregroundStyle(.secondary) }
                }
                Section {
                    Picker("环形汇总方式", selection: $draft.reduction) { ForEach(VLogsAnalysisReduction.allCases) { Text($0.rawValue).tag($0) } }.vlogsSeparator()
                } footer: { Text("环形图按系列或分类汇总。平均值、分位数等指标请按统计含义选择汇总方式，或先在 LogsQL 中计算目标值。") }
            }
        }
        .onChange(of: draft.x) { _, _ in removeConflicts() }
        .onChange(of: draft.y) { _, _ in if draft.x == draft.y { draft.x = nil }; removeConflicts() }
    }
    private func removeConflicts() {
        let x = draft.x, y = draft.y
        draft.groups.removeAll { $0 == x || $0 == y }
    }
}

struct VLogsAnalysisFavoriteEditor: View {
    @ObservedObject var store: VLogsAnalysisStore
    @Environment(\.dismiss) private var dismiss
    private let initialName: String
    @State private var name: String
    @State private var error: String?
    init(store: VLogsAnalysisStore) {
        self.store = store; initialName = store.presentation.title; _name = State(initialValue: store.presentation.title)
    }
    private var valid: Bool { let value = name.trimmingCharacters(in: .whitespacesAndNewlines); return !value.isEmpty && value.count <= 100 }
    var body: some View {
        SettingsSheet(title: "收藏分析", hasChanges: name != initialName,
                      saveEnabled: valid && store.configurationError == nil, onSave: save, saveAccessibilityLabel: "保存分析收藏") {
            Form {
                Section {
                    HakoFormTextInput(title: "收藏名称", placeholder: "为这份分析命名", text: $name)
                } footer: { Text("保存查询语句、时间范围与图表配置，不保存日志内容。") }
                if let error = error ?? store.configurationError {
                    Section {
                        Text(error).foregroundStyle(.orange)
                        if store.configurationError != nil { Button("重新读取分析收藏") { store.load() } }
                    }
                }
            }
        }
    }
    private func save() {
        do { try store.saveFavorite(name: name); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

struct VLogsAnalysisTableView: View {
    let result: VLogsAnalysisResult
    @State private var limit = 100
    @State private var selected: VLogsAnalysisResult.Row?
    private var fields: [String] { result.columns.map(\.name) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 12) {
                        if result.comparisonWindow != nil { cell("时段", secondary: true) }
                        ForEach(fields, id: \.self) { cell($0, secondary: true) }
                    }.padding(.vertical, 8)
                    Divider()
                    ForEach(result.rows.prefix(limit)) { row in
                        Button { selected = row } label: {
                            HStack(alignment: .top, spacing: 12) {
                                if result.comparisonWindow != nil { cell(row.previous ? result.request.comparison.title : "当前时段", secondary: true) }
                                ForEach(fields, id: \.self) { cell(row.fields[$0] ?? "—") }
                            }.padding(.vertical, 10).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            if result.rows.count > limit { Button("显示更多（已展示 \(limit) / \(result.rows.count) 行）") { limit += 100 }.font(.caption) }
            Text("点选行查看完整字段与原始时间。").font(.caption2).foregroundStyle(.secondary)
        }
        .onChange(of: result.id) { _, _ in limit = 100 }
        .sheet(item: $selected) { row in
            SettingsSheet(title: "查询结果") {
                Form {
                    if result.comparisonWindow != nil { Section { LabeledContent("时段", value: row.previous ? result.request.comparison.title : "当前时段") } }
                    ForEach(fields, id: \.self) { field in
                        Section(field) { Text(row.fields[field] ?? "（缺失）").font(.callout.monospaced()).textSelection(.enabled) }
                    }
                }
            }
        }
    }
    private func cell(_ text: String, secondary: Bool = false) -> some View {
        Text(text).font(.caption.monospaced()).foregroundStyle(secondary ? Color.secondary : Color.primary)
            .lineLimit(3).frame(width: 150, alignment: .leading)
    }
}
