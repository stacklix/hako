import SwiftUI

struct FinanceDataAssistantView: View {
    @ObservedObject var store: InvestmentReferenceStore
    @StateObject private var agent = FinanceDataAssistantSession.shared
    @State private var showsHistory = false
    @State private var showsModelSettings = false
    @State private var selectedTool: ToolSelection?
    @State private var expandedThinking: Set<UUID> = []
    @State private var following = ConversationScrollFollowing()
    @State private var position = ScrollPosition(edge: .bottom)
    @Environment(\.scenePhase) private var phase
    @FocusState private var composing: Bool
    private struct ToolSelection: Identifiable { let id: UUID }
    private struct Geometry: Equatable { let height: CGFloat; let viewport: CGFloat; let nearBottom: Bool }

    var body: some View {
        VStack(spacing: 0) {
            thread
            composer
        }
        .background(HakoStyle.background)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showsHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel("数据助手历史会话").disabled(agent.working || agent.changingConversation)
                Button { Task { if await agent.startNewConversation() { resetScroll() } } } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("新建数据查询会话").disabled(agent.working || agent.changingConversation)
                Button { showsModelSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("数据助手模型设置").disabled(agent.working || agent.changingConversation)
            }
        }
        .sheet(isPresented: $showsModelSettings, onDismiss: agent.checkConfiguration) { LanguageModelSelectionSheet(scope: .financeData) }
        .sheet(isPresented: $showsHistory) {
            AssistantHistorySheet(name: "数据助手", entries: agent.historyEntries, messages: agent.historyMessages, resume: { id in
                guard await agent.openHistory(id) else { return false }
                resetScroll(); return true
            })
        }
        .sheet(item: $selectedTool) { AssistantToolDetail(source: agent, id: $0.id) }
        .task(id: store.scopeKey) { await store.activate(); agent.connect(store) }
        .onChange(of: store.scopeKey) { _, _ in
            selectedTool = nil; showsHistory = false; showsModelSettings = false; resetScroll()
        }
        .onDisappear { agent.saveComposerDraft() }
        .onChange(of: phase) { _, value in if value != .active { agent.saveComposerDraft() } }
    }
    private var thread: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 15) {
                if agent.messages.isEmpty { welcome }
                ForEach(agent.messages) { message in row(message).id(message.id) }
                if let error = agent.error { Text(error).font(.footnote).foregroundStyle(.orange).textSelection(.enabled) }
                if agent.canRetry { Button("重试本轮查询", action: agent.retryReply).buttonStyle(HakoActionButtonStyle(primary: false)).disabled(agent.working) }
                if let issue = agent.storageIssue { Text(issue).font(.footnote).foregroundStyle(.red) }
                if agent.working { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(agent.progress).font(.footnote).foregroundStyle(.secondary); Spacer() } }
                Color.clear.frame(height: 1)
            }.padding(16).scrollTargetLayout()
        }
        .scrollPosition($position).defaultScrollAnchor(.bottom, for: .initialOffset).scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Geometry.self) { value in
            Geometry(height: value.contentSize.height, viewport: value.visibleRect.height, nearBottom: value.contentSize.height - value.visibleRect.maxY <= 60)
        } action: { before, after in
            following.observe(nearBottom: after.nearBottom)
            if before.height != after.height || before.viewport != after.viewport { followLatest() }
        }
        .onScrollPhaseChange { _, phase, context in
            if phase == .tracking || phase == .interacting { following.beginInteraction() }
            else if phase == .idle {
                let g = context.geometry
                following.endInteraction(atBottom: ConversationScrollFollowing.Layout(contentHeight: g.contentSize.height, viewportHeight: g.visibleRect.height, visibleBottom: g.visibleRect.maxY).atBottom)
            }
        }
        .onChange(of: agent.messages.last?.id) { _, _ in
            if agent.messages.last?.isUser == true { following = ConversationScrollFollowing() }
            followLatest()
        }
        .onChange(of: agent.streamContent.text) { _, _ in followLatest() }
        .onChange(of: agent.toolCalls) { _, _ in followLatest() }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "sparkle.magnifyingglass").font(.title2).padding(12)
                .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 13))
            Text("想查询哪些数据？").font(.title2.bold())
            Text("查询行情、自选、历史与宏观数据，也能查询页面尚未展示的参考数据。")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(["查看可用的数据和来源", "查询我的自选最新可用行情", "查询最近公布的国内 GDP 和 CPI"], id: \.self) { text in
                AssistantShortcutButton(title: text) { send(text) }.disabled(!agent.configured || agent.working)
            }
            Text("按需查询的数据将用于当前模型回答。结果会注明实际来源和获取时间。")
                .font(.caption).foregroundStyle(.secondary)
            if !agent.configured { Button("配置大模型") { showsModelSettings = true }.buttonStyle(HakoActionButtonStyle()) }
        }.padding(.vertical, 14)
    }
    @ViewBuilder private func row(_ message: FinanceDataConversation.Message) -> some View {
        if let record = agent.toolCalls[message.id] {
            AssistantToolRow(record: record) { selectedTool = .init(id: record.id) }
        } else if message.isUser { AssistantUserMessage(text: message.text, images: []) { _, _ in } }
        else {
            VStack(alignment: .leading, spacing: 8) {
                Label("数据助手", systemImage: "sparkles").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                let streaming = agent.working && message.id == agent.streamContent.id
                let thought = streaming ? agent.streamContent.thinking : agent.thinking[message.id] ?? ""
                if !thought.isEmpty {
                    AssistantThinkingView(text: thought, expanded: Binding(get: { expandedThinking.contains(message.id) }, set: {
                        if $0 { expandedThinking.insert(message.id) } else { expandedThinking.remove(message.id) }
                    }))
                }
                if streaming { Text(verbatim: agent.streamContent.displayText).textSelection(.enabled) }
                else if let html = message.html { AssistantReplyView(html: html) }
                else { Text(verbatim: message.text).textSelection(.enabled) }
            }
        }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("查询问题").font(.caption).foregroundStyle(.secondary).onTapGesture { if !agent.changingConversation { composing = true } }
            AssistantInputBar(text: $agent.composerDraft.text, prompt: "例如：查询最近一期 CPI…", imageCount: 0, maximumImages: 0,
                allowsPhotos: false, canSend: agent.configured && !agent.working && agent.storageIssue == nil && !agent.composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                working: agent.working, focus: $composing, onPhotos: {}, onSend: { send(agent.composerDraft.text) }, onStop: agent.stop, showsPhotos: false)
        }.padding(.horizontal, 16).padding(.vertical, 8).background(HakoStyle.background).disabled(agent.changingConversation)
    }
    private func send(_ text: String) {
        let fromDraft = text.trimmingCharacters(in: .whitespacesAndNewlines) == agent.composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.send(text) { if fromDraft { agent.composerDraft.text = "" }; composing = false; agent.saveComposerDraft() }
    }
    private func resetScroll() { composing = false; expandedThinking = []; following = .init(); position = ScrollPosition(edge: .bottom) }
    private func followLatest() {
        if following.shouldFollowUpdates, selectedTool == nil, !expandedThinking.contains(agent.streamContent.id) { position.scrollTo(edge: .bottom) }
    }
}
