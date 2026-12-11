import SwiftUI

struct AssistantHistorySheet: View {
    let name: String
    let entries: () async throws -> [AssistantConversationHistory.Entry]
    let messages: (UUID) async throws -> [AssistantHistoryMessage]
    let resume: (UUID) async -> Bool
    var statuses: [UUID: String] = [:]
    var pendingIDs: Set<UUID> = []
    var openDirectly: Set<UUID> = []
    var revision = ""
    @Environment(\.dismiss) private var dismiss
    @State private var history: [AssistantConversationHistory.Entry] = []
    @State private var loading = true
    @State private var error: String?
    @State private var resuming = false

    var body: some View {
        SettingsSheet(title: "历史会话", isBusy: resuming) {
            List {
                Section {
                    if loading { ProgressView("正在读取会话…") }
                    else if let error { Text(error).foregroundStyle(.red) }
                    else if history.isEmpty { Text("暂无历史会话").foregroundStyle(.secondary) }
                    if pendingIDs.isEmpty { ForEach(history) { entry in row(entry) } }
                } footer: {
                    Text("新建会话后，原对话、图片和操作结果仍保留在本机。")
                }
                if !pendingIDs.isEmpty {
                    Section("待处理 · \(pendingIDs.count)") {
                        ForEach(history.filter { pendingIDs.contains($0.id) }) { entry in row(entry) }
                    }
                    Section("已完成与其他会话") {
                        ForEach(history.filter { !pendingIDs.contains($0.id) }) { entry in row(entry) }
                    }
                }
            }
            .navigationDestination(for: AssistantConversationHistory.Entry.self) { entry in
                AssistantHistoryDetail(name: name, entry: entry, load: { try await messages(entry.id) }, resume: {
                    resuming = true
                    defer { resuming = false }
                    if await resume(entry.id) { dismiss(); return true }
                    return false
                })
            }
        }
        .task(id: revision) {
            do { history = try await entries() }
            catch { self.error = "无法读取历史会话：" + error.localizedDescription }
            loading = false
        }
    }

    @ViewBuilder private func row(_ entry: AssistantConversationHistory.Entry) -> some View {
        Group {
            if openDirectly.contains(entry.id) {
                Button {
                    guard !resuming else { return }
                    resuming = true
                    Task {
                        defer { resuming = false }
                        if await resume(entry.id) { dismiss() }
                        else { error = "无法打开会话，请重试。" }
                    }
                } label: { rowLabel(entry) }.buttonStyle(.plain).disabled(resuming)
            } else {
                NavigationLink(value: entry) { rowLabel(entry) }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }

    private func rowLabel(_ entry: AssistantConversationHistory.Entry) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if pendingIDs.contains(entry.id) {
                Circle().fill(.red).frame(width: 6, height: 6).padding(.top, 7).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Text(entry.title).lineLimit(2)
                    Spacer(minLength: 0)
                    if let status = statuses[entry.id] {
                        Text(status).font(.caption).foregroundStyle(pendingIDs.contains(entry.id) ? .primary : .secondary)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(.quaternary, in: Capsule())
                    }
                }
                if !entry.preview.isEmpty { Text(entry.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                Text(entry.updatedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if openDirectly.contains(entry.id) { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).padding(.top, 6) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AssistantHistoryDetail: View {
    let name: String
    let entry: AssistantConversationHistory.Entry
    let load: () async throws -> [AssistantHistoryMessage]
    let resume: () async -> Bool
    @State private var messages: [AssistantHistoryMessage] = []
    @State private var loading = true
    @State private var switching = false
    @State private var error: String?
    @State private var preview: AssistantImageSelection?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if loading { ProgressView("正在读取会话…") }
                    ForEach(messages) { message in
                        if message.isUser {
                            AssistantUserMessage(text: message.text, images: message.images) { images, index in
                                preview = .init(images: images, index: index)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 7) {
                                Label(name, systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                                if let html = message.html {
                                    AssistantReplyView(html: html, confirmation: message.confirmationSymbols.map { .init(itemSymbols: $0) })
                                }
                                else { Text(verbatim: message.text).textSelection(.enabled) }
                                if let outcome = message.outcome { Text(verbatim: outcome).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                            }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 10) {
                Text("历史结果仅供查看，打开会话不会重复执行。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(switching ? "正在打开…" : "继续对话") {
                    switching = true
                    Task {
                        if !(await resume()) { error = "无法打开会话，请返回后重试。" }
                        switching = false
                    }
                }.buttonStyle(HakoActionButtonStyle()).disabled(loading || switching || error != nil)
            }.padding(16)
        }
        .background(HakoStyle.background)
        .navigationTitle(entry.title).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(switching)
        .interactiveDismissDisabled(switching)
        .sheet(item: $preview) { AssistantPhotoPreview(images: $0.images, selection: $0.index) }
        .task {
            do { messages = try await load() }
            catch { self.error = "无法读取会话：" + error.localizedDescription }
            loading = false
        }
    }
}
