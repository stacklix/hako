import Foundation

/// A completed automatic pass has its own cooldown, independently of per-symbol
/// quote freshness. Persist it so reopening the sub-app also avoids local work.
@MainActor
final class InvestmentAutomaticRefreshHistory {
    private struct Completion: Codable {
        let date: Date
        let revision: Int64
    }
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func isRecent(scope: String, revision: Int64? = nil, now: Date = Date()) -> Bool {
        guard let data = defaults.data(forKey: key(scope)),
              let completion = try? JSONDecoder().decode(Completion.self, from: data),
              revision == nil || completion.revision == revision else { return false }
        let age = now.timeIntervalSince(completion.date)
        return age >= 0 && age < 300
    }

    func complete(scope: String, revision: Int64, now: Date = Date()) {
        guard let data = try? JSONEncoder().encode(Completion(date: now, revision: revision)) else { return }
        defaults.set(data, forKey: key(scope))
    }

    func invalidate(scope: String) { defaults.removeObject(forKey: key(scope)) }
    private func key(_ scope: String) -> String { "investment.automaticRefreshCompletion." + scope }
}

@MainActor
enum InvestmentRefreshCoordinator {
    /// Wait without dropping a requested refresh, but never carry it into a new login scope.
    static func waitUntilIdle(isBusy: () -> Bool, isCurrent: () -> Bool,
                              onReady: () -> Void = {}) async throws {
        while isBusy() {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        onReady()
    }
}

/// One active update and at most one pending recheck. Joined callers share the
/// active task; a recheck uses current state instead of synchronizing again.
@MainActor
final class InvestmentUpdatePipeline {
    static func needsSnapshotFollowup(attemptedRevision: Int64?, currentRevision: Int64,
                                      dirtyFrom: Date?, today: Date) -> Bool {
        guard let attemptedRevision, attemptedRevision != currentRevision, let dirtyFrom else { return false }
        return dirtyFrom <= today
    }

    enum Stage: String, CaseIterable {
        case synchronize, history, plans, snapshots, latest, presentation
        var progress: String? {
            switch self {
            case .history: return "检查历史行情"
            case .plans: return "处理定投"
            case .snapshots: return "计算历史快照"
            case .latest: return "更新最新报价"
            case .synchronize: return "同步账本"
            case .presentation: return "更新今日暂估盈亏"
            }
        }
    }

    static func runStages(synchronize: Bool, isCurrent: () -> Bool,
                          progress: (String?) -> Void,
                          failure: (Stage, Error) -> Void,
                          snapshotsChangedAfterLatest: () -> Bool = { false },
                          operation: (Stage) async throws -> Void) async throws {
        for stage in Stage.allCases {
            if stage == .synchronize && !synchronize { continue }
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            if let text = stage.progress { progress(text) }
            // Latest-price writes can also confirm a late historical close/NAV.
            // Finish only that new snapshot revision, without another provider pass.
            if stage == .presentation && snapshotsChangedAfterLatest() {
                progress(Stage.snapshots.progress)
                do { try await operation(.snapshots) }
                catch is CancellationError { throw CancellationError() }
                catch { failure(.snapshots, error) }
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                progress(stage.progress)
            }
            do { try await operation(stage) }
            catch is CancellationError { throw CancellationError() }
            catch { failure(stage, error) }
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }
    private var task: Task<Void, Never>?
    private var pending = false
    private var identity: UUID?
    var isRunning: Bool { task != nil }

    func run(_ operation: @escaping @MainActor (Bool) async -> Void) async {
        guard !Task.isCancelled else { return }
        if let task {
            pending = true
            await task.value
            return
        }
        let id = UUID()
        identity = id
        let work = Task { @MainActor [weak self] in
            guard let self else { return }
            var synchronize = true
            repeat {
                guard self.identity == id, !Task.isCancelled else { break }
                self.pending = false
                await operation(synchronize)
                synchronize = false
            } while self.pending && self.identity == id && !Task.isCancelled
            if self.identity == id {
                self.task = nil
                self.identity = nil
            }
        }
        task = work
        await work.value
    }

    func cancel() {
        task?.cancel()
        task = nil
        identity = nil
        pending = false
    }
}

/// Attempts are scoped to one drained queue. Failed/unpublished gaps remain in
/// the ledger and can be retried on the next independent refresh request.
@MainActor
final class InvestmentRefreshAttempts {
    private var keys = Set<String>()
    func begin(_ key: String) -> Bool { keys.insert(key).inserted }
}

struct InvestmentRefreshStatus: Equatable, Sendable {
    let stage: String
    var detail: String? = nil
    var text: String { stage + (detail.map { " " + $0 } ?? "") + "中.." }
    static func displayText(_ status: Self?, isUpdating: Bool, failed: Bool) -> String {
        failed ? "读取未完成" : status?.text ?? (isUpdating ? "更新中.." : "更新完成")
    }
}

@MainActor
final class InvestmentRefreshProgress {
    private var stage: String?
    private var items: [UUID: String] = [:]
    private let changed: (InvestmentRefreshStatus?) -> Void
    init(changed: @escaping (InvestmentRefreshStatus?) -> Void) { self.changed = changed }

    func setStage(_ title: String?) {
        stage = title
        items = [:]
        publish()
    }
    func begin(_ name: String) -> UUID? {
        guard stage != nil else { return nil }
        let id = UUID()
        items[id] = name
        publish()
        return id
    }
    func end(_ id: UUID?) {
        guard let id, items.removeValue(forKey: id) != nil else { return }
        publish()
    }
    private func publish() {
        guard let stage else { changed(nil); return }
        let names = Set(items.values).sorted()
        if names.isEmpty && (stage == InvestmentUpdatePipeline.Stage.latest.progress ||
                              stage == InvestmentUpdatePipeline.Stage.snapshots.progress ||
                              stage == InvestmentUpdatePipeline.Stage.plans.progress ||
                              stage == InvestmentUpdatePipeline.Stage.history.progress ||
                              stage == InvestmentUpdatePipeline.Stage.presentation.progress) {
            changed(nil)
            return
        }
        var detail = names.prefix(3).joined(separator: "、")
        if names.count > 3 { detail += "等\(names.count)项" }
        let title = stage == InvestmentUpdatePipeline.Stage.history.progress && !names.isEmpty ? "补充历史行情" : stage
        changed(.init(stage: title, detail: detail.isEmpty ? nil : detail))
    }
}
