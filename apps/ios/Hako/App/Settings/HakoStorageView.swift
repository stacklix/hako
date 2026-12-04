import SwiftUI

struct HakoStorageView: View {
    @State private var report: HakoStorageReport?
    @State private var loading = false
    @State private var error: String?
    @State private var filter: HakoStorageUsage?

    var body: some View {
        SettingsSheet(title: "存储与缓存") {
            Form {
                Section {
                    if let report {
                        LabeledContent("文件总大小", value: size(report.totalBytes))
                        LabeledContent("检查时间", value: report.scannedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if loading { ProgressView("正在读取文件信息…") }
                    Button { Task { await refresh() } } label: { Label("重新检查", systemImage: "arrow.clockwise") }
                        .disabled(loading)
                    Picker("查看范围", selection: $filter) {
                        Text("全部").tag(Optional<HakoStorageUsage>.none)
                        ForEach(HakoStorageUsage.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                } footer: {
                    Text("只查看文件信息，不读取文件正文、不删除数据。用途状态来自当前版本的路径登记；修改时间不是最后使用时间，未登记也不代表可以删除。钥匙串和系统剪贴板不在统计范围内。")
                }
                if let report {
                    let visible = report.entries.filter { filter == nil || $0.usage == filter }
                    Section("本机数据") {
                        if visible.isEmpty { Text("没有符合条件的数据").foregroundStyle(.secondary) }
                        ForEach(visible) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(entry.title).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(size(entry.bytes)).font(.subheadline.monospacedDigit())
                                }
                                Text(entry.usage.title).font(.caption.weight(.medium))
                                    .foregroundStyle(entry.usage == .retired ? Color.orange : entry.usage == .active ? Color.green : Color.secondary)
                                Text(entry.purpose).font(.footnote).foregroundStyle(.secondary)
                                Text(entry.area.title + " / " + entry.path).font(.caption.monospaced()).textSelection(.enabled)
                                Text("\(entry.files) 个文件 · 修改于 " + (entry.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "未知"))
                                    .font(.caption).foregroundStyle(.secondary)
                                if entry.incomplete { Text("包含未扫描的链接项目").font(.caption).foregroundStyle(.orange) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        }
                    }
                    if !report.issues.isEmpty { Section("未完整读取") { ForEach(report.issues, id: \.self) { Text($0).font(.footnote).foregroundStyle(.orange) } } }
                }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
            }
            .refreshable { await refresh() }
            .task { await refresh() }
        }
    }

    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    @MainActor private func refresh() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        let task = Task.detached(priority: .utility) { try HakoStorageInspection.scan(roots: HakoStorageInspection.appRoots) }
        do {
            let result = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            try Task.checkCancellation()
            report = result
        } catch is CancellationError { }
        catch { self.error = "无法完成本机存储检查，请稍后重试。" }
    }
}
