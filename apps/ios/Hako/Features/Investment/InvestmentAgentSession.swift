import Combine
import Foundation
import PhotosUI
import SwiftUI

@MainActor
final class InvestmentAgentSession: ObservableObject {
    static let shared = InvestmentAgentSession(store: .shared)

    typealias Message = InvestmentAgentConversation.Message

    @Published private(set) var messages: [Message] = []
    @Published private(set) var proposal: InvestmentAgentProposal?
    @Published private(set) var changingConversation = false
    @Published private(set) var working = false
    @Published private(set) var commitStatus: String?
    var committing: Bool { commitStatus != nil }
    @Published private(set) var stale = false
    @Published private(set) var canExport = false
    @Published private(set) var configured = false
    @Published private(set) var storageIssue: String?
    @Published private(set) var canRetry = false
    @Published private(set) var progress = "正在准备请求…"
    @Published private(set) var streamContent = InvestmentAgentStream()
    @Published private(set) var thinking: [UUID: String] = [:]
    @Published private(set) var toolCalls: [UUID: InvestmentAgentToolCall] = [:]
    @Published private(set) var toolFollowUps: [UUID: UUID] = [:]
    @Published var composerDraft = AssistantComposerDraft()
    @Published private(set) var loadingPhoto = false
    @Published var error: String?

    private let requestFile: URL?
    private let requestScope: String?
    private let sharedAt: Date?
    var sharedRequestDidPersist: ((InvestmentAgentSession) -> Void)?
    var sharedRequestDidFinish: ((InvestmentShareRequest.State) -> Void)?
    private(set) var unverifiedWrite = false

    var page: String?
    private let store: InvestmentStore
    private var chat = AssistantChat<InvestmentUnfinishedForm>()
    private var trades = InvestmentAgentTradeContext()
    private var pendingResponse: Data?
    private var session: UUID?
    private var modelKey: String?
    private var format: LanguageModelFormat?
    private var conversationFile: InvestmentAgentConversationFile?
    private var turn: Task<Void, Never>?
    private var ledgerChanges: AnyCancellable?
    private let photoImporter = AssistantPhotoImporter()

    init(store: InvestmentStore, requestFile: URL? = nil, requestScope: String? = nil, sharedAt: Date? = nil) {
        self.store = store
        self.requestFile = requestFile
        self.requestScope = requestScope
        self.sharedAt = sharedAt
        ledgerChanges = store.$ledgerRevision.dropFirst().sink { [weak self] _ in
            guard let self, self.conversationFile != nil else { return }
            self.resetLedgerSession()
        }
    }

    func checkConfiguration() {
        if let session, (try? store.agentSnapshot().session) != session { resetLedgerSession() }
        do { configured = try LanguageModelProfiles.load().profile(for: .investment) != nil }
        catch { self.error = error.localizedDescription; configured = false }
    }

    func restoreConversation() {
        guard let base = try? store.agentSnapshot() else { return }
        do { try restoreConversation(from: base) }
        catch { storageIssue = "无法读取本机保存的会话。" }
    }

    func checkProposal() async {
        guard !working, !committing, let proposal, let current = try? store.agentSnapshot(), current.session == proposal.session else { return }
        // A portfolio refresh cannot invalidate or clear an expense conflict.
        guard proposal.expenses == nil else { return }
        let version = store.bookVersion
        do {
            let changed = try await Task.detached(priority: .utility) { try proposal.isStale(comparedTo: current) }.value
            guard !Task.isCancelled, !committing, self.proposal?.id == proposal.id,
                  current.session == (try? store.agentSnapshot().session), version == store.bookVersion else { return }
            stale = changed
            if stale { error = InvestmentAgentCommitError.stale.localizedDescription }
            else if error == InvestmentAgentCommitError.stale.localizedDescription { error = nil }
        } catch { self.error = error.localizedDescription }
    }

    func saveComposerDraft(whileSwitching: Bool = false) {
        guard !changingConversation || whileSwitching else { return }
        guard let conversationFile else { return }
        if working, !committing, streamContent.hasContent {
            preserveStreamedReply()
            persistConversation()
        }
        do {
            try conversationFile.saveComposerDraft(composerDraft)
            if storageIssue == "无法将输入草稿保存到本机。" { storageIssue = nil }
        } catch { storageIssue = "无法将输入草稿保存到本机。" }
    }

    func loadPhotos(_ items: [PhotosPickerItem]) {
        photoImporter.load(items, maximumCount: InvestmentAgentConversation.maximumImageCount,
            draft: Binding(get: { [weak self] in self?.composerDraft ?? .init() }, set: { [weak self] in self?.composerDraft = $0 }),
            onLoading: { [weak self] in self?.loadingPhoto = $0 }, onCompletion: { [weak self] issue in
                guard let self else { return }
                if let issue { self.error = issue }
                self.saveComposerDraft()
            })
    }

    @discardableResult
    func send(_ text: String, images: [Data]) -> Bool {
        start(text, images: images, retry: false)
    }

    func retryReply() {
        guard canRetry, let message = messages.last(where: \.isUser) else { return }
        _ = start(message.text, images: message.images, retry: true)
    }

    var retryMessageID: UUID? {
        guard canRetry, !working, !committing else { return nil }
        return messages.last(where: \.isUser)?.id
    }

    func retryReply(messageID: UUID) {
        guard messageID == retryMessageID else { return }
        retryReply()
    }

    @discardableResult
    func select(_ choice: AssistantReplyChoices.Choice, replyingTo messageID: UUID) -> Bool {
        guard !changingConversation, !working, !committing, !canRetry, messages.last?.id == messageID,
              let html = messages.last?.html,
              AssistantReplyChoices(html).choices.contains(choice) else { return false }
        return send(choice.reply, images: [])
    }

    @discardableResult
    func processSavedShare() -> Bool {
        restoreConversation()
        guard let message = messages.first(where: \.isUser), proposal == nil, !unverifiedWrite else { return false }
        return start(message.text, images: message.images, retry: false, savedUser: true)
    }

    private func start(_ text: String, images: [Data], retry: Bool, savedUser: Bool = false) -> Bool {
        restoreConversation()
        guard !changingConversation, !working, !committing, !text.isEmpty || !images.isEmpty else { return false }
        guard images.count <= InvestmentAgentConversation.maximumImageCount else {
            error = "每条消息最多添加 \(InvestmentAgentConversation.maximumImageCount) 张图片。"
            return false
        }
        guard session != nil || storageIssue == nil else { return false }
        do {
            guard let profile = try LanguageModelProfiles.load().profile(for: .investment) else {
                configured = false
                throw LanguageModelError.invalid("请先在主应用设置中配置大模型。")
            }
            _ = try profile.configuration.endpoint()
            error = nil
            canRetry = false
            progress = "正在准备请求…"
            if retry { streamContent.interruptResponse() }
            else { streamContent = .init() }
            working = true
            turn = Task { await run(text, images: images, profile: profile, retry: retry, savedUser: savedUser) }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func stop() { turn?.cancel() }

    func waitForReply() async { await turn?.value }

    func startNewConversation() async -> Bool {
        guard !changingConversation, !working, !committing, !loadingPhoto else { return false }
        restoreConversation()
        guard let file = conversationFile, let expected = session else { return false }
        changingConversation = true
        defer { changingConversation = false }
        do {
            try await archiveCurrent(file)
            try await AssistantConversationHistory.shared.reset(current: file.url)
            guard (try? store.agentSnapshot().session) == expected else { return false }
            clearConversation()
            restoreConversation()
            error = nil
            return true
        } catch {
            storageIssue = "无法保留当前会话，尚未新建。" + error.localizedDescription
            return false
        }
    }

    func historyEntries() async throws -> [AssistantConversationHistory.Entry] {
        guard !changingConversation, !committing, !loadingPhoto else { throw CancellationError() }
        restoreConversation()
        guard let file = conversationFile else { throw CocoaError(.fileReadNoSuchFile) }
        if working { return try await AssistantConversationHistory.shared.list(current: file.url) }
        changingConversation = true
        defer { changingConversation = false }
        try await importSharedReplies()
        try await archiveCurrent(file)
        let entries = try await AssistantConversationHistory.shared.list(current: file.url)
        guard isCurrentHistoryFile(file) else { throw CancellationError() }
        return entries
    }

    func importSharedReplies() async throws {
        restoreConversation()
        guard let conversationFile else { return }
        let inbox = try HakoShareInbox.shared()
        let items = try await Task.detached(priority: .utility) { try inbox.items() }.value
        let scope = store.dataCacheScope
        let current = conversationFile.url
        for item in items where item.destination == .investment {
            if try inbox.assistantJob(for: item.id) != nil { continue }
            guard let reply = try inbox.reply(for: item.id), reply.id == item.id, reply.scope == scope,
                  let format = LanguageModelFormat(rawValue: reply.format) else { continue }
            let images = try await Task.detached(priority: .utility) { try inbox.images(for: item) }.value
            guard self.conversationFile?.url == current, store.dataCacheScope == scope else { throw CancellationError() }
            let escaped = reply.text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\n", with: "<br>")
            let conversation = InvestmentAgentConversation(messages: [
                .init(id: item.id, text: item.text.isEmpty ? "识别交易截图" : item.text, isUser: true, images: images.map(\.data)),
                .init(text: reply.text, isUser: false, html: AssistantHTML("<p>" + escaped + "</p>"))
            ], history: reply.wireHistory, modelKey: reply.modelKey, format: format, proposal: nil, canExport: false, commitStarted: false)
            let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
            let entry = AssistantConversationHistory.Entry(id: item.id, title: "分享 · " + String((item.text.isEmpty ? "交易截图" : item.text).prefix(100)),
                preview: String(reply.text.prefix(180)), updatedAt: reply.completedAt)
            try await AssistantConversationHistory.shared.importShared(.init(entry: entry, conversation: encoder.encode(conversation), tools: nil, draft: nil), current: current)
            try inbox.remove(item.id)
        }
    }

    func historyMessages(_ id: UUID) async throws -> [AssistantHistoryMessage] {
        guard let file = conversationFile else { throw CocoaError(.fileReadNoSuchFile) }
        let snapshot = try await AssistantConversationHistory.shared.load(id, current: file.url)
        guard isCurrentHistoryFile(file) else { throw CancellationError() }
        let conversation = try PropertyListDecoder().decode(InvestmentAgentConversation.self, from: snapshot.conversation)
        var result = conversation.messages.map { message in
            AssistantHistoryMessage(id: message.id, text: message.text, isUser: message.isUser, images: message.images,
                html: message.html, confirmationSymbols: message.receipt.map { receipt in
                    Dictionary(receipt.buyItemIndices.map { ($0, "arrow.down.left") }, uniquingKeysWith: { first, _ in first })
                })
        }
        if let proposal = conversation.proposal {
            result.append(.init(id: proposal.id, text: "未确认的记账草稿：" + proposal.preview.summary + "。继续对话后需重新生成并核对。", isUser: false))
        }
        if let bytes = snapshot.draft {
            let draft = try PropertyListDecoder().decode(AssistantComposerDraft.self, from: bytes)
            if !draft.isEmpty {
                result.append(.init(id: snapshot.entry.id, text: "未发送的草稿：\n" + draft.text, isUser: true, images: draft.attachments.map(\.data)))
            }
        }
        return result
    }

    func openHistory(_ id: UUID) async -> Bool {
        guard !changingConversation, !working, !committing, !loadingPhoto,
              let file = conversationFile, let expected = session else { return false }
        changingConversation = true
        defer { changingConversation = false }
        do {
            try await archiveCurrent(file)
            guard isCurrentHistoryFile(file) else { return false }
            if try await AssistantConversationHistory.shared.isActive(id, current: file.url) { return true }
            let saved = try await AssistantConversationHistory.shared.load(id, current: file.url)
            try saved.validate(conversation: InvestmentAgentConversation.self, tool: InvestmentAgentToolCall.self)
            guard isCurrentHistoryFile(file) else { return false }
            try await AssistantConversationHistory.shared.activate(saved, current: file.url)
            guard (try? store.agentSnapshot().session) == expected else { return false }
            clearConversation()
            restoreConversation()
            // Old proposals are evidence only; opening chat.history must never revive a write action.
            proposal = nil; stale = false; canRetry = false
            return persistConversation()
        } catch { storageIssue = "无法打开历史会话。" + error.localizedDescription; return false }
    }

    private func isCurrentHistoryFile(_ file: InvestmentAgentConversationFile) -> Bool {
        conversationFile?.url == file.url && session != nil && session == (try? store.agentSnapshot().session)
    }

    private func archiveCurrent(_ file: InvestmentAgentConversationFile) async throws {
        guard !messages.isEmpty || !composerDraft.isEmpty else { return }
        guard persistConversation() else { throw CocoaError(.fileWriteUnknown) }
        saveComposerDraft(whileSwitching: true)
        guard storageIssue == nil else { throw CocoaError(.fileWriteUnknown) }
        let first = messages.first(where: \.isUser)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? composerDraft.text
        try await AssistantConversationHistory.shared.save(current: file.url,
            title: first.isEmpty ? "图片记账" : first,
            preview: messages.last?.text ?? "未发送的消息")
    }

    private func run(_ text: String, images: [Data], profile: LanguageModelProfile, retry: Bool, savedUser: Bool = false) async {
        var replyID = streamContent.id
        defer {
            if streamContent.id == replyID, streamContent.hasContent {
                preserveStreamedReply()
                persistConversation()
            }
            working = false
            turn = nil
            persistConversation()
        }
        do {
            if !store.hasLoaded { await store.load() }
            try Task.checkCancellation()
            let base = try store.agentSnapshot()
            try restoreConversation(from: base)
            let pending = proposal
            let key = try profile.investmentAssistantKey()
            if (retry || savedUser), modelKey != key {
                throw LanguageModelError.invalid("模型配置已变化，请确认当前模型后重新发送消息。")
            }
            if modelKey != key {
                chat = .init()
                trades = InvestmentAgentTradeContext()
                pendingResponse = nil
                canExport = false
            }
            modelKey = key
            format = profile.configuration.format
            var client = LanguageModelClient(configuration: profile.configuration)
            client.stablePromptEncoding = true
            let window = AssistantWindow(profile.configuration.effectiveContextWindow)
            let exchange: [[String: Any]]
            if (retry || savedUser), let saved = chat.history.last {
                exchange = saved
            } else {
                if !savedUser { messages.append(.init(text: text, isUser: true, images: images)) }
                pendingResponse = nil
                exchange = [client.userMessage(text, images: images)]
                chat.history.append(exchange)
            }
            persistConversation()
            let now = Date()
            let expenses = expenseTurn(for: base.session)
            let trade = trades
            trade.begin(base)
            let continuing = chat.memory.unfinished != nil
            var catalog = InvestmentAgentCatalog.initial(page: page, pending: pending, continuingTrade: continuing)
            if pending.map({ $0.expenses != nil }) ?? (page == "支出" && !continuing) {
                progress = "正在读取支出分类和标签…"
                // Preloading is optional. Other modules remain usable if the expense
                // endpoint is unavailable. Explicit load_skills reports any failure.
                catalog = (try? await InvestmentAgentCatalog.selected(["skills": ["expenses"]],
                    expenses: expenses, date: now)) ?? InvestmentAgentCatalog()
                try ensureSession(base.session)
            }
            func environment() throws -> InvestmentAgentHarness {
                try InvestmentAgentConversation.harness(now: now, sharedAt: sharedAt, catalog: catalog,
                    pending: pending, stale: stale, page: page, expenseDirectory: expenses.directory(),
                    book: store.agentSnapshot().book, memory: chat.memory)
            }
            var active = try environment()
            var staged: InvestmentAgentProposal?
            try await active.run(client: client, prior: [], exchange: exchange,
                                  pendingResponse: pendingResponse, sharedAt: sharedAt, current: { active }, complete: { input, continuing in
                try ensureSession(base.session)
                active = try environment()
                let request = try await window.prepare(prior: Array(chat.history.dropLast()), current: input,
                    memory: chat.memory, revision: store.agentSnapshot().revision, environment: active, client: client) { previous, material, images in
                    try ensureSession(base.session)
                    progress = "正在整理较早的记账对话…"
                    let text = "此前摘要：\n\(previous)\n新增历史：\n\(material)"
                    var message = client.userMessage(text)
                    if !images.isEmpty {
                        let parts = message["content"] as? [[String: Any]] ?? [["type": "text", "text": text]]
                        message["content"] = parts + images
                    }
                    let summary = try await client.complete(system: AssistantWindow.instructions +
                        "\n尽量控制在 \(min(1200, window.capacity / 16)) 个汉字内。", messages: [message])
                    try ensureSession(base.session)
                    guard summary.calls.isEmpty else { throw LanguageModelError.unreadable }
                    return summary.text
                }
                try ensureSession(base.session)
                if request.folded > 0 {
                    chat.accept(request)
                    persistConversation()
                }
                let requestSession = base.session
                let responseID = streamContent.id
                streamContent.beginResponse(continuing: continuing)
                let reply = try await client.complete(system: active.system, messages: request.messages, tools: active.tools, onProgress: { [weak self] state in
                    guard let self, self.session == requestSession, self.working, self.streamContent.id == responseID else { return }
                    self.progress = self.streamContent.progressTitle(state)
                }, onContent: { [weak self] content in
                    guard let self, self.session == requestSession, self.working, self.streamContent.id == responseID else { return }
                    self.streamContent.receive(content)
                    if !self.messages.contains(where: { $0.id == self.streamContent.id }) {
                        self.preserveStreamedReply()
                    }
                })
                try ensureSession(base.session)
                chat.account(reply, request: request)
                return reply
            }, receive: { reply in
                try ensureSession(base.session)
                if reply.calls.isEmpty && AssistantHTML(reply.text) == nil { throw LanguageModelError.unreadable }
                // The extension can suggest reads, but only the full agent answers the user.
                if pendingResponse == nil {
                    streamContent.finishResponse(reply.text)
                    finishStreamedReply()
                    replyID = streamContent.id
                }
            }, execute: { call in
                try ensureSession(base.session)
                let current = try store.agentSnapshot()
                trade.synchronize(current)
                let result = try await InvestmentAgentToolCall.perform(call, book: current.book, update: { [weak self] record in
                    guard let self, self.session == base.session else { return }
                    self.updateToolCall(record)
                }) {
                    guard let args = call.arguments else { throw InvestmentError.invalid("工具参数无效。") }
                    let result: String
                    switch call.name {
                    case InvestmentAgentMemory.recall.name:
                        progress = "正在回读会话工具结果…"
                        result = try chat.memory.read(args, records: toolCalls, pageBytes: window.pageBytes)
                    case InvestmentAgentMemory.dismiss.name:
                        guard args.isEmpty, chat.memory.unfinished != nil else { throw InvestmentError.invalid("没有可放弃的未完成表单。") }
                        chat.memory.unfinished = nil
                        result = try InvestmentAgentTools.json(["status": "dismissed"])
                    case InvestmentAgentCatalog.load.name:
                        progress = "正在加载记账技能…"
                        catalog = try await InvestmentAgentCatalog.selected(args, expenses: expenses, date: sharedAt ?? now, current: catalog)
                        result = try InvestmentAgentTools.json(["loaded": catalog.loaded.sorted()])
                    case InvestmentAgentHarness.readExpenses.name:
                        progress = "正在查询日常支出…"
                        let data = try await expenses.month(args["month"] as? String ?? "")
                        result = try InvestmentAgentTools.json(ExpenseAgentPlan.query(args, data: data))
                    case ExpenseAgentPlan.tool.name:
                        guard staged == nil else { throw InvestmentError.invalid("一次只能提交一份预览。") }
                        progress = "正在核对支出…"
                        let (revision, inputs) = try ExpenseAgentPlan.parse(args)
                        staged = try await prepareExpenses(inputs, revision: revision, from: current, turn: expenses)
                        result = try InvestmentAgentTools.json(["status": "pending_user_confirmation", "summary": staged?.preview.summary ?? ""])
                    case InvestmentAgentCatalog.read.name:
                        progress = "正在查询账本…"
                        result = try trade.read(args, base: current)
                    case InvestmentAgentCatalog.searchTool.name:
                        progress = "正在查询标的与行情…"
                        result = try await InvestmentAgentTools.search(args, base: current, context: trade) { query, kind, currency, connect in
                            try await self.store.searchInstruments(.init(query: query, kind: kind, currency: currency, stockConnect: connect))
                        }
                    case InvestmentAgentAction.toolName:
                        progress = args["mode"] as? String == "inspect" ? "正在核对表单…" : "正在生成记账预览…"
                        guard staged == nil else { throw InvestmentError.invalid("请把同一批变更合并为一份预览。") }
                        let (inspect, inputs) = try catalog.form(args)
                        let actions = try trade.expanded(inputs, in: current.book)
                        let forms = InvestmentAgentAction.inspect(actions, in: current.book)
                        if inputs.contains(where: { $0.kind == .addEvent }) {
                            chat.memory.unfinished = .init(inputs, forms: forms, revision: current.revision)
                        }
                        if let feedback = try trade.feedback(actions, forms: forms, inspect: inspect) {
                            result = feedback
                        } else {
                            staged = try await prepare(actions, from: current)
                            result = try InvestmentAgentTools.json(["status": "pending_user_confirmation", "summary": staged?.preview.summary ?? ""])
                        }
                    case InvestmentAgentCatalog.export.name:
                        progress = "正在准备导出…"
                        guard args.isEmpty else { throw InvestmentError.invalid("导出账本无需参数。") }
                        canExport = true
                        result = try InvestmentAgentTools.json(["status": "export_available_in_app"])
                    default: throw InvestmentError.invalid("此工具不在投资记账能力范围内。")
                    }
                    return result
                }
                return result
            }, checkpoint: { exchange in
                try ensureSession(base.session)
                pendingResponse = nil
                chat.history[chat.history.count - 1] = exchange
                if let staged {
                    chat.memory.unfinished = nil
                    finishStreamedReply(outcome: pending == nil ? "已整理好草稿，请核对；有问题可以继续告诉我。" : "已更新草稿，请核对后确认。")
                    proposal = staged
                    stale = false
                }
                persistConversation()
                return staged != nil
            })
        } catch is CancellationError {
            if !Task.isCancelled { resetLedgerSession() }
        } catch let error as URLError where error.code == .cancelled {
            if !Task.isCancelled {
                self.error = "模型连接已中断，请重试。"
                canRetry = !chat.history.isEmpty && messages.contains(where: \.isUser)
            }
        } catch let error as LanguageModelError {
            self.error = error.localizedDescription
            if error.allowsManualRetry, !chat.history.isEmpty, messages.contains(where: \.isUser) {
                canRetry = true
                self.error = error.localizedDescription + "本轮问题和已有查询结果已保留。"
            }
        } catch { self.error = error.localizedDescription }
    }

    func discard() {
        guard proposal != nil, !working, !committing else { return }
        proposal = nil
        stale = false
        error = nil
        addOutcome("草稿已放弃，账本未写入。")
        if persistConversation() { sharedRequestDidFinish?(.discarded) }
    }

    private func preserveStreamedReply(incomplete: Bool = true, outcome: String? = nil) {
        guard let message = streamContent.message(incomplete: incomplete, outcome: outcome) else { return }
        if !streamContent.thinking.isEmpty { thinking[message.id] = streamContent.thinking }
        if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index] = message }
        else { messages.append(message) }
    }

    private func finishStreamedReply(outcome: String? = nil) {
        preserveStreamedReply(incomplete: false, outcome: outcome)
        streamContent = .init()
    }

    private func updateToolCall(_ record: InvestmentAgentToolCall) {
        toolCalls[record.id] = record
        chat.memory.remember(record)
        if let index = messages.firstIndex(where: { $0.id == record.id }) { messages[index] = record.message }
        else { messages.append(record.message) }
        toolFollowUps = AssistantToolFollowUp.resolved(timeline: messages.map { .init(id: $0.id, isUser: $0.isUser) }, records: toolCalls)
        persistConversation()
    }

    private func expenseTurn(for session: UUID) -> ExpenseAgentTurn {
        ExpenseAgentTurn { key in
            try self.ensureSession(session)
            let data = try await self.store.agentExpenses(month: key, session: session)
            try self.ensureSession(session)
            return data
        }
    }

    private func prepareExpenses(_ inputs: [ExpenseAgentPlan.Input], revision: Int64?, from base: InvestmentAgentSnapshot,
                                 turn: ExpenseAgentTurn) async throws -> InvestmentAgentProposal {
        let (plan, changes) = try await turn.prepare(inputs, revision: revision, now: .now)
        try ensureSession(base.session)
        return InvestmentAgentProposal(base: base, expenses: plan, preview: changes)
    }

    func revise(_ actions: [InvestmentAgentAction]) async throws {
        guard let proposal, !working, !committing else { return }
        let base = try store.agentSnapshot()
        guard base.session == proposal.session else { resetLedgerSession(); throw CancellationError() }
        working = true
        progress = "正在更新预览…"
        defer { working = false }
        if let expenses = proposal.expenses {
            self.proposal = try await prepareExpenses(expenses.inputs, revision: nil, from: base, turn: expenseTurn(for: base.session))
        } else {
            self.proposal = try await prepare(actions, from: base)
        }
        canRetry = false
        stale = false
        error = nil
        persistConversation()
    }

    func commit(_ id: UUID) {
        guard !changingConversation else { return }
        guard let proposal, proposal.id == id, !committing, !working, !stale else { return }
        guard let file = conversationFile else { error = "无法定位当前草稿，请重新打开会话。"; return }
        commitStatus = "正在核对"
        error = nil
        Task { await submit(proposal, file: file) }
    }

    private func submit(_ proposal: InvestmentAgentProposal, file: InvestmentAgentConversationFile) async {
        defer { commitStatus = nil }
        do { try ensureSession(proposal.session) }
        catch { resetLedgerSession(); return }
        do {
            try await Task.detached(priority: .userInitiated) {
                try InvestmentAgentConversation.markCommitStarted(in: file, proposalID: proposal.id)
            }.value
        } catch InvestmentAgentCommitError.stale {
            stale = true
            error = "保存的草稿已变化，请重新预览。"
            return
        } catch {
            storageIssue = "无法保存提交状态，尚未写入账本，请重试。"
            return
        }
        guard session == proposal.session, self.proposal?.id == proposal.id else { return }
        storageIssue = nil
        var completed = false
        do {
            try ensureSession(proposal.session)
            try await store.commitAgent(proposal) { self.commitStatus = $0 }
            guard session == proposal.session else { return }
            self.proposal = nil
            addOutcome("已写入账本：\(proposal.preview.summary)。", recorded: proposal)
            completed = true
        } catch InvestmentAgentCommitError.stale {
            stale = true
            error = proposal.expenses == nil ? InvestmentAgentCommitError.stale.localizedDescription : "支出已发生变化，请重新预览并核对。"
        } catch InvestmentAgentCommitError.unverified {
            self.proposal = nil
            unverifiedWrite = true
            addOutcome(InvestmentAgentCommitError.unverified.localizedDescription)
        } catch is CancellationError { resetLedgerSession() }
        catch { self.error = error.localizedDescription }
        if session == proposal.session, persistConversation(), completed { sharedRequestDidFinish?(.completed) }
    }

    func export() async throws -> Data {
        guard canExport, let session else { throw CancellationError() }
        try ensureSession(session)
        let data = try await store.exportLedger()
        try ensureSession(session)
        return data
    }

    private func prepare(_ actions: [InvestmentAgentAction], from base: InvestmentAgentSnapshot) async throws -> InvestmentAgentProposal {
        let maintenance = actions.filter { $0.kind == .refreshMarket || $0.kind == .rebuildSnapshots }
        guard maintenance.isEmpty || actions.count == 1 else { throw InvestmentError.invalid("请分别确认行情刷新和快照重算。") }
        let prepared: InvestmentBook?
        switch maintenance.first?.kind {
        case .refreshMarket: prepared = try await store.prepareAgentMarket(base)
        case .rebuildSnapshots: prepared = try await store.prepareAgentSnapshots(base)
        default: prepared = try await store.prepareAgentEntries(actions, from: base)
        }
        try ensureSession(base.session)
        let task = Task.detached(priority: .userInitiated) { try InvestmentAgentProposal(base: base, actions: actions, prepared: prepared) }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try ensureSession(base.session)
        guard try !result.isStale(comparedTo: store.agentSnapshot()) else { throw InvestmentAgentCommitError.stale }
        return result
    }

    private func ensureSession(_ expected: UUID) throws {
        try Task.checkCancellation()
        if let requestScope, requestScope != store.dataCacheScope { throw CancellationError() }
        guard (try? store.agentSnapshot().session) == expected else { throw CancellationError() }
    }

    private func addOutcome(_ text: String, recorded proposal: InvestmentAgentProposal? = nil) {
        trades = InvestmentAgentTradeContext()
        chat.memory.unfinished = nil
        canRetry = false
        messages.append(proposal.map { Message.recorded($0) } ?? .init(text: text, isUser: false))
        if !chat.history.isEmpty, let format {
            // Continue the turn without adding a fake user message to the model context.
            let content: Any = format == .anthropic ? [["type": "text", "text": text]] : text
            chat.history[chat.history.count - 1].append(["role": "assistant", "content": content])
        }
    }

    private func restoreConversation(from base: InvestmentAgentSnapshot) throws {
        if let requestScope, requestScope != store.dataCacheScope { throw CancellationError() }
        guard session != base.session else { return }
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
            .appendingPathComponent("InvestmentAgent", isDirectory: true)
        let file = InvestmentAgentConversationFile(url: requestFile ?? directory.appendingPathComponent(store.agentConversationKey + "-multiphoto.plist"))
        conversationFile = file
        let saved = try file.load()
        let savedTools = try file.loadToolCalls()
        composerDraft = try file.loadComposerDraft()
        if let saved {
            try chat.restore(saved.history, memory: saved.memory)
            pendingResponse = saved.pendingResponse
            modelKey = saved.modelKey
            format = saved.format
            canExport = saved.canExport
            proposal = saved.commitStarted ? nil : saved.proposal.flatMap { $0.restorable ? $0.restored(for: base.session) : nil }
            stale = try proposal.map { try $0.isStale(comparedTo: base) } ?? false
            if stale { error = InvestmentAgentCommitError.stale.localizedDescription }
            else if error == InvestmentAgentCommitError.stale.localizedDescription { error = nil }
            messages = saved.messages
            let ids = Set(messages.map(\.id))
            toolCalls = Dictionary(savedTools.filter { ids.contains($0.id) }.map { ($0.id, $0.restored()) },
                                   uniquingKeysWith: { _, last in last })
            for index in messages.indices {
                if let record = toolCalls[messages[index].id] { messages[index] = record.message }
            }
            toolFollowUps = AssistantToolFollowUp.resolved(timeline: messages.map { .init(id: $0.id, isUser: $0.isUser) }, records: toolCalls)
        }
        session = base.session
        storageIssue = nil
        if saved?.commitStarted == false, let oldProposal = saved?.proposal, !oldProposal.restorable {
            messages.append(.init(text: "旧版待确认预览已清除，截图和会话已保留。请基于当前账本重新生成预览。", isUser: false))
            persistConversation()
        }
        if saved?.commitStarted == true {
            unverifiedWrite = true
            addOutcome(InvestmentAgentCommitError.unverified.localizedDescription)
            persistConversation()
        }
    }

    @discardableResult
    private func persistConversation() -> Bool {
        guard let conversationFile, session != nil else { return false }
        do {
            let wireHistory = try chat.encoded()
            // Write tool details before their message references. Both files use atomic writes.
            try conversationFile.saveToolCalls(messages.compactMap { toolCalls[$0.id] })
            try conversationFile.save(.init(messages: messages, history: wireHistory, modelKey: modelKey, format: format,
                                            proposal: proposal, canExport: canExport, commitStarted: false, pendingResponse: pendingResponse,
                                            memory: chat.memory))
            storageIssue = nil
            sharedRequestDidPersist?(self)
            return true
        } catch {
            storageIssue = "无法将会话保存到本机。"
            return false
        }
    }

    private func clearConversation() {
        trades = InvestmentAgentTradeContext()
        chat = .init()
        photoImporter.cancel()
        loadingPhoto = false
        composerDraft = .init()
        session = nil
        modelKey = nil
        format = nil
        conversationFile = nil
        storageIssue = nil
        pendingResponse = nil
        messages = []
        proposal = nil
        stale = false
        canExport = false
        canRetry = false
        unverifiedWrite = false
        progress = "正在准备请求…"
        streamContent = .init()
        thinking = [:]
        toolCalls = [:]; toolFollowUps = [:]
    }

    private func resetLedgerSession() {
        saveComposerDraft()
        stop()
        clearConversation()
        error = "账本登录状态已变化，请重新发送。"
    }
}
