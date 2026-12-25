import Foundation

struct WorkshopInputPrediction: Codable, Equatable, Sendable {
    let sourceTurnId: String
    let text: String
}

struct WorkshopComposerPrediction: Equatable {
    private(set) var suggestion: WorkshopInputPrediction?
    private var dismissed: Set<String> = []

    mutating func receive(_ prediction: WorkshopInputPrediction?, sourceTurnId: String?, ready: Bool) {
        guard ready, let prediction, prediction.sourceTurnId == sourceTurnId,
              !dismissed.contains(prediction.sourceTurnId), !prediction.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prediction.text.count <= 200 else { suggestion = nil; return }
        suggestion = prediction
    }

    mutating func dismiss() {
        if let suggestion { dismissed.insert(suggestion.sourceTurnId) }
        suggestion = nil
    }
}

struct WorkshopConversationVisibility {
    private var owners: [UUID: UUID] = [:]
    private var previews: Set<UUID> = []
    var foreground: Set<UUID> {
        previews.isEmpty ? Set(owners.values) : Set(previews.compactMap { owners[$0] })
    }
    func contains(_ conversation: UUID) -> Bool { owners.values.contains(conversation) }
    mutating func enter(_ owner: UUID, conversation: UUID, preview: Bool) {
        owners[owner] = conversation
        if preview { previews.insert(owner) } else { previews.remove(owner) }
    }
    mutating func leave(_ owner: UUID) { owners[owner] = nil; previews.remove(owner) }
}

enum WorkshopConnectionState: Equatable {
    case disconnected, connecting, reconnecting, connected, unavailable

    var beginningRequest: Self { self == .connected ? .connected : (self == .reconnecting ? .reconnecting : .connecting) }
    func forConversation(verified: Bool, needsRecovery: Bool, checking: Bool = false, unavailable: Bool = false) -> Self {
        if checking, !needsRecovery, self == .reconnecting || self == .disconnected { return .connecting }
        guard self == .connected else { return self }
        if unavailable { return .unavailable }
        if needsRecovery { return .reconnecting }
        return verified ? .connected : .connecting
    }

    var conversationAccessibilityDescription: String {
        switch self {
        case .disconnected: "电脑未连接"
        case .connecting: "正在确认会话同步状态"
        case .reconnecting: "会话同步尚未恢复"
        case .connected: "会话同步正常"
        case .unavailable: "电脑已连接，会话未就绪"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .disconnected: "电脑未连接"
        case .connecting: "正在连接电脑"
        case .reconnecting: "正在恢复连接"
        case .connected: "电脑已连接"
        case .unavailable: "电脑已连接，会话未就绪"
        }
    }

    func afterFailure(_ error: Error) -> Self {
        if error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
            return self == .connected ? .connected : .disconnected
        }
        if let failure = error as? WorkshopFailure {
            switch failure.code {
            case "computer_offline":
                return .disconnected
            case "workshop_disconnected", "workshop_timeout", "stream_overflow":
                return .reconnecting
            case "workshop_busy", "invalid_request", "unsupported_method":
                return self == .connected ? .connected : .disconnected
            default:
                // An Agent error still proves that the computer replied.
                return .connected
            }
        }
        return .reconnecting
    }
}

enum WorkshopReadIssue {
    static func needsNewConnection(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return code == .timedOut || code == .networkConnectionLost
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let underlying = error as NSError
        return underlying.domain == NSURLErrorDomain && underlying.code == NSURLErrorCancelled
    }

    static func isMissingOperation(_ error: Error) -> Bool {
        (error as? WorkshopFailure)?.code == "codex_operation_missing"
    }

    static func worktreeMessage(for error: Error) -> String? {
        guard !isCancellation(error) else { return nil }
        if let failure = error as? WorkshopFailure, ["query_timeout", "workshop_timeout"].contains(failure.code) {
            return "读取工作区超时，请稍后刷新工作区。"
        }
        return error.localizedDescription
    }

    static func message(for error: Error) -> String? {
        guard !isCancellation(error) else { return nil }
        if let failure = error as? WorkshopFailure {
            switch failure.code {
            case "query_timeout":
                return "电脑读取会话数据超时，最新消息和任务状态暂未同步。正在自动重试；这不表示任务失败，请勿重复发送原消息。"
            case "process_unavailable", "process_disconnected":
                return "电脑端会话服务暂时不可用，可能正在启动、更新或重启。正在自动重试；任务是否结束需恢复后确认。"
            case "computer_offline":
                return "服务器暂未连接到执行电脑，正在尝试恢复。当前任务状态尚未确认，请勿重复发送原消息。"
            case "workshop_timeout":
                return "等待电脑响应超时，最新消息和任务状态暂未同步。正在自动重试，请勿重复发送原消息。"
            case "workshop_busy":
                return "会话查询较多，最新数据尚未同步。稍后会自动重试，请勿重复发送原消息。"
            case "workshop_disconnected", "codex_connection_closed", "stream_overflow":
                return "会话同步连接已中断，正在重新连接。最新任务结果暂未确认，请勿重复发送原消息。"
            default: return nil
            }
        }
        let underlying = error as NSError
        if underlying.domain == NSURLErrorDomain || underlying.domain == NSPOSIXErrorDomain {
            return "手机与服务器的同步连接暂时中断，正在重新连接。最新任务结果尚未确认，请勿重复发送原消息。"
        }
        return nil
    }
}

enum WorkshopSystemPrompt {
    static let maximumLength = 4000
    static let defaultText = """
    你通过 Hako 代码工坊与用户协作，遵循用户指示和当前仓库规范。

    原型交付规则：
    每次新建或修改原型，都必须在本次最终回复中发送一张新的原型卡片。
    已有原型可以直接在原有实现和 HTTP 预览地址上持续更新，无需每次另建预览地址。
    每次交付仍须为新卡片生成一份本次完整原型的 HTML 快照，使用全新、唯一的文件名和绝对路径，不得覆盖此前卡片的快照文件。
    最终回复必须包含本次新文件的原型卡片引用：visualize{"path":"本次新文件的绝对路径","title":"原型标题"}。
    卡片须展示本次修改后的完整原型，不能只说明“已修改”，也不能让用户返回旧卡片查看。
    同时提供可复制的完整 HTTP 预览地址，放在独立代码块中，供其他设备访问。复用当前环境已配置的固定端口、持续后台运行的原型服务；原型 URL 格式为 /prototype/<随机字符串>/，第一段 path 固定为 prototype，第二段为创建该原型时生成的独立随机标识。不同原型的路由和快照相互隔离；修改已有原型时沿用其现有预览地址，只更新该原型对应的路由。
    """

    static func valid(_ text: String) -> Bool {
        text.utf16.count <= maximumLength && !text.contains("\0")
    }
}

enum WorkshopCacheIdentity {
    // Stable across route changes, login restoration and token/session rotation.
    static func account(serverURL: String, username: String) -> String {
        String(data: try! JSONEncoder().encode([serverURL, username]), encoding: .utf8)!
    }
}

struct WorkshopAgent: Codable, Identifiable, Equatable, Sendable {
    struct LAN: Codable, Equatable, Sendable {
        let addresses: [String]
        let port: Int
    }
    let id: String
    let name: String
    let online: Bool
    let protocolVersion: Int
    let lan: LAN
    init(id: String, name: String, online: Bool, protocolVersion: Int, lan: LAN = LAN(addresses: [], port: 0)) {
        self.id = id; self.name = name; self.online = online; self.protocolVersion = protocolVersion; self.lan = lan
    }
    var supported: Bool { protocolVersion == 1 }
    var supportsArchiving: Bool { protocolVersion == 1 }

}

struct WorkshopWorktree: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let branch: String
    let isMain: Bool
    let locked: Bool
    let missing: Bool
    var changes: Int? = nil

    var name: String { branch.isEmpty ? "分离 HEAD" : branch }
    static func normalized(_ path: String) -> String {
        var value = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        if value.hasPrefix("//?/unc/") { value = "//" + value.dropFirst(8) }
        else if value.hasPrefix("//?/") { value = String(value.dropFirst(4)) }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }
    func contains(_ cwd: String) -> Bool {
        let directory = Self.normalized(cwd), root = Self.normalized(path)
        return directory == root || directory.hasPrefix(root == "/" ? root : root + "/")
    }
    static func defaultWorkspace(selectedID: String?, in values: [Self]) -> Self? {
        values.first { $0.id == selectedID && !$0.missing } ?? values.first { $0.isMain && !$0.missing }
    }
}

struct WorkshopApplication: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    var worktrees: [WorkshopWorktree]? = nil

    static func containing(_ cwd: String, in applications: [Self]) -> Self? {
        func normalized(_ path: String) -> String {
            WorkshopWorktree.normalized(path)
        }
        let directory = normalized(cwd)
        return applications.flatMap { application in
            ([application.path] + (application.worktrees ?? []).map(\.path)).compactMap { path -> (Self, Int)? in
                let root = normalized(path)
                guard !root.isEmpty, directory == root || directory.hasPrefix(root == "/" ? root : root + "/") else { return nil }
                return (application, root.count)
            }
        }.max { $0.1 < $1.1 }?.0
    }
}

struct WorkshopThreadAccess: Codable, Hashable, Sendable {
    let state: String
    let checkedAt: Int64
    var canSend: Bool { state != "occupied" }
    var unavailableReason: String? {
        switch state {
        case "occupied": "其他客户端占用此会话，请释放后再发送；可先编辑草稿。"
        default: nil
        }
    }

    func synchronizationWarning(operation: WorkshopOperation?, threadId: String?) -> String? {
        return unavailableReason
    }
}

struct WorkshopSession: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let applicationId: String
    let cwd: String
    let preview: String
    let updatedAt: Int64
    let state: String
    let operationId: String?
    var completionId: String? = nil
    var lastSentAt: Int64 = 0
    var access: WorkshopThreadAccess? = nil
    var parentThreadId: String? = nil

    var inProgress: Bool { ["starting", "running", "waiting", "stopping", "finishing", "queued", "steering"].contains(state) }
    var canDeleteSidechat: Bool {
        parentThreadId != nil && UUID(uuidString: id) != nil && !inProgress && state != "paused"
    }

    var listTitle: String {
        let lines = title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.first == "# Files mentioned by the user:" {
            for line in lines where line.hasPrefix("## ") {
                let heading = String(line.dropFirst(3))
                if let separator = heading.range(of: ": ") {
                    let filename = heading[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
                    if !filename.isEmpty { return "附件 · " + filename }
                }
            }
            return "附件会话"
        }
        return title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct WorkshopCatalog: Codable, Equatable, Sendable {
    let applications: [WorkshopApplication]
    let sessions: [WorkshopSession]
    let nextCursor: String?

    static func orderedApplications(_ applications: [WorkshopApplication], sessions: [WorkshopSession],
                                    order: [String]) -> [WorkshopApplication] {
        let latest = Dictionary(sessions.map { ($0.applicationId, max($0.updatedAt, $0.lastSentAt)) },
                                uniquingKeysWith: max)
        let positions = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return applications.enumerated().sorted { left, right in
            let leftDate = latest[left.element.id] ?? 0
            let rightDate = latest[right.element.id] ?? 0
            if leftDate != rightDate { return leftDate > rightDate }
            let leftPosition = positions[left.element.id] ?? (order.count + left.offset)
            let rightPosition = positions[right.element.id] ?? (order.count + right.offset)
            return leftPosition < rightPosition
        }.map(\.element)
    }

    static func sameListContent(_ left: [WorkshopSession], _ right: [WorkshopSession]) -> Bool {
        guard left.count == right.count else { return false }
        return zip(left, right).allSatisfy { first, second in
            var comparable = second
            comparable.access = first.access
            return first == comparable && first.access?.state == second.access?.state
        }
    }

    func hasSameListContent(as other: Self) -> Bool {
        applications == other.applications && Self.sameListContent(sessions, other.sessions) &&
            (nextCursor == nil) == (other.nextCursor == nil)
    }

    static func merge(_ page: [WorkshopSession], existing: [WorkshopSession], more: Bool) -> [WorkshopSession] {
        var seen = Set<String>()
        return ordered((page + (more ? existing : [])).filter { item in
            seen.insert(item.id).inserted
        })
    }

    static func ordered(_ sessions: [WorkshopSession]) -> [WorkshopSession] {
        sessions.sorted {
            if $0.lastSentAt != $1.lastSentAt { return $0.lastSentAt > $1.lastSentAt }
            return $0.id < $1.id
        }
    }

    static func prioritizing(_ sessions: [WorkshopSession], draftIDs: Set<String>, unreadIDs: Set<String>) -> [WorkshopSession] {
        let chronological = ordered(sessions)
        let drafts = chronological.filter { draftIDs.contains($0.id) }
        let attention = chronological.filter { !draftIDs.contains($0.id) && ($0.inProgress || unreadIDs.contains($0.id)) }
        let read = chronological.filter { !draftIDs.contains($0.id) && !$0.inProgress && !unreadIDs.contains($0.id) }
        return drafts + attention + read
    }

    static func listItems(_ sessions: [WorkshopSession], hasDraft: (WorkshopSession) -> Bool,
                          isUnread: (WorkshopSession) -> Bool) -> [WorkshopSessionListItem] {
        sessions.map { WorkshopSessionListItem(session: $0, hasDraft: hasDraft($0), isUnread: isUnread($0)) }
            .sorted(by: WorkshopSessionListItem.precedes)
    }
}

struct WorkshopSessionListItem: Identifiable {
    let session: WorkshopSession
    let hasDraft: Bool
    let isUnread: Bool
    var id: String { session.id }

    private var priority: Int { hasDraft ? 0 : session.inProgress || isUnread ? 1 : 2 }

    static func precedes(_ left: Self, _ right: Self) -> Bool {
        if left.priority != right.priority { return left.priority < right.priority }
        if left.session.lastSentAt != right.session.lastSentAt { return left.session.lastSentAt > right.session.lastSentAt }
        return left.id < right.id
    }
}

struct WorkshopQuickAccessItem: Identifiable {
    let agent: WorkshopAgent
    let application: WorkshopApplication
    let item: WorkshopSessionListItem
    var id: String { agent.id + ":" + item.id }

    static func precedes(_ left: Self, _ right: Self) -> Bool {
        if WorkshopSessionListItem.precedes(left.item, right.item) { return true }
        if WorkshopSessionListItem.precedes(right.item, left.item) { return false }
        return left.agent.id < right.agent.id
    }
}

// Detail reads fence older catalog responses. A verified terminal state also
// survives later stale polls until the catalog proves a newer operation/activity.
struct WorkshopSessionUpdates {
    private struct Update { let revision: Int; let session: WorkshopSession }
    private var updates: [String: Update] = [:]
    private(set) var revision = 0

    mutating func record(_ session: WorkshopSession, agentId: String) {
        revision += 1
        updates[agentId + ":" + session.id] = Update(revision: revision, session: session)
    }

    mutating func remove(threadId: String, agentId: String) {
        updates[agentId + ":" + threadId] = nil
    }

    func merging(_ sessions: [WorkshopSession], agentId: String, since checkpoint: Int) -> [WorkshopSession] {
        sessions.map { session in
            guard let update = updates[agentId + ":" + session.id],
                  update.session.operationId == session.operationId,
                  session.updatedAt <= update.session.updatedAt,
                  session.completionId == nil || session.completionId == update.session.completionId else { return session }
            let known = update.session
            let staleRunning = session.inProgress && ["completed", "failed", "interrupted", "cancelled"].contains(known.state)
            guard update.revision > checkpoint || staleRunning else { return session }
            return WorkshopSession(id: session.id, title: session.title, applicationId: session.applicationId,
                cwd: session.cwd, preview: session.preview, updatedAt: session.updatedAt,
                state: known.state, operationId: known.operationId, completionId: known.completionId, lastSentAt: session.lastSentAt,
                access: session.access)
        }
    }
}

struct WorkshopArchiveReply: Decodable {
    let threadId: String
    let archived: Bool
}

struct WorkshopCachedCatalog: Codable, Equatable, Sendable {
    let catalog: WorkshopCatalog
    let savedAt: Date
}

struct WorkshopListSnapshot: Codable, Equatable, Sendable {
    let agents: [WorkshopAgent]
    let catalogs: [String: WorkshopCachedCatalog]

    func hasSameListContent(as other: Self) -> Bool {
        agents == other.agents && catalogs.count == other.catalogs.count && catalogs.allSatisfy { key, value in
            other.catalogs[key].map { value.catalog.hasSameListContent(as: $0.catalog) } ?? false
        }
    }
}

enum WorkshopTranscriptOrder {
    static func isTimedItem(_ entry: WorkshopEntry) -> Bool {
        guard let turn = entry.turnId, !turn.isEmpty,
              let started = entry.startedAtMs, (1...253_402_300_799_999).contains(started),
              entry.plan == nil, entry.agents == nil else { return false }
        return !["turn", "followup", "notice", "plan", "subagents", "subagentGroup"].contains(entry.kind)
    }

    static func ordered(_ entries: [WorkshopEntry]) -> [WorkshopEntry] {
        // Native history can move an item to its completion position. Restore
        // start order across the entire loaded turn, not individual pages.
        // Untimed/structural rows keep their slots, as do all other turns.
        var slots: [String: [Int]] = [:]
        for index in entries.indices where isTimedItem(entries[index]) {
            slots[entries[index].turnId!, default: []].append(index)
        }
        var result = entries
        for indices in slots.values where indices.count > 1 {
            guard zip(indices, indices.dropFirst()).contains(where: {
                entries[$0.0].startedAtMs! > entries[$0.1].startedAtMs!
            }) else { continue }
            let sorted = indices.sorted {
                let left = entries[$0].startedAtMs!, right = entries[$1].startedAtMs!
                return left == right ? $0 < $1 : left < right
            }
            for (destination, source) in zip(indices, sorted) where destination != source {
                result[destination] = entries[source]
            }
        }
        return result
    }
}

struct WorkshopTurn: Codable, Equatable, Sendable {
    let id: String
    let state: String
    let startedAt: Int64?
    let completedAt: Int64?
    let durationMs: Int64?

    var elapsedText: String? {
        guard state == "completed" else { return nil }
        let milliseconds: Int64
        if let durationMs, durationMs >= 0 { milliseconds = durationMs }
        else if let startedAt, let completedAt, startedAt > 0, completedAt >= startedAt,
                completedAt - startedAt <= Int64.max / 1000 { milliseconds = (completedAt - startedAt) * 1000 }
        else { return nil }
        let seconds = milliseconds / 1000
        if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m \(seconds % 60)s" }
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }

    static func footers(in entries: [WorkshopEntry]) -> [String: Self] {
        var turns: [String: Self] = [:]
        var replies: [String: String] = [:]
        for entry in WorkshopTranscriptOrder.ordered(entries) {
            if let turn = entry.turn, turn.id == entry.turnId,
               turns[turn.id]?.state != "completed" || turn.state == "completed" { turns[turn.id] = turn }
            if entry.role == "assistant", entry.kind != "imageGeneration", let id = entry.turnId,
               !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { replies[id] = entry.id }
        }
        var result: [String: Self] = [:]
        for (id, reply) in replies where turns[id]?.state == "completed" { result[reply] = turns[id] }
        return result
    }
}

struct WorkshopPlanStep: Codable, Equatable, Sendable {
    let step: String
    let status: String
}

struct WorkshopAgentActivity: Codable, Equatable, Sendable {
    let agentId: String
    var name: String
    let action: String
    var task: String
    var state: String
    var summary: String
    var turn: WorkshopTurn? = nil

    func enriched(name: String, state: String, summary: String, turn candidate: WorkshopTurn?,
                  dispatchedAtMs: Int64?, parentTurn: WorkshopTurn?, allowsActiveBinding: Bool) -> Self {
        var result = self
        if !name.isEmpty { result.name = name }
        guard let candidate, !candidate.id.isEmpty else { return result }
        if ["completed", "interrupted", "failed", "closed"].contains(self.state), candidate.state == "inProgress" { return result }
        let sameTurn = turn?.id == candidate.id
        let withinDispatch: Bool
        if let dispatchedAtMs, let started = candidate.startedAt {
            withinDispatch = started >= dispatchedAtMs / 1000 && (parentTurn?.completedAt.map { started <= $0 } ?? true)
        } else { withinDispatch = allowsActiveBinding && candidate.state == "inProgress" }
        // A reused child's newer turn must never rewrite an older task card.
        guard sameTurn || turn == nil && withinDispatch else { return result }
        result.turn = candidate
        result.state = state
        if !summary.isEmpty { result.summary = summary }
        return result
    }
}

struct WorkshopAgentGroup: Identifiable, Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: String
        var activity: WorkshopAgentActivity
        var sources: [String]
        var name: String { activity.name.isEmpty ? "子代理" : activity.name }
        var title: String { activity.task.isEmpty ? "子代理任务" : activity.task }
        var active: Bool { ["running", "starting", "waiting"].contains(activity.state) }
        var status: String {
            switch activity.state {
            case "running", "starting": "执行中"
            case "waiting": "等待中"
            case "completed": "已完成"
            case "interrupted": "已中断"
            case "failed": "失败"
            case "closed": "已关闭"
            default: "状态待确认"
            }
        }
        func elapsed(at now: Date) -> String? {
            guard let turn = activity.turn else { return nil }
            if let elapsed = turn.elapsedText { return elapsed }
            guard active, turn.state == "inProgress", let start = turn.startedAt, start > 0 else { return nil }
            let elapsed = now.timeIntervalSince1970 - Double(start)
            guard elapsed.isFinite, elapsed >= 0, elapsed < Double(Int.max) else { return nil }
            let seconds = Int(elapsed)
            if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m \(seconds % 60)s" }
            if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
            return "\(seconds)s"
        }
    }
    let id: String
    let anchorID: String
    var rows: [Row]
    var completedCount: Int { rows.filter { $0.activity.state == "completed" }.count }

    static func groups(in entries: [WorkshopEntry]) -> [Self] {
        var groups: [Self] = []
        for entry in entries {
            guard let turn = entry.turnId, let agents = entry.agents, !agents.isEmpty else { continue }
            if !groups.contains(where: { $0.id == turn }) { groups.append(Self(id: turn, anchorID: "agents-" + turn, rows: [])) }
            let groupIndex = groups.firstIndex { $0.id == turn }!
            for agent in agents {
                if let index = groups[groupIndex].rows.firstIndex(where: { $0.activity.agentId == agent.agentId }) {
                    var row = groups[groupIndex].rows[index]
                    var merged = agent
                    if merged.name.isEmpty { merged.name = row.activity.name }
                    if merged.state.isEmpty { merged.state = row.activity.state }
                    if merged.summary.isEmpty { merged.summary = row.activity.summary }
                    let newDispatch = ["spawnAgent", "followupTask"].contains(agent.action) && !row.sources.contains(entry.id)
                    if merged.turn == nil && !newDispatch { merged.turn = row.activity.turn }
                    if merged.task.isEmpty {
                        merged = WorkshopAgentActivity(agentId: merged.agentId, name: merged.name, action: merged.action,
                            task: row.activity.task, state: merged.state, summary: merged.summary, turn: merged.turn)
                    }
                    row.activity = merged
                    if !row.sources.contains(entry.id) { row.sources.append(entry.id) }
                    groups[groupIndex].rows[index] = row
                } else {
                    groups[groupIndex].rows.append(Row(id: turn + ":" + agent.agentId, activity: agent, sources: [entry.id]))
                }
            }
        }
        return groups
    }
}

struct WorkshopExecutionPlan: Identifiable, Equatable, Sendable {
    struct Position: Equatable, Sendable {
        let id: String
        let contentTop: Double
        func top(for planID: String) -> Double? { id == planID ? contentTop : nil }
    }

    let entry: WorkshopEntry
    var id: String { entry.id }
    var steps: [WorkshopPlanStep] { entry.plan ?? [] }
    var completedCount: Int { steps.filter { $0.status == "completed" }.count }
    var summary: String {
        steps.first { $0.status == "inProgress" }?.step ?? steps.first { $0.status == "pending" }?.step ?? "全部步骤已完成"
    }

    static func shouldFloat(cardTop: Double?, visibleTop: Double?, cardIndex: Int,
                            firstVisibleIndex: Int?, cardVisible: Bool) -> Bool {
        // Visibility remains authoritative after LazyVStack culls a row. Its
        // last geometry must neither hide a plan above nor float one below.
        if !cardVisible, let firstVisibleIndex { return cardIndex < firstVisibleIndex }
        if let cardTop, let visibleTop { return cardTop <= visibleTop }
        return false
    }

    static func active(in entries: [WorkshopEntry], operation: WorkshopOperation?) -> Self? {
        guard operation?.active == true, let turn = operation?.turnId,
              // History decorates individual messages with cached turn snapshots.
              // A Steer refresh must not let those snapshots finish a live task.
              !entries.contains(where: { $0.kind == "turn" && $0.turn?.id == turn &&
                  ["completed", "failed", "interrupted"].contains($0.turn?.state ?? "") }),
              let entry = entries.last(where: { $0.kind == "plan" && $0.turnId == turn && $0.plan != nil }),
              entry.plan?.isEmpty == false else { return nil }
        return Self(entry: entry)
    }
}

struct WorkshopEntry: Codable, Identifiable, Equatable, Sendable {
    let kind: String
    let id: String
    var text: String
    let role: String
    let state: String
    let truncated: Bool
    var replacesId: String? = nil
    var questions: [WorkshopAsyncQuestion]? = nil
    var questionId: String? = nil
    var turnId: String? = nil
    var startedAtMs: Int64? = nil
    var completedAtMs: Int64? = nil
    var turn: WorkshopTurn? = nil
    var plan: [WorkshopPlanStep]? = nil
    var agents: [WorkshopAgentActivity]? = nil

    var messageDate: Date? {
        guard let value = startedAtMs ?? completedAtMs, (1...253_402_300_799_999).contains(value) else { return nil }
        return Date(timeIntervalSince1970: Double(value) / 1000)
    }

    func elapsedText(at now: Date, running: Bool) -> String? {
        guard let start = startedAtMs, start > 0 else { return nil }
        let end: Double
        if let completedAtMs { end = Double(completedAtMs) }
        else if running { end = now.timeIntervalSince1970 * 1000 }
        else { return nil }
        let elapsed = (end - Double(start)) / 1000
        guard elapsed.isFinite, elapsed >= 0, elapsed < Double(Int.max) else { return nil }
        let seconds = Int(elapsed)
        if seconds >= 3600 { return "\(seconds / 3600) 小时 \(seconds / 60 % 60) 分 \(seconds % 60) 秒" }
        if seconds >= 60 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds) 秒"
    }

    func isTimingActive(operation: WorkshopOperation?) -> Bool {
        completedAtMs == nil && startedAtMs != nil && turnId != nil && turnId == operation?.turnId && operation?.active == true
    }

    // Item-start, delta and item-complete events carry different portions of the
    // same native metadata. Replayed fragments must not erase known boundaries.
    func preservingTiming(from previous: Self) -> Self {
        guard id == previous.id, turnId == nil || previous.turnId == nil || turnId == previous.turnId else { return self }
        var result = self
        result.turnId = turnId ?? previous.turnId
        // Completion/history updates may report a different start. A known
        // item keeps its first observed start and therefore its timeline slot.
        result.startedAtMs = previous.startedAtMs ?? startedAtMs
        result.completedAtMs = completedAtMs ?? previous.completedAtMs
        result.turn = previous.turn?.state == "completed" && turn?.state != "completed" ? previous.turn : (turn ?? previous.turn)
        if let agents, let old = previous.agents {
            result.agents = agents.map { agent in
                guard let previous = old.first(where: { $0.agentId == agent.agentId }) else { return agent }
                var result = agent
                result.turn = agent.turn ?? previous.turn
                if result.name.isEmpty { result.name = previous.name }
                if result.task.isEmpty { result.task = previous.task }
                if result.state.isEmpty { result.state = previous.state }
                if result.summary.isEmpty { result.summary = previous.summary }
                if let turn = previous.turn, ["completed", "interrupted", "failed"].contains(turn.state) {
                    result.state = previous.state
                    result.summary = previous.summary
                }
                return result
            }
        }
        return result
    }

    var recordTitle: String {
        switch kind {
        case "commandExecution": "命令执行"
        case "fileChange": "文件改动"
        case "plan": "计划更新"
        default: "工具记录"
        }
    }

    var recordIcon: String {
        switch kind {
        case "commandExecution": "terminal"
        case "fileChange": "doc.text"
        case "plan": "checklist"
        default: "wrench.and.screwdriver"
        }
    }

    var recordSummary: String {
        let line = text.drop(while: \.isNewline).prefix { !$0.isNewline }
        let first = line.isEmpty ? "查看详情" : String(line)
        if kind == "fileChange" { return first.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").last ?? first }
        if kind == "commandExecution", first.hasPrefix("\""), let end = first.dropFirst().firstIndex(of: "\"") {
            let executable = first[first.index(after: first.startIndex)..<end].replacingOccurrences(of: "\\", with: "/")
            return (executable.components(separatedBy: "/").last ?? executable) + first[first.index(after: end)...]
        }
        return first
    }
}

struct WorkshopQuestionReply: Equatable, Sendable {
    let question: String
    let answer: String
}

struct WorkshopAsyncQuestion: Codable, Equatable, Sendable {
    let title: String
    let options: [String]
    private static let replyPrefix = "针对提问的回答：\n"

    static func replyMessage(_ questions: [Self], answers: [Int: String]) -> String? {
        guard !questions.isEmpty, questions.indices.allSatisfy({ !(answers[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        let message = replyPrefix + questions.enumerated().map { index, question in
            question.title + "\n" + answers[index]!.trimmingCharacters(in: .whitespacesAndNewlines)
        }.joined(separator: "\n\n")
        return message.utf16.count <= 4000 ? message : nil
    }

    static func replySections(in message: String, questions: [Self]) -> [WorkshopQuestionReply]? {
        guard !questions.isEmpty, message.hasPrefix(replyPrefix) else { return nil }
        var remaining = String(message.dropFirst(replyPrefix.count))
        var result: [WorkshopQuestionReply] = []
        for (index, question) in questions.enumerated() {
            let heading = question.title + "\n"
            guard !question.title.isEmpty, remaining.hasPrefix(heading) else { return nil }
            remaining.removeFirst(heading.count)
            let answer: String
            if index + 1 < questions.count {
                let separator = "\n\n" + questions[index + 1].title + "\n"
                guard let boundary = remaining.range(of: separator),
                      remaining.range(of: separator, range: boundary.upperBound..<remaining.endIndex) == nil else { return nil }
                answer = String(remaining[..<boundary.lowerBound])
                remaining = String(remaining[boundary.lowerBound...].dropFirst(2))
            } else { answer = remaining }
            guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            result.append(WorkshopQuestionReply(question: question.title, answer: answer))
        }
        return result
    }
}

struct WorkshopArtifact: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let threadId: String
}

struct WorkshopHistory: Decodable {
    var title: String? = nil
    var parentThreadId: String? = nil
    let threadId: String
    let cwd: String
    let entries: [WorkshopEntry]
    let artifacts: [WorkshopArtifact]
    let nextCursor: String?
    let operationId: String?
    let completionId: String?
    var model: String? = nil
    var reasoningEffort: String? = nil
    var access: WorkshopThreadAccess? = nil
    var contextUsage: WorkshopContextUsage? = nil
    var generation: WorkshopGenerationSettings { .init(model: model, reasoningEffort: reasoningEffort) }
}

struct WorkshopContextUsage: Codable, Equatable, Sendable {
    let usedTokens: Int64?
    let modelContextWindow: Int64?
    let updatedAt: Int64

    var usedFraction: Double? {
        guard let usedTokens, usedTokens >= 0, let modelContextWindow, modelContextWindow > 0 else { return nil }
        return Double(usedTokens) / Double(modelContextWindow)
    }
    var remainingFraction: Double? { usedFraction.map { max(0, min(1, 1 - $0)) } }
    var usedPercentText: String? { usedFraction.map { ($0 * 100).formatted(.number.precision(.fractionLength(0))) + "%" } }
    var remainingPercentText: String? { remainingFraction.map { ($0 * 100).formatted(.number.precision(.fractionLength(0))) + "%" } }
    var usedText: String? {
        guard usedFraction != nil, let usedTokens, let modelContextWindow else { return nil }
        return "已用 \(Self.tokens(usedTokens)) / \(Self.tokens(modelContextWindow)) tokens"
    }
    var remainingText: String? {
        guard usedFraction != nil, let usedTokens, let modelContextWindow else { return nil }
        return "剩余 \(Self.tokens(max(0, modelContextWindow - usedTokens))) tokens"
    }
    var date: Date { Date(timeIntervalSince1970: Double(updatedAt) / 1000) }
    private static func tokens(_ count: Int64) -> String {
        count >= 1000 ? (Double(count) / 1000).formatted(.number.grouping(.never).precision(.fractionLength(0...1))) + "k" : String(count)
    }
    static func newest(_ current: Self?, _ incoming: Self?) -> Self? {
        guard let incoming else { return current }
        guard let current else { return incoming }
        return incoming.updatedAt >= current.updatedAt ? incoming : current
    }
}

struct WorkshopGenerationSettings: Equatable {
    let model: String?
    let reasoningEffort: String?
    init(model: String? = nil, reasoningEffort: String? = nil) {
        self.model = model.flatMap { $0.isEmpty ? nil : $0 }
        self.reasoningEffort = reasoningEffort.flatMap { $0.isEmpty ? nil : $0 }
    }
    static func displayed(history: Self, operation: WorkshopOperation?) -> Self {
        if let operation, operation.active { return operation.generation }
        return history
    }
    var effortLabel: String {
        reasoningEffort.map { WorkshopReasoningEffort(id: $0, description: "").title } ?? "Reasoning pending"
    }
}

struct WorkshopReadState: Codable, Sendable {
    struct Receipt: Codable, Sendable { let completionId: String; let readAt: Date }
    private(set) var receipts: [String: Receipt] = [:]
    static let unreadLifetime: TimeInterval = 12 * 60 * 60

    func isUnread(_ session: WorkshopSession, agentId: String, now: Date = .now) -> Bool {
        guard session.state == "completed", let completion = session.completionId,
              now.timeIntervalSince1970 - Double(session.updatedAt) <= Self.unreadLifetime else { return false }
        return receipts[agentId + ":" + session.id]?.completionId != completion
    }

    @discardableResult mutating func markRead(threadId: String, completionId: String, agentId: String) -> Bool {
        let key = agentId + ":" + threadId
        guard receipts[key]?.completionId != completionId else { return false }
        receipts[key] = Receipt(completionId: completionId, readAt: .now)
        if receipts.count > 1000 {
            receipts = Dictionary(uniqueKeysWithValues: receipts.sorted { $0.value.readAt > $1.value.readAt }.prefix(1000).map { ($0.key, $0.value) })
        }
        return true
    }
}

struct WorkshopOperation: Codable, Equatable, Sendable {
    var title: String? = nil
    let id: String
    let applicationId: String
    let threadId: String?
    let turnId: String?
    let state: String
    var prediction: WorkshopInputPrediction? = nil
    var predictionPending: Bool? = nil
    var waitingForPrediction: Bool { state == "completed" && predictionPending == true }
    let message: String?
    let startedAt: Int64
    var finishedAt: Int64? = nil
    var model: String? = nil
    var reasoningEffort: String? = nil
    var contextUsage: WorkshopContextUsage? = nil
    var cwd: String? = nil
    var generation: WorkshopGenerationSettings { .init(model: model, reasoningEffort: reasoningEffort) }
    var active: Bool { ["starting", "running", "waiting", "stopping", "finishing"].contains(state) }
    var resultUnconfirmed: Bool { state == "unknown" }
    var failedToStart: Bool { state == "failed" && turnId == nil }
    var unconfirmedNoticeID: String? { resultUnconfirmed ? "error-" + id : nil }

    func errorCardMessage(_ error: String?) -> String? {
        // The unknown outcome belongs to the lightweight composer hint. Keep
        // unrelated errors (for example photo import failures) visible.
        resultUnconfirmed && error == message ? nil : error
    }

    func elapsedText(at now: Date) -> String? {
        guard startedAt > 0 else { return nil }
        let end: TimeInterval
        if active { end = now.timeIntervalSince1970 }
        else if ["completed", "failed", "interrupted", "cancelled"].contains(state), let finishedAt, finishedAt > 0 {
            // Operation starts use Unix seconds; durable terminal records use milliseconds.
            end = Double(finishedAt) / 1000
        } else { return nil }
        let elapsed = max(0, end - Double(startedAt))
        guard elapsed.isFinite, elapsed < Double(Int.max) else { return nil }
        let seconds = Int(elapsed)
        if seconds >= 3600 { return "\(seconds / 3600) 小时 \(seconds / 60 % 60) 分 \(seconds % 60) 秒" }
        if seconds >= 60 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds) 秒"
    }

    var statusLabel: String {
        switch state {
        case "starting": "正在准备会话…"
        case "running": "任务在电脑上执行中"
        case "waiting": "等待你确认"
        case "stopping": "正在停止任务"
        case "finishing": "正在保存结果并释放会话"
        case "completed": "本轮已完成"
        case "interrupted", "cancelled": "任务已停止"
        case "failed": "本轮未完成"
        default: "请核对本轮执行结果"
        }
    }

    var statusIcon: String {
        switch state {
        case "completed": "checkmark.circle"
        case "failed": "exclamationmark.circle"
        case "interrupted", "cancelled": "stop.circle"
        default: active ? "circle.dotted" : "questionmark.circle"
        }
    }
}

struct WorkshopQuestion: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let question: String
    let options: [String]
}

struct WorkshopApproval: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let detail: String
    let questions: [WorkshopQuestion]
}

struct WorkshopOperationPage: Decodable, Sendable {
    let operation: WorkshopOperation
    let events: [WorkshopEntry]
    let cursor: Int64
    let hasMore: Bool
    let approvals: [WorkshopApproval]
    let artifacts: [WorkshopArtifact]
    let followups: [WorkshopFollowupState]
}

struct WorkshopFollowupState: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let state: String
    let revision: Int
    let imageIds: [String]
    var editable: Bool { state == "queued" || state == "paused" }

    static func reconciling(_ statuses: [Self], with entries: [WorkshopEntry]) -> [Self] {
        let pending: Set<String> = ["pending", "queued", "paused", "steering", "unknown"]
        let consumed: Set<String> = ["starting", "running", "waiting", "finishing", "sent", "completed", "steered"]
        return statuses.map { status in
            guard pending.contains(status.state) else { return status }
            let messages = entries.filter { $0.id == status.id && $0.role == "user" }
            let state: String
            if messages.contains(where: { $0.kind != "followup" }) { state = "sent" }
            else if let receipt = messages.first(where: { consumed.contains($0.state) }) { state = receipt.state }
            else { return status }
            // A matching native item or accepted receipt is stronger than a
            // waiting summary. Keep its revision and attachment identities.
            return Self(id: status.id, state: state, revision: status.revision, imageIds: status.imageIds)
        }
    }

    static func merging(_ updates: [Self], into current: [Self]) -> [Self] {
        var result = current
        for update in updates {
            guard let index = result.firstIndex(where: { $0.id == update.id }) else {
                result.append(update)
                continue
            }
            let previous = result[index]
            guard update.revision >= previous.revision else { continue }
            if update.revision == previous.revision {
                // Steer acknowledgement changes state within one revision.
                // Older pages or RPC replies can arrive after that acknowledgement.
                if previous.state == "steered", update.state != "steered" { continue }
                if ["starting", "running", "waiting", "finishing", "sent", "completed"].contains(previous.state),
                   ["pending", "queued", "paused", "steering"].contains(update.state) { continue }
            }
            result[index] = update
        }
        return result
    }
}

struct WorkshopFollowupReply: Decodable {
    let id: String
    let message: String
    let imageIds: [String]
    let state: String
    let revision: Int
    let detail: String?
    var questionId: String? = nil
    var status: WorkshopFollowupState { WorkshopFollowupState(id: id, state: state, revision: revision, imageIds: imageIds) }
    var entry: WorkshopEntry { WorkshopEntry(kind: "followup", id: id,
        text: message + (imageIds.isEmpty ? "" : "\n[图片 × \(imageIds.count)]"), role: "user", state: state, truncated: false, questionId: questionId) }
}

struct WorkshopQueuedSend: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let operationId: String
    let message: String
    let imageIds: [String]
    var questionId: String? = nil
    var reasoningEffort: String? = nil
    var collaborationMode: WorkshopCollaborationMode? = nil
    var automaticSteer: WorkshopQueuedSteer? = nil

    func retainsDeliveryIntent(after status: WorkshopFollowupState) -> Bool {
        guard let automaticSteer, status.id == id, status.editable else { return false }
        return automaticSteer.revision.map { status.revision <= $0 } ?? true
    }

    mutating func prepareAutomaticSteer(after status: WorkshopFollowupState) -> [String: Any]? {
        guard retainsDeliveryIntent(after: status), var command = automaticSteer, command.revision == nil else { return nil }
        command.revision = status.revision
        automaticSteer = command
        return ["operationId": operationId, "messageId": id, "requestId": command.requestId,
            "revision": status.revision]
    }
    var parameters: [String: Any] {
        var result: [String: Any] = ["operationId": operationId, "requestId": id, "message": message, "imageIds": imageIds]
        result["questionId"] = questionId
        result["reasoningEffort"] = reasoningEffort
        result["collaborationMode"] = collaborationMode?.rawValue
        return result
    }
    var entry: WorkshopEntry { WorkshopEntry(kind: "followup", id: id,
        text: message + (imageIds.isEmpty ? "" : "\n[图片 × \(imageIds.count)]"), role: "user", state: "pending", truncated: false, questionId: questionId) }
}

struct WorkshopQueuedSteer: Codable, Equatable, Sendable {
    let requestId: String
    var revision: Int? = nil
}

struct WorkshopArtifactChunk: Decodable {
    let id: String
    let name: String
    let revision: String
    let offset: Int
    let total: Int
    let content: String
    let nextOffset: Int
}

struct WorkshopFailure: Error, Decodable, LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? { message }
}

struct WorkshopReply<Value: Decodable>: Decodable {
    let result: Value?
    let error: WorkshopFailure?
}

struct WorkshopReceipt: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let agentId: String
    let applicationId: String
    let originalThreadId: String?
    var threadId: String?
    let title: String
    let message: String
    let createdAt: Date
    var state: String
    var model: String? = nil
    var permission: String? = nil
    var imageIds: [String]? = nil
    var serviceTier: String? = nil
    var questionId: String? = nil
    var systemPrompt: String? = nil
    var reasoningEffort: String? = nil
    var collaborationMode: WorkshopCollaborationMode? = nil
    var parentThreadId: String? = nil
    var worktreeId: String? = nil
    var cwd: String? = nil

    var displayTitle: String {
        guard title.isEmpty else { return title }
        let preview = String(message.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(60))
        return preview.isEmpty ? "新会话" : preview
    }

    var entry: WorkshopEntry { WorkshopEntry(kind: "item", id: id,
        text: message + ((imageIds ?? []).isEmpty ? "" : "\n[图片 × \((imageIds ?? []).count)]"),
        role: "user", state: state == "unknown" ? "unknown" : "pending", truncated: false, questionId: questionId) }

    func unconfirmed() -> Self {
        var copy = self
        copy.state = "unknown"
        return copy
    }

    var parameters: [String: Any] {
        var result: [String: Any] = ["requestId": id, "applicationId": applicationId, "name": title, "message": message]
        result["threadId"] = originalThreadId
        result["model"] = model
        result["permission"] = permission
        result["imageIds"] = imageIds
        result["serviceTier"] = serviceTier
        result["reasoningEffort"] = reasoningEffort
        result["collaborationMode"] = collaborationMode?.rawValue
        result["questionId"] = questionId
        if originalThreadId == nil {
            result["systemPrompt"] = systemPrompt
            result["parentThreadId"] = parentThreadId
            if parentThreadId == nil { result["worktreeId"] = worktreeId }
        }
        return result
    }

    var fitsRequestBudget: Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: ["method": "turn.start", "params": parameters]) else { return false }
        return data.count <= 16 * 1024
    }
}

// Local transfer state is separate from the durable request and server task.
// Reopening restores the request identity; an interrupted transfer is never
// assumed to have completed or automatically submitted a second time.
enum WorkshopDeliveryState: Equatable, Sendable {
    case waiting, uploading(Double), sending, failed(String), unconfirmed(String)

    var awaitingRetry: Bool {
        // A lost acknowledgement or restored receipt is not proof of failure.
        switch self { case .failed: true; default: false }
    }
    var manualRetryReason: String? {
        // A missing acknowledgement is not evidence that sending failed.
        // Only confirmed failures expose a retry action beside the message.
        switch self {
        case .failed(let reason): reason
        default: nil
        }
    }
    var holdsOperation: Bool {
        switch self { case .waiting, .uploading, .failed: true; default: false }
    }
}

struct WorkshopOutbox: Equatable, Sendable {
    private(set) var states: [String: WorkshopDeliveryState] = [:]
    private(set) var activeID: String?

    mutating func enqueue(_ id: String) { states[id] = .waiting }
    mutating func restore(_ id: String) { states[id] = .unconfirmed("发送结果待确认，文字和图片已保留。") }
    mutating func begin(_ id: String, images: Bool) {
        activeID = id; states[id] = images ? .uploading(0) : .sending
    }
    mutating func progress(_ value: Double, id: String) {
        guard activeID == id, case .uploading = states[id] else { return }
        states[id] = .uploading(min(1, max(0, value)))
    }
    mutating func sending(_ id: String) { if activeID == id { states[id] = .sending } }
    mutating func failed(_ id: String, message: String, submitted: Bool) {
        states[id] = submitted ? .unconfirmed(message) : .failed(message)
    }
    mutating func acknowledge(_ id: String) { states[id] = nil }
    mutating func finish(_ id: String) { if activeID == id { activeID = nil } }
    func holdsOperation(_ id: String?) -> Bool { id.flatMap { states[$0] }?.holdsOperation == true }
    func nextQueued(_ ids: [String]) -> String? {
        guard activeID == nil, let first = ids.first, states[first] == .waiting else { return nil }
        return first
    }
}

struct WorkshopPreferences: Codable, Equatable, Sendable {
    var agentId = ""
    var applicationId = ""
    var order: [String] = []
    var seenSessions: [String] = []
    var receipts: [WorkshopReceipt] = []
    var choices: [String: WorkshopChoice]? = nil
    var defaultGenerations: [String: WorkshopGenerationDefaults]? = nil
    var messageDelivery: WorkshopMessageDelivery? = nil

    func messageDelivery(for choice: WorkshopChoice, inheriting parent: WorkshopChoice? = nil) -> WorkshopMessageDelivery {
        (parent ?? choice).messageDelivery ?? messageDelivery ?? .queue
    }

    func choice(agentID: String, thread: String?, applicationID: String) -> WorkshopChoice {
        if let saved = choices?[agentID + ":" + (thread ?? "new-" + applicationID)] { return saved }
        return thread == nil ? (defaultGenerations?[agentID]?.choice ?? WorkshopChoice()) : WorkshopChoice()
    }

    mutating func recordChoice(_ choice: WorkshopChoice, agentID: String, thread: String?, applicationID: String, resolvingNew: Bool = false) {
        if choices == nil { choices = [:] }
        choices?[agentID + ":" + (thread ?? "new-" + applicationID)] = choice
        let draftKey = agentID + ":new-" + applicationID
        if resolvingNew, thread != nil, choices?[draftKey] == choice { choices?[draftKey] = nil }
    }
}

// Reflect sends immediately, until the catalog acknowledges their operation
// and activity time. An older catalog response must not undo the local state.
struct WorkshopLocalSessions: Equatable {
    struct Verification: Equatable {
        let operationId: String
        let agentId: String
        let revision: Int
    }
    private struct Activity: Equatable {
        var receipt: WorkshopReceipt
        let date: Date
        let preview: String
        let queued: Bool
        let queuedMessageId: String?
        let revision: Int
    }
    private var receipts: [String: Activity] = [:]
    private var revision = 0

    mutating func record(_ receipt: WorkshopReceipt, isNew: Bool, queued: Bool = false, queuedMessageId: String? = nil) {
        if receipt.state == "rejected" { receipts[receipt.id] = nil }
        else if isNew || receipts[receipt.id] != nil {
            if isNew, let threadId = receipt.threadId {
                receipts = receipts.filter { $0.key == receipt.id || $0.value.receipt.agentId != receipt.agentId || $0.value.receipt.threadId != threadId }
            }
            let previous = receipts[receipt.id]
            let keepActivity = previous.map { $0.date > receipt.createdAt } == true
            revision += 1
            receipts[receipt.id] = Activity(receipt: receipt,
                date: keepActivity ? previous!.date : receipt.createdAt,
                preview: keepActivity ? previous!.preview : receipt.message,
                queued: queued || (!isNew && previous?.queued == true),
                queuedMessageId: queuedMessageId ?? (!isNew ? previous?.queuedMessageId : nil), revision: revision)
        }
    }

    func verifications(for sessions: [WorkshopSession], agentId: String) -> [Verification] {
        receipts.values.filter { activity in
            activity.receipt.agentId == agentId && sessions.contains { session in
                !session.inProgress && (session.id == activity.receipt.threadId || session.operationId == activity.receipt.id)
            }
        }.sorted { $0.receipt.id < $1.receipt.id }.map {
            Verification(operationId: $0.receipt.id, agentId: agentId, revision: $0.revision)
        }
    }

    @discardableResult mutating func verify(_ ticket: Verification, operation: WorkshopOperation,
        followups: [WorkshopFollowupState], pendingMessages: [String] = []) -> Bool {
        guard let activity = receipts[ticket.operationId], activity.revision == ticket.revision,
              activity.receipt.agentId == ticket.agentId, operation.id == ticket.operationId,
              operation.applicationId == activity.receipt.applicationId,
              activity.receipt.threadId == nil || operation.threadId == activity.receipt.threadId,
              ["completed", "failed", "interrupted", "cancelled"].contains(operation.state) else { return false }
        // A parent's completion cannot acknowledge a follow-up that the computer
        // has not seen yet. Match each outstanding message by its own identity.
        if activity.queued && activity.queuedMessageId == nil { return false }
        let required = pendingMessages + [activity.queuedMessageId].compactMap { $0 }
        guard required.allSatisfy({ id in followups.contains { $0.id == id &&
            ["completed", "sent", "steered", "failed", "interrupted", "cancelled", "paused"].contains($0.state) } }) else { return false }
        receipts[ticket.operationId] = nil
        return true
    }

    // A missing task is not proof of completion. Only retire its activity when
    // a later send in our own receipt order is confirmed by the current catalog.
    @discardableResult mutating func verifyMissing(_ ticket: Verification, sessions: [WorkshopSession],
        history: [WorkshopReceipt], pendingMessages: [String] = []) -> Bool {
        guard let activity = receipts[ticket.operationId], activity.revision == ticket.revision,
              activity.receipt.agentId == ticket.agentId, !activity.queued, pendingMessages.isEmpty,
              let threadId = activity.receipt.threadId,
              let index = history.firstIndex(where: { $0.id == ticket.operationId && $0.agentId == ticket.agentId }),
              let current = sessions.first(where: { $0.id == threadId && $0.applicationId == activity.receipt.applicationId }),
              ["completed", "failed", "interrupted", "cancelled"].contains(current.state),
              let currentId = current.operationId, currentId != ticket.operationId,
              history.dropFirst(index + 1).contains(where: {
                  $0.id == currentId && $0.agentId == ticket.agentId && $0.threadId == threadId &&
                  $0.applicationId == current.applicationId && $0.state == current.state
              }) else { return false }
        receipts[ticket.operationId] = nil
        return true
    }

    mutating func confirm(_ sessions: [WorkshopSession], agentId: String) {
        receipts = receipts.filter { _, activity in
            activity.receipt.agentId != agentId || !sessions.contains { acknowledges($0, activity: activity) }
        }
    }

    mutating func remove(threadId: String, agentId: String) {
        receipts = receipts.filter { $0.value.receipt.agentId != agentId || $0.value.receipt.threadId != threadId }
    }

    mutating func settle(threadId: String, operationId: String?, agentId: String) {
        receipts = receipts.filter { _, value in
            value.receipt.agentId != agentId || value.receipt.threadId != threadId || value.receipt.id != operationId
        }
    }

    private func acknowledges(_ session: WorkshopSession, activity: Activity) -> Bool {
        guard session.operationId == activity.receipt.id else { return false }
        // An operation ID identifies the original send across both clocks.
        // A queued follow-up shares its parent's ID, so it still needs evidence
        // of newer activity before that parent's completion can acknowledge it.
        if !activity.queued && ["completed", "failed", "interrupted", "cancelled"].contains(session.state) { return true }
        return session.updatedAt >= Int64(activity.date.timeIntervalSince1970)
            && (activity.receipt.state == "pending" || !session.inProgress)
    }

    mutating func reject(operationId: String, agentId: String) {
        if receipts[operationId]?.receipt.agentId == agentId { receipts[operationId] = nil }
    }

    func merging(_ sessions: [WorkshopSession], agentId: String, applications: [WorkshopApplication], archived: Bool) -> [WorkshopSession] {
        guard !archived else { return sessions }
        var result = sessions
        var localDates: [String: Date] = [:]
        for activity in receipts.values {
            let receipt = activity.receipt
            guard receipt.agentId == agentId,
                  let application = applications.first(where: { $0.id == receipt.applicationId }) else { continue }
            let index = result.firstIndex { $0.id == receipt.threadId || $0.operationId == receipt.id }
            // Only the catalog decides membership for existing threads. Local
            // receipts may update a row, but even an outstanding send cannot
            // recreate a thread archived on the computer. New threads retain
            // their placeholder until the catalog acknowledges creation.
            if index == nil, receipt.originalThreadId != nil { continue }
            let remote = index.map { result[$0] }
            if let remote, acknowledges(remote, activity: activity) { continue }
            let local = WorkshopSession(id: receipt.threadId ?? remote?.id ?? "pending-" + receipt.id, title: remote?.title ?? receipt.displayTitle,
                applicationId: receipt.applicationId, cwd: remote?.cwd ?? receipt.cwd ?? application.path,
                preview: receipt.threadId == nil ? "发送结果等待确认" :
                    (!activity.queued && remote?.operationId == receipt.id ? remote!.preview : activity.preview),
                updatedAt: max(Int64(activity.date.timeIntervalSince1970), remote?.updatedAt ?? 0),
                state: receipt.state == "pending" ? (receipt.threadId == nil ? "unknown" : "starting") : receipt.state,
                operationId: receipt.id, lastSentAt: max(Int64(activity.date.timeIntervalSince1970), remote?.lastSentAt ?? 0),
                access: remote?.access)
            if let index { result[index] = local } else { result.append(local) }
            localDates[local.id] = activity.date
        }
        return result.sorted {
            if $0.lastSentAt != $1.lastSentAt { return $0.lastSentAt > $1.lastSentAt }
            let left = localDates[$0.id] ?? Date(timeIntervalSince1970: Double($0.lastSentAt))
            let right = localDates[$1.id] ?? Date(timeIntervalSince1970: Double($1.lastSentAt))
            return left != right ? left > right : $0.id < $1.id
        }
    }
}

struct WorkshopModel: Decodable, Identifiable {
    let id: String
    let name: String
    let description: String
    let isDefault: Bool
    let supportsImages: Bool
    let serviceTiers: [WorkshopSpeed]
    let reasoningEfforts: [WorkshopReasoningEffort]
    let defaultReasoningEffort: String
}

struct WorkshopReasoningEffort: Decodable, Identifiable {
    let id: String
    let description: String
    var title: String {
        switch id {
        case "none": "None"
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        case "max": "Max"
        case "ultra": "Ultra"
        default: id
        }
    }

    var detail: String {
        switch id {
        case "none": "不使用额外推理。"
        case "minimal": "使用最低推理强度，优先快速响应。"
        case "low": "使用较低推理强度，适合简单任务。"
        case "medium": "兼顾推理深度与响应速度。"
        case "high": "投入更多推理，适合复杂任务。"
        case "xhigh": "使用超高推理强度，可能需要更长时间。"
        case "max": "使用最高推理强度，可能需要更长时间。"
        case "ultra": "使用极高推理强度，可能需要更长时间。"
        default: description
        }
    }
}

struct WorkshopSpeed: Decodable, Identifiable {
    let id: String
    let name: String
    let description: String
    static let standard = WorkshopSpeed(id: "default", name: "Standard", description: "标准速度")
}

struct WorkshopModelList: Decodable { let models: [WorkshopModel] }
struct WorkshopPhoto: Identifiable { let id: String; let data: Data }

struct WorkshopImageCaption {
    let text: String
    let count: Int

    init(_ message: String) {
        if let range = message.range(of: #"\n+\[图片 × [1-3]\]$"#, options: .regularExpression),
           let number = message[range].first(where: { $0.isNumber })?.wholeNumberValue {
            text = String(message[..<range.lowerBound]); count = number
        } else { text = message; count = 0 }
    }
}

enum WorkshopPermission: String, Codable, CaseIterable, Identifiable, Sendable {
    case ask, auto, full, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: "请求确认"
        case .auto: "自动审批"
        case .full: "完全访问"
        case .custom: "跟随 config.toml"
        }
    }
    var detail: String {
        switch self {
        case .ask: "使用工作区沙箱，额外权限请求由你确认。"
        case .auto: "使用工作区沙箱，由 Codex 自动审查额外权限请求。"
        case .full: "允许访问整台电脑和网络，执行前不再请求确认。"
        case .custom: "使用执行电脑 config.toml 中配置的沙箱和审批规则。"
        }
    }
}

enum WorkshopCollaborationMode: String, Codable, Sendable {
    case `default`, plan
}

enum WorkshopPlanImplementation {
    static let message = "按本会话中最新确认的计划开始实现，完成后运行必要验证并说明结果。"

    static func replyID(mode: WorkshopCollaborationMode?, entries: [WorkshopEntry], footers: [String: WorkshopTurn]) -> String? {
        guard mode == .plan, let latest = entries.last(where: { $0.role == "user" || $0.role == "assistant" }),
              latest.role == "assistant", latest.kind != "imageGeneration",
              !latest.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              footers[latest.id]?.state == "completed" else { return nil }
        return latest.id
    }

    static func executionChoice(_ choice: WorkshopChoice) -> WorkshopChoice {
        var result = choice
        result.collaborationMode = .default
        return result
    }
}

struct WorkshopChoice: Codable, Equatable, Sendable {
    var model: String? = nil
    var permission: WorkshopPermission = .auto
    var serviceTier: String? = nil
    var reasoningEffort: String? = nil
    var collaborationMode: WorkshopCollaborationMode? = nil
    var messageDelivery: WorkshopMessageDelivery? = nil
}

enum WorkshopMessageDelivery: String, Codable, CaseIterable, Identifiable, Sendable {
    case steer, queue
    var id: String { rawValue }
    var title: String { self == .steer ? "Steer" : "排队" }
    var detail: String {
        self == .steer ? "将新消息追加到正在执行的任务中。" : "等待当前任务结束后，再执行新消息。"
    }
}

struct WorkshopGenerationDefaults: Codable, Equatable, Sendable {
    var model: String? = nil
    var serviceTier: String? = nil
    var reasoningEffort: String? = nil

    var choice: WorkshopChoice {
        WorkshopChoice(model: model, serviceTier: serviceTier, reasoningEffort: reasoningEffort)
    }

    func validationError(models: [WorkshopModel]) -> String? {
        if model == nil && serviceTier == nil && reasoningEffort == nil { return nil }
        let selected = model.flatMap { id in models.first { $0.id == id } } ?? (model == nil ? models.first { $0.isDefault } : nil)
        guard let selected else { return "所选模型不可用，请刷新模型列表后重新选择。" }
        if let serviceTier, serviceTier != "default", !selected.serviceTiers.contains(where: { $0.id == serviceTier }) {
            return "所选模型不支持此速度，请重新选择。"
        }
        if let reasoningEffort, !selected.reasoningEfforts.contains(where: { $0.id == reasoningEffort }) {
            return "所选模型不支持此推理强度，请重新选择。"
        }
        return nil
    }
}
