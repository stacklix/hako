import Combine
import Foundation
import UIKit

@MainActor
final class InvestmentShareRequests: ObservableObject {
    static let shared = InvestmentShareRequests()
    @Published private(set) var requests: [InvestmentShareRequest] = []
    @Published private(set) var issue: String?
    @Published private(set) var stoppingRecognition = Set<UUID>()
    private var scope: String?
    private var files: InvestmentShareRequestFiles?
    private var sessions: [UUID: InvestmentAgentSession] = [:]
    private var processing: Task<Void, Never>?
    private var processingID = UUID()
    private var refreshing = false
    private var refreshAgain = false
    private let store = InvestmentStore.shared

    var pendingCount: Int { requests.filter { $0.state.pending }.count }
    var preferredID: UUID? {
        requests.first { $0.state == .ready || $0.state == .needsInput || $0.state == .failed }?.id
            ?? requests.first { $0.state.pending }?.id
    }

    func request(_ id: UUID?) -> InvestmentShareRequest? { requests.first { $0.id == id } }

    func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            do { try await importRequests(); issue = nil }
            catch { issue = "记账请求尚未同步，原始截图已保留。" }
        } while refreshAgain
        startProcessing()
    }

    private func importRequests() async throws {
        let console = ConsoleClient.shared
        let nextScope = console.authenticated && !console.logoutPending ? store.dataCacheScope : nil
        if nextScope != scope {
            processing?.cancel(); processing = nil
            sessions.values.forEach { $0.stop() }
            sessions = [:]; requests = []; files = nil; scope = nextScope; stoppingRecognition = []
            HakoApplicationBadges.shared.set(0, for: HakoApplications.Application.investment.rawValue)
        }
        guard let scope else { return }
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("InvestmentAgent/SharedRequests/" + scope, isDirectory: true)
        let files = InvestmentShareRequestFiles(directory: directory)
        self.files = files
        requests = try files.list(scope: scope)
        for var record in requests where record.state.pending {
            if let conversation = try InvestmentAgentConversationFile(url: files.conversation(record.id)).load(),
               conversation.messages.contains(where: { $0.receipt != nil }) {
                record.state = .completed; record.issue = nil; record.updatedAt = .now
                try files.save(record); replace(record)
            }
        }
        HakoApplicationBadges.shared.set(pendingCount, for: HakoApplications.Application.investment.rawValue)
        let inbox = try HakoShareInbox.shared()
        let items = try await Task.detached(priority: .utility) { try inbox.items() }.value
        guard self.scope == scope, store.dataCacheScope == scope else { throw CancellationError() }
        for item in items where item.destination == .investment {
            guard let job = try inbox.assistantJob(for: item.id), job.scope == scope else { continue }
            let existing = request(item.id)
            if let existing, existing.state != .recognizing {
                // A complete app copy is the ownership boundary. Never replay or overwrite it.
                if job.state == .recognized || job.state == .failed { try inbox.remove(item.id) }
                continue
            }
            let reply = try inbox.reply(for: item.id)
            let terminal = reply != nil || job.state == .recognized || job.state == .failed
            if job.state == .recognized, reply == nil { throw CocoaError(.coderReadCorrupt) }
            if existing == nil || terminal {
                let images = try await Task.detached(priority: .utility) { try inbox.images(for: item) }.value
                guard self.scope == scope, store.dataCacheScope == scope else { throw CancellationError() }
                let messages: [InvestmentAgentConversation.Message] = [
                    .init(id: item.id, text: item.investmentMessage, isUser: true, images: images.map(\.data))
                ]
                if let reply {
                    guard reply.scope == scope, reply.id == item.id else { throw CocoaError(.coderReadCorrupt) }
                    guard reply.modelKey == job.modelKey, reply.format == job.format else { throw CocoaError(.coderReadCorrupt) }
                }
                let conversation = InvestmentAgentConversation(messages: messages, history: reply?.wireHistory ?? Data("[]".utf8),
                    modelKey: job.modelKey, format: LanguageModelFormat(rawValue: job.format),
                    proposal: nil, canExport: false, commitStarted: false, pendingResponse: reply?.pendingResponse)
                try InvestmentAgentConversationFile(url: files.conversation(item.id)).save(conversation)
                if terminal { sessions.removeValue(forKey: item.id) }
            }
            let record = InvestmentShareRequest(id: item.id, scope: scope, createdAt: item.createdAt,
                title: item.text.isEmpty ? "记账截图 · " + item.createdAt.formatted(date: .omitted, time: .shortened) : String(item.text.prefix(100)),
                preview: terminal ? "已保存，等待核对账本" : "截图和消息已保存，正在后台识别", state: job.state == .failed ? .failed : terminal ? .recognized : .recognizing,
                issue: job.issue, updatedAt: job.updatedAt)
            try files.save(record)
            replace(record)
            // Remove only after both the full conversation and its metadata are durable.
            if terminal { try inbox.remove(item.id) }
        }
    }

    func session(for id: UUID) -> InvestmentAgentSession? {
        guard let record = request(id), record.scope == scope, let files else { return nil }
        if let session = sessions[id] { return session }
        let agent = InvestmentAgentSession(store: store, requestFile: files.conversation(id), requestScope: record.scope,
                                           sharedAt: record.createdAt)
        agent.sharedRequestDidPersist = { [weak self] agent in self?.update(id, agent: agent) }
        agent.sharedRequestDidFinish = { [weak self] state in self?.finish(id, state: state) }
        agent.restoreConversation()
        sessions[id] = agent
        return agent
    }

    func historyEntries() -> [AssistantConversationHistory.Entry] {
        requests.map { .init(id: $0.id, title: $0.title, preview: $0.issue ?? $0.preview, updatedAt: $0.updatedAt) }
    }

    func retry(_ id: UUID) {
        guard var record = request(id), record.state.pending, record.state != .recognizing,
              let agent = session(for: id), !agent.working, !agent.committing, !agent.unverifiedWrite else { return }
        record.state = .recognized; record.issue = nil
        save(record)
        startProcessing()
    }

    func stopRecognition(_ id: UUID) async {
        guard let record = request(id), record.scope == scope, record.scope == store.dataCacheScope,
              record.state == .recognizing, stoppingRecognition.insert(id).inserted else { return }
        do {
            try await HakoShareAssistantTransfer.stop(id, scope: record.scope)
            await refresh()
        } catch {
            stoppingRecognition.remove(id)
            issue = "未能停止后台识别，截图已保留，请重试。"
        }
    }

    private func replace(_ record: InvestmentShareRequest) {
        if record.state != .recognizing { stoppingRecognition.remove(record.id) }
        var next = requests.filter { $0.id != record.id }; next.append(record)
        requests = InvestmentShareRequest.ordered(next)
        HakoApplicationBadges.shared.set(pendingCount, for: HakoApplications.Application.investment.rawValue)
    }

    private func save(_ record: InvestmentShareRequest) {
        guard record.scope == scope, record.scope == store.dataCacheScope, let files else { return }
        do { try files.save(record); replace(record) }
        catch { issue = "无法保存记账请求状态，待处理角标尚未更新。" }
    }

    private func update(_ id: UUID, agent: InvestmentAgentSession) {
        guard var record = request(id), record.state.pending, record.state != .recognizing else { return }
        if agent.unverifiedWrite {
            record.state = .failed; record.issue = InvestmentAgentCommitError.unverified.localizedDescription
        } else if agent.working {
            if record.state == .preparing { return }
            record.state = .preparing; record.issue = nil
        } else if agent.proposal != nil {
            record.state = .ready; record.issue = agent.error
        } else if let error = agent.error {
            record.state = .failed; record.issue = error
        } else {
            record.state = .needsInput; record.issue = nil
        }
        if let preview = agent.proposal?.preview.summary { record.preview = preview; record.title = String(preview.prefix(100)) }
        else if let last = agent.messages.last(where: { !$0.isUser && !$0.text.isEmpty }) { record.preview = String(last.text.prefix(180)) }
        if record != request(id) { record.updatedAt = .now; save(record) }
    }

    private func finish(_ id: UUID, state: InvestmentShareRequest.State) {
        guard var record = request(id), state == .completed || state == .discarded else { return }
        record.state = state; record.issue = nil; record.updatedAt = .now
        save(record)
    }

    private func startProcessing() {
        guard processing == nil, requests.contains(where: { $0.state == .recognized || $0.state == .preparing }) else { return }
        let expected = scope
        let operationID = UUID(); processingID = operationID
        processing = Task { [weak self] in
            guard let self else { return }
            defer {
                if processingID == operationID { processing = nil }
                if !Task.isCancelled { startProcessing() }
            }
            if !store.hasLoaded { await store.load() }
            guard !Task.isCancelled, scope == expected, store.dataCacheScope == expected else { return }
            guard (try? store.agentSnapshot()) != nil else {
                for var record in requests where record.state == .recognized || record.state == .preparing {
                    record.state = .failed; record.issue = store.loadError ?? "账本尚未读取成功，请稍后重试处理。"; save(record)
                }
                return
            }
            // A background execution assertion covers normal multi-step preparation;
            // expiration preserves the request for a later foreground attempt.
            var assertion = UIBackgroundTaskIdentifier.invalid
            assertion = UIApplication.shared.beginBackgroundTask(withName: "准备分享记账预览") { [weak self] in
                Task { @MainActor in self?.processing?.cancel(); self?.sessions.values.forEach { $0.stop() } }
            }
            defer { if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) } }
            let queue = requests.filter { $0.state == .recognized || $0.state == .preparing }.map(\.id)
            for id in queue {
                guard !Task.isCancelled, scope == expected, let agent = session(for: id) else { return }
                guard request(id)?.state.pending == true else { continue }
                if agent.messages.contains(where: { $0.receipt != nil }) { finish(id, state: .completed); continue }
                if agent.working { await agent.waitForReply(); continue }
                if agent.unverifiedWrite { update(id, agent: agent); continue }
                if agent.proposal != nil { update(id, agent: agent); continue }
                if agent.processSavedShare() { await agent.waitForReply() }
                else { update(id, agent: agent) }
                if Task.isCancelled, var record = request(id), record.state.pending {
                    record.state = .recognized; save(record)
                }
            }
        }
    }
}
