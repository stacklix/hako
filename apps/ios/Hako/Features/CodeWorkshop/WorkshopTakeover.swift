import SwiftUI

struct WorkshopTakeoverPreview: Decodable, Identifiable {
    struct Process: Decodable { let id: Int; let name: String }
    struct Session: Decodable, Identifiable { let id: String; let title: String; let project: String }
    let id: String
    let threadId: String
    let expiresAt: Int64
    let process: Process
    let sessions: [Session]
}

struct WorkshopTakeoverResult: Decodable {
    let threadId: String
    let terminated: Bool
    let access: WorkshopThreadAccess
    let message: String
    var released: Bool { ["available", "workshop"].contains(access.state) }
}

struct WorkshopTakeoverView: View {
    @ObservedObject var conversation: WorkshopConversation
    @Environment(\.dismiss) private var dismiss
    @State private var preview: WorkshopTakeoverPreview?
    @State private var loading = false
    @State private var executing = false
    @State private var error: String?

    var body: some View {
        SettingsSheet(title: "强制接管", isBusy: executing) {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("将结束占用方的 Codex 进程。")
                            Text("以下会话中的任务可能中断，已保存的会话历史保留。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }.listRowBackground(Color.clear)
                if loading {
                    Section { ProgressView("正在检查占用进程和影响范围…") }
                }
                if let preview {
                    Section("占用进程") {
                        LabeledContent(preview.process.name, value: "PID \(preview.process.id)")
                            .frame(maxWidth: .infinity)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                    Section {
                        ForEach(preview.sessions) { session in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(session.title).font(.subheadline.weight(.medium))
                                        Spacer(minLength: 0)
                                        if session.id == preview.threadId {
                                            Text("当前会话").font(.caption2).foregroundStyle(HakoStyle.link)
                                        }
                                    }
                                    Text("\(session.project.isEmpty ? "未知项目" : session.project) · 占用中")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        HStack {
                            Text("受影响的会话")
                            Spacer()
                            Text("\(preview.sessions.count) 个 · \(Set(preview.sessions.map(\.project)).count) 个项目")
                        }
                    }
                    Section {
                        Text("确认前会再次检查。占用方或影响范围变化时，需要重新确认。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button(role: .destructive) { Task { await confirm(preview) } } label: {
                            HStack {
                                if executing { ProgressView().controlSize(.small) }
                                Text(executing ? "正在接管…" : "结束占用进程并接管")
                            }
                        }
                        .buttonStyle(HakoActionButtonStyle(destructive: true))
                        .disabled(executing || loading || !conversation.canTakeover)
                        Button("取消") { dismiss() }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(HakoStyle.link).disabled(executing)
                    }.listRowBackground(Color.clear)
                }
                if let error {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("重新检查影响范围") { Task { await load() } }
                            .disabled(loading || executing)
                    }
                }
            }
            .refreshable { await load() }
        }
        .task { await load() }
    }

    private func load() async {
        guard !loading, !executing else { return }
        loading = true; preview = nil; error = nil
        defer { loading = false }
        do { preview = try await conversation.previewTakeover() }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }

    private func confirm(_ preview: WorkshopTakeoverPreview) async {
        guard !executing, !loading else { return }
        executing = true; error = nil
        defer { executing = false }
        do {
            let result = try await conversation.confirmTakeover(preview)
            if result.released { dismiss() }
            else { self.preview = nil; error = result.message }
        } catch {
            self.preview = nil
            self.error = error is CancellationError ? "接管结果尚待确认，请重新检查占用状态。" : error.localizedDescription
        }
    }
}
