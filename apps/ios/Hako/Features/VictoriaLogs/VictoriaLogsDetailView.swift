import SwiftUI

struct VLogsDetailView: View {
    @ObservedObject var store: VLogsStore
    let record: VLogsRecord
    var isQueryResult = false
    var allowsFiltering = true
    let filter: (String, String) -> Void
    @State private var tab = "字段"
    @State private var context: [VLogsRecord] = []
    @State private var loading = false
    @State private var error: String?
    private var group: VLogsGroup { record.group(using: store.grouping) }
    var body: some View {
        SettingsSheet(title: isQueryResult ? "查询结果详情" : "日志详情") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !isQueryResult {
                        VLogsRecordRow(record: record, grouping: store.grouping)
                        Text(record.message).font(.subheadline.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).vlogsPanel()
                    }
                    HStack {
                        Picker("日志展示", selection: $tab) {
                            Text("字段").tag("字段"); Text("JSON").tag("JSON")
                            if !isQueryResult { Text("上下文").tag("上下文") }
                        }.pickerStyle(.segmented)
                        ShareLink(item: record.prettyJSON) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("导出当前日志 JSON")
                    }
                    if tab == "字段" {
                        if !isQueryResult && allowsFiltering { Text("点击来源、\(group.kind == .domain ? "域名" : "服务")、状态或级别继续筛选").font(.caption).foregroundStyle(.secondary) }
                        ForEach(record.fields.keys.sorted(), id: \.self) { key in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(key).font(.caption).foregroundStyle(.secondary)
                                if !isQueryResult && allowsFiltering && ["server", group.field, "status", "level"].contains(key) { Button(record[key].isEmpty ? "未标注" : record[key]) { filter(key, record[key]) }.font(.subheadline) }
                                else { Text(record[key]).font(.subheadline.monospaced()).textSelection(.enabled) }
                                Divider()
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if tab == "JSON" { Text(record.prettyJSON).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    else {
                        Text("同一日志流 · 前后 30 秒 · 最多 200 条。日志流相同不代表同一请求链路。").font(.caption).foregroundStyle(.secondary)
                        if loading { ProgressView() }
                        if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                        ForEach(context) { row in VLogsRecordRow(record: row, grouping: store.grouping); Divider() }
                        if !loading && error == nil && context.isEmpty { Text("当前时间窗没有日志").foregroundStyle(.secondary) }
                    }
                }.padding(20)
            }.background(Color(.systemGroupedBackground))
                .task(id: tab) {
                    guard tab == "上下文" else { return }
                    loading = true; error = nil
                    defer { loading = false }
                    do { context = try await store.context(record) }
                    catch { if !HTTPTransport.isTaskCancellation(error) { self.error = error.localizedDescription } }
                }
        }
    }
}
