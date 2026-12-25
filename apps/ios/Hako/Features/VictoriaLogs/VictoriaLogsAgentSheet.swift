import SwiftUI

struct VLogsAgentSheet: View {
    @ObservedObject var agent: VLogsAgentSession
    @ObservedObject var store: VLogsStore
    @ObservedObject var analysis: VLogsAnalysisStore
    let openResult: (VLogsAgentResult) -> Void
    @State private var scopeEditor = false
    @State private var showsHistory = false
    @State private var showsModelSettings = false
    @State private var selectedTool: ToolSelection?
    @State private var selectedRecord: RecordSelection?
    @State private var saving: VLogsAgentResult?
    @State private var expandedThinking: Set<UUID> = []
    @State private var scrollFollowing = ConversationScrollFollowing()
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @Environment(\.scenePhase) private var phase
    @FocusState private var composing: Bool
    private struct ToolSelection: Identifiable { let id: UUID }
    private struct RecordSelection: Identifiable { let id = UUID(); let record: VLogsRecord }
    private struct Geometry: Equatable { let height: CGFloat; let viewport: CGFloat; let nearBottom: Bool }

    var body: some View {
        SettingsSheet(title: "日志助手", isBusy: agent.changingConversation) {
            VStack(spacing: 0) {
                scopeBar
                thread
                composer
            }.background(HakoStyle.background)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showsHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("历史会话").disabled(agent.working || agent.changingConversation)
                    Button { Task { if await agent.startNewConversation() { resetScroll() } } } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("新建日志会话").disabled(agent.working || agent.changingConversation)
                }
            }
        }
        .sheet(isPresented: $scopeEditor) { VLogsAgentContextEditor(initial: agent.context, sources: store.sources, defaultRange: store.configuration.defaultRange, save: agent.setContext) }
        .sheet(isPresented: $showsModelSettings, onDismiss: agent.checkConfiguration) { LanguageModelSelectionSheet(scope: .victoriaLogs) }
        .sheet(isPresented: $showsHistory) {
            AssistantHistorySheet(name: "日志助手", entries: agent.historyEntries, messages: agent.historyMessages, resume: { id in
                guard await agent.openHistory(id) else { return false }
                resetScroll(); return true
            })
        }
        .sheet(item: $selectedTool) { AssistantToolDetail(source: agent, id: $0.id) }
        .sheet(item: $selectedRecord) { item in
            VLogsDetailView(store: store, record: item.record, isQueryResult: item.record.time == nil, allowsFiltering: false) { _, _ in }
        }
        .sheet(item: $saving) { result in
            VLogsAgentFavoriteEditor(result: result) { name, presentation in
                guard let request = result.request else { throw VLogsAgentTools.invalid() }
                try analysis.saveFavorite(name: name, request: request, presentation: presentation)
            }
        }
        .onAppear { agent.checkConfiguration() }
        .onDisappear { agent.saveComposerDraft() }
        .onChange(of: phase) { _, value in if value != .active { agent.saveComposerDraft() } }
    }
    private var scopeBar: some View {
        Button { scopeEditor = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease").font(.caption)
                Text(agent.context.title).font(.caption).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.caption2)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).padding(.horizontal, 16).padding(.bottom, 8)
            .accessibilityLabel("查询上下文：" + agent.context.title).disabled(agent.working || agent.changingConversation)
    }
    private var thread: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 15) {
                if agent.messages.isEmpty { welcome }
                ForEach(agent.messages) { message in messageRow(message).id(message.id) }
                if let error = agent.error { Text(error).font(.footnote).foregroundStyle(.orange).textSelection(.enabled) }
                if agent.canRetry { Button("重试本轮回复", action: agent.retryReply).buttonStyle(HakoActionButtonStyle(primary: false)).disabled(agent.working) }
                if let issue = agent.storageIssue { Text(issue).font(.footnote).foregroundStyle(.red) }
                if agent.working { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(agent.progress).font(.footnote).foregroundStyle(.secondary); Spacer() } }
                Color.clear.frame(height: 1)
            }.padding(16).scrollTargetLayout()
        }
        .scrollPosition($scrollPosition).defaultScrollAnchor(.bottom, for: .initialOffset).scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Geometry.self) { geometry in
            Geometry(height: geometry.contentSize.height, viewport: geometry.visibleRect.height, nearBottom: geometry.contentSize.height - geometry.visibleRect.maxY <= 60)
        } action: { before, after in
            scrollFollowing.observe(nearBottom: after.nearBottom)
            if before.height != after.height || before.viewport != after.viewport { followLatest() }
        }
        .onScrollPhaseChange { _, phase, context in
            if phase == .tracking || phase == .interacting { scrollFollowing.beginInteraction() }
            else if phase == .idle {
                let geometry = context.geometry
                scrollFollowing.endInteraction(atBottom: ConversationScrollFollowing.Layout(contentHeight: geometry.contentSize.height, viewportHeight: geometry.visibleRect.height, visibleBottom: geometry.visibleRect.maxY).atBottom)
            }
        }
        .onChange(of: agent.messages.last?.id) { _, _ in
            if agent.messages.last?.isUser == true { scrollFollowing = ConversationScrollFollowing() }
            followLatest()
        }
        .onChange(of: agent.streamContent.text) { _, _ in followLatest() }
        .onChange(of: agent.toolCalls) { _, _ in followLatest() }
        .onChange(of: agent.working) { _, _ in followLatest() }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "sparkles").font(.title2).padding(12).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 13))
            Text("想查什么日志？").font(.title2.bold())
            Text("告诉我你关注的问题。我会帮你查日志、看趋势，找到排查线索。")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(["查询最近一小时的 5xx 日志", "为什么错误突然增多？", "对比前一时段的错误趋势"], id: \.self) { text in
                Button { send(text) } label: { HStack { Text(text); Spacer(minLength: 6); Image(systemName: "arrow.up.right") }.font(.subheadline).padding(14).frame(maxWidth: .infinity, alignment: .leading).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 12)) }
                    .buttonStyle(.plain).disabled(!agent.configured || agent.working || agent.storageIssue != nil)
            }
            Text("当前连接：" + (store.connection?.name ?? "尚未配置") + "。仅统计结果与字段名提供给模型，日志原文仅在本机展示。")
                .font(.footnote).foregroundStyle(.secondary)
            if !agent.configured { Button("打开大模型配置") { showsModelSettings = true }.buttonStyle(HakoActionButtonStyle(primary: false)) }
        }.padding(.vertical, 18)
    }
    @ViewBuilder private func messageRow(_ item: VLogsAgentConversation.Message) -> some View {
        if item.isUser { AssistantUserMessage(text: item.text, images: []) { _, _ in } }
        else if let record = agent.toolCalls[item.id] {
            AssistantToolRow(record: record) { selectedTool = .init(id: record.id) }.equatable()
        } else if let result = item.result {
            VLogsAgentResultCard(result: result, open: openResult, save: { saving = $0 }, detail: { selectedRecord = .init(record: $0) })
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("日志助手", systemImage: "sparkles").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                if let context = item.context {
                    Text(context.title + (context.query.fixedWindow.map { " · " + $0.title } ?? ""))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                let streaming = agent.working && item.id == agent.streamContent.id
                let thought = streaming ? agent.streamContent.thinking : agent.thinking[item.id] ?? ""
                if !thought.isEmpty { AssistantThinkingView(text: thought, expanded: Binding(get: { expandedThinking.contains(item.id) }, set: { if $0 { expandedThinking.insert(item.id) } else { expandedThinking.remove(item.id) } })) }
                if streaming { Text(verbatim: agent.streamContent.displayText).textSelection(.enabled) }
                else if let html = item.html { AssistantReplyView(html: html) }
                else { Text(verbatim: item.text).textSelection(.enabled) }
            }
        }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !agent.messages.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(followUps, id: \.self) { text in
                            AssistantShortcutButton(title: text) { send(text) }.disabled(agent.working || agent.changingConversation)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            AssistantInputBar(text: $agent.composerDraft.text, prompt: "描述日志查询或分析问题…", imageCount: 0, maximumImages: 0,
                allowsPhotos: false, canSend: canSend, working: agent.working, focus: $composing, onPhotos: {},
                onSend: { send(agent.composerDraft.text) }, onStop: agent.stop, showsPhotos: false)
        }.padding(.horizontal, 16).padding(.vertical, 8).background(HakoStyle.background).disabled(agent.changingConversation)
    }
    private var canSend: Bool { agent.configured && !agent.working && agent.storageIssue == nil && !agent.composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var followUps: [String] {
        let source = store.sources.first { !$0.value.isEmpty }?.value
        return [source.map { "只看 " + $0 } ?? "按来源分组", "改成最近 24 小时", "按服务分组"]
    }
    private func send(_ text: String) {
        let sendingDraft = text.trimmingCharacters(in: .whitespacesAndNewlines) == agent.composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.send(text) { if sendingDraft { agent.composerDraft.text = "" }; composing = false; agent.saveComposerDraft() }
    }
    private func resetScroll() { composing = false; expandedThinking = []; scrollFollowing = ConversationScrollFollowing(); scrollPosition = ScrollPosition(edge: .bottom) }
    private func followLatest() {
        if scrollFollowing.shouldFollowUpdates, selectedTool == nil, selectedRecord == nil, saving == nil,
           !expandedThinking.contains(agent.streamContent.id) { scrollPosition.scrollTo(edge: .bottom) }
    }
}

extension VLogsAgentSession: AssistantToolSource { }

private struct VLogsAgentResultCard: View {
    let result: VLogsAgentResult
    let open: (VLogsAgentResult) -> Void
    let save: (VLogsAgentResult) -> Void
    let detail: (VLogsRecord) -> Void
    @State private var chart: VLogsAnalysisResult?
    @State private var chartError: String?
    @State private var presentation = VLogsAnalysisPresentation()
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(result.title).font(.headline); Spacer(minLength: 4); Text(String(result.id.uuidString.prefix(8))).font(.caption2.monospaced()).foregroundStyle(.secondary) }
            Text(result.context.title).font(.caption2).foregroundStyle(.secondary)
            if let window = result.query.fixedWindow { Text(window.title).font(.caption2).foregroundStyle(.secondary) }
            if let total = result.total { Text(total.formatted() + " 条匹配").font(.title2.weight(.semibold)).monospacedDigit() }
            if let notice = result.notice { Text(notice).font(.footnote).foregroundStyle(.orange) }
            Text("日志原文与文本取值仅本机展示，模型只接收统计结果。")
                .font(.caption2).foregroundStyle(.secondary)
            if let error = chartError { Text(error).font(.footnote).foregroundStyle(.orange) }
            if let chart {
                if result.kind == .analysis {
                    Picker("图表类型", selection: $presentation.chart) { ForEach(VLogsAnalysisChart.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                }
                if presentation.chart == .table { VLogsAnalysisTableView(result: chart) }
                else { VLogsAnalysisChartView(result: chart, presentation: presentation) }
                if let previous = chart.comparisonWindow { Text(chart.request.comparison.title + "：" + previous.title).font(.caption2).foregroundStyle(.secondary) }
            }
            if result.kind == .logs {
                if result.rows.isEmpty { Text("本次查询没有返回记录，可调整条件或扩大时间范围。").font(.footnote).foregroundStyle(.secondary) }
                ForEach(Array(result.rows.prefix(expanded ? result.rows.count : 3).enumerated()), id: \.offset) { index, fields in
                    Button { detail(VLogsRecord(fields: fields)) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("证据 \(index + 1)").font(.caption2).foregroundStyle(.secondary)
                            VLogsFieldsRow(record: VLogsRecord(fields: fields))
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
                if result.rows.count > 3 { Button(expanded ? "收起记录" : "查看本次全部 \(result.rows.count) 条") { expanded.toggle() }.font(.caption) }
                Text("本次加载 \(result.rows.count) 条 · 不代表完整匹配总数").font(.caption2).foregroundStyle(.secondary)
            }
            DisclosureGroup("查看查询与执行信息") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.request?.queries ?? [VLogsAnalysisQuery(id: "primary", logsQL: result.query.expression)]) { query in
                        if !query.name.isEmpty { Text(query.name).font(.caption2).foregroundStyle(.secondary) }
                        Text(verbatim: query.logsQL).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Text(result.updated.formatted(date: .abbreviated, time: .standard) + " · " + result.routeTitle + " · " + String(format: "%.2f 秒", result.duration)).font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption).foregroundStyle(.secondary)
            if !result.modelCategoryLabels.isEmpty {
                DisclosureGroup("模型分组编号对应值（仅本机）") {
                    ForEach(result.modelCategoryLabels, id: \.id) { label in
                        Text(label.id + " · " + label.field + " = " + label.value)
                            .font(.caption.monospaced()).textSelection(.enabled)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(result.kind == .analysis ? "在分析中打开 ↗" : "在检索中打开 ↗") { var value = result; value.presentation = presentation; open(value) }.font(.caption)
                Spacer(minLength: 4)
                if result.kind == .analysis { Button { var value = result; value.presentation = presentation; save(value) } label: { Label("收藏", systemImage: "star") }.font(.caption) }
            }
        }.vlogsPanel()
        .task(id: result.id) {
            presentation = result.presentation
            do { chart = try result.chartResult() } catch { chartError = error.localizedDescription }
        }
    }
}

private struct VLogsAgentContextEditor: View {
    let initial: VLogsAgentContext
    let sources: [VLogsFacet]
    let defaultRange: VLogsRange
    let save: (VLogsAgentContext) -> Void
    @State private var draft: VLogsAgentContext
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    init(initial: VLogsAgentContext, sources: [VLogsFacet], defaultRange: VLogsRange, save: @escaping (VLogsAgentContext) -> Void) {
        self.initial = initial; self.sources = sources; self.defaultRange = defaultRange; self.save = save; _draft = State(initialValue: initial)
    }
    private var sourceNames: [String] { Array(Set(sources.map(\.value) + (draft.query.sources ?? []))).sorted() }
    var body: some View {
        SettingsSheet(title: "查询上下文", hasChanges: draft != initial, onSave: {
            do { _ = try draft.query.validatedExpression(); _ = try draft.analysis?.validatedQueries(); _ = try draft.analysis?.queryWindow(); save(draft); dismiss() }
            catch { self.error = error.localizedDescription }
        }) {
            Form {
                Section { Text("仅影响下一次查询，历史结果保留各自条件。助手内调整不会修改原页面。").font(.footnote).foregroundStyle(.secondary).hakoFormRow() }
                Section("时间范围") {
                    Picker("时间范围", selection: $draft.query.range) { ForEach(VLogsRange.allCases) { Text($0.title).tag($0) } }.hakoFormRow()
                        .onChange(of: draft.query.range) { _, value in draft.query.fixedWindow = nil; draft.analysis?.range = value; draft.analysis?.fixedWindow = nil }
                    if let window = draft.query.fixedWindow {
                        Text(window.title).font(.caption).hakoFormRow()
                        Button("改用相对时间") { draft.query.fixedWindow = nil; draft.analysis?.fixedWindow = nil }.hakoFormRow()
                    }
                }
                if !draft.query.usesLogsQL {
                    Section("来源") {
                        Button { draft.query.sources = nil } label: { HStack { Text("全部来源"); Spacer(); if draft.query.sources == nil { Image(systemName: "checkmark") } } }.hakoFormRow()
                        ForEach(sourceNames, id: \.self) { source in
                            Button {
                                draft.query.sources = [source]
                            } label: { HStack { Text(source.isEmpty ? "未标注来源" : source); Spacer(); if draft.query.sources == [source] { Image(systemName: "checkmark") } } }.hakoFormRow()
                        }
                    }
                }
                Section("查询条件") {
                    if draft.query.usesLogsQL {
                        HakoFormTextInput(title: "完整 LogsQL", placeholder: "输入查询…", text: Binding(get: { draft.query.logsQL ?? "" }, set: { draft.query.logsQL = $0; draft.analysis?.logsQL = $0 }), lineLimit: 2...8)
                    } else {
                        HakoFormTextInput(title: "关键词", placeholder: "搜索日志内容与路径", text: $draft.query.keyword)
                        DisclosureGroup("当前完整筛选") { Text(draft.query.expression).font(.caption.monospaced()).textSelection(.enabled) }.hakoFormRow()
                    }
                    if draft.analysis != nil {
                        Picker("时段对比", selection: Binding(get: { draft.analysis?.comparison ?? .none }, set: { draft.analysis?.comparison = $0 })) {
                            ForEach(VLogsAnalysisComparison.allCases) { Text($0.title).tag($0) }
                        }.hakoFormRow()
                        if draft.analysis?.usesQueryTime == true { Text("时间由 QL 指定；时段对比保持关闭。").font(.footnote).foregroundStyle(.secondary).hakoFormRow() }
                        ForEach(draft.analysis?.additionalQueries ?? []) { query in
                            HakoFormTextInput(title: query.name.isEmpty ? "附加 LogsQL 查询" : query.name, placeholder: "LogsQL 查询", text: Binding(get: { draft.analysis?.additionalQueries?.first { $0.id == query.id }?.logsQL ?? "" }, set: { value in
                                if let index = draft.analysis?.additionalQueries?.firstIndex(where: { $0.id == query.id }) { draft.analysis?.additionalQueries?[index].logsQL = value }
                            }), lineLimit: 2...8)
                        }
                    }
                }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.red).hakoFormRow() } }
                Section { Button("清除查询条件") { draft = .init(query: VLogsQuery(range: defaultRange)) }.hakoFormRow() }
            }
        }
    }
}

private struct VLogsAgentFavoriteEditor: View {
    let result: VLogsAgentResult
    let save: (String, VLogsAnalysisPresentation) throws -> Void
    @State private var name = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SettingsSheet(title: "收藏分析", hasChanges: !name.isEmpty, saveEnabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, onSave: {
            do { try save(name, result.presentation); dismiss() } catch { self.error = error.localizedDescription }
        }) {
            Form {
                Section { HakoFormTextInput(title: "收藏名称", placeholder: "例如 服务错误趋势", text: $name) }
                Section { Text("保存查询、绝对时间窗口与图表配置，不保存原始日志。").font(.footnote).foregroundStyle(.secondary).hakoFormRow() }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
            }
        }
    }
}
