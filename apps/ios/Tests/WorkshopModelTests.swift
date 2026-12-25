import Foundation

@main struct WorkshopModelTests {
    static func messageDelivery() throws {
        var preferences = WorkshopPreferences()
        var choice = WorkshopChoice()
        precondition(preferences.messageDelivery(for: choice) == .queue)
        preferences.messageDelivery = .steer
        for computer in ["first-computer", "second-computer"] {
            let existing = preferences.choice(agentID: computer, thread: "existing", applicationID: "app")
            precondition(preferences.messageDelivery(for: existing) == .steer,
                "All computers and existing sessions must inherit the current global delivery choice")
        }
        choice.messageDelivery = .queue
        preferences.recordChoice(choice, agentID: "first-computer", thread: "existing", applicationID: "app")
        var restored = try JSONDecoder().decode(WorkshopPreferences.self, from: JSONEncoder().encode(preferences))
        let override = restored.choice(agentID: "first-computer", thread: "existing", applicationID: "app")
        precondition(restored.messageDelivery(for: override) == .queue)
        restored.messageDelivery = .queue
        choice.messageDelivery = .steer
        precondition(restored.messageDelivery(for: choice) == .steer)
        choice.messageDelivery = nil
        precondition(restored.messageDelivery(for: choice) == .queue)
        restored.messageDelivery = .steer
        precondition(restored.messageDelivery(for: choice) == .steer,
            "Following global must remain live instead of copying its value into the session")

        var queued = WorkshopQueuedSend(id: "message", operationId: "operation", message: "Follow up", imageIds: ["image"],
            reasoningEffort: "high", collaborationMode: .plan,
            automaticSteer: WorkshopQueuedSteer(requestId: "stable-steer-request"))
        let acknowledgement = WorkshopFollowupState(id: queued.id, state: "queued", revision: 0, imageIds: queued.imageIds)
        precondition(queued.retainsDeliveryIntent(after: acknowledgement),
            "A queue receipt must not discard the unfinished automatic Steer")
        let saved = try JSONDecoder().decode(WorkshopQueuedSend.self, from: JSONEncoder().encode(queued))
        preferences.messageDelivery = .queue
        precondition(saved.automaticSteer?.requestId == "stable-steer-request",
            "Upload retries must preserve the sent choice and command identity after settings change")
        precondition(saved.parameters["automaticSteer"] == nil && saved.parameters["messageDelivery"] == nil,
            "Delivery preferences are local and must not change the existing queue protocol")
        let command = queued.prepareAutomaticSteer(after: acknowledgement)!
        precondition(command["operationId"] as? String == queued.operationId && command["messageId"] as? String == queued.id)
        precondition(command["requestId"] as? String == "stable-steer-request" && command["revision"] as? Int == 0)
        let uncertain = try JSONDecoder().decode(WorkshopQueuedSend.self, from: JSONEncoder().encode(queued))
        var reopened = uncertain
        precondition(reopened.prepareAutomaticSteer(after: acknowledgement) == nil,
            "A lost Steer response must not automatically issue another mutation after reopening")
        precondition(reopened.retainsDeliveryIntent(after: acknowledgement),
            "A delayed queue snapshot does not prove the Steer failed")
        for state in ["steered", "starting", "running", "unknown", "cancelled"] {
            let status = WorkshopFollowupState(id: queued.id, state: state, revision: 1, imageIds: queued.imageIds)
            precondition(!reopened.retainsDeliveryIntent(after: status))
        }
        precondition(!reopened.retainsDeliveryIntent(after: WorkshopFollowupState(id: queued.id, state: "paused", revision: 1, imageIds: [])))
        var ordinary = WorkshopQueuedSend(id: "ordinary", operationId: "operation", message: "Queue only", imageIds: [])
        precondition(ordinary.prepareAutomaticSteer(after: WorkshopFollowupState(id: ordinary.id, state: "queued", revision: 0, imageIds: [])) == nil)
        var alreadyStarted = saved
        precondition(alreadyStarted.prepareAutomaticSteer(after: WorkshopFollowupState(id: queued.id, state: "running", revision: 1, imageIds: [])) == nil)
        precondition(alreadyStarted.prepareAutomaticSteer(after: WorkshopFollowupState(id: "another", state: "queued", revision: 0, imageIds: [])) == nil)
        print("PASS: global/session delivery inheritance, persisted overrides, frozen sends and queue/Steer acknowledgement ordering")
    }

    static func planImplementation() throws {
        let turn = WorkshopTurn(id: "plan-turn", state: "completed", startedAt: 1, completedAt: 2, durationMs: 1000)
        let reply = WorkshopEntry(kind: "reply", id: "plan-reply", text: "先调整布局，再验证", role: "assistant",
            state: "", truncated: false, turnId: turn.id, turn: turn)
        let user = WorkshopEntry(kind: "message", id: "question", text: "再调整一下", role: "user", state: "pending", truncated: false)
        let footers = WorkshopTurn.footers(in: [reply])
        precondition(WorkshopPlanImplementation.replyID(mode: .plan, entries: [reply], footers: footers) == reply.id)
        precondition(WorkshopPlanImplementation.replyID(mode: .default, entries: [reply], footers: footers) == nil)
        precondition(WorkshopPlanImplementation.replyID(mode: .plan, entries: [reply, user], footers: footers) == nil,
            "An older plan cannot be confirmed after another message has been sent")
        precondition(WorkshopPlanImplementation.replyID(mode: .plan, entries: [reply], footers: [:]) == nil,
            "Streaming or unsuccessful turns cannot offer implementation")
        let image = WorkshopEntry(kind: "imageGeneration", id: "image", text: "image", role: "assistant", state: "", truncated: false)
        precondition(WorkshopPlanImplementation.replyID(mode: .plan, entries: [reply, image], footers: footers) == nil)
        let choice = WorkshopChoice(model: "fixture-model", permission: .auto, serviceTier: "fast", reasoningEffort: "high", collaborationMode: .plan)
        let execution = WorkshopPlanImplementation.executionChoice(choice)
        precondition(execution.collaborationMode == .default && choice.collaborationMode == .plan)
        precondition(execution.model == choice.model && execution.permission == choice.permission &&
            execution.serviceTier == choice.serviceTier && execution.reasoningEffort == choice.reasoningEffort)
        var receipt = WorkshopReceipt(id: "implement", agentId: "agent", applicationId: "app", originalThreadId: "thread",
            title: "Plan", message: WorkshopPlanImplementation.message, createdAt: .now, state: "pending")
        receipt.collaborationMode = execution.collaborationMode
        let restored = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(receipt))
        precondition(restored.parameters["collaborationMode"] as? String == "default" && restored.id == receipt.id,
            "Implementation retries must retain their original ID and execution mode")
    }
    static func workspaces() throws {
        let automatic = WorkshopReceipt(id: "auto", agentId: "agent", applicationId: "app", originalThreadId: nil,
            title: "", message: "优化工坊连接\n复用快捷命令", createdAt: .now, state: "pending")
        precondition(automatic.parameters["name"] as? String == "", "Automatic names must not set the content preview as an explicit native title")
        precondition(automatic.displayTitle == "优化工坊连接 复用快捷命令")
        let restoredAutomatic = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(automatic))
        precondition(restoredAutomatic.title.isEmpty && restoredAutomatic.parameters["name"] as? String == "")
        let main = WorkshopWorktree(id: "main", path: "C:\\Code\\hako", branch: "master", isMain: true, locked: false, missing: false)
        let linked = WorkshopWorktree(id: "linked", path: "C:\\Code\\hako-feature", branch: "feature/search", isMain: false, locked: false, missing: false)
        let missing = WorkshopWorktree(id: "missing", path: "C:\\Code\\gone", branch: "gone", isMain: false, locked: false, missing: true)
        let values = [main, linked, missing]
        precondition(WorkshopWorktree.defaultWorkspace(selectedID: "linked", in: values) == linked)
        precondition(WorkshopWorktree.defaultWorkspace(selectedID: nil, in: values) == main)
        precondition(WorkshopWorktree.defaultWorkspace(selectedID: "missing", in: values) == main)
        precondition(linked.contains("c:/code/HAKO-feature/src"))
        precondition(linked.contains("\\\\?\\C:\\Code\\hako-feature\\src"))
        precondition(!main.contains(linked.path), "Sibling worktrees must not match by path prefix")
        let application = WorkshopApplication(id: "app", name: "hako", path: main.path, worktrees: values)
        precondition(WorkshopApplication.containing(linked.path, in: [application]) == application)
        var receipt = WorkshopReceipt(id: "request", agentId: "agent", applicationId: "app", originalThreadId: nil,
            title: "Search", message: "Implement", createdAt: .now, state: "pending", worktreeId: linked.id, cwd: linked.path)
        precondition(receipt.parameters["worktreeId"] as? String == "linked")
        let restored = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(receipt))
        precondition(restored.worktreeId == linked.id && restored.cwd == linked.path,
            "Retry and app restart must retain the original selected workspace")
        receipt.parentThreadId = "parent"
        precondition(receipt.parameters["worktreeId"] == nil, "Sidechats inherit the parent workspace")
        let continuation = WorkshopReceipt(id: "next", agentId: "agent", applicationId: "app", originalThreadId: "thread",
            title: "Search", message: "Continue", createdAt: .now, state: "pending", worktreeId: main.id)
        precondition(continuation.parameters["worktreeId"] == nil, "Existing sessions must keep their own native cwd")
    }
    static func predictions() {
        let prediction = WorkshopInputPrediction(sourceTurnId: "latest", text: "查看修改")
        var state = WorkshopComposerPrediction()
        state.receive(prediction, sourceTurnId: "latest", ready: false)
        precondition(state.suggestion == nil, "Running turns must not show a suggestion")
        state.receive(prediction, sourceTurnId: "older", ready: true)
        precondition(state.suggestion == nil, "A suggestion cannot cross turn boundaries")
        state.receive(prediction, sourceTurnId: "latest", ready: true)
        precondition(state.suggestion == prediction)
        state.dismiss()
        state.receive(prediction, sourceTurnId: "latest", ready: true)
        precondition(state.suggestion == nil, "Sync must not restore an accepted or dismissed suggestion")
        state.receive(.init(sourceTurnId: "next", text: "继续检查"), sourceTurnId: "next", ready: true)
        precondition(state.suggestion?.text == "继续检查", "A new turn can provide a fresh suggestion")
        state.receive(nil, sourceTurnId: "next", ready: true)
        precondition(state.suggestion == nil, "No suggestion is a normal outcome")
    }
    static func inlineAgents() throws {
        let native = WorkshopTurn(id: "child-turn", state: "completed", startedAt: 1000, completedAt: 1128, durationMs: 128000)
        let task = WorkshopAgentActivity(agentId: "child", name: "Pascal", action: "spawnAgent", task: "检查版本", state: "starting", summary: "")
        let entry = WorkshopEntry(kind: "subagents", id: "dispatch", text: "", role: "", state: "", truncated: false,
            turnId: "parent-turn", startedAtMs: 1000000, agents: [task])
        var completed = entry
        completed.agents = [task.enriched(name: "Pascal", state: "completed", summary: "检查通过", turn: native,
            dispatchedAtMs: entry.startedAtMs, parentTurn: nil, allowsActiveBinding: false)]
        let group = WorkshopAgentGroup.groups(in: [entry, completed])[0]
        precondition(group.anchorID == "agents-parent-turn" && group.rows.count == 1 && group.completedCount == 1)
        precondition(group.rows[0].elapsed(at: .distantFuture) == "2m 8s")
        precondition(group.rows[0].sources == ["dispatch"], "Replayed dispatches must not duplicate task cards")
        var reused = entry; reused.turnId = "new-parent-turn"
        let groups = WorkshopAgentGroup.groups(in: [entry, reused])
        precondition(groups.count == 2 && groups[0].rows[0].id != groups[1].rows[0].id, "Reused children remain scoped to their parent round")
        let newer = WorkshopTurn(id: "another-turn", state: "inProgress", startedAt: 1200, completedAt: nil, durationMs: nil)
        let old = completed.agents![0]
        let unchanged = old.enriched(name: "Pascal", state: "running", summary: "新任务", turn: newer,
            dispatchedAtMs: entry.startedAtMs, parentTurn: nil, allowsActiveBinding: true)
        precondition(unchanged == old, "A later child turn cannot replace an existing task's result or duration")
        let stale = task.enriched(name: "Pascal", state: "completed", summary: "旧结果", turn: native,
            dispatchedAtMs: 1200000, parentTurn: nil, allowsActiveBinding: false)
        precondition(stale.turn == nil && stale.summary.isEmpty, "Pre-dispatch child turns are unrelated")
        let running = WorkshopTurn(id: "live", state: "inProgress", startedAt: 1000, completedAt: nil, durationMs: nil)
        let activity = task.enriched(name: "Pascal", state: "running", summary: "验证中", turn: running,
            dispatchedAtMs: nil, parentTurn: nil, allowsActiveBinding: true)
        precondition(WorkshopAgentGroup.Row(id: "r", activity: activity, sources: []).elapsed(at: Date(timeIntervalSince1970: 1084)) == "1m 24s")
        precondition(WorkshopAgentGroup.Row(id: "r", activity: task, sources: []).elapsed(at: .now) == nil,
            "Missing native timing must not become a fabricated duration")
        let restored = try JSONDecoder().decode(WorkshopEntry.self, from: JSONEncoder().encode(completed))
        precondition(restored == completed, "Task snapshots survive transcript caching")
    }
    static func executionPlans() throws {
        let steps = [WorkshopPlanStep(step: "检查", status: "completed"), WorkshopPlanStep(step: "测试", status: "inProgress")]
        let entry = WorkshopEntry(kind: "plan", id: "plan-round", text: "验证代理", role: "", state: "", truncated: false, turnId: "round", plan: steps)
        let operation = WorkshopOperation(id: "o", applicationId: "a", threadId: "t", turnId: "round", state: "running", message: nil, startedAt: 100)
        let plan = WorkshopExecutionPlan.active(in: [entry], operation: operation)
        precondition(plan?.completedCount == 1 && plan?.summary == "测试")
        let position = WorkshopExecutionPlan.Position(id: entry.id, contentTop: 160)
        precondition(WorkshopExecutionPlan.shouldFloat(cardTop: position.top(for: entry.id), visibleTop: 161,
            cardIndex: 1, firstVisibleIndex: 1, cardVisible: true),
            "Compare the visible edge and plan anchor in the same scroll-content coordinates")
        precondition(!WorkshopExecutionPlan.shouldFloat(cardTop: position.top(for: "next-plan"), visibleTop: 161,
            cardIndex: 1, firstVisibleIndex: 1, cardVisible: true),
            "A previous plan's geometry cannot pin the latest plan before its position is measured")
        // A lazy row need not produce another measurement when revisited.
        // Moving the viewport must still pin/unpin the same retained anchor.
        for _ in 0..<3 {
            for (top, floats) in [(159.0, false), (160.0, true), (320.0, true), (159.0, false)] {
                precondition(WorkshopExecutionPlan.shouldFloat(cardTop: position.top(for: entry.id), visibleTop: top,
                    cardIndex: 1, firstVisibleIndex: 1, cardVisible: true) == floats,
                    "Each repeated scroll past the same plan must update floating without a new row measurement")
            }
        }
        precondition(WorkshopExecutionPlan.shouldFloat(cardTop: 99, visibleTop: 100, cardIndex: 1,
            firstVisibleIndex: 1, cardVisible: true), "A partially visible plan must float as soon as its header is covered")
        precondition(!WorkshopExecutionPlan.shouldFloat(cardTop: 101, visibleTop: 100, cardIndex: 1,
            firstVisibleIndex: 1, cardVisible: true), "Returning below the visible content edge must restore the inline plan")
        precondition(WorkshopExecutionPlan.shouldFloat(cardTop: 140, visibleTop: 180, cardIndex: 1,
            firstVisibleIndex: 1, cardVisible: true), "Expanded context details move the plan's visible top boundary")
        precondition(WorkshopExecutionPlan.shouldFloat(cardTop: nil, visibleTop: 100, cardIndex: 1,
            firstVisibleIndex: 3, cardVisible: false), "A culled lazy row above the viewport must keep its floating summary")
        precondition(WorkshopExecutionPlan.shouldFloat(cardTop: 900, visibleTop: 100, cardIndex: 1,
            firstVisibleIndex: 3, cardVisible: false), "A culled plan above the viewport must float even if its last measured geometry is stale")
        precondition(WorkshopExecutionPlan.shouldFloat(cardTop: 120, visibleTop: 121, cardIndex: 1,
            firstVisibleIndex: nil, cardVisible: false), "Scrolling the visible edge past a stable content anchor must float without a new row measurement")
        precondition(!WorkshopExecutionPlan.shouldFloat(cardTop: 120, visibleTop: 119, cardIndex: 1,
            firstVisibleIndex: nil, cardVisible: false), "Scrolling back before the same content anchor must hide the summary")
        precondition(!WorkshopExecutionPlan.shouldFloat(cardTop: 0, visibleTop: 100, cardIndex: 3,
            firstVisibleIndex: 1, cardVisible: false), "A plan below the viewport must ignore stale geometry from a previous scroll")
        precondition(!WorkshopExecutionPlan.shouldFloat(cardTop: nil, visibleTop: nil, cardIndex: 1,
            firstVisibleIndex: nil, cardVisible: false), "An unmeasured plan must not create a floating summary")
        precondition(WorkshopExecutionPlan.active(in: [entry], operation: nil) == nil)
        var updated = entry; updated.plan = [WorkshopPlanStep(step: "最终检查", status: "inProgress")]
        precondition(WorkshopExecutionPlan.active(in: [entry, updated], operation: operation)?.summary == "最终检查",
            "Only the current turn's latest execution plan participates in floating")
        let steered = WorkshopEntry(kind: "followup", id: "steer", text: "补充要求", role: "user", state: "steered", truncated: false)
        let canonicalSteer = WorkshopEntry(kind: "item", id: steered.id, text: steered.text, role: "user", state: "completed",
            truncated: false, turnId: "round", turn: WorkshopTurn(id: "round", state: "inProgress", startedAt: 100, completedAt: nil, durationMs: nil))
        for status in ["completed", "failed", "interrupted"] {
            let historySnapshot = WorkshopEntry(kind: "item", id: "old-message", text: "先前的消息", role: "assistant", state: "completed",
                truncated: false, turnId: "round", turn: WorkshopTurn(id: "round", state: status, startedAt: 100, completedAt: 150, durationMs: nil))
            for input in [steered, canonicalSteer] {
                precondition(WorkshopExecutionPlan.active(in: [entry, historySnapshot, input], operation: operation)?.id == entry.id,
                    "Steer acknowledgement and canonical history must preserve the running turn's plan despite cached message turn snapshots")
                precondition(WorkshopExecutionPlan.active(in: [entry, historySnapshot, input, updated], operation: operation)?.summary == "最终检查",
                    "A same-turn plan update after Steer must replace its previous summary")
            }
        }
        for state in ["completed", "failed", "interrupted", "cancelled", "unknown"] {
            let ended = WorkshopOperation(id: operation.id, applicationId: "a", threadId: "t", turnId: "round",
                state: state, message: nil, startedAt: 100)
            precondition(WorkshopExecutionPlan.active(in: [entry, steered], operation: ended) == nil,
                "An old Steer receipt must not keep a terminal or uncertain operation floating")
        }
        var next = entry; next.turnId = "another"
        precondition(WorkshopExecutionPlan.active(in: [next], operation: operation) == nil, "Prior-turn plans cannot float in a new round")
        var empty = entry; empty.plan = []
        precondition(WorkshopExecutionPlan.active(in: [entry, empty], operation: operation) == nil, "An empty plan clears the current plan")
        let terminal = WorkshopEntry(kind: "turn", id: "turn-round", text: "", role: "", state: "", truncated: false, turnId: "round",
            turn: WorkshopTurn(id: "round", state: "completed", startedAt: 100, completedAt: 200, durationMs: nil))
        precondition(WorkshopExecutionPlan.active(in: [entry, terminal], operation: operation) == nil, "A completed native turn hides its floating plan before polling catches up")
        precondition(WorkshopExecutionPlan.active(in: [entry, steered, terminal, canonicalSteer], operation: operation) == nil,
            "A late Steer acknowledgement cannot revive a genuinely completed native turn")
        let restored = try JSONDecoder().decode(WorkshopEntry.self, from: JSONEncoder().encode(entry))
        precondition(restored == entry)
    }

    static func completedTurnFooters() throws {
        let turn = WorkshopTurn(id: "round", state: "completed", startedAt: 1800000000, completedAt: 1800000383, durationMs: 383250)
        let interim = WorkshopEntry(kind: "item", id: "progress", text: "Checking", role: "assistant", state: "completed", truncated: false,
            turnId: "round", startedAtMs: 1800000000000, completedAtMs: 1800000000500)
        var final = WorkshopEntry(kind: "item", id: "final", text: "Done", role: "assistant", state: "completed", truncated: false,
            turnId: "round", startedAtMs: 1800000382000, completedAtMs: 1800000383000)
        precondition(WorkshopTurn.footers(in: [interim, final]).isEmpty, "An item completion is not a turn completion")
        let event = WorkshopEntry(kind: "turn", id: "turn-round", text: "", role: "", state: "", truncated: false, turnId: "round", turn: turn)
        let footers = WorkshopTurn.footers(in: [interim, final, event])
        precondition(footers.count == 1 && footers["final"]?.elapsedText == "6m 23s" && footers["progress"] == nil)
        final.turn = turn
        precondition(WorkshopTurn.footers(in: [interim, final])["final"] == turn, "History pages retain native turn boundaries")
        var active = final
        active.turn = WorkshopTurn(id: "round", state: "inProgress", startedAt: 1800000000, completedAt: nil, durationMs: nil)
        precondition(WorkshopTurn.footers(in: [interim, active]).isEmpty)
        let unknown = WorkshopTurn(id: "unknown", state: "completed", startedAt: nil, completedAt: nil, durationMs: nil)
        precondition(unknown.elapsedText == nil, "Missing native timing must not become zero seconds")
        let seconds = WorkshopTurn(id: "round", state: "completed", startedAt: 1000, completedAt: 1383, durationMs: nil)
        precondition(seconds.elapsedText == "6m 23s")
        for (duration, expected) in [(Int64(0), "0s"), (59999, "59s"), (60000, "1m 0s"), (3601000, "1h 0m 1s")] {
            precondition(WorkshopTurn(id: "round", state: "completed", startedAt: nil, completedAt: nil, durationMs: duration).elapsedText == expected)
        }
        let restored = try JSONDecoder().decode(WorkshopEntry.self, from: JSONEncoder().encode(final))
        precondition(restored == final)
    }

    static func main() throws {
        try workspaces()
        try completedTurnFooters()
        try executionPlans()
        try inlineAgents()
        do {
        let timed = WorkshopEntry(kind: "item", id: "timed", text: "Reply", role: "assistant", state: "", truncated: false,
            turnId: "turn", startedAtMs: 1_800_000_000_125, completedAtMs: 1_800_000_028_875)
        precondition(timed.messageDate == Date(timeIntervalSince1970: 1_800_000_000.125))
        precondition(timed.elapsedText(at: .distantFuture, running: false) == "28 秒")
        let decodedTiming = try JSONDecoder().decode(WorkshopEntry.self, from: JSONEncoder().encode(timed))
        precondition(decodedTiming == timed)
        var live = timed; live.completedAtMs = nil
        let timingOperation = WorkshopOperation(id: "o", applicationId: "a", threadId: "t", turnId: "turn",
            state: "running", message: nil, startedAt: 1_800_000_000)
        precondition(live.isTimingActive(operation: timingOperation))
        precondition(live.elapsedText(at: Date(timeIntervalSince1970: 1_800_000_154.125), running: true) == "2 分 34 秒")
        precondition(live.elapsedText(at: .now, running: false) == nil, "Unknown outcomes must not keep accumulating time")
        var previous = live; previous.turnId = "previous-turn"
        precondition(!previous.isTimingActive(operation: timingOperation), "Only the exact executing turn can tick")
        var malformed = timed; malformed.completedAtMs = timed.startedAtMs! - 1
        precondition(malformed.elapsedText(at: .now, running: false) == nil)
        malformed.startedAtMs = 0
        precondition(malformed.messageDate == nil && malformed.elapsedText(at: .now, running: true) == nil)
        }
        let context = WorkshopContextUsage(usedTokens: 67_200, modelContextWindow: 160_000, updatedAt: 1_800_000_000_000)
        precondition(abs((context.usedFraction ?? -1) - 0.42) < 0.000001 && abs((context.remainingFraction ?? -1) - 0.58) < 0.000001)
        precondition(context.usedText == "已用 67.2k / 160k tokens" && context.remainingText == "剩余 92.8k tokens")
        precondition(context.usedPercentText == "42%" && context.remainingPercentText == "58%")
        let decodedContext = try JSONDecoder().decode(WorkshopContextUsage.self, from: JSONEncoder().encode(context))
        precondition(decodedContext == context)
        let compactedContext = WorkshopContextUsage(usedTokens: nil, modelContextWindow: nil, updatedAt: context.updatedAt + 1)
        precondition(WorkshopContextUsage.newest(context, compactedContext) == compactedContext)
        precondition(WorkshopContextUsage.newest(compactedContext, context) == compactedContext,
            "An older history response must not restore pre-compaction occupancy")
        for invalid in [WorkshopContextUsage(usedTokens: -1, modelContextWindow: 160000, updatedAt: 1),
                        WorkshopContextUsage(usedTokens: 100, modelContextWindow: nil, updatedAt: 1),
                        WorkshopContextUsage(usedTokens: 100, modelContextWindow: 0, updatedAt: 1)] {
            precondition(invalid.remainingFraction == nil && invalid.usedText == nil)
        }
        let overfull = WorkshopContextUsage(usedTokens: 200000, modelContextWindow: 160000, updatedAt: 2)
        precondition(overfull.remainingFraction == 0 && overfull.usedPercentText == "125%" && overfull.remainingText == "剩余 0 tokens",
            "Clamp only the drawing, retaining the actual reported usage")
        let historyWithContext = try JSONDecoder().decode(WorkshopHistory.self, from: Data(#"{"threadId":"t","cwd":"/app","entries":[],"artifacts":[],"contextUsage":{"usedTokens":67200,"modelContextWindow":160000,"updatedAt":1800000000000}}"#.utf8))
        precondition(historyWithContext.contextUsage == context)
        let operationWithContext = try JSONDecoder().decode(WorkshopOperation.self, from: Data(#"{"id":"o","applicationId":"a","threadId":"t","state":"running","startedAt":1,"contextUsage":{"usedTokens":67200,"modelContextWindow":160000,"updatedAt":1800000000000}}"#.utf8))
        precondition(operationWithContext.contextUsage == context)
        let projects = ["lingrove", "xkode", "S2Arm", "hako", "empty"].map {
            WorkshopApplication(id: $0, name: $0, path: "/" + $0)
        }
        func projectSession(_ id: String, project: String, updated: Int64, sent: Int64) -> WorkshopSession {
            WorkshopSession(id: id, title: id, applicationId: project, cwd: "/" + project, preview: "Reply",
                updatedAt: updated, state: "completed", operationId: nil, lastSentAt: sent)
        }
        let projectOrder = projects.map(\.id)
        let olderProjects = [projectSession("l", project: "lingrove", updated: 200, sent: 200),
                             projectSession("h", project: "hako", updated: 100, sent: 100)]
        precondition(WorkshopCatalog.orderedApplications(projects, sessions: olderProjects, order: projectOrder).first?.id == "lingrove")
        let updatedProjects = [olderProjects[0], projectSession("h", project: "hako", updated: 300, sent: 100)]
        precondition(WorkshopCatalog.orderedApplications(projects, sessions: updatedProjects, order: projectOrder).first?.id == "hako",
            "A reply in an existing session must move its project ahead of the saved new-session order")
        let newSend = projectSession("x", project: "xkode", updated: 1, sent: 400)
        let orderedProjects = WorkshopCatalog.orderedApplications(projects, sessions: updatedProjects + [newSend], order: projectOrder)
        precondition(orderedProjects.map(\.id) == ["xkode", "hako", "lingrove", "S2Arm", "empty"],
            "A new send must update project order while keeping projects without conversations")
        precondition(WorkshopCatalog.orderedApplications(projects.reversed(), sessions: [], order: projectOrder).map(\.id) == projectOrder,
            "Equal activity dates must preserve saved project order")
        precondition(WorkshopCatalog.orderedApplications(projects, sessions: [], order: []).map(\.id) == projectOrder)
        precondition(WorkshopCatalog.orderedApplications(projects, sessions: updatedProjects + [olderProjects[1]], order: projectOrder).first?.id == "hako",
            "An older session must not overwrite the latest activity for the same project")
        let attachmentTitle = "# Files mentioned by the user:\n\n## Photo 1.jpg: C:\\Users\\example\\.codex\\codex-remote-attachments\\long-folder-id"
        let attachment = WorkshopSession(id: "attachment", title: attachmentTitle, applicationId: "app", cwd: "/app",
            preview: "latest reply", updatedAt: 1, state: "completed", operationId: nil)
        precondition(attachment.listTitle == "附件 · Photo 1.jpg")
        precondition(attachment.title == attachmentTitle, "A concise list title must not rename or discard the original conversation title")
        let missingFilename = WorkshopSession(id: "empty-attachment", title: "# Files mentioned by the user:", applicationId: "app",
            cwd: "/app", preview: "", updatedAt: 1, state: "completed", operationId: nil)
        precondition(missingFilename.listTitle == "附件会话")
        let multilineTitle = WorkshopSession(id: "ordinary", title: "  Hako\n\n日常优化  ", applicationId: "app",
            cwd: "/app", preview: "", updatedAt: 1, state: "completed", operationId: nil)
        precondition(multilineTitle.listTitle == "Hako 日常优化")
        let sampleRows = (0..<300).map { index in
            WorkshopSession(id: "list-\(index)", title: "Session", applicationId: "app", cwd: "/app", preview: "",
                updatedAt: 1, state: index == 1 ? "running" : "completed", operationId: nil, lastSentAt: Int64(index))
        }
        var draftReads = 0, unreadReads = 0
        let listRows = WorkshopCatalog.listItems(sampleRows, hasDraft: { row in
            draftReads += 1; return row.id == "list-0"
        }, isUnread: { row in
            unreadReads += 1; return row.id == "list-2"
        })
        precondition(draftReads == 300 && unreadReads == 300, "List counts and rows must share a single evaluation of draft and unread flags")
        precondition(listRows.prefix(3).map(\.id) == ["list-0", "list-2", "list-1"],
            "Preparing row flags once must preserve draft, active/unread and chronological priority")
        let quickAccessAgents = ["a", "b"].map { WorkshopAgent(id: $0, name: $0, online: true, protocolVersion: 1) }
        let quickAccessRows = sampleRows.enumerated().map { index, session in
            WorkshopQuickAccessItem(agent: quickAccessAgents[index % 2], application: projects[index % 2],
                item: WorkshopSessionListItem(session: session, hasDraft: session.id == "list-0", isUnread: session.id == "list-2"))
        }
        precondition(quickAccessRows.reversed().sorted(by: WorkshopQuickAccessItem.precedes).map(\.item.id) == listRows.map(\.id),
            "Quick access must use the workshop's draft, attention, last-send and ID ordering across computers and projects")
        let mirrored = quickAccessAgents.reversed().map {
            WorkshopQuickAccessItem(agent: $0, application: projects[0], item: listRows[0])
        }.sorted(by: WorkshopQuickAccessItem.precedes)
        precondition(Set(mirrored.map(\.id)).count == 2 && mirrored.map(\.agent.id) == ["a", "b"],
            "The same thread on different computers must remain independently selectable with a stable tie-breaker")
        for state in ["available", "workshop", "occupied", "unknown", "unrecognized"] {
            let access = WorkshopThreadAccess(state: state, checkedAt: 123)
            precondition(access.canSend == (state != "occupied"))
            precondition((access.unavailableReason == nil) == access.canSend)
            let decoded = try JSONDecoder().decode(WorkshopThreadAccess.self, from: JSONEncoder().encode(access))
            precondition(decoded == access)
        }
        let unknownAccess = WorkshopThreadAccess(state: "unknown", checkedAt: 123)
        for state in ["starting", "running", "waiting", "stopping", "finishing", "completed", "failed", "unknown"] {
            let operation = WorkshopOperation(id: "accepted", applicationId: "app", threadId: "thread", turnId: nil,
                state: state, message: nil, startedAt: 1)
            precondition(unknownAccess.synchronizationWarning(operation: operation, threadId: "thread") == nil,
                         "Unknown access must not show a warning")
            precondition(unknownAccess.synchronizationWarning(operation: operation, threadId: "another-thread") == nil)
            let occupied = WorkshopThreadAccess(state: "occupied", checkedAt: 123)
            precondition(occupied.synchronizationWarning(operation: operation, threadId: "thread") == occupied.unavailableReason,
                         "A confirmed external writer conflict was hidden")
        }
        precondition(unknownAccess.canSend, "Unknown access must allow sending")
        precondition(unknownAccess.synchronizationWarning(operation: nil, threadId: "thread") == nil)
        let computer = try JSONDecoder().decode(WorkshopAgent.self, from: Data(#"{"id":"desktop","name":"PC","online":false,"protocolVersion":1,"lan":{"addresses":["192.168.0.10"],"port":8005}}"#.utf8))
        precondition(computer.lan.addresses == ["192.168.0.10"] && computer.lan.port == 8005 && !computer.online)
        var originalListRow = WorkshopSession(id: "thread", title: "Task", applicationId: "app", cwd: "/app",
            preview: "working", updatedAt: 1, state: "running", operationId: "operation")
        originalListRow.access = WorkshopThreadAccess(state: "available", checkedAt: 100)
        var freshListRow = originalListRow
        freshListRow.access = WorkshopThreadAccess(state: "available", checkedAt: 200)
        precondition(originalListRow != freshListRow, "Access timestamps must retain their ordering semantics outside the list")
        precondition(WorkshopCatalog.sameListContent([originalListRow], [freshListRow]),
            "A fresh access check without a state change must not redraw the list")
        let oldList = WorkshopCatalog(applications: [], sessions: [originalListRow], nextCursor: "old-snapshot")
        let freshList = WorkshopCatalog(applications: [], sessions: [freshListRow], nextCursor: "new-snapshot")
        precondition(oldList.hasSameListContent(as: freshList), "Pagination token rotation must not force a cache write")
        precondition(!oldList.hasSameListContent(as: WorkshopCatalog(applications: [], sessions: [freshListRow], nextCursor: nil)),
            "Changing whether more pages exist must still be saved")
        freshListRow.access = WorkshopThreadAccess(state: "occupied", checkedAt: 300)
        precondition(!WorkshopCatalog.sameListContent([originalListRow], [freshListRow]),
            "Writer conflicts must still update the list immediately")
        precondition(WorkshopReadIssue.isMissingOperation(WorkshopFailure(code: "codex_operation_missing", message: "missing")))
        precondition(!WorkshopReadIssue.isMissingOperation(WorkshopFailure(code: "codex_workspace_invalid", message: "invalid")))
        precondition(!WorkshopReadIssue.isMissingOperation(URLError(.timedOut)))
        precondition(WorkshopReadIssue.needsNewConnection(URLError(.timedOut)))
        precondition(WorkshopReadIssue.needsNewConnection(URLError(.networkConnectionLost)))
        precondition(!WorkshopReadIssue.needsNewConnection(URLError(.cancelled)))
        precondition(!WorkshopReadIssue.needsNewConnection(URLError(.badServerResponse)))
        let missingReceipt = WorkshopReceipt(id: "missing", agentId: "desktop", applicationId: "app",
            originalThreadId: "thread", threadId: "thread", title: "Task", message: "Preserve this input",
            createdAt: .now, state: "pending", imageIds: ["photo"])
        let unresolved = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(missingReceipt.unconfirmed()))
        precondition(unresolved.state == "unknown" && unresolved.entry.state == "unknown")
        precondition(unresolved.id == missingReceipt.id && unresolved.message == missingReceipt.message &&
            unresolved.imageIds == missingReceipt.imageIds && unresolved.originalThreadId == missingReceipt.originalThreadId,
            "A missing task must preserve the original request and attachments without claiming delivery")
        var missingActivity = WorkshopLocalSessions()
        missingActivity.record(missingReceipt, isNew: true)
        let actualSession = WorkshopSession(id: "thread", title: "Task", applicationId: "app", cwd: "/app",
            preview: "Previous completed reply", updatedAt: 1, state: "completed", operationId: "actual-task")
        let actualApplication = WorkshopApplication(id: "app", name: "App", path: "/app")
        precondition(missingActivity.merging([actualSession], agentId: "desktop", applications: [actualApplication], archived: false).first?.operationId == "missing")
        missingActivity.record(unresolved, isNew: false)
        missingActivity.reject(operationId: unresolved.id, agentId: unresolved.agentId)
        precondition(missingActivity.merging([actualSession], agentId: "desktop", applications: [actualApplication], archived: false) == [actualSession],
            "Preserving a missing request must release its stale activity without changing the real conversation result")
        var unresolvedOutbox = WorkshopOutbox()
        unresolvedOutbox.restore(unresolved.id)
        precondition(unresolvedOutbox.nextQueued([unresolved.id]) == nil && !unresolvedOutbox.holdsOperation(unresolved.id),
            "An unresolved request must neither resend automatically nor block history synchronization")
        precondition(WorkshopReadIssue.isCancellation(CancellationError()))
        precondition(WorkshopReadIssue.isCancellation(URLError(.cancelled)))
        precondition(!WorkshopReadIssue.isCancellation(URLError(.networkConnectionLost)))
        precondition(WorkshopReadIssue.message(for: URLError(.cancelled)) == nil,
            "Expected background suspension and navigation cancellation must not become connection failures")
        for transport in [WorkshopConnectionState.disconnected, .reconnecting] {
            precondition(transport.forConversation(verified: false, needsRecovery: false, checking: true) == .connecting,
                "Normal cache restoration must show a neutral check instead of a stale disconnection")
            precondition(transport.forConversation(verified: false, needsRecovery: true, checking: true) == transport,
                "A fresh real connection failure must remain visible")
        }
        for code in ["query_timeout", "process_unavailable", "process_disconnected", "computer_offline", "workshop_timeout", "workshop_busy", "workshop_disconnected", "codex_connection_closed", "stream_overflow"] {
            let failure = WorkshopFailure(code: code, message: "Raw internal message")
            let message = WorkshopReadIssue.message(for: failure)
            precondition(message != nil && message != failure.message, "Recoverable read failures need actionable synchronization guidance: " + code)
            precondition(WorkshopConnectionState.connected.afterFailure(failure) != .disconnected || code == "computer_offline",
                "A local read failure must not label the computer offline")
        }
        for code in ["query_timeout", "workshop_timeout"] {
            let timeout = WorkshopFailure(code: code, message: "会话数据超时，请勿重复发送原消息")
            let message = WorkshopReadIssue.worktreeMessage(for: timeout)!
            precondition(message.contains("工作区") && !message.contains("会话") && !message.contains("发送"))
        }
        precondition(WorkshopReadIssue.worktreeMessage(for: CancellationError()) == nil)
        precondition(WorkshopReadIssue.worktreeMessage(for: WorkshopFailure(code: "worktree_git_failed", message: "Git 错误")) == "Git 错误")
        precondition(WorkshopReadIssue.message(for: WorkshopFailure(code: "query_timeout", message: ""))!.contains("不表示任务失败"))
        precondition(WorkshopReadIssue.message(for: WorkshopFailure(code: "process_unavailable", message: ""))!.contains("恢复后确认"))
        precondition(WorkshopReadIssue.message(for: URLError(.timedOut))!.contains("手机与服务器"))
        precondition(WorkshopReadIssue.message(for: WorkshopFailure(code: "codex_workspace_invalid", message: "Invalid workspace")) == nil,
            "Permanent business errors must not promise automatic recovery")
        var outbox = WorkshopOutbox()
        outbox.enqueue("first"); outbox.enqueue("second")
        precondition(outbox.nextQueued(["first", "second"]) == "first")
        precondition(outbox.holdsOperation("first"), "A locally saved request must not be queried as an accepted server operation")
        outbox.begin("first", images: true)
        outbox.progress(0.49, id: "first")
        precondition(outbox.states["first"] == .uploading(0.49) && outbox.nextQueued(["first", "second"]) == nil)
        outbox.progress(0.9, id: "second")
        precondition(outbox.states["first"] == .uploading(0.49) && outbox.states["second"] == .waiting,
            "Upload callbacks must stay attached to their own message")
        outbox.failed("first", message: "Network lost", submitted: false); outbox.finish("first")
        precondition(outbox.states["first"]?.awaitingRetry == true && outbox.holdsOperation("first"))
        precondition(outbox.nextQueued(["first", "second"]) == nil, "A failed head must not let later input overtake it")
        outbox.begin("first", images: true); outbox.sending("first")
        precondition(!outbox.holdsOperation("first"), "Once submitted, uncertain results must be checked on the server")
        outbox.failed("first", message: "Reply lost", submitted: true); outbox.finish("first")
        precondition(outbox.states["first"]?.awaitingRetry == false,
            "A lost acknowledgement must never enter automatic retries")
        precondition(outbox.states["first"]?.manualRetryReason == nil,
            "A lost acknowledgement must not be presented as a confirmed sending failure")
        precondition(!outbox.holdsOperation("first") && outbox.nextQueued(["first", "second"]) == nil)
        outbox.acknowledge("first"); outbox.progress(0.8, id: "first")
        precondition(outbox.states["first"] == nil && outbox.nextQueued(["second"]) == "second",
            "Acknowledgement must finish the original row without resurrecting progress")
        outbox.restore("second")
        precondition(outbox.nextQueued(["second"]) == nil && outbox.states["second"]?.awaitingRetry == false,
            "Reopening must preserve uncertain requests without automatically resending them")
        precondition(outbox.states["second"]?.manualRetryReason == nil,
            "Restoring an uncertain receipt must not flash a retry button on entry")
        precondition(!outbox.holdsOperation("second"),
            "Restored receipts must allow reconciliation while preventing automatic resends")
        outbox.restore("acknowledged"); outbox.acknowledge("acknowledged")
        precondition(outbox.states["acknowledged"] == nil,
            "A server acknowledgement must remove the restored receipt without ever offering retry")
        outbox.failed("second", message: "Upload failed", submitted: false)
        precondition(outbox.states["second"]?.manualRetryReason == "Upload failed" &&
            outbox.states["second"]?.awaitingRetry == true,
            "A confirmed sending failure must still expose manual retry with its actual reason")
        for state in [WorkshopDeliveryState.waiting, .uploading(0.5), .sending] {
            precondition(state.manualRetryReason == nil, "An in-flight send must not offer another retry")
        }
        precondition(WorkshopDeliveryState.failed("Upload failed").manualRetryReason == "Upload failed")
        let savedSend = WorkshopReceipt(id: "request", agentId: "agent", applicationId: "app", originalThreadId: nil,
            threadId: nil, title: "Session", message: "图片说明", createdAt: .now, state: "pending", imageIds: ["image-a", "image-b"])
        let restoredSend = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(savedSend))
        precondition(restoredSend.entry.id == "request" && restoredSend.entry.role == "user" &&
            restoredSend.entry.text == "图片说明\n[图片 × 2]", "The first pending bubble must survive reopening with its image references")
        var resolvedSend = restoredSend
        resolvedSend.threadId = "resolved-native-thread"
        precondition(NSDictionary(dictionary: resolvedSend.parameters).isEqual(to: restoredSend.parameters),
            "Retry must preserve the original payload even after the native thread is discovered")
        precondition(resolvedSend.parameters["requestId"] as? String == "request" && resolvedSend.imageIds == savedSend.imageIds,
            "Retry must reuse the original request ID and all image references")
        let generationHistory = try JSONDecoder().decode(WorkshopHistory.self, from: Data(
            #"{"threadId":"thread","cwd":"project","entries":[],"artifacts":[],"model":"session-model","reasoningEffort":"max"}"#.utf8))
        precondition(generationHistory.generation.model == "session-model" && generationHistory.generation.effortLabel == "Max")
        var currentOperation = WorkshopOperation(id: "operation", applicationId: "app", threadId: "thread", turnId: "turn",
            state: "running", message: nil, startedAt: 1, model: "running-model", reasoningEffort: "high")
        precondition(WorkshopGenerationSettings.displayed(history: generationHistory.generation, operation: currentOperation)
            == WorkshopGenerationSettings(model: "running-model", reasoningEffort: "high"))
        currentOperation.model = nil; currentOperation.reasoningEffort = nil
        precondition(WorkshopGenerationSettings.displayed(history: generationHistory.generation, operation: currentOperation)
            == WorkshopGenerationSettings(), "An unconfirmed new turn must not display the previous turn's settings")
        currentOperation = WorkshopOperation(id: "operation", applicationId: "app", threadId: "thread", turnId: "turn",
            state: "completed", message: nil, startedAt: 1, model: "older-model", reasoningEffort: "low")
        precondition(WorkshopGenerationSettings.displayed(history: generationHistory.generation, operation: currentOperation)
            == generationHistory.generation, "Completed operation records must not overwrite the current session metadata")
        precondition(WorkshopGenerationSettings(model: "", reasoningEffort: "").model == nil)
        precondition(WorkshopGenerationSettings(reasoningEffort: "future-effort").effortLabel == "future-effort")
        var visibility = WorkshopConversationVisibility()
        let pageA = UUID(), sheetB = UUID(), pageB = UUID(), conversationA = UUID(), conversationB = UUID()
        visibility.enter(pageA, conversation: conversationA, preview: false)
        visibility.enter(sheetB, conversation: conversationB, preview: true)
        precondition(visibility.foreground == [conversationB], "The preview, not the covered conversation, is being read")
        precondition(visibility.contains(conversationA), "A covered conversation must retain its messages and draft")
        visibility.leave(sheetB)
        precondition(visibility.foreground == [conversationA], "Closing a preview returns to the original conversation")
        visibility.enter(sheetB, conversation: conversationB, preview: true)
        visibility.enter(pageB, conversation: conversationB, preview: false)
        visibility.leave(sheetB); visibility.leave(pageA)
        precondition(visibility.foreground == [conversationB], "A sheet's disappearance cannot unregister the full page's owner")
        visibility.leave(pageB)
        precondition(visibility.foreground.isEmpty)
        precondition(WorkshopConnectionState.disconnected.beginningRequest == .connecting)
        precondition(WorkshopConnectionState.connected.beginningRequest == .connected,
            "Routine reads must not flash the project name on a healthy connection")
        for code in ["computer_offline"] {
            precondition(WorkshopConnectionState.connected.afterFailure(WorkshopFailure(code: code, message: "Offline")) == .disconnected)
        }
        precondition(WorkshopConnectionState.connecting.afterFailure(URLError(.cannotConnectToHost)) == .reconnecting)
        for code in ["workshop_disconnected", "workshop_timeout", "stream_overflow"] {
            precondition(WorkshopConnectionState.connected.afterFailure(WorkshopFailure(code: code, message: "Retry")) == .reconnecting)
        }
        precondition(WorkshopConnectionState.connecting.afterFailure(CancellationError()) == .disconnected)
        precondition(WorkshopConnectionState.connected.afterFailure(CancellationError()) == .connected)
        precondition(WorkshopConnectionState.connecting.afterFailure(WorkshopFailure(code: "codex_busy", message: "Busy")) == .connected,
            "An application failure is still a reply from the Agent")
        precondition(WorkshopConnectionState.connected.accessibilityDescription == "电脑已连接",
            "Transport status must identify the computer connection, not imply Codex readiness")
        for verified in [false, true] {
            precondition(WorkshopConnectionState.connected.forConversation(verified: verified, needsRecovery: true) == .reconnecting,
                "Replies from other requests must not hide this conversation's synchronization failure")
            for transport in [WorkshopConnectionState.disconnected, .connecting, .reconnecting] {
                precondition(transport.forConversation(verified: verified, needsRecovery: false) == transport,
                    "A previously verified conversation cannot override a lost computer connection")
                precondition(transport.forConversation(verified: verified, needsRecovery: true) == transport)
            }
        }
        precondition(WorkshopConnectionState.connected.forConversation(verified: false, needsRecovery: false) == .connecting,
            "Opening an unverified conversation must not borrow another conversation's green status")
        precondition(WorkshopConnectionState.connected.forConversation(verified: true, needsRecovery: false) == .connected,
            "Only this conversation's successful recovery may restore green")
        precondition(WorkshopConnectionState.connected.conversationAccessibilityDescription == "会话同步正常")
        let rejectedResume = WorkshopOperation(id: "rejected", applicationId: "app", threadId: "thread", turnId: nil,
            state: "failed", message: "Codex rejected resume", startedAt: 1)
        precondition(rejectedResume.failedToStart)
        for checking in [false, true] {
            precondition(WorkshopConnectionState.connected.forConversation(verified: true, needsRecovery: false,
                checking: checking, unavailable: rejectedResume.failedToStart) == .unavailable,
                "Successful history reads must not make a rejected resume appear ready")
        }
        for transport in [WorkshopConnectionState.disconnected, .connecting, .reconnecting] {
            precondition(transport.forConversation(verified: true, needsRecovery: false, unavailable: true) == transport,
                "A rejected resume cannot hide a lost computer connection")
        }
        let failedTurn = WorkshopOperation(id: "turn-failed", applicationId: "app", threadId: "thread", turnId: "turn",
            state: "failed", message: "Task failed", startedAt: 1)
        precondition(!failedTurn.failedToStart, "A task failure after starting is distinct from a rejected session")
        precondition(WorkshopConnectionState.connected.forConversation(verified: true, needsRecovery: false,
            unavailable: failedTurn.failedToStart) == .connected)
        precondition(WorkshopConnectionState.unavailable.conversationAccessibilityDescription == "电脑已连接，会话未就绪")
        precondition(WorkshopConnectionState.reconnecting.conversationAccessibilityDescription == "会话同步尚未恢复")
        for state in ["failed", "unknown", "interrupted", "cancelled", "starting", "running", "waiting", "finishing", "completed"] {
            let operation = WorkshopOperation(id: "operation", applicationId: "app", threadId: "thread", turnId: nil,
                state: state, message: nil, startedAt: 1)
            precondition((operation.statusIcon == "checkmark.circle") == (state == "completed"),
                "Only a confirmed completed task may display a success icon: " + state)
            precondition(operation.resultUnconfirmed == (state == "unknown"))
            precondition(operation.unconfirmedNoticeID == (state == "unknown" ? "error-operation" : nil),
                "Only the current unknown outcome should move out of the transcript")
            precondition(WorkshopConnectionState.connected.forConversation(verified: true,
                needsRecovery: operation.resultUnconfirmed) == (state == "unknown" ? .reconnecting : .connected),
                "A successful read of an unknown result must not restore the green connection status")
        }
        let unknownResult = WorkshopOperation(id: "unknown", applicationId: "app", threadId: "thread", turnId: nil,
            state: "unknown", message: "Result not confirmed", startedAt: 1)
        precondition(unknownResult.errorCardMessage("Result not confirmed") == nil,
            "The unconfirmed result must use only the lightweight composer hint")
        precondition(unknownResult.errorCardMessage("Photo import failed") == "Photo import failed",
            "Unrelated errors must remain visible while the result is unconfirmed")
        precondition(unknownResult.errorCardMessage(nil) == nil)
        precondition(WorkshopConnectionState.connecting.afterFailure(WorkshopFailure(code: "workshop_busy", message: "Server busy")) == .disconnected,
            "A broker response must not falsely verify an offline Agent")
        func timedOperation(_ state: String, start: Int64 = 1000, finish: Int64? = nil) -> WorkshopOperation {
            WorkshopOperation(id: "timed", applicationId: "app", threadId: "thread", turnId: "turn",
                state: state, message: nil, startedAt: start, finishedAt: finish)
        }
        for state in ["starting", "running", "waiting", "stopping", "finishing"] {
            let running = timedOperation(state)
            precondition(running.elapsedText(at: Date(timeIntervalSince1970: 1083.9)) == "1 分 23 秒")
            precondition(running.elapsedText(at: Date(timeIntervalSince1970: 1084)) == "1 分 24 秒",
                "Elapsed time must advance from the Agent's start, including when the view is reopened")
        }
        for state in ["completed", "failed", "interrupted"] {
            let ended = timedOperation(state, finish: 1083999)
            let reopened = try JSONDecoder().decode(WorkshopOperation.self, from: JSONEncoder().encode(ended))
            precondition(reopened.elapsedText(at: Date(timeIntervalSince1970: 5000)) == "1 分 23 秒",
                "Terminal durations must use the persisted millisecond timestamp, not when the phone reads them")
        }
        precondition(timedOperation("running").elapsedText(at: Date(timeIntervalSince1970: 1000)) == "0 秒")
        precondition(timedOperation("running").elapsedText(at: Date(timeIntervalSince1970: 1059)) == "59 秒")
        precondition(timedOperation("running").elapsedText(at: Date(timeIntervalSince1970: 1060)) == "1 分 0 秒")
        precondition(timedOperation("running").elapsedText(at: Date(timeIntervalSince1970: 4661)) == "1 小时 1 分 1 秒")
        precondition(timedOperation("running").elapsedText(at: Date(timeIntervalSince1970: 91061)) == "25 小时 1 分 1 秒")
        precondition(timedOperation("running").elapsedText(at: Date(timeIntervalSince1970: 999)) == "0 秒",
            "A clock difference must not display a negative duration")
        precondition(timedOperation("starting", start: 0).elapsedText(at: .now) == nil,
            "A queued task without a processing start must not count queue time")
        for state in ["completed", "unknown", "paused"] {
            precondition(timedOperation(state).elapsedText(at: .now) == nil, "Missing or uncertain end times must not be invented")
        }
        precondition(timedOperation("unknown", finish: 1083999).elapsedText(at: .now) == nil)
        precondition(WorkshopSystemPrompt.defaultText.contains("新的原型卡片") && WorkshopSystemPrompt.defaultText.contains("唯一") && WorkshopSystemPrompt.defaultText.contains("不得覆盖此前卡片的快照文件"))
        precondition(WorkshopSystemPrompt.defaultText.contains("沿用其现有预览地址") && WorkshopSystemPrompt.defaultText.contains("第一段 path 固定为 prototype"))
        precondition(WorkshopSystemPrompt.defaultText.contains("/prototype/<随机字符串>/") && WorkshopSystemPrompt.defaultText.contains("路由和快照相互隔离"))
        precondition(WorkshopSystemPrompt.valid("") && !WorkshopSystemPrompt.valid(String(repeating: "a", count: 4001)) && !WorkshopSystemPrompt.valid("bad\0prompt"))
        precondition(!WorkshopSystemPrompt.valid(String(repeating: "😀", count: 2001)), "Prompt length must agree with the Agent's UTF-16 limit")
        var firstReceipt = WorkshopReceipt(id: "first", agentId: "pc", applicationId: "app", originalThreadId: nil,
            threadId: nil, title: "New", message: "Start", createdAt: .now, state: "pending", systemPrompt: "Initial instructions")
        precondition(firstReceipt.parameters["systemPrompt"] as? String == "Initial instructions")
        firstReceipt.threadId = "resolved-thread"
        let savedFirst = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(firstReceipt))
        precondition(savedFirst.parameters["systemPrompt"] as? String == "Initial instructions", "Retrying the first request must retain its original prompt after thread resolution")
        let laterReceipt = WorkshopReceipt(id: "later", agentId: "pc", applicationId: "app", originalThreadId: "existing",
            threadId: "existing", title: "Existing", message: "Continue", createdAt: .now, state: "pending", systemPrompt: "Do not resend")
        precondition(laterReceipt.parameters["systemPrompt"] == nil, "Existing conversations never send the editable global prompt")
        let largeInitial = WorkshopReceipt(id: "large", agentId: "pc", applicationId: "app", originalThreadId: nil,
            threadId: nil, title: "New", message: String(repeating: "中", count: 4000), createdAt: .now, state: "pending", systemPrompt: String(repeating: "中", count: 4000))
        precondition(!largeInitial.fitsRequestBudget && firstReceipt.fitsRequestBudget,
            "Combined prompt/message size must be rejected locally before creating an uncertain send receipt")
        precondition(WorkshopQueuedSend(id: "queue", operationId: "first", message: "Follow-up", imageIds: []).parameters["systemPrompt"] == nil)
        let account = WorkshopCacheIdentity.account(serverURL: "https://hako.example", username: "alice")
        precondition(account == WorkshopCacheIdentity.account(serverURL: "https://hako.example", username: "alice"))
        precondition(account != WorkshopCacheIdentity.account(serverURL: "https://hako.example", username: "bob"))
        precondition(account != WorkshopCacheIdentity.account(serverURL: "https://other.example", username: "alice"))
        precondition(WorkshopCacheIdentity.account(serverURL: "a\nb", username: "c") !=
            WorkshopCacheIdentity.account(serverURL: "a", username: "b\nc"), "Account cache keys must not collide across field boundaries")
        let root = WorkshopApplication(id: "root", name: "Root", path: "C:\\Code\\")
        let project = WorkshopApplication(id: "project", name: "Project", path: "C:\\Code\\Hako\\")
        precondition(WorkshopApplication.containing("c:/code/hako", in: [root, project]) == project)
        precondition(WorkshopApplication.containing("C:\\CODE\\HAKO\\apps", in: [root, project]) == project,
            "Notification routing must choose the closest project, regardless of separator, case or trailing slash")
        precondition(WorkshopApplication.containing("C:/Code/Hako-other", in: [project]) == nil,
            "A project name prefix must not route a notification into a different project")
        precondition(WorkshopApplication.containing("/repo/app", in: [.init(id: "unix", name: "Unix", path: "/repo/")])?.id == "unix")
        let question = WorkshopAsyncQuestion(title: "如何升级？", options: ["同步升级", "保留兼容"])
        precondition(WorkshopAsyncQuestion.replyMessage([question], answers: [:]) == nil)
        precondition(WorkshopAsyncQuestion.replyMessage([question], answers: [0: " \n "]) == nil)
        precondition(WorkshopAsyncQuestion.replyMessage([question], answers: [0: "同步升级"]) == "针对提问的回答：\n如何升级？\n同步升级")
        precondition(WorkshopAsyncQuestion.replyMessage([question], answers: [0: String(repeating: "a", count: 4000)]) == nil)
        let secondQuestion = WorkshopAsyncQuestion(title: "需要保留哪些数据？\n请说明范围。", options: [])
        let questions = [question, secondQuestion]
        let multiline = "第一行\n\n保留这段 `code` 和换行。"
        let replyMessage = WorkshopAsyncQuestion.replyMessage(questions, answers: [0: "同步升级", 1: multiline])!
        precondition(WorkshopAsyncQuestion.replySections(in: replyMessage, questions: questions) == [
            WorkshopQuestionReply(question: question.title, answer: "同步升级"),
            WorkshopQuestionReply(question: secondQuestion.title, answer: multiline)
        ], "Each original question must be paired with its complete multiline answer")
        precondition(WorkshopAsyncQuestion.replySections(in: "普通消息", questions: questions) == nil)
        precondition(WorkshopAsyncQuestion.replySections(in: replyMessage, questions: []) == nil)
        precondition(WorkshopAsyncQuestion.replySections(in: replyMessage, questions: [secondQuestion]) == nil)
        precondition(WorkshopAsyncQuestion.replySections(in: "针对提问的回答：\n如何升级？\n", questions: [question]) == nil)
        let ambiguousReply = WorkshopAsyncQuestion.replyMessage(questions,
            answers: [0: "引用：\n\n" + secondQuestion.title + "\n不要把引用当成下一题", 1: "完整保留"])!
        precondition(WorkshopAsyncQuestion.replySections(in: ambiguousReply, questions: questions) == nil,
            "Ambiguous boundaries must preserve the original message instead of showing incorrect question/answer pairs")
        let answer = WorkshopQueuedSend(id: "reply", operationId: "op", message: "同步升级", imageIds: [], questionId: "async-question")
        precondition(answer.parameters["questionId"] as? String == "async-question" && answer.entry.questionId == "async-question")
        let restoredAnswer = try! JSONDecoder().decode(WorkshopQueuedSend.self, from: JSONEncoder().encode(answer))
        precondition(restoredAnswer.questionId == "async-question")

        let now = Date(timeIntervalSince1970: 1000)
        var completion = WorkshopSession(id: "thread", title: "Task", applicationId: "app", cwd: "project", preview: "Latest response", updatedAt: 1,
            state: "completed", operationId: nil, completionId: "turn-one", lastSentAt: 1)
        var reads = WorkshopReadState()
        precondition(reads.isUnread(completion, agentId: "computer-one", now: now))
        precondition(reads.markRead(threadId: completion.id, completionId: "turn-one", agentId: "computer-one"))
        precondition(!reads.markRead(threadId: completion.id, completionId: "turn-one", agentId: "computer-one"), "Repeated polling must not rewrite read receipts")
        let restoredReads = try JSONDecoder().decode(WorkshopReadState.self, from: JSONEncoder().encode(reads))
        precondition(!restoredReads.isUnread(completion, agentId: "computer-one", now: now), "Read state must survive reopening the app")
        precondition(restoredReads.isUnread(completion, agentId: "computer-two", now: now), "Read state must be scoped to the computer and conversation")
        completion.completionId = "turn-two"
        precondition(restoredReads.isUnread(completion, agentId: "computer-one", now: now), "A new completion with identical reply text must become unread")
        let renamed = WorkshopSession(id: "thread", title: "Renamed", applicationId: "app", cwd: "project", preview: "Latest response", updatedAt: 999,
            state: "completed", operationId: nil, completionId: "turn-one", lastSentAt: 999)
        precondition(!restoredReads.isUnread(renamed, agentId: "computer-one", now: now), "Renaming must not turn an already-read completion unread")
        let running = WorkshopSession(id: "thread", title: "Task", applicationId: "app", cwd: "project", preview: "New request", updatedAt: 999,
            state: "running", operationId: nil, lastSentAt: 999)
        precondition(running.inProgress && !restoredReads.isUnread(running, agentId: "computer-one", now: now))
        let deadline = Date(timeIntervalSince1970: Double(completion.updatedAt) + 12 * 60 * 60)
        precondition(restoredReads.isUnread(completion, agentId: "computer-one", now: deadline), "Exactly twelve hours remains unread")
        precondition(!restoredReads.isUnread(completion, agentId: "computer-one", now: deadline.addingTimeInterval(1)),
            "An unread completion must expire after twelve hours even without another server response")
        precondition(restoredReads.receipts["computer-one:thread"]?.completionId == "turn-one",
            "Expiring a badge must preserve the saved read receipt")
        let recentUnread = WorkshopSession(id: "recent", title: "Unread", applicationId: "app", cwd: "project", preview: "", updatedAt: 990,
            state: "completed", operationId: nil, completionId: "recent-turn", lastSentAt: 990)
        let ordinary = WorkshopSession(id: "ordinary", title: "Earlier read", applicationId: "app", cwd: "project", preview: "", updatedAt: 999,
            state: "idle", operationId: nil, lastSentAt: 999)
        let activityOrder = WorkshopCatalog.ordered([ordinary, completion, recentUnread])
        precondition(activityOrder.map(\.id) == [ordinary.id, recentUnread.id, completion.id],
            "Catalog paging must retain send-time order before local display priorities are applied")
        let equalTimeA = WorkshopSession(id: "a", title: "A", applicationId: "app", cwd: "project", preview: "", updatedAt: 999,
            state: "idle", operationId: nil, lastSentAt: 999)
        let equalTimeB = WorkshopSession(id: "b", title: "B", applicationId: "app", cwd: "project", preview: "", updatedAt: 999,
            state: "idle", operationId: nil, lastSentAt: 999)
        precondition(WorkshopCatalog.ordered([equalTimeB, equalTimeA]).map(\.id) == ["a", "b"],
            "Equal activity timestamps must have a stable order across refreshes")
        let older = WorkshopSession(id: "archived-elsewhere", title: "Earlier", applicationId: "app", cwd: "project", preview: "", updatedAt: 1, state: "idle", operationId: nil, lastSentAt: 1)
        let live = WorkshopSession(id: "live", title: "Live", applicationId: "app", cwd: "project", preview: "", updatedAt: 2, state: "idle", operationId: nil, lastSentAt: 2)
        let latest = WorkshopSession(id: "live", title: "Updated", applicationId: "app", cwd: "project", preview: "", updatedAt: 3, state: "idle", operationId: nil, lastSentAt: 3)
        precondition(WorkshopCatalog.merge([latest], existing: [older, live], more: false).map(\.id) == ["live"],
            "Refreshing must remove threads that were archived outside the phone")
        let more = WorkshopCatalog.merge([latest], existing: [older, live], more: true)
        precondition(more.map(\.id) == ["live", "archived-elsewhere"] && more[0].title == "Updated",
            "Pagination must retain earlier pages and reconcile duplicate thread IDs")
        let activated = WorkshopSession(id: older.id, title: older.title, applicationId: older.applicationId, cwd: older.cwd,
            preview: "New activity", updatedAt: 4, state: "running", operationId: "new-operation", lastSentAt: 4)
        let firstPage = WorkshopCatalog.merge([activated], existing: [latest, older], more: true)
        precondition(firstPage.map(\.id) == [older.id, latest.id] && firstPage[0].preview == "New activity",
            "Publishing the newest page must immediately move updated conversations forward while retaining older loaded pages")
        let caption = WorkshopImageCaption("附件说明\n\n[图片 × 2]")
        precondition(caption.text == "附件说明" && caption.count == 2)
        precondition(WorkshopImageCaption("\n[图片 × 1]").text.isEmpty)
        precondition(WorkshopImageCaption("这是正文 [图片 × 1]").count == 0)
        let original = WorkshopReceipt(id: UUID().uuidString, agentId: "Agent", applicationId: "app", originalThreadId: nil,
            threadId: nil, title: "New", message: "Hello", createdAt: .now, state: "pending")
        var resolved = original
        resolved.threadId = UUID().uuidString
        let application = WorkshopApplication(id: "app", name: "App", path: "project")
        var local = WorkshopLocalSessions()
        func listing(_ remote: [WorkshopSession] = [], agentId: String = "Agent", archived: Bool = false) -> [WorkshopSession] {
            local.merging(remote, agentId: agentId, applications: [application], archived: archived)
        }
        local.record(original, isNew: true)
        precondition(listing().first?.id == "pending-" + original.id,
            "A new send must appear immediately before any catalog response")
        precondition(listing(agentId: "other").isEmpty && listing(archived: true).isEmpty,
            "New conversations must stay scoped to their computer and active list")
        local.record(resolved, isNew: false)
        precondition(listing().count == 1 && listing()[0].id == resolved.threadId && listing()[0].inProgress,
            "Resolving the thread ID must replace the placeholder without waiting for the catalog")
        local.confirm([], agentId: "Agent")
        precondition(listing().first?.id == resolved.threadId,
            "An older in-flight catalog response must not hide a newly created thread")
        let remote = WorkshopSession(id: resolved.threadId!, title: "Remote title", applicationId: "app", cwd: "project",
            preview: "Remote response", updatedAt: Int64(original.createdAt.timeIntervalSince1970), state: "running", operationId: original.id, lastSentAt: Int64(original.createdAt.timeIntervalSince1970))
        precondition(listing([remote]).count == 1 && listing([remote])[0].title == "Remote title",
            "The catalog must replace local data without a duplicate row")
        local.confirm([remote], agentId: "other")
        precondition(listing().count == 1, "Another computer cannot acknowledge this conversation")
        local.confirm([remote], agentId: "Agent")
        local.record(resolved, isNew: false)
        precondition(listing().isEmpty,
            "Later operation events must not resurrect an acknowledged thread after external archival")
        local.record(original, isNew: true)
        var rejected = original; rejected.state = "rejected"
        local.record(rejected, isNew: false)
        precondition(listing().isEmpty, "A rejected send must not leave a phantom conversation")
        local.record(resolved, isNew: true)
        local.remove(threadId: resolved.threadId!, agentId: "Agent")
        precondition(listing().isEmpty, "Archiving before catalog acknowledgement must remove the local row")
        let saved = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(resolved))
        precondition(saved.threadId != nil)
        precondition(saved.parameters["threadId"] == nil, "A retry of a new thread must preserve the original request fingerprint")
        precondition(saved.parameters["requestId"] as? String == original.id)
        let previous = UUID().uuidString
        let continuing = WorkshopReceipt(id: UUID().uuidString, agentId: "Agent", applicationId: "app", originalThreadId: previous,
            threadId: previous, title: "Existing", message: "Continue", createdAt: .now, state: "pending")
        precondition(continuing.parameters["threadId"] as? String == previous)
        var activeList = WorkshopLocalSessions()
        let old = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "Old reply", updatedAt: 100, state: "completed", operationId: "older-request", lastSentAt: 100)
        let recent = WorkshopSession(id: "other", title: "Other", applicationId: "app", cwd: "project",
            preview: "Other reply", updatedAt: 200, state: "completed", operationId: "other-request", lastSentAt: 200)
        let executing = WorkshopSession(id: "executing", title: "Executing", applicationId: "app", cwd: "project",
            preview: "Recent tool output", updatedAt: 999999, state: "running", operationId: "active", lastSentAt: 50)
        precondition(WorkshopCatalog.ordered([executing, recent, old]).map(\.id) == [recent.id, old.id, executing.id],
            "Opening, tool output or assistant activity must not outrank a later user send")
        let sendOrder = WorkshopCatalog.ordered([executing, recent, old])
        precondition(WorkshopCatalog.prioritizing(sendOrder, draftIDs: [executing.id], unreadIDs: []).map(\.id) == [executing.id, recent.id, old.id],
            "An unsent draft must precede newer sends, including while the conversation is running")
        precondition(WorkshopCatalog.prioritizing(sendOrder, draftIDs: [executing.id, recent.id], unreadIDs: []).map(\.id) == [recent.id, executing.id, old.id],
            "Multiple drafts must retain their send order")
        precondition(WorkshopCatalog.prioritizing(sendOrder, draftIDs: [], unreadIDs: []).map(\.id) == [executing.id, recent.id, old.id],
            "A running conversation must stay before read conversations after its draft is cleared")
        precondition(WorkshopCatalog.prioritizing(sendOrder, draftIDs: [], unreadIDs: [old.id]).map(\.id) == [old.id, executing.id, recent.id],
            "Unread and running sessions share one tier ordered by send time, ahead of newer read sessions")
        precondition(WorkshopCatalog.prioritizing(sendOrder, draftIDs: [old.id], unreadIDs: [recent.id]).map(\.id) == [old.id, recent.id, executing.id],
            "Drafts precede both unread and processing sessions")
        let pagedPriority = WorkshopCatalog.merge([executing], existing: [recent, old], more: true)
        precondition(WorkshopCatalog.prioritizing(pagedPriority, draftIDs: [], unreadIDs: [old.id]).map(\.id) == [old.id, executing.id, recent.id],
            "A processing session on a later page must join the attention tier without dropping existing sessions")
        var priorityReads = WorkshopReadState()
        let prioritySource = [ordinary, old, executing, recentUnread]
        func prioritized(at date: Date) -> [String] {
            WorkshopCatalog.prioritizing(prioritySource, draftIDs: [old.id],
                unreadIDs: Set(prioritySource.filter { priorityReads.isUnread($0, agentId: "Agent", now: date) }.map(\.id))).map(\.id)
        }
        precondition(prioritized(at: now) == [old.id, recentUnread.id, executing.id, ordinary.id])
        precondition(prioritized(at: now.addingTimeInterval(WorkshopReadState.unreadLifetime + 1)) == [old.id, executing.id, ordinary.id, recentUnread.id],
            "Expired unread sessions must return to chronological read order while processing sessions stay prioritized")
        priorityReads.markRead(threadId: recentUnread.id, completionId: "recent-turn", agentId: "Agent")
        precondition(prioritized(at: now) == [old.id, executing.id, ordinary.id, recentUnread.id],
            "Reading a completed session must lower only that session's priority")
        let tiedProcessing = WorkshopSession(id: "a", title: "Processing", applicationId: "app", cwd: "project",
            preview: "", updatedAt: 999999, state: "waiting", operationId: "wait", lastSentAt: 999)
        precondition(WorkshopCatalog.prioritizing([equalTimeB, tiedProcessing], draftIDs: [], unreadIDs: [equalTimeB.id]).map(\.id) == ["a", "b"],
            "Processing and unread sessions with equal send times must use the same stable ID tie-breaker")
        let decodedOrder = try JSONDecoder().decode(WorkshopSession.self, from: JSONEncoder().encode(executing))
        precondition(decodedOrder.lastSentAt == 50 && decodedOrder.updatedAt == 999999,
            "List snapshots must preserve the send timestamp separately from execution freshness")
        func activeListing(_ remote: [WorkshopSession]) -> [WorkshopSession] {
            activeList.merging(remote, agentId: "Agent", applications: [application], archived: false)
        }
        activeList.record(continuing, isNew: true)
        let immediate = activeListing([recent, old])
        precondition(immediate.count == 2 && immediate[0].id == previous && immediate[0].inProgress,
            "Sending to an existing conversation must immediately move it to the top and mark it active")
        precondition(immediate[0].preview == continuing.message)
        activeList.confirm([old], agentId: "Agent")
        precondition(activeListing([recent, old])[0].inProgress,
            "An older catalog response for the same thread must not undo a new send")
        let staleTime = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "Old reply", updatedAt: 100, state: "running", operationId: continuing.id, lastSentAt: 100)
        activeList.confirm([staleTime], agentId: "Agent")
        precondition(activeListing([recent, staleTime])[0].updatedAt == Int64(continuing.createdAt.timeIntervalSince1970),
            "Acknowledging the operation before the catalog timestamp updates must preserve the new activity time")
        var finished = continuing; finished.state = "completed"
        activeList.record(finished, isNew: false)
        precondition(!activeListing([staleTime])[0].inProgress, "A stale running catalog must not undo confirmed completion")
        var denied = continuing; denied.state = "rejected"
        activeList.record(denied, isNew: false)
        precondition(activeListing([recent, old]) == [recent, old], "Rejecting a send must restore the catalog's state and order")
        activeList.record(continuing, isNew: true)
        let acceptedSession = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "Current", updatedAt: Int64(continuing.createdAt.timeIntervalSince1970), state: "running", operationId: continuing.id, lastSentAt: Int64(continuing.createdAt.timeIntervalSince1970))
        var runningReceipt = continuing; runningReceipt.state = "running"
        activeList.record(runningReceipt, isNew: false)
        precondition(activeListing([acceptedSession])[0].preview == "Current",
            "An unsettled send receipt must not hide the latest confirmed message of its running operation")
        activeList.record(continuing, isNew: false)
        activeList.confirm([acceptedSession], agentId: "Agent")
        activeList.record(continuing, isNew: false)
        precondition(activeListing([]).isEmpty, "After catalog acknowledgement, polling must not resurrect an archived thread")
        for state in ["pending", "starting", "running", "waiting", "unknown", "paused", "completed", "failed", "interrupted", "cancelled"] {
            var archivedSend = WorkshopLocalSessions()
            var receipt = continuing; receipt.state = state
            // Disk restoration rebuilds local activity from saved receipts.
            let restored = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(receipt))
            archivedSend.record(restored, isNew: true)
            precondition(archivedSend.merging([], agentId: "Agent", applications: [application], archived: false).isEmpty,
                "A saved send cannot recreate an existing thread absent from the active catalog: " + state)
            precondition(archivedSend.merging([old], agentId: "Agent", applications: [application], archived: false).count == 1,
                "Local activity must still update existing active rows: " + state)
            precondition(archivedSend.merging([], agentId: "other", applications: [application], archived: false).isEmpty,
                "Saved activity must stay scoped to its computer")
            precondition(archivedSend.merging([old], agentId: "Agent", applications: [application], archived: true) == [old],
                "Archived rows must remain available in the archived catalog")
        }
        var newBeforeCatalog = WorkshopLocalSessions()
        var newFailed = resolved; newFailed.state = "failed"
        newBeforeCatalog.record(newFailed, isNew: true)
        precondition(newBeforeCatalog.merging([], agentId: "Agent", applications: [application], archived: false).count == 1,
            "A newly created thread must remain visible until the catalog acknowledges it")
        var updates = WorkshopSessionUpdates()
        let inFlight = updates.revision
        let verifiedDone = WorkshopSession(id: acceptedSession.id, title: acceptedSession.title, applicationId: "app", cwd: "project",
            preview: "Final reply", updatedAt: acceptedSession.updatedAt, state: "completed", operationId: continuing.id, completionId: "verified-turn", lastSentAt: acceptedSession.updatedAt)
        updates.record(verifiedDone, agentId: "Agent")
        let reconciled = updates.merging([acceptedSession], agentId: "Agent", since: inFlight)[0]
        precondition(!reconciled.inProgress && reconciled.completionId == "verified-turn",
            "A running catalog requested before detail confirmed completion must not restore a green icon")
        precondition(updates.merging([], agentId: "Agent", since: inFlight).isEmpty,
            "Verified state must not resurrect a session missing from a fresh catalog")
        precondition(updates.merging([acceptedSession], agentId: "other", since: inFlight)[0].inProgress)
        for _ in 0..<3 {
            let repeated = updates.merging([acceptedSession], agentId: "Agent", since: updates.revision)[0]
            precondition(!repeated.inProgress && repeated.completionId == "verified-turn",
                "Returning to the list and polling again must not undo verified completion without new activity")
        }
        let newTurn = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "New task", updatedAt: verifiedDone.updatedAt + 1, state: "running", operationId: continuing.id, lastSentAt: verifiedDone.updatedAt + 1)
        precondition(updates.merging([newTurn], agentId: "Agent", since: inFlight)[0].inProgress,
            "New activity in the same queue group must not be hidden by a previous completion")
        let newOperation = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "New task", updatedAt: verifiedDone.updatedAt, state: "running", operationId: "different-operation", lastSentAt: verifiedDone.updatedAt)
        precondition(updates.merging([newOperation], agentId: "Agent", since: inFlight)[0].inProgress)
        let newCompletion = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "Another completed turn", updatedAt: verifiedDone.updatedAt, state: "completed",
            operationId: continuing.id, completionId: "new-completion", lastSentAt: verifiedDone.updatedAt)
        precondition(updates.merging([newCompletion], agentId: "Agent", since: inFlight)[0].completionId == "new-completion",
            "A newly completed turn in the same timestamp bucket must retain its unread identity")
        for state in ["failed", "interrupted", "cancelled", "unknown", "paused"] {
            var terminalUpdates = WorkshopSessionUpdates()
            terminalUpdates.record(WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
                preview: "Terminal", updatedAt: acceptedSession.updatedAt, state: state, operationId: continuing.id, lastSentAt: acceptedSession.updatedAt), agentId: "Agent")
            let result = terminalUpdates.merging([acceptedSession], agentId: "Agent", since: terminalUpdates.revision)[0]
            precondition(result.inProgress == ["unknown", "paused"].contains(state),
                "Verified terminal states must survive stale polls, while uncertain or paused operations can recover")
        }
        updates.remove(threadId: previous, agentId: "other")
        precondition(!updates.merging([acceptedSession], agentId: "Agent", since: updates.revision)[0].inProgress)
        updates.remove(threadId: previous, agentId: "Agent")
        precondition(updates.merging([acceptedSession], agentId: "Agent", since: updates.revision)[0].inProgress,
            "An explicit new send must allow resumed activity even in the same timestamp bucket")
        var settledActivity = WorkshopLocalSessions()
        let skewedDone = WorkshopSession(id: verifiedDone.id, title: verifiedDone.title, applicationId: "app", cwd: "project",
            preview: verifiedDone.preview, updatedAt: 100, state: "completed", operationId: continuing.id, completionId: "verified-turn", lastSentAt: 100)
        settledActivity.record(continuing, isNew: true)
        settledActivity.settle(threadId: previous, operationId: "unrelated", agentId: "Agent")
        precondition(!settledActivity.merging([skewedDone], agentId: "Agent", applications: [application], archived: false)[0].inProgress,
            "Completion of the exact operation must override a pending send even when the computer clock is behind")
        settledActivity.confirm([skewedDone], agentId: "Agent")
        precondition(settledActivity.merging([], agentId: "Agent", applications: [application], archived: false).isEmpty,
            "Catalog completion must remove the pending overlay without opening conversation details")
        settledActivity.settle(threadId: previous, operationId: continuing.id, agentId: "Agent")
        let settled = settledActivity.merging([skewedDone], agentId: "Agent", applications: [application], archived: false)[0]
        precondition(!settled.inProgress && settled.completionId == "verified-turn",
            "Verified completion must remove a pending-send overlay and retain unread/read identity")
        let queuedActivity = WorkshopReceipt(id: continuing.id, agentId: "Agent", applicationId: "app", originalThreadId: previous,
            threadId: previous, title: "Existing", message: "Queued follow-up", createdAt: continuing.createdAt.addingTimeInterval(2), state: "pending")
        activeList.record(queuedActivity, isNew: true, queued: true)
        activeList.record(continuing, isNew: false)
        activeList.confirm([acceptedSession], agentId: "Agent")
        let queuedListing = activeListing([acceptedSession, recent])
        precondition(queuedListing[0].preview == queuedActivity.message && queuedListing[0].updatedAt == Int64(queuedActivity.createdAt.timeIntervalSince1970),
            "Polling the parent operation must not replace a queued message's newer preview and activity time")
        activeList.confirm([verifiedDone], agentId: "Agent")
        precondition(activeListing([verifiedDone])[0].inProgress,
            "Completion of the parent must not clear a newer queued follow-up sharing its operation ID")
        activeList.reject(operationId: continuing.id, agentId: "Agent")
        precondition(activeListing([]).isEmpty, "Rejected queue activity must not leave a phantom running row")
        var verifiedActivity = WorkshopLocalSessions()
        verifiedActivity.record(continuing, isNew: true)
        let newerCatalog = WorkshopSession(id: previous, title: "Existing", applicationId: "app", cwd: "project",
            preview: "Latest reply", updatedAt: 300, state: "completed", operationId: "newer-operation", completionId: "newer-turn", lastSentAt: 300)
        precondition(verifiedActivity.merging([newerCatalog], agentId: "Agent", applications: [application], archived: false)[0].inProgress,
            "An unrelated catalog completion alone cannot discard an unconfirmed send")
        let verification = verifiedActivity.verifications(for: [newerCatalog], agentId: "Agent")[0]
        let oldCompleted = WorkshopOperation(id: continuing.id, applicationId: "app", threadId: previous,
            turnId: "older-turn", state: "completed", message: nil, startedAt: 1)
        let stillRunning = WorkshopOperation(id: continuing.id, applicationId: "app", threadId: previous,
            turnId: "older-turn", state: "running", message: nil, startedAt: 1)
        precondition(!verifiedActivity.verify(verification, operation: stillRunning, followups: []))
        let wrongThread = WorkshopOperation(id: continuing.id, applicationId: "app", threadId: "other-thread",
            turnId: "older-turn", state: "completed", message: nil, startedAt: 1)
        precondition(!verifiedActivity.verify(verification, operation: wrongThread, followups: []))
        precondition(verifiedActivity.verify(verification, operation: oldCompleted, followups: []))
        let verifiedListing = verifiedActivity.merging([newerCatalog], agentId: "Agent", applications: [application], archived: false)[0]
        precondition(!verifiedListing.inProgress && verifiedListing.operationId == "newer-operation" &&
            verifiedListing.completionId == "newer-turn" && verifiedListing.preview == "Latest reply",
            "Verifying an old request must remove its stale overlay without replacing newer catalog activity")
        verifiedActivity.record(continuing, isNew: true)
        let beforeQueue = verifiedActivity.verifications(for: [newerCatalog], agentId: "Agent")[0]
        verifiedActivity.record(queuedActivity, isNew: true, queued: true, queuedMessageId: "follow-up")
        precondition(!verifiedActivity.verify(beforeQueue, operation: oldCompleted, followups: []),
            "A delayed verification must not discard a newer queued message")
        let queueCheck = verifiedActivity.verifications(for: [newerCatalog], agentId: "Agent")[0]
        precondition(!verifiedActivity.verify(queueCheck, operation: oldCompleted, followups: []),
            "A parent result cannot confirm a follow-up the computer has not accepted")
        precondition(!verifiedActivity.verify(queueCheck, operation: oldCompleted,
            followups: [WorkshopFollowupState(id: "follow-up", state: "queued", revision: 0, imageIds: [])]))
        precondition(verifiedActivity.verify(queueCheck, operation: oldCompleted,
            followups: [WorkshopFollowupState(id: "follow-up", state: "completed", revision: 0, imageIds: [])]),
            "An identified completed follow-up must settle independently of phone/computer clock skew")
        verifiedActivity.record(continuing, isNew: true)
        let unconfirmed = verifiedActivity.verifications(for: [newerCatalog], agentId: "Agent")[0]
        precondition(!verifiedActivity.verify(unconfirmed, operation: oldCompleted, followups: [], pendingMessages: ["unconfirmed-message"]),
            "Persisted unconfirmed queued sends must survive a completed parent result")
        do {
            // Reproduce a phone receipt whose request was never saved by the
            // Agent, followed by a different, successfully completed request.
            var missing = WorkshopLocalSessions()
            missing.record(continuing, isNew: true)
            let check = missing.verifications(for: [newerCatalog], agentId: "Agent")[0]
            let later = WorkshopReceipt(id: "newer-operation", agentId: "Agent", applicationId: "app",
                originalThreadId: previous, threadId: previous, title: "Existing", message: "Later send",
                createdAt: continuing.createdAt.addingTimeInterval(-100), state: "completed")
            let history = [continuing, later]
            precondition(!missing.verifyMissing(check, sessions: [newerCatalog], history: [continuing]),
                "Missing alone must not discard a new, unconfirmed send")
            precondition(!missing.verifyMissing(check, sessions: [newerCatalog], history: [later, continuing]),
                "An older completed request cannot confirm a newer missing send")
            var pendingLater = later; pendingLater.state = "pending"
            precondition(!missing.verifyMissing(check, sessions: [newerCatalog], history: [continuing, pendingLater]))
            precondition(!missing.verifyMissing(check, sessions: [newerCatalog], history: history,
                pendingMessages: ["unconfirmed-followup"]))
            precondition(missing.verifyMissing(check, sessions: [newerCatalog], history: history),
                "A verified later send must release a missing old request regardless of clock skew")
            let row = missing.merging([newerCatalog], agentId: "Agent", applications: [application], archived: false)[0]
            precondition(row == newerCatalog && !row.inProgress,
                "The latest completed catalog row must survive retirement of a missing request")
            precondition(history[0].message == continuing.message && history[0].state == "pending",
                "Retiring list activity must not delete the original receipt or input")
            missing.record(continuing, isNew: true)
            let stale = missing.verifications(for: [newerCatalog], agentId: "Agent")[0]
            missing.record(queuedActivity, isNew: true, queued: true, queuedMessageId: "followup")
            precondition(!missing.verifyMissing(stale, sessions: [newerCatalog], history: history))
            let queuedCheck = missing.verifications(for: [newerCatalog], agentId: "Agent")[0]
            precondition(!missing.verifyMissing(queuedCheck, sessions: [newerCatalog], history: history),
                "A missing parent must not discard a queued follow-up")
        }
        let sameSecond = WorkshopReceipt(id: "same-second", agentId: "Agent", applicationId: "app", originalThreadId: "z",
            threadId: "z", title: "Same second", message: "Latest", createdAt: Date(timeIntervalSince1970: 200.75), state: "pending")
        let sameSecondSession = WorkshopSession(id: "z", title: "Same second", applicationId: "app", cwd: "project",
            preview: "Earlier", updatedAt: 200, state: "completed", operationId: nil, lastSentAt: 200)
        activeList.record(sameSecond, isNew: true)
        precondition(activeListing([recent, sameSecondSession])[0].id == "z", "Subsecond local sends must win timestamp ties without depending on the session ID")
        let operation = try JSONDecoder().decode(WorkshopOperation.self, from: Data("""
            {"id":"request","applicationId":"app","threadId":null,"turnId":null,"state":"finishing","message":null,"startedAt":1}
            """.utf8))
        precondition(operation.active, "A finishing worker must keep the composer disabled until the writer has exited")
        precondition(WorkshopChoice().permission == .auto, "New conversations must default to automatic review")
        var defaults = WorkshopPreferences()
        let generationDefaults = WorkshopGenerationDefaults(model: "fixture-vision", serviceTier: "priority", reasoningEffort: "high")
        defaults.defaultGenerations = ["computer-a": generationDefaults]
        precondition(defaults.choice(agentID: "computer-a", thread: nil, applicationID: "app").model == "fixture-vision")
        precondition(defaults.choice(agentID: "computer-b", thread: nil, applicationID: "app") == WorkshopChoice())
        precondition(defaults.choice(agentID: "computer-a", thread: "existing", applicationID: "app") == WorkshopChoice(),
                     "Computer defaults must not change existing conversations without a saved override")
        let overridden = WorkshopChoice(model: "override", permission: .ask, serviceTier: nil, reasoningEffort: "low")
        defaults.recordChoice(overridden, agentID: "computer-a", thread: nil, applicationID: "app")
        precondition(defaults.choice(agentID: "computer-a", thread: nil, applicationID: "app") == overridden)
        defaults.recordChoice(overridden, agentID: "computer-a", thread: "created", applicationID: "app", resolvingNew: true)
        precondition(defaults.choice(agentID: "computer-a", thread: "created", applicationID: "app") == overridden)
        precondition(defaults.choice(agentID: "computer-a", thread: nil, applicationID: "app") == generationDefaults.choice,
                     "Promoted new-session settings must not override defaults for the next new session")
        defaults.defaultGenerations?["computer-a"] = WorkshopGenerationDefaults(model: "new-default")
        precondition(defaults.choice(agentID: "computer-a", thread: "created", applicationID: "app") == overridden)
        let restoredDefaults = try JSONDecoder().decode(WorkshopPreferences.self, from: JSONEncoder().encode(defaults))
        precondition(restoredDefaults == defaults && restoredDefaults.defaultGenerations?["computer-a"]?.model == "new-default")
        precondition(generationDefaults.choice.permission == .auto, "Generation defaults must not increase permissions")
        let supportedModels = [WorkshopModel(id: "fixture-vision", name: "Fixture", description: "", isDefault: true, supportsImages: true,
            serviceTiers: [WorkshopSpeed(id: "priority", name: "Priority", description: "")],
            reasoningEfforts: [WorkshopReasoningEffort(id: "high", description: "")], defaultReasoningEffort: "high")]
        precondition(generationDefaults.validationError(models: supportedModels) == nil)
        precondition(WorkshopGenerationDefaults(model: "missing").validationError(models: supportedModels) != nil)
        precondition(WorkshopGenerationDefaults(serviceTier: "unavailable").validationError(models: supportedModels) != nil)
        precondition(WorkshopGenerationDefaults(reasoningEffort: "ultra").validationError(models: supportedModels) != nil)
        precondition(WorkshopGenerationDefaults().validationError(models: []) == nil)
        defaults.recordChoice(overridden, agentID: "computer-a", thread: nil, applicationID: "parallel")
        defaults.recordChoice(generationDefaults.choice, agentID: "computer-a", thread: "another-created", applicationID: "parallel", resolvingNew: true)
        precondition(defaults.choice(agentID: "computer-a", thread: nil, applicationID: "parallel") == overridden,
                     "Resolving another conversation must not discard a newer draft override")
        print("PASS: per-computer defaults, existing-session isolation, explicit overrides, promotion, persistence and supported model options")
        var withImages = original
        withImages.model = "fixture-vision"
        withImages.permission = WorkshopPermission.auto.rawValue
        withImages.imageIds = [UUID().uuidString]
        withImages.serviceTier = "priority"
        withImages.reasoningEffort = "high"
        let roundTrip = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(withImages))
        precondition(roundTrip.parameters["model"] as? String == "fixture-vision")
        precondition(roundTrip.parameters["permission"] as? String == "auto")
        precondition(roundTrip.parameters["imageIds"] as? [String] == withImages.imageIds)
        precondition(roundTrip.parameters["serviceTier"] as? String == "priority", "Retries must preserve the submitted speed")
        precondition(roundTrip.parameters["reasoningEffort"] as? String == "high", "A retry must use its originally submitted Intelligence")
        let reasoningModel = try JSONDecoder().decode(WorkshopModel.self, from: Data(#"{"id":"model","name":"Model","description":"Test","isDefault":true,"supportsImages":true,"serviceTiers":[],"defaultReasoningEffort":"low","reasoningEfforts":[{"id":"high","description":"Deep"},{"id":"low","description":"Quick"},{"id":"future-effort","description":"Future"}]}"#.utf8))
        precondition(reasoningModel.reasoningEfforts.map(\.id) == ["high", "low", "future-effort"])
        precondition(reasoningModel.reasoningEfforts.last?.title == "future-effort" && reasoningModel.defaultReasoningEffort == "low")
        precondition(reasoningModel.reasoningEfforts.first?.title == "High")
        precondition(reasoningModel.reasoningEfforts.first?.detail == "投入更多推理，适合复杂任务。")
        precondition(reasoningModel.reasoningEfforts.last?.detail == "Future")
        var reasoningChoice = WorkshopChoice(); reasoningChoice.reasoningEffort = "high"
        let restoredReasoningChoice = try JSONDecoder().decode(WorkshopChoice.self, from: JSONEncoder().encode(reasoningChoice))
        precondition(restoredReasoningChoice == reasoningChoice)
        precondition(WorkshopSpeed.standard.id == "default", "Standard must clear a previous priority override")
        let followup = try JSONDecoder().decode(WorkshopFollowupReply.self, from: Data("""
            {"id":"queued-message","message":"Focus on iOS","imageIds":[],"state":"queued","revision":2,"detail":null}
            """.utf8))
        precondition(followup.status.editable && followup.status.revision == 2)
        precondition(followup.entry.id == followup.id && followup.entry.kind == "followup" && followup.entry.state == "queued")
        let steered = WorkshopFollowupState(id: followup.id, state: "steered", revision: 3, imageIds: [])
        precondition(!steered.editable, "Accepted steering must not offer edit or cancel")
        var statuses = WorkshopFollowupState.merging([steered], into: [followup.status])
        precondition(statuses == [steered])
        statuses = WorkshopFollowupState.merging([followup.status], into: statuses)
        precondition(statuses == [steered], "A late queued snapshot or queue RPC reply must not undo accepted steering")
        for state in ["queued", "paused", "steering", "unknown"] {
            let stale = WorkshopFollowupState(id: steered.id, state: state, revision: steered.revision, imageIds: ["stale-image"])
            precondition(WorkshopFollowupState.merging([stale], into: statuses) == [steered],
                "A same-revision pre-acknowledgement state cannot overwrite steered: " + state)
        }
        precondition(WorkshopFollowupState.merging([], into: statuses) == [steered],
            "An older snapshot must not erase a request acknowledgement")
        let paused = WorkshopFollowupState(id: steered.id, state: "paused", revision: 4, imageIds: [])
        precondition(WorkshopFollowupState.merging([paused], into: statuses) == [paused], "Newer revisions remain authoritative")
        let steering = WorkshopFollowupState(id: paused.id, state: "steering", revision: 4, imageIds: [])
        precondition(WorkshopFollowupState.merging([paused], into: [steering]) == [paused],
            "A rejected steer must still be allowed to return to paused within its revision")
        let another = WorkshopFollowupState(id: "another-message", state: "queued", revision: 0, imageIds: [])
        precondition(WorkshopFollowupState.merging([another, followup.status], into: statuses) == [steered, another])
        let queued = WorkshopQueuedSend(id: "stable-message", operationId: "original-operation", message: "Hello", imageIds: ["image"], reasoningEffort: "high")
        let queuedRetry = try JSONDecoder().decode(WorkshopQueuedSend.self, from: JSONEncoder().encode(queued))
        precondition(queuedRetry.parameters["requestId"] as? String == "stable-message")
        precondition(queuedRetry.parameters["operationId"] as? String == "original-operation")
        precondition(queuedRetry.parameters["reasoningEffort"] as? String == "high")
        precondition(queuedRetry.entry.role == "user" && queuedRetry.entry.state == "pending")
        var planChoice = WorkshopChoice()
        planChoice.collaborationMode = .plan
        let restoredPlanChoice = try JSONDecoder().decode(WorkshopChoice.self, from: JSONEncoder().encode(planChoice))
        precondition(restoredPlanChoice.collaborationMode == .plan)
        var planReceipt = WorkshopReceipt(id: "plan", agentId: "agent", applicationId: "app", originalThreadId: nil,
            title: "Plan", message: "Plan", createdAt: .now, state: "pending")
        planReceipt.collaborationMode = .plan
        let restoredPlanReceipt = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(planReceipt))
        precondition(restoredPlanReceipt.parameters["collaborationMode"] as? String == "plan", "Retries must preserve the sent mode")
        var planQueued = queued
        planQueued.collaborationMode = .default
        let restoredPlanQueued = try JSONDecoder().decode(WorkshopQueuedSend.self, from: JSONEncoder().encode(planQueued))
        precondition(restoredPlanQueued.parameters["collaborationMode"] as? String == "default", "Queued messages must explicitly reset Plan when disabled")
        try messageDelivery()
        predictions()
        try planImplementation()
        print("PASS: immediate new-session listing, catalog reconciliation, activity ordering, unread expiry, stable request identity and composer predictions")
    }
}
