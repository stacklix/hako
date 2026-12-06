import SwiftUI
import UIKit

struct VLogsAnalysisView: View {
    @ObservedObject var store: VLogsAnalysisStore
    let connection: VLogsConnection
    @State private var configuring = false
    @State private var selectingWindow = false
    @State private var editingQueryID = "primary"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { rangePicker; Spacer(minLength: 12); comparisonPicker }
                VStack(alignment: .leading, spacing: 6) { rangePicker; comparisonPicker }
            }
            if let window = store.request.fixedWindow, !store.request.usesQueryTime {
                Text(window.title).font(.caption2).foregroundStyle(.secondary)
            }
            queryTabs
            if let query = store.request.queries.first(where: { $0.id == editingQueryID }) {
                VLogsAnalysisQueryEditor(name: queryBinding(query.id, \.name), logsQL: queryBinding(query.id, \.logsQL),
                                         title: query.name, removable: store.request.queries.count > 1,
                                         remove: { store.request.removeQuery(query.id); editingQueryID = "primary" })
                    .id(query.id)
            }
            HStack {
                Text(timeHint).font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("查询", action: run).font(.caption).padding(12).disabled(!canRun).accessibilityLabel("运行全部 LogsQL 查询")
            }
            if store.request.queries.count > 1 {
                Text("共用横轴 · 数值字段可分别配置")
                    .font(.caption2).foregroundStyle(.secondary)
            }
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
            VLogsAnalysisWindowView(initial: store.request.fixedWindow ?? VLogsWindow(range: store.request.range)) { store.request.fixedWindow = $0; store.request.queryTime = false }
        }
        .onChange(of: store.request.additionalQueries) { _, _ in
            if !store.request.queries.contains(where: { $0.id == editingQueryID }) { editingQueryID = "primary" }
        }
    }
    private var rangePicker: some View {
        Menu {
            Button("由 QL 指定时间") { store.request.queryTime = true; store.request.comparison = .none }
            Divider()
            ForEach(VLogsRange.allCases) { range in
                Button(range.title) { store.request.range = range; store.request.fixedWindow = nil; store.request.queryTime = false }
            }
            Divider()
            Button("今天") {
                let now = Date.now
                store.request.queryTime = false
                store.request.fixedWindow = VLogsWindow(start: Calendar.current.startOfDay(for: now), end: now)
            }
            Button("昨天") {
                let end = Calendar.current.startOfDay(for: .now)
                store.request.queryTime = false
                if let start = Calendar.current.date(byAdding: .day, value: -1, to: end) { store.request.fixedWindow = VLogsWindow(start: start, end: end) }
            }
            Button("自定义时间…") { selectingWindow = true }
        } label: {
            HStack(spacing: 5) { Text("时间范围").foregroundStyle(.secondary); Text(store.request.usesQueryTime ? "由 QL 指定" : store.request.fixedWindow == nil ? store.request.range.title : "自定义"); Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)) }
                .font(.caption).foregroundStyle(.primary).padding(.vertical, 6)
        }.accessibilityLabel("分析时间范围")
    }
    private var comparisonPicker: some View {
        VLogsDropdown(title: "时段对比", valueText: "时段 · " + store.request.comparison.title,
                      options: VLogsAnalysisComparison.allCases.map { .init(value: $0, title: $0.title) },
                      selection: $store.request.comparison).disabled(store.request.usesQueryTime)
    }
    private var canRun: Bool { !store.loading && (try? store.request.validatedQueries()) != nil }
    private var queryTabs: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(store.request.queries.enumerated()), id: \.element.id) { index, query in
                            Button { editingQueryID = query.id } label: {
                                Text(String(UnicodeScalar(65 + index)!) + " · " + query.name).font(.caption).lineLimit(1)
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .background(editingQueryID == query.id ? Color.primary : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(editingQueryID == query.id ? Color(.systemBackground) : Color.primary)
                            }.buttonStyle(.plain).id(query.id).accessibilityAddTraits(editingQueryID == query.id ? .isSelected : [])
                        }
                    }
                }.scrollIndicators(.hidden)
                    .onChange(of: editingQueryID) { _, value in proxy.scrollTo(value) }
            }
            Button {
                if let id = store.request.addQuery(copying: editingQueryID) { editingQueryID = id }
            } label: { Image(systemName: "plus").frame(minWidth: 44, minHeight: 44) }
                .disabled(store.request.queries.count >= VLogsAnalysisRequest.queryLimit).accessibilityLabel("添加查询对比")
        }
    }
    private var timeHint: String { store.request.usesQueryTime ? "由 QL 指定时间；无 _time 条件则查询全部时间" : "共用上方选择的时间范围" }
    private func queryBinding(_ id: String, _ key: WritableKeyPath<VLogsAnalysisQuery, String>) -> Binding<String> {
        Binding(get: {
            if id == "primary" { return key == \.name ? store.request.queryName ?? "" : store.request.logsQL }
            return (store.request.additionalQueries ?? []).first { $0.id == id }?[keyPath: key] ?? ""
        }, set: { value in
            if id == "primary" {
                if key == \.name { store.request.queryName = value } else { store.request.logsQL = value }
                return
            }
            guard let index = store.request.additionalQueries?.firstIndex(where: { $0.id == id }) else { return }
            store.request.additionalQueries?[index][keyPath: key] = value
        })
    }
    private func run() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil); store.run(connection: connection) }
    private func resultPanel(_ result: VLogsAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.displayTitle).font(.headline)
                    if result.queries.count > 1 {
                        Text("\(result.queries.count) 组查询 · " + (store.presentation.x ?? "单值") + " 共用横轴").font(.caption2).foregroundStyle(.secondary)
                    } else if let y = store.presentation.y {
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
                    if let window = result.window { Text("当前：" + window.title) }
                    Text(result.request.comparison.title + "：" + result.comparisonWindow!.title)
                    Text("时间轴按相同时刻对齐；表格保留原始时间。")
                }.font(.caption2).foregroundStyle(.secondary)
            }
        }.vlogsPanel()
    }
}

private struct VLogsAnalysisQueryEditor: View {
    @Binding var name: String
    @Binding var logsQL: String
    let title: String
    let removable: Bool
    let remove: () -> Void
    @FocusState private var focused: Bool
    @FocusState private var nameFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text("名称").font(.caption2).foregroundStyle(.secondary)
                    TextField(title, text: $name).font(.caption).focused($nameFocused).accessibilityLabel(title + "名称").textInputAutocapitalization(.never).autocorrectionDisabled()
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { nameFocused = true })
                Menu {
                    ForEach(VLogsAnalysisExample.allCases) { example in
                        Button(example.rawValue) { logsQL = example.query }
                    }
                } label: { Text("示例").font(.caption).frame(minWidth: 44, minHeight: 44) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.borderless).accessibilityLabel("选择 LogsQL 查询示例")
                if removable {
                    Button(role: .destructive, action: remove) { Image(systemName: "trash").frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("移除" + title)
                }
            }.padding(.horizontal, 16).padding(.top, 12)
            VStack(alignment: .leading, spacing: 6) {
                Text("LogsQL 查询").font(.caption2).foregroundStyle(.secondary)
                TextField("输入 LogsQL 查询…", text: $logsQL, axis: .vertical).font(.subheadline.monospaced()).lineLimit(2...6)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(title + " LogsQL 查询")
            }.padding(.horizontal, 16).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { focused = true })
        }.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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
                        ForEach(result.commonColumns.filter { $0.name != draft.y }) { column in Text(column.name).tag(Optional(column.name)) }
                    }.vlogsSeparator()
                    if result.queries.count == 1 { Picker("数值字段", selection: $draft.y) {
                        Text("未选择").tag(String?.none)
                        ForEach(result.numericFields, id: \.self) { name in Text(name).tag(Optional(name)) }
                    }.vlogsSeparator() }
                    Picker("数值单位", selection: $draft.unit) { ForEach(VLogsAnalysisUnit.allCases) { Text($0.rawValue).tag($0) } }.vlogsSeparator()
                } footer: { Text("横轴、数值和分组来自本次查询结果。修改显示方式无需重新查询。百分比单位使用 0–100 数值，不自动乘以 100。") }
                if result.queries.count > 1 {
                    Section("每组查询的数值字段") {
                        ForEach(result.queries) { query in
                            Picker(query.name, selection: Binding(get: { draft.metrics?[query.id] }, set: { value in
                                var metrics = draft.metrics ?? [:]; metrics[query.id] = value; draft.metrics = metrics
                            })) {
                                Text("自动识别").tag(String?.none)
                                ForEach(result.numericFields(queryID: query.id), id: \.self) { Text($0).tag(Optional($0)) }
                            }.vlogsSeparator()
                        }
                    }
                }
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
        .onChange(of: draft.metrics) { _, _ in removeConflicts() }
    }
    private func removeConflicts() {
        let x = draft.x, y = draft.y
        draft.groups.removeAll { $0 == x || $0 == y || (draft.metrics ?? [:]).values.contains($0) }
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
                        if result.queries.count > 1 { cell("查询", secondary: true) }
                        if result.comparisonWindow != nil { cell("时段", secondary: true) }
                        ForEach(fields, id: \.self) { cell($0, secondary: true) }
                    }.padding(.vertical, 8)
                    Divider()
                    ForEach(result.rows.prefix(limit)) { row in
                        Button { selected = row } label: {
                            HStack(alignment: .top, spacing: 12) {
                                if result.queries.count > 1 { cell(result.queryLabel(row.queryID), secondary: true) }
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
                    if result.queries.count > 1 { Section { LabeledContent("查询", value: result.queryLabel(row.queryID)) } }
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
