import SwiftUI

struct VLogsOverviewView: View {
    @ObservedObject var store: VLogsStore
    let active: Bool
    let showSearch: () -> Void
    @State private var inventory = VLogsOverviewInventory.groups
    @State private var expanded = false
    @State private var field: VLogsFacet?
    @State private var streamInfo = false
    private struct InventoryWork: Hashable { let revision: UUID; let sources: [String]?; let range: VLogsRange; let window: VLogsWindow?; let active: Bool; let inventory: VLogsOverviewInventory }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let metrics = store.overviewMetrics, let summary = store.summary, store.summaryIsCurrent {
                metricsPanel(metrics)
                HStack(spacing: 12) {
                    errorButton("服务端错误", count: summary.errors, status: "5xx")
                    errorButton("未授权请求", count: summary.unauthorized, status: "401")
                }
                HakoUnderlineTabs(title: "日志统计明细", options: VLogsOverviewInventory.allCases, selection: $inventory, label: \.rawValue)
                inventoryPanel(summary: summary)
                Text(metrics.window.title + "\n变化率对比前一个等长时段。来源与时间范围联动全部指标。")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if !store.loading && store.error == nil { Text("正在准备日志统计…").foregroundStyle(.secondary) }
        }
        .task(id: InventoryWork(revision: store.revision, sources: store.query.sources, range: store.query.range, window: store.overviewMetrics?.window, active: active, inventory: inventory)) {
            guard active, let window = store.overviewMetrics?.window else { return }
            await store.loadInventory(inventory, window: window)
        }
        .onChange(of: inventory) { _, _ in expanded = false }
        .onChange(of: store.query.sources) { _, _ in expanded = false }
        .sheet(item: $field) { value in
            if let window = store.overviewMetrics?.window {
                VLogsFieldValuesView(store: store, field: value.value, window: window) { selected in
                    store.overviewDrill(window: window, field: value.value, value: selected)
                    field = nil; showSearch()
                }
            }
        }
        .sheet(isPresented: $streamInfo) {
            SettingsSheet(title: "日志流数量") {
                VStack(alignment: .leading, spacing: 18) {
                    Text((store.overviewMetrics?.streams ?? 0).formatted() + " 个").font(.largeTitle.weight(.semibold)).monospacedDigit()
                    Text("当前来源与时间范围内不同 _stream_id 的数量。日志流由平台的流字段组合决定，不等于来源、服务或域名数量。")
                    Button("查看日志流") { inventory = .streams; streamInfo = false }.buttonStyle(HakoActionButtonStyle(primary: false))
                }.padding(20)
            }
        }
    }
    private func metricsPanel(_ metrics: VLogsOverviewMetrics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("日志总量").font(.caption).foregroundStyle(.secondary); Spacer(); rangeMenu }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(metrics.total.formatted()).font(.system(size: 42, weight: .semibold)).monospacedDigit()
                Text("条").font(.caption).foregroundStyle(.secondary)
            }
            change(metrics, compact: false)
            Divider().padding(.vertical, 4)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("平均写入速率").font(.caption).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(metrics.rate.formatted(.number.precision(.fractionLength(0...3)))).font(.title2.weight(.semibold)).monospacedDigit()
                        Text("条 / 秒").font(.caption).foregroundStyle(.secondary)
                    }
                    change(metrics, compact: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Button { streamInfo = true } label: { Label("日志流数量", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel("日志流数量说明")
                    HStack(alignment: .firstTextBaseline, spacing: 4) { Text(metrics.streams.formatted()).font(.title2.weight(.semibold)).monospacedDigit(); Text("个").font(.caption).foregroundStyle(.secondary) }
                    Text("当前范围内去重").font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.fixedSize(horizontal: false, vertical: true)
        }.vlogsPanel()
    }
    private var rangeMenu: some View {
        VLogsDropdown(title: "概览时间范围", valueText: store.query.range.title,
                      options: VLogsRange.allCases.map { .init(value: $0, title: $0.title) },
                      selection: Binding(get: { store.query.range }, set: { store.setRange($0) }))
    }
    @ViewBuilder private func change(_ metrics: VLogsOverviewMetrics, compact: Bool) -> some View {
        if let change = metrics.change {
            HStack(spacing: 5) {
                Text((change >= 0 ? "↑ " : "↓ ") + abs(change).formatted(.percent.precision(.fractionLength(2)))).monospacedDigit()
                if !compact { Text("较前一时段").foregroundStyle(.secondary) }
            }.font(.caption2).accessibilityLabel("较前一个等长时段\(change >= 0 ? "增加" : "减少")\(abs(change).formatted(.percent))")
        } else { Text("前一时段无日志").font(.caption2).foregroundStyle(.secondary) }
    }
    private func errorButton(_ title: String, count: Int64, status: String) -> some View {
        Button { store.overviewDrill(status: status); showSearch() } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack { Text(title + " · " + status).font(.caption2).foregroundStyle(.secondary); Spacer(minLength: 0); Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary) }
                Text(count.formatted()).font(.title2.weight(.semibold)).monospacedDigit()
            }.frame(maxWidth: .infinity, alignment: .leading).vlogsPanel()
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func inventoryPanel(summary: VLogsSummary) -> some View {
        if inventory == .groups {
            inventoryHeading("\(summary.groups.count) 个" + store.query.groupTitle, count: "日志条数")
            LazyVStack(spacing: 0) {
                ForEach(expanded ? summary.groups : Array(summary.groups.prefix(5))) { group in
                    Button { store.overviewDrill(group: group); showSearch() } label: { inventoryRow(group.label, subtitle: group.kind == .domain ? "请求域名" : "服务", count: group.count) }.buttonStyle(.plain)
                    Divider()
                }
            }
            expandButton(total: summary.groups.count, limit: 5)
            if summary.groups.isEmpty { Text("当前范围暂无日志").font(.caption).foregroundStyle(.secondary) }
        } else {
            if store.inventoryLoading { ProgressView("正在读取\(inventory.rawValue)…").font(.caption) }
            if let error = store.inventoryError {
                Text(error).font(.footnote).foregroundStyle(.orange)
                Button("重新读取") { Task { if let window = store.overviewMetrics?.window { await store.loadInventory(inventory, window: window) } } }.font(.caption)
            }
            if inventory == .fields, let fields = store.overviewFields {
                inventoryHeading("\(fields.count) 个字段", count: "取值分布")
                LazyVStack(spacing: 0) {
                    ForEach(expanded ? fields : Array(fields.prefix(8))) { value in
                        Button { field = value } label: {
                            HStack { Text(value.value).font(.subheadline).lineLimit(2); Spacer(); Text("查看取值").font(.caption).foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }.padding(.vertical, 13).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
                expandButton(total: fields.count, limit: 8)
                if fields.isEmpty { Text("当前范围暂无字段").font(.caption).foregroundStyle(.secondary) }
            } else if inventory == .streams, let streams = store.overviewStreams {
                inventoryHeading("\(streams.count) 个日志流", count: "日志条数")
                LazyVStack(spacing: 0) {
                    ForEach(expanded ? streams : Array(streams.prefix(8))) { stream in
                        Button { store.overviewDrill(stream: stream); showSearch() } label: { inventoryRow(stream.title, subtitle: stream.labels, count: stream.count) }.buttonStyle(.plain)
                        Divider()
                    }
                }
                expandButton(total: streams.count, limit: 8)
                if streams.isEmpty { Text("当前范围暂无日志流").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
    private func inventoryHeading(_ title: String, count: String) -> some View { HStack { Text(title); Spacer(); Text(count) }.font(.caption2).foregroundStyle(.secondary) }
    private func inventoryRow(_ title: String, subtitle: String, count: Int64) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) { Text(title).font(.subheadline).lineLimit(2); Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
            Spacer(minLength: 4); Text(count.formatted()).font(.subheadline).monospacedDigit(); Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
        }.padding(.vertical, 13).contentShape(Rectangle())
    }
    @ViewBuilder private func expandButton(total: Int, limit: Int) -> some View {
        if total > limit { Button(expanded ? "收起" : "查看全部 \(total) 项 →") { expanded.toggle() }.font(.caption).padding(.top, 3) }
    }
}

private struct VLogsFieldValuesView: View {
    @ObservedObject var store: VLogsStore
    let field: String
    let window: VLogsWindow
    let select: (String) -> Void
    @State private var values: [VLogsFacet] = []
    @State private var loading = true
    @State private var error: String?
    @State private var refresh = UUID()
    var body: some View {
        SettingsSheet(title: field) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text(window.title).font(.caption).foregroundStyle(.secondary)
                    if loading { ProgressView("正在读取取值分布…") }
                    if let error { Text(error).font(.footnote).foregroundStyle(.orange); Button("重新读取") { refresh = UUID() }.font(.caption) }
                    if !loading && error == nil {
                        Text("\(values.count) 种取值 · 点击继续检索").font(.caption).foregroundStyle(.secondary)
                        ForEach(values) { value in
                            Button { select(value.value) } label: {
                                HStack(alignment: .top, spacing: 12) { Text(value.value.isEmpty ? "（空）" : value.value).font(.subheadline.monospaced()).frame(maxWidth: .infinity, alignment: .leading); Text(value.count.formatted() + " 条").font(.caption).monospacedDigit() }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                        if values.isEmpty { Text("当前范围暂无取值").foregroundStyle(.secondary) }
                    }
                }.padding(20)
            }
            .task(id: refresh) {
                loading = true; error = nil
                let generation = store.revision, expression = store.query.sourceExpression
                defer { loading = false }
                do {
                    guard let connection = store.connection else { throw CancellationError() }
                    let operation = try await VLogsStore.client(connection).operation()
                    let result = try await operation.overviewValues(field: field, query: expression, window: window)
                    try Task.checkCancellation()
                    guard generation == store.revision else { throw CancellationError() }
                    values = result
                } catch { if !HTTPTransport.isTaskCancellation(error), generation == store.revision { self.error = error.localizedDescription } }
            }
        }
    }
}
