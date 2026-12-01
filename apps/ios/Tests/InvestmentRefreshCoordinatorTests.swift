import Foundation

@main
struct InvestmentRefreshCoordinatorTests {
    @MainActor
    static func main() async throws {
        var busy = true
        var requests = 0
        let latest = Task { @MainActor in
            try await InvestmentRefreshCoordinator.waitUntilIdle(isBusy: { busy }, isCurrent: { true })
            requests += 1
        }
        try await Task.sleep(for: .milliseconds(50))
        precondition(requests == 0, "Latest-price requests must wait for snapshot backfill")
        busy = false
        try await latest.value
        precondition(requests == 1, "The pending latest-price request must run after the backfill")

        busy = true
        let cancelled = Task { @MainActor in
            try await InvestmentRefreshCoordinator.waitUntilIdle(isBusy: { busy }, isCurrent: { true })
            requests += 1
        }
        await Task.yield()
        cancelled.cancel()
        do { try await cancelled.value; preconditionFailure("Cancelled work must not refresh") }
        catch is CancellationError { }

        var current = true
        let switched = Task { @MainActor in
            try await InvestmentRefreshCoordinator.waitUntilIdle(isBusy: { busy }, isCurrent: { current })
            requests += 1
        }
        await Task.yield()
        current = false
        busy = false
        do { try await switched.value; preconditionFailure("Waiting work must not cross login scopes") }
        catch is CancellationError { }
        precondition(requests == 1)
        busy = false
        var active = 0
        let overlapping = (0..<3).map { _ in Task { @MainActor in
            try await InvestmentRefreshCoordinator.waitUntilIdle(
                isBusy: { busy }, isCurrent: { true }, onReady: { busy = true })
            active += 1
            precondition(active == 1, "Only one caller may acquire the refresh slot")
            try await Task.sleep(for: .milliseconds(20))
            active -= 1
            busy = false
            requests += 1
        } }
        for task in overlapping { try await task.value }
        precondition(requests == 4)
        progressTracksConcurrentSymbols()
        automaticRefreshCompletionPersistsAndExpires()
        try await coalescesPendingRequests()
        try await failedHistoryStillUpdatesLatest()
        try await cancelledStagesDoNotAdvanceFreshness()
        print("Investment refresh coordination: queued latest prices, cancellation and login-scope isolation passed")
    }

    @MainActor
    static func automaticRefreshCompletionPersistsAndExpires() {
        let suite = "investment-refresh-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = InvestmentAutomaticRefreshHistory(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_795_999_900)
        precondition(!history.isRecent(scope: "first", revision: 4, now: now), "Queued or skipped work has no completion")
        history.complete(scope: "first", revision: 4, now: now)
        let restored = InvestmentAutomaticRefreshHistory(defaults: UserDefaults(suiteName: suite)!)
        precondition(restored.isRecent(scope: "first", revision: 4, now: now.addingTimeInterval(299)))
        precondition(!restored.isRecent(scope: "first", revision: 4, now: now.addingTimeInterval(300)))
        precondition(!restored.isRecent(scope: "first", revision: 4, now: now.addingTimeInterval(-1)))
        precondition(!restored.isRecent(scope: "other-account-or-server", revision: 4, now: now))
        precondition(!restored.isRecent(scope: "first", revision: 5, now: now), "Changed ledger inputs must be checked again")
        restored.invalidate(scope: "first")
        precondition(!history.isRecent(scope: "first", revision: 4, now: now))
    }

    @MainActor
    static func progressTracksConcurrentSymbols() {
        var text: String?
        let progress = InvestmentRefreshProgress { text = $0?.text }
        progress.setStage("检查历史行情")
        precondition(text == "检查历史行情中..", "Checking cached gaps must not imply an external history request")
        let first = progress.begin("SPYM")
        let second = progress.begin("QQQM")
        precondition(text == "补充历史行情 QQQM、SPYM中..")
        progress.end(second)
        precondition(text == "补充历史行情 SPYM中..")
        progress.end(first)
        precondition(text == "检查历史行情中..", "The fetching label must end when the last actual request finishes")
        let late = progress.begin("SPYM")
        progress.setStage("处理定投")
        progress.end(late)
        precondition(text == "处理定投中..", "A late completion must not overwrite the next stage")
        progress.setStage(nil)
        precondition(text == nil)
        progress.setStage("计算历史快照")
        let range = progress.begin("2026-11-01 至 2026-11-30")
        precondition(text == "计算历史快照 2026-11-01 至 2026-11-30中..")
        progress.end(range)
    }

    @MainActor
    static func coalescesPendingRequests() async throws {
        let pipeline = InvestmentUpdatePipeline()
        var release = false
        var passes: [Bool] = []
        var ignoredJoinOperations = 0
        let first = Task { @MainActor in
            await pipeline.run { synchronize in
                passes.append(synchronize)
                while !release { await Task.yield() }
            }
        }
        while passes.isEmpty { await Task.yield() }
        let joins = (0..<20).map { _ in Task { @MainActor in
            await pipeline.run { _ in ignoredJoinOperations += 1 }
        } }
        for _ in 0..<40 { await Task.yield() }
        release = true
        await first.value
        for join in joins { await join.value }
        precondition(passes == [true, false], "Twenty duplicate requests must become one gap recheck without another sync")
        precondition(ignoredJoinOperations == 0 && !pipeline.isRunning)
        let attempts = InvestmentRefreshAttempts()
        precondition(attempts.begin("unpublished|SPYM|27"))
        precondition(!attempts.begin("unpublished|SPYM|27"), "Pending rechecks must not repeat failed/unpublished windows")
        precondition(InvestmentRefreshAttempts().begin("unpublished|SPYM|27"), "A later independent refresh can retry the gap")
    }

    @MainActor
    static func failedHistoryStillUpdatesLatest() async throws {
        enum Failure: Error { case unpublished }
        var stages: [InvestmentUpdatePipeline.Stage] = []
        var progress: [String] = []
        var failed: [InvestmentUpdatePipeline.Stage] = []
        var freshnessRecorded = false
        try await InvestmentUpdatePipeline.runStages(synchronize: true, isCurrent: { true },
            progress: { if let text = $0 { progress.append(text) } },
            failure: { stage, _ in failed.append(stage) }) { stage in
                stages.append(stage)
                if stage == .history || stage == .snapshots { throw Failure.unpublished }
                if stage == .latest { freshnessRecorded = true }
            }
        precondition(stages == InvestmentUpdatePipeline.Stage.allCases)
        precondition(failed == [.history, .snapshots] && freshnessRecorded,
                     "History/provider/snapshot failures must not prevent current prices and today's presentation")
        precondition(progress == ["同步账本", "检查历史行情", "处理定投", "计算历史快照", "更新最新报价", "更新今日暂估盈亏"])
    }

    @MainActor
    static func cancelledStagesDoNotAdvanceFreshness() async throws {
        var freshnessRecorded = false
        var reachedHistory = false
        let work = Task { @MainActor in
            try await InvestmentUpdatePipeline.runStages(synchronize: true, isCurrent: { true },
                progress: { _ in }, failure: { _, _ in preconditionFailure("Cancellation must propagate") }) { stage in
                    if stage == .history {
                        reachedHistory = true
                        try await Task.sleep(for: .seconds(30))
                    }
                    if stage == .latest { freshnessRecorded = true }
                }
        }
        while !reachedHistory { await Task.yield() }
        work.cancel()
        do { try await work.value; preconditionFailure("Cancelled pipeline completed") }
        catch is CancellationError { }
        precondition(!freshnessRecorded)
    }
}
