import SwiftUI
import UIKit

struct HakoLogsView: View {
    @Environment(\.scenePhase) private var scenePhase
    // Hold the model without observing it here. Only the log-dependent child
    // views subscribe, so incoming entries cannot rebuild the filter Pickers.
    @State private var snapshot = HakoLogsSnapshot()
    @State private var source: HakoLogSource?
    @State private var level: HakoLogLevel?
    @State private var search = ""
    @State private var confirmingClear = false
    private let fixedSource: HakoLogSource?
    private let title: String

    init(source: HakoLogSource? = nil, title: String = "日志") {
        fixedSource = source
        self.title = title
        _source = State(initialValue: source)
    }

    var body: some View {
        List {
            Section {
                if fixedSource == nil {
                    Picker("子应用", selection: $source) {
                        Text("全部").tag(Optional<HakoLogSource>.none)
                        ForEach(HakoLogSource.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    .logRowSeparators()
                }
                Picker("级别", selection: $level) {
                    Text("全部").tag(Optional<HakoLogLevel>.none)
                    ForEach(HakoLogLevel.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                .logRowSeparators()
                HakoLogCopyButton(snapshot: snapshot, source: fixedSource, title: title)
                    .logRowSeparators()
            } footer: { Text("仅保存在本机，保留最近 \(HakoLogStore.capacity) 条。HTTP 请求头、响应头和不超过 8 KiB 的文本正文会脱敏后记录。") }
            HakoLogEntriesSection(snapshot: snapshot, source: source, level: level, search: search)
        }
        .navigationTitle(title)
        .searchable(text: $search, prompt: "搜索日志内容")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HakoLogActions(snapshot: snapshot, source: source, level: level, search: search,
                               fixedSource: fixedSource) { confirmingClear = true }
            }
        }
        .hakoDeleteConfirmation(Text(fixedSource.map { "清空本机\($0.rawValue)日志？" } ?? "清空本机全部日志？"), isPresented: $confirmingClear) {
            HakoLogStore.shared.clear(source: fixedSource)
            snapshot.reload()
        }
        .refreshable { snapshot.reload() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            snapshot.reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                snapshot.reload()
            }
        }
        .privacySensitive()
    }
}

@MainActor private final class HakoLogsSnapshot: ObservableObject {
    @Published private(set) var entries: [HakoLogEntry] = []
    @Published private(set) var storageIssue: String?

    func filtered(source: HakoLogSource?, level: HakoLogLevel? = nil, search: String = "") -> [HakoLogEntry] {
        entries.filter { entry in
            (source == nil || entry.source == source) && (level == nil || entry.level == level)
                && (search.isEmpty || (entry.message + "\n" + entry.detail).localizedCaseInsensitiveContains(search))
        }
    }

    func reload() {
        let next = HakoLogStore.shared.snapshot()
        // Entries are immutable. Equal ordered IDs mean there is no new data,
        // including when the rolling store is already at its capacity.
        if !entries.map(\.id).elementsEqual(next.entries.map(\.id)) { entries = next.entries }
        if storageIssue != next.issue { storageIssue = next.issue }
    }
}

private struct HakoLogEntriesSection: View {
    @ObservedObject var snapshot: HakoLogsSnapshot
    let source: HakoLogSource?
    let level: HakoLogLevel?
    let search: String
    private var filtered: [HakoLogEntry] { snapshot.filtered(source: source, level: level, search: search) }

    var body: some View {
        if let issue = snapshot.storageIssue { Section { Text(issue).foregroundStyle(.orange).font(.footnote) } }
        Section("\(filtered.count) 条日志 · 最新在前") {
            if filtered.isEmpty {
                ContentUnavailableView("暂无日志", systemImage: "doc.text.magnifyingglass", description: Text("操作子应用后返回查看，或调整筛选条件。"))
            }
            ForEach(filtered) { entry in
                NavigationLink { HakoLogDetailView(entry: entry) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.source.rawValue)
                            Text(entry.level.rawValue).foregroundStyle(entry.level == .error ? .red : entry.level == .warning ? .orange : .secondary)
                            Spacer()
                            Text(entry.time, format: .dateTime.hour().minute().second())
                        }.font(.caption).foregroundStyle(.secondary)
                        Text(entry.message).font(.subheadline).lineLimit(2)
                        if !entry.detail.isEmpty { Text(entry.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2) }
                    }.padding(.vertical, 3)
                }
                .logRowSeparators()
            }
        }
    }
}

private struct HakoLogCopyButton: View {
    @ObservedObject var snapshot: HakoLogsSnapshot
    let source: HakoLogSource?
    let title: String
    @State private var copied = false
    var body: some View {
        Button {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
            let text = HakoLogExport.text(title: title, entries: snapshot.filtered(source: source), version: version)
            HakoClipboard.copy(text, localOnly: true)
            copied = true
        } label: {
            Label(copied ? "已复制全部日志" : "复制全部日志", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .disabled(snapshot.filtered(source: source).isEmpty)
    }
}

private struct HakoLogActions: View {
    @ObservedObject var snapshot: HakoLogsSnapshot
    let source: HakoLogSource?
    let level: HakoLogLevel?
    let search: String
    let fixedSource: HakoLogSource?
    let clear: () -> Void
    private var filtered: [HakoLogEntry] { snapshot.filtered(source: source, level: level, search: search) }
    var body: some View {
        Menu {
            ShareLink(item: filtered.map(\.text).joined(separator: "\n\n")) { Label("分享当前筛选的日志", systemImage: "square.and.arrow.up") }
                .disabled(filtered.isEmpty)
            Button(fixedSource.map { "清空\($0.rawValue)日志" } ?? "清空全部日志", systemImage: "trash", role: .destructive, action: clear)
                .disabled(snapshot.filtered(source: fixedSource).isEmpty)
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("日志操作")
    }
}

struct HakoLogDetailView: View {
    let entry: HakoLogEntry
    var title = "日志详情"
    @State private var copied = false
    var body: some View {
        List {
            Section {
                LabeledContent("子应用", value: entry.source.rawValue)
                    .logRowSeparators()
                LabeledContent("级别", value: entry.level.rawValue)
                    .logRowSeparators()
                LabeledContent("时间", value: entry.time.formatted(date: .complete, time: .standard))
                    .logRowSeparators()
            }
            Section("事件") { Text(entry.message).textSelection(.enabled) }
            if !entry.detail.isEmpty {
                Section {
                    Button {
                        HakoClipboard.copy(entry.detail, localOnly: true)
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制正文", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .logRowSeparators()
                    Text(entry.detail).font(.footnote.monospaced()).textSelection(.enabled)
                        .logRowSeparators()
                } header: { Text("详情") }
            }
        }
        .navigationTitle(title)
        .toolbar { ShareLink(item: entry.text) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享此条日志") }
        .privacySensitive()
    }
}

private extension View {
    func logRowSeparators() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
