import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct InvestmentAgentContainer: View {
    let store: InvestmentStore
    let page: String
    @ObservedObject private var requests = InvestmentShareRequests.shared
    @State private var selected: UUID?
    @State private var choseSession = false

    var body: some View {
        InvestmentAgentSheet(store: store, agent: selected.flatMap { requests.session(for: $0) } ?? .shared,
            page: page, requestID: selected, switchRequest: { id in selected = id; choseSession = true })
            .id(selected)
            .task {
                await requests.refresh()
                if !choseSession { selected = requests.preferredID }
            }
    }
}

@MainActor
struct InvestmentAgentSheet: View {


    private struct ToolSelection: Identifiable { let id: UUID }

    @ObservedObject private var store: InvestmentStore
    @ObservedObject private var agent: InvestmentAgentSession
    @ObservedObject private var requests = InvestmentShareRequests.shared
    private let page: String
    private let requestID: UUID?
    private let switchRequest: ((UUID?) -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var scrollFollowing = ConversationScrollFollowing()
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var expandedThinking: Set<UUID> = []
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var photoSelectionLimit = InvestmentAgentConversation.maximumImageCount
    @State private var imagePreview: AssistantImageSelection?
    @State private var selectedTool: ToolSelection?
    @State private var showsHistory = false
    @State private var showsPhotos = false
    @State private var showsModelSettings = false
    @State private var editing: InvestmentAgentProposal?
    @State private var exportDocument: InvestmentExportDocument?
    @State private var exporting = false
    @State private var showsExporter = false
    @State private var viewingPreviewItem = false
    @FocusState private var composing: Bool

    init(store: InvestmentStore, agent: InvestmentAgentSession, page: String, requestID: UUID? = nil, switchRequest: ((UUID?) -> Void)? = nil) {
        self.store = store
        self.agent = agent
        self.page = page
        self.requestID = requestID
        self.switchRequest = switchRequest
    }

    var body: some View {
        SettingsSheet(title: "记账助手",
                      isBusy: agent.committing || exporting || agent.changingConversation) {
            VStack(spacing: 0) {
                if let request = requests.request(requestID) { requestStatus(request) }
                thread
                composer
            }
            .background(HakoStyle.background)
            .disabled(agent.changingConversation)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showsHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath").modifier(HakoCountBadge(count: requests.pendingCount))
                    }
                        .accessibilityLabel("历史会话，\(requests.pendingCount) 个待处理请求")
                        .disabled((requestID == nil && agent.working) || agent.committing || agent.changingConversation || loadingPhoto)

                    Button(action: startNewConversation) {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("新建会话")
                    .disabled(!canStartNewConversation)
                }
            }
        }
        .onAppear {
            if requestID == nil { agent.page = page }
            agent.checkConfiguration()
        }
        .onDisappear { agent.saveComposerDraft() }
        .task(id: requestID) {
            guard let requestID else { return }
            while let request = requests.request(requestID), request.state == .recognizing {
                if Date.now.timeIntervalSince(request.updatedAt) >= HakoShareAssistantJob.recognitionTimeout {
                    await requests.stopRecognition(requestID)
                    return
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { agent.saveComposerDraft() } }
        .onChange(of: store.ledgerRevision) { _, _ in showsHistory = false }
        .task(id: store.bookVersion) { await agent.checkProposal() }
        .onChange(of: store.hasLoaded, initial: true) { _, loaded in
            if loaded { agent.restoreConversation() }
        }
        .sheet(isPresented: $showsHistory) {
            AssistantHistorySheet(name: "记账助手",
                entries: {
                    await requests.refresh()
                    return requests.historyEntries() + (try await InvestmentAgentSession.shared.historyEntries())
                }, messages: { id in
                    if let shared = requests.session(for: id) {
                        shared.restoreConversation()
                        return shared.messages.map { .init(id: $0.id, text: $0.text, isUser: $0.isUser, images: $0.images, html: $0.html) }
                    }
                    return try await InvestmentAgentSession.shared.historyMessages(id)
                }, resume: { id in
                    if requests.request(id) != nil { switchRequest?(id); return switchRequest != nil }
                    guard await InvestmentAgentSession.shared.openHistory(id) else { return false }
                    switchRequest?(nil)
                    selectedPhotos = []; expandedThinking = []; composing = false
                    viewingPreviewItem = false
                    scrollFollowing = ConversationScrollFollowing()
                    scrollPosition = ScrollPosition(edge: .bottom)
                    return true
                }, statuses: Dictionary(uniqueKeysWithValues: requests.requests.map { ($0.id, $0.state.title) }),
                pendingIDs: Set(requests.requests.filter { $0.state.pending }.map(\.id)),
                openDirectly: Set(requests.requests.map(\.id)),
                revision: requests.requests.map { $0.id.uuidString + $0.state.rawValue }.joined())
        }
        .photosPicker(isPresented: $showsPhotos, selection: $selectedPhotos,
                      maxSelectionCount: photoSelectionLimit,
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: selectedPhotos) { _, items in agent.loadPhotos(items) }
        .sheet(item: $imagePreview) { preview in
            AssistantPhotoPreview(images: preview.images, selection: preview.index)
        }
        .sheet(item: $selectedTool) { selection in
            AssistantToolDetail(source: agent, id: selection.id)
        }
        .sheet(isPresented: $showsModelSettings, onDismiss: agent.checkConfiguration) { LanguageModelSelectionSheet(scope: .investment) }
        .sheet(item: $editing) { proposal in
            InvestmentAgentEditSheet(proposal: proposal, store: store) { actions in
                let live = try store.agentSnapshot()
                guard agent.proposal?.id == proposal.id, live.session == proposal.session,
                      try !proposal.isStale(comparedTo: live) else {
                    throw InvestmentAgentCommitError.stale
                }
                guard !agent.working, !agent.committing else { throw InvestmentError.invalid("助手正在处理，请稍后完成修改。") }
                try await agent.revise(actions)
                editing = nil
            }
        }
        .fileExporter(isPresented: $showsExporter, document: exportDocument, contentType: .zip,
                      defaultFilename: "投资记账-" + InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day())) { result in
            exportDocument = nil
            if case .failure(let error) = result { agent.error = error.localizedDescription }
        }
    }

    private func requestStatus(_ request: InvestmentShareRequest) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text("截图分享 · 独立会话 · 已保存").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if request.state == .failed {
                    Button { requests.retry(request.id) } label: {
                        Text("重试").font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(agent.working || agent.committing || agent.unverifiedWrite || agent.changingConversation)
                    .accessibilityLabel("重试处理这条截图分享")
                } else {
                    Text(request.state.title).font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary, in: Capsule())
                }
            }
            if request.state == .recognizing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("后台识别中 · 已等待")
                    Text(request.updatedAt, style: .timer).monospacedDigit()
                }.font(.footnote).foregroundStyle(.secondary)
                Text("识别请求超过 30 秒将结束，原始截图会保留，可手动重试。也可以随时停止识别。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(requests.stoppingRecognition.contains(request.id) ? "正在停止…" : "停止识别") {
                    Task { await requests.stopRecognition(request.id) }
                }
                .buttonStyle(HakoActionButtonStyle(primary: false))
                .disabled(requests.stoppingRecognition.contains(request.id))
            }
            if let issue = requests.issue { Text(issue).font(.footnote).foregroundStyle(.red) }
            if let issue = request.issue { Text(issue).font(.footnote).foregroundStyle(.red) }
            if !request.state.pending, let next = requests.preferredID {
                Button("继续处理下一条（\(requests.pendingCount)）") { switchRequest?(next) }
                    .buttonStyle(HakoActionButtonStyle(primary: false))
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var thread: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if agent.messages.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        assistantLabel
                        Text("可以描述日常支出或投资交易，发送支付或成交截图，也可以查询账本。记账前会请你确认。")
                            .font(.subheadline)
                        if !agent.configured {
                            Button("打开大模型配置") { showsModelSettings = true }
                                .buttonStyle(HakoActionButtonStyle(primary: false))
                        }
                    }
                }
                ForEach(agent.messages) { item in messageRow(item).id(item.id) }
                if let proposal = agent.proposal {
                    InvestmentAgentPreview(proposal: proposal, commitStatus: agent.commitStatus, busy: agent.working, stale: agent.stale,
                        edit: { editing = proposal }, discard: agent.discard,
                        confirm: { agent.commit(proposal.id) }, regenerate: { Task { await regenerate(proposal) } },
                        onSelection: { viewingPreviewItem = true })
                        .id(proposal.id)
                }
                if agent.canExport {
                    Button(exporting ? "正在准备账本…" : "导出账本") { Task { await exportLedger() } }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                        .disabled(exporting || agent.committing || agent.working)
                }
                if let error = agent.error { Text(error).font(.footnote).foregroundStyle(.red) }
                if let issue = agent.storageIssue { Text(issue).font(.footnote).foregroundStyle(.red) }
                if agent.working {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(agent.progress).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                Color.clear.frame(height: 1).id("end")
            }
            .padding(15)
            .scrollTargetLayout()
        }
        .scrollPosition($scrollPosition)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: ConversationScrollFollowing.Layout.self) { geometry in
            .init(contentHeight: geometry.contentSize.height, viewportHeight: geometry.visibleRect.height,
                  visibleBottom: geometry.visibleRect.maxY)
        } action: { _, layout in
            if scrollFollowing.observe(layout) { followLatest() }
        }
        .onScrollPhaseChange { _, phase, context in
            if phase == .tracking || phase == .interacting { scrollFollowing.beginInteraction() }
            else if phase == .idle {
                let geometry = context.geometry
                let layout = ConversationScrollFollowing.Layout(contentHeight: geometry.contentSize.height,
                    viewportHeight: geometry.visibleRect.height, visibleBottom: geometry.visibleRect.maxY)
                scrollFollowing.endInteraction(atBottom: layout.atBottom)
                if layout.atBottom { viewingPreviewItem = false }
            }
        }
        .onChange(of: agent.streamContent.text) { _, _ in
            if agent.streamContent.hasContent { followLatest() }
        }
        .onChange(of: agent.streamContent.thinking) { _, _ in
            if expandedThinking.contains(agent.streamContent.id) { followLatest() }
        }
        .onChange(of: agent.messages.last?.id, initial: true) { _, _ in
            if agent.messages.last?.isUser == true {
                scrollFollowing = ConversationScrollFollowing()
                viewingPreviewItem = false
            }
            followLatest()
        }
        .onChange(of: agent.toolCalls) { _, _ in followLatest() }
        .onChange(of: agent.proposal?.id) { _, _ in followLatest() }
        .onChange(of: agent.working) { _, _ in followLatest() }
        .onChange(of: agent.committing) { _, _ in followLatest() }
    }

    private func followLatest() {
        if !viewingPreviewItem, scrollFollowing.shouldFollowUpdates, selectedTool == nil, editing == nil, imagePreview == nil,
           agent.messages.last.map({ expandedThinking.contains($0.id) }) != true {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private var assistantLabel: some View {
        Label("记账助手", systemImage: "sparkles")
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }

    private func thinkingView(_ text: String, id: UUID) -> some View {
        AssistantThinkingView(text: text, expanded: Binding(get: { expandedThinking.contains(id) }, set: {
            if $0 { expandedThinking.insert(id) } else { expandedThinking.remove(id) }
        }))
    }

    @ViewBuilder
    private func messageRow(_ item: InvestmentAgentSession.Message) -> some View {
        if item.isUser {
            AssistantUserMessage(text: item.text, images: item.images,
                                 retry: agent.retryMessageID == item.id ? { agent.retryReply(messageID: item.id) } : nil) { images, index in
                imagePreview = AssistantImageSelection(images: images, index: index)
            }
        } else if let record = agent.toolCalls[item.id] {
            AssistantToolRow(record: record, resolved: agent.toolFollowUps[record.id] != nil) { selectedTool = ToolSelection(id: record.id) }.equatable()
        } else if !item.text.isEmpty || item.html != nil || agent.thinking[item.id]?.isEmpty == false {
            VStack(alignment: .leading, spacing: 7) {
                assistantLabel
                let streaming = agent.working && item.id == agent.streamContent.id
                let thought = streaming ? agent.streamContent.thinking : agent.thinking[item.id] ?? ""
                if !thought.isEmpty { thinkingView(thought, id: item.id) }
                if streaming {
                    if !agent.streamContent.text.isEmpty {
                        Text(verbatim: agent.streamContent.displayText).textSelection(.enabled)
                    }
                } else if let html = item.html {
                    AssistantReplyView(html: html, onChoice: !agent.working && !agent.committing && !agent.canRetry && !loadingPhoto && agent.messages.last?.id == item.id ? { choice in
                        if agent.select(choice, replyingTo: item.id) { composing = false }
                    } : nil, confirmation: item.receipt.map { receipt in
                        .init(itemSymbols: Dictionary(receipt.buyItemIndices.map { ($0, "arrow.down.left") }, uniquingKeysWith: { first, _ in first }))
                    }, onPreviewSelection: { viewingPreviewItem = true })
                } else {
                    Text(verbatim: item.text).textSelection(.enabled)
                }
            }
        }
    }

    private var expenseContext: Bool {
        if let proposal = agent.proposal { return proposal.expenses != nil }
        return page == "支出"
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    shortcut("文字记账") { message = expenseContext ? "帮我记一笔支出，" : "帮我记一笔买入："; composing = true }
                    shortcut(expenseContext ? "支付截图" : "成交截图") {
                        openPhotos()
                    }
                    .disabled(!canAddPhotos)
                    shortcut(expenseContext ? "查支出" : "查交易记录") {
                        message = expenseContext ? "查一下本月的支出。" : "查一下最近的交易记录。"
                        composing = true
                    }
                }
            }
            .scrollIndicators(.hidden)
            if !attachments.isEmpty { photoAttachments }
            if loadingPhoto { ProgressView("正在读取图片…").font(.footnote) }
            if agent.proposal != nil {
                Text("有问题可以直接补充或提问，确认后才会写入。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            AssistantInputBar(text: $agent.composerDraft.text, prompt: agent.proposal == nil ? (expenseContext ? "描述一笔或多笔支出…" : "描述这笔交易…") : "补充、更正或询问这份草稿…",
                              imageCount: attachments.count, maximumImages: InvestmentAgentConversation.maximumImageCount,
                              allowsPhotos: canAddPhotos, canSend: canSend, working: agent.working,
                              focus: $composing, onPhotos: openPhotos, onSend: send, onStop: agent.stop)
        }
        .padding(.horizontal, 16).padding(.vertical, 8).background(HakoStyle.background)
        .disabled(agent.committing)
    }

    private var photoAttachments: some View {
        AssistantAttachmentsView(attachments: $agent.composerDraft.attachments, loadingPhoto: loadingPhoto) { images, index in
            imagePreview = AssistantImageSelection(images: images, index: index)
        }
    }

    private var message: String {
        get { agent.composerDraft.text }
        nonmutating set { agent.composerDraft.text = newValue }
    }
    private var attachments: [AssistantComposerDraft.Attachment] {
        get { agent.composerDraft.attachments }
        nonmutating set { agent.composerDraft.attachments = newValue }
    }
    private var loadingPhoto: Bool { agent.loadingPhoto }

    private var canAddPhotos: Bool {
        !loadingPhoto && !agent.committing && attachments.count < InvestmentAgentConversation.maximumImageCount
    }

    private var canSend: Bool {
        requests.request(requestID)?.state != .recognizing && !agent.working && !agent.committing && !loadingPhoto &&
            (!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private var hasUnsentMessage: Bool { !message.isEmpty || !attachments.isEmpty || loadingPhoto }

    private var canStartNewConversation: Bool {
        !agent.changingConversation && !loadingPhoto && !agent.working && !agent.committing && !exporting &&
            (!agent.messages.isEmpty || agent.proposal != nil || agent.error != nil || agent.storageIssue != nil || hasUnsentMessage)
    }

    private func startNewConversation() {
        guard canStartNewConversation else { return }
        Task {
            if requestID != nil, let switchRequest {
                guard await InvestmentAgentSession.shared.startNewConversation() else { return }
                switchRequest(nil)
                return
            }
            guard await agent.startNewConversation() else { return }
            selectedPhotos = []; expandedThinking = []; composing = false
            viewingPreviewItem = false
            scrollFollowing = ConversationScrollFollowing()
            scrollPosition = ScrollPosition(edge: .bottom)
        }
    }

    private func shortcut(_ title: String, action: @escaping () -> Void) -> some View {
        AssistantShortcutButton(title: title, action: action)
    }


    private func send() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 12_000 else { agent.error = "消息太长，请分段发送。"; return }
        if agent.send(text, images: attachments.map(\.data)) {
            message = ""
            attachments = []
            selectedPhotos = []
            composing = false
            agent.saveComposerDraft()
        }
    }

    private func openPhotos() {
        guard canAddPhotos else { return }
        photoSelectionLimit = InvestmentAgentConversation.maximumImageCount - attachments.count
        selectedPhotos = []
        showsPhotos = true
    }

    private func regenerate(_ proposal: InvestmentAgentProposal) async {
        do { try await agent.revise(proposal.actions) }
        catch is CancellationError { return }
        catch { agent.error = error.localizedDescription }
    }

    private func exportLedger() async {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        do {
            exportDocument = InvestmentExportDocument(data: try await agent.export())
            showsExporter = true
        } catch is CancellationError { return }
        catch { agent.error = error.localizedDescription }
    }
}

private struct InvestmentAgentPreview: View {
    let proposal: InvestmentAgentProposal
    let commitStatus: String?
    let busy: Bool
    let stale: Bool
    let edit: () -> Void
    let discard: () -> Void
    let confirm: () -> Void
    let regenerate: () -> Void
    let onSelection: () -> Void
    @State private var selectedItem = ""

    var body: some View {
        let preview = proposal.preview
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("记账预览").font(.caption).foregroundStyle(.secondary)
                    Text(preview.summary).font(.headline)
                }
                Spacer()
                Text(commitStatus ?? (stale ? "预览已过期" : "待确认"))
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(.primary)
                    .background(.orange.opacity(0.18), in: Capsule())
            }
            AssistantPreviewTabs(items: preview.items.map {
                .init(id: $0.id, title: $0.title, type: AssistantPreviewType($0.typeTitle))
            }, selection: Binding(get: { currentItem(in: preview)?.id ?? "" }, set: { selectedItem = $0 }), onSelection: onSelection)
            if let item = currentItem(in: preview) {
                Text("第 \((preview.items.firstIndex { $0.id == item.id } ?? 0) + 1) \(item.transaction ? "笔" : "项") / 共 \(preview.items.count) \(preview.items.allSatisfy(\.transaction) ? "笔" : "项")")
                    .font(.caption).foregroundStyle(.secondary)
                formItem(item)
            }
            if proposal.snapshotsOnly {
                Text("先补查缺失行情和汇率，再重算快照；仍缺少输入的日期会标记为不完整。确认后一起保存。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Divider()
            if proposal.editable {
                Button("修改", action: edit).font(.subheadline).disabled(stale)
            }
            if proposal.destructive {
                Text("确认后删除所列数据，删除不可撤销。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("取消", action: discard)
                    .buttonStyle(HakoActionButtonStyle(primary: false))
                if let commitStatus {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(commitStatus).font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityElement(children: .combine)
                } else if stale {
                    Button("重新预览", action: regenerate).buttonStyle(HakoActionButtonStyle())
                } else if proposal.destructive {
                    HakoDeleteButton(title: proposal.deletesOnly ? "确认删除" : "确认执行", action: confirm)
                } else {
                    Button(preview.items.count > 1 ? "确认全部记账" : "确认记账", action: confirm)
                        .buttonStyle(HakoActionButtonStyle())
                }
            }
            if preview.items.count > 1 {
                Text("确认将执行全部 \(preview.items.count) 项，切换 Tab 仅查看明细。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(commitStatus != nil || busy)
        .padding(12)
        .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func currentItem(in preview: InvestmentAgentProposal.Preview) -> InvestmentAgentProposal.Preview.Item? {
        preview.items.first { $0.id == selectedItem } ?? preview.items.first
    }

    private func formItem(_ item: InvestmentAgentProposal.Preview.Item) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                AssistantPreviewTypeBadge(type: AssistantPreviewType(item.typeTitle))
                Text("\(item.operation.rawValue) · \(item.title)").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(item.groups) { group in
                VStack(alignment: .leading, spacing: 12) {
                    if !group.title.isEmpty {
                        Text(group.title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }
                    ForEach(group.fields) { field in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(field.label).font(.subheadline).foregroundStyle(.secondary)
                            if item.operation == .edit, let before = field.before, before != field.after {
                                Text(before).strikethrough().foregroundStyle(.secondary)
                                Text(field.after ?? "—").monospacedDigit()
                            } else {
                                Text(field.after ?? field.before ?? "—").monospacedDigit()
                            }
                        }
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                }
                Divider()
            }
        }
    }
}

extension InvestmentAgentSession: AssistantToolSource {}
