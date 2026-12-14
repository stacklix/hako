import Foundation

@main struct WorkshopTranscriptTests {
    static func entry(_ id: String, _ text: String, kind: String = "item", role: String = "assistant", state: String = "") -> WorkshopEntry {
        WorkshopEntry(kind: kind, id: id, text: text, role: role, state: state, truncated: false)
    }

    static func main() async throws {
        do {
            let turnID = "steered-plan-round"
            let operation = WorkshopOperation(id: "operation", applicationId: "app", threadId: "thread", turnId: turnID,
                state: "running", message: nil, startedAt: 100)
            let plan = WorkshopEntry(kind: "plan", id: "plan-" + turnID, text: "", role: "", state: "", truncated: false,
                turnId: turnID, plan: [WorkshopPlanStep(step: "继续执行", status: "inProgress")])
            let cachedTurn = WorkshopTurn(id: turnID, state: "completed", startedAt: 100, completedAt: 150, durationMs: nil)
            let cachedReply = WorkshopEntry(kind: "item", id: "reply", text: "先前的回复", role: "assistant", state: "completed",
                truncated: false, turnId: turnID, turn: cachedTurn)
            let queued = WorkshopEntry(kind: "followup", id: "steer", text: "补充要求", role: "user", state: "queued", truncated: false)
            var entries = [plan, cachedReply, queued]
            var streamText: [String: String] = [:]
            let acknowledgement = WorkshopEntry(kind: "followup", id: queued.id, text: queued.text, role: "user", state: "steered", truncated: false)
            WorkshopTranscriptMerge.apply(acknowledgement, entries: &entries, streamText: &streamText)
            precondition(WorkshopExecutionPlan.active(in: entries, operation: operation)?.id == plan.id,
                "Accepting Steer cannot clear the active plan because an older message carries a completed turn snapshot")
            let canonical = WorkshopEntry(kind: "item", id: queued.id, text: queued.text, role: "user", state: "completed",
                truncated: false, turnId: turnID)
            entries = WorkshopTranscriptMerge.history(entries, page: [cachedReply, canonical])
            precondition(WorkshopExecutionPlan.active(in: entries, operation: operation)?.id == plan.id,
                "Canonical history reconciliation after Steer must retain the same active plan")
            let terminal = WorkshopEntry(kind: "turn", id: "turn-" + turnID, text: "", role: "", state: "", truncated: false,
                turnId: turnID, turn: cachedTurn)
            WorkshopTranscriptMerge.apply(terminal, entries: &entries, streamText: &streamText)
            precondition(WorkshopExecutionPlan.active(in: entries, operation: operation) == nil,
                "The real native turn completion must still remove the floating plan")
        }
        do {
            let plan = WorkshopExecutionPlan.Position(id: "latest-plan", contentTop: 160)
            var previous: WorkshopTranscriptGeometry?
            var previousFollowing: ConversationScrollFollowing.Layout?
            for (top, floats) in [(159.0, false), (160.0, true), (600.0, true), (159.0, false),
                                  (160.0, true), (600.0, true), (159.0, false)] {
                let geometry = WorkshopTranscriptGeometry(contentHeight: 10000, viewportHeight: 400,
                    visibleTop: top, visibleBottom: top + 400)
                let following = ConversationScrollFollowing.Layout(contentHeight: geometry.contentHeight,
                    viewportHeight: geometry.viewportHeight, visibleBottom: geometry.visibleBottom)
                if let previous, let previousFollowing {
                    precondition(following == previousFollowing && geometry != previous,
                        "Repeated scroll offsets must reach the view even when all scroll-following flags stay unchanged")
                }
                precondition(WorkshopExecutionPlan.shouldFloat(cardTop: plan.top(for: "latest-plan"),
                    visibleTop: geometry.visibleTop, cardIndex: 1, firstVisibleIndex: nil, cardVisible: false) == floats,
                    "A retained plan must pin and unpin on every pass, including while its lazy row has no new geometry")
                previous = geometry
                previousFollowing = following
            }
        }
        do {
            // Native history can place a long command at its completion point,
            // after the final reply emitted while that command was still open.
            func timed(_ id: String, _ start: Int64, kind: String = "item", role: String = "assistant",
                       turn: String = "started-order", end: Int64? = nil) -> WorkshopEntry {
                WorkshopEntry(kind: kind, id: id, text: id, role: role, state: "completed", truncated: false,
                    turnId: turn, startedAtMs: start, completedAtMs: end)
            }
            let prompt = timed("order-prompt", 100, role: "user")
            let progress = timed("order-progress", 110)
            let command = timed("order-command", 120, kind: "commandExecution", role: "", end: 180)
            let final = timed("order-final", 150, end: 160)
            let boundary = WorkshopEntry(kind: "turn", id: "order-boundary", text: "", role: "", state: "completed",
                truncated: false, turnId: "started-order")
            let next = timed("order-next", 50, role: "user", turn: "next-order")
            let completionOrder = [prompt, progress, final, command, boundary, next]
            let expected = [prompt, progress, command, final, boundary, next]
            precondition(WorkshopTranscriptOrder.ordered(completionOrder) == expected,
                "A command started before the final reply must remain before it even when it completes later")
            precondition(WorkshopTranscriptOrder.ordered(expected) == expected,
                "Normalizing a transcript twice must be stable and must never sort across turns")

            let live = [prompt, progress, command, final, boundary, next]
            let reconciled = WorkshopTranscriptMerge.history(live, page: [progress, final, command])
            precondition(reconciled == expected,
                "Completion-ordered history must not corrupt the correct start order already received live")
            precondition(WorkshopTranscriptMerge.history(reconciled, page: [progress, final, command]) == expected,
                "Replaying the same completion-ordered page must not move or duplicate the command")
            let cachedGap = WorkshopTranscriptMerge.history([prompt, progress, final, boundary, next], page: [final, command])
            precondition(cachedGap == expected,
                "A page overlapping the final reply must place the recovered command by its start time")

            let newestPage = WorkshopTranscriptMerge.history([], page: [final, command])
            precondition(newestPage == [command, final], "A cold latest page must not first display completion order")
            let olderPage = WorkshopTranscriptMerge.history(newestPage, page: [prompt, progress], older: true)
            precondition(olderPage == Array(expected.prefix(4)),
                "An older disjoint page and a later completion-ordered page must form the same start timeline")
            let paged = WorkshopTranscriptMerge.history(olderPage, page: completionOrder)
            precondition(paged == expected, "Receiving all pages later must preserve the recovered timeline")

            var late = [prompt, progress, final, boundary, next]
            var text: [String: String] = [:]
            WorkshopTranscriptMerge.apply(command, entries: &late, streamText: &text)
            precondition(late == expected,
                "A late completed tool event must precede the later-started final reply without crossing the next turn")
            WorkshopTranscriptMerge.apply(command, entries: &late, streamText: &text)
            precondition(late == expected, "A repeated tool completion must update its existing position")
            let presentation = WorkshopTranscriptPresentation(entries: completionOrder, followups: [])
            precondition(presentation.history.map(\.id) == expected.filter { $0.kind != "turn" }.map(\.id),
                "Direct cached presentation must use the same timeline as live and history reconciliation")
        }
        do {
            func timed(_ id: String, _ start: Int64, kind: String = "item", role: String = "assistant",
                       turn: String? = "anchored-order") -> WorkshopEntry {
                WorkshopEntry(kind: kind, id: id, text: id, role: role, state: "", truncated: false,
                    turnId: turn, startedAtMs: start)
            }
            let late = timed("anchor-late", 300)
            let equalFirst = timed("anchor-equal-first", 200)
            let early = timed("anchor-early", 100, kind: "commandExecution", role: "")
            let equalSecond = timed("anchor-equal-second", 200)
            let file = timed("anchor-file", 250, kind: "fileChange", role: "")
            let notice = timed("anchor-notice", 1, kind: "notice", role: "")
            let noTime = WorkshopEntry(kind: "item", id: "anchor-no-time", text: "without timing", role: "assistant",
                state: "", truncated: false, turnId: "anchored-order")
            let otherTurn = timed("anchor-other-turn", 1, turn: "another-turn")
            let queued = WorkshopEntry(kind: "followup", id: "anchor-queued", text: "next question", role: "user",
                state: "queued", truncated: false, turnId: "anchored-order", startedAtMs: 1)
            let noTurn = timed("anchor-no-turn", 1, turn: nil)
            let plan = timed("anchor-plan", 1, kind: "plan", role: "")
            let subagents = timed("anchor-subagents", 1, kind: "subagents", role: "")
            let boundary = timed("anchor-turn", 1, kind: "turn", role: "")
            let raw = [late, notice, noTime, equalFirst, otherTurn, queued, early, plan, equalSecond, subagents, file, noTurn, boundary]
            let expected = [early, notice, noTime, equalFirst, otherTurn, queued, equalSecond, plan, file, subagents, late, noTurn, boundary]
            let ordered = WorkshopTranscriptOrder.ordered(raw)
            precondition(ordered == expected,
                "Only timed timeline slots within the same turn may move; equal times retain their original order")
            precondition(WorkshopTranscriptOrder.ordered(ordered) == ordered,
                "Unknown timestamps and non-timeline anchors must not make repeated normalization oscillate")
            let presentation = WorkshopTranscriptPresentation(entries: raw, followups: [])
            precondition(presentation.queued == [queued], "Timestamp normalization must not consume a real queued request")
            precondition(presentation.history.first?.id == early.id && !presentation.history.contains { $0.id == queued.id })
        }
        do {
            let question = entry("question", "请选择 App Group")
            var queued = entry("answer-request", "group.me.stackli.hako 可以吗", kind: "followup", role: "user", state: "queued")
            queued.questionId = question.id
            let reply = entry("reply", "可以，推荐使用这个 App Group")
            let tool = entry("tool", "修改配置", kind: "fileChange", role: "")
            let accepted = WorkshopFollowupState(id: queued.id, state: "steered", revision: 1, imageIds: [])
            let cached = [question, reply, tool, queued]
            let unresolved = WorkshopTranscriptMerge.unresolvedSteers(in: cached, followups: [accepted])
            precondition(unresolved == [queued.id])
            precondition(WorkshopTranscriptMerge.missingCanonicalUsers(unresolved, in: [reply, tool]),
                "Overlapping a cached tool cannot stop paging before the accepted answer's canonical item")
            var refresh = WorkshopHistoryRefresh()
            refresh.request()
            let refreshRevision = refresh.revision
            let laggingHistory = WorkshopTranscriptMerge.history(cached, page: [reply, tool])
            refresh.complete(refreshRevision,
                missingCanonicalUsers: WorkshopTranscriptMerge.missingCanonicalUsers(unresolved, in: laggingHistory))
            precondition(refresh.pending,
                "A successful but lagging history read must keep reconciliation pending until the accepted user item arrives")
            precondition(WorkshopTranscriptMerge.unresolvedSteers(in: cached, followups: []).isEmpty,
                "An actually queued answer must not force history reads or be treated as consumed")
            let canonical = WorkshopEntry(kind: "item", id: queued.id, text: queued.text, role: "user", state: "", truncated: false,
                questionId: queued.questionId, turnId: "active-turn")
            let page = [canonical, reply, tool]
            precondition(!WorkshopTranscriptMerge.missingCanonicalUsers(unresolved, in: page))
            let merged = WorkshopTranscriptMerge.history(cached, page: page)
            precondition(merged.map(\.id) == [question.id, canonical.id, reply.id, tool.id],
                "The consumed question answer must precede its response and subsequent tools")
            let layout = WorkshopTranscriptPresentation(entries: merged, followups: [accepted])
            precondition(layout.queued.isEmpty && layout.history[1].questionId == question.id,
                "Canonical reconciliation must remove the stale Queued row without losing the question link")
            precondition(WorkshopTranscriptMerge.unresolvedSteers(in: merged, followups: [accepted]).isEmpty,
                "A reconciled answer must not keep triggering history pagination")
            refresh.complete(refreshRevision,
                missingCanonicalUsers: WorkshopTranscriptMerge.missingCanonicalUsers(unresolved, in: merged))
            precondition(!refresh.pending, "Canonical user reconciliation must release the same live stream to continue")
            precondition(WorkshopTranscriptMerge.history(merged, page: page) == merged,
                "Replaying the canonical page must preserve the corrected order")
            // Followup summaries can arrive ahead of their paged queue receipt.
            let beforeReceipt = WorkshopTranscriptMerge.unresolvedSteers(in: [question, reply, tool], followups: [accepted])
            precondition(!unresolved.subtracting(beforeReceipt).isEmpty,
                "A late receipt must request reconciliation even when its accepted state was already known")
            precondition(!WorkshopWatchStep.continueStreaming(needsHistoryRefresh: true,
                operationFinished: false, waitingForPrediction: false),
                "An active stream must yield for accepted-answer history, without waiting for the turn to finish")
            precondition(WorkshopWatchStep.next(operationId: "live", observedTerminal: nil,
                needsRecovery: true, busy: false) == .synchronize)
            precondition(WorkshopWatchStep.continueStreaming(needsHistoryRefresh: false,
                operationFinished: false, waitingForPrediction: false),
                "After reconciliation the same live operation must resume streaming")
            precondition(!WorkshopWatchStep.continueStreaming(needsHistoryRefresh: true,
                operationFinished: true, waitingForPrediction: true),
                "Prediction waiting must not starve a pending history refresh")
            precondition(!WorkshopWatchStep.continueStreaming(needsHistoryRefresh: false,
                operationFinished: true, waitingForPrediction: false))
            precondition(WorkshopWatchStep.continueStreaming(needsHistoryRefresh: false,
                operationFinished: true, waitingForPrediction: true))
        }
        do {
            let id = UUID().uuidString
            let parent = UUID().uuidString
            func session(_ state: String, id: String = id, parent: String? = parent) -> WorkshopSession {
                WorkshopSession(id: id, title: "侧聊", applicationId: "app", cwd: "/project", preview: "",
                    updatedAt: 1, state: state, operationId: nil, parentThreadId: parent)
            }
            let sidechat = session("completed")
            precondition(sidechat.canDeleteSidechat)
            for state in ["starting", "running", "waiting", "stopping", "finishing", "queued", "paused", "steering"] {
                precondition(!session(state).canDeleteSidechat, "Active or queued sidechats cannot be deleted")
            }
            precondition(session("failed").canDeleteSidechat)
            precondition(!session("completed", parent: nil).canDeleteSidechat, "Main sessions cannot use sidechat deletion")
            precondition(!session("completed", id: "pending-request").canDeleteSidechat, "Unconfirmed sidechat creation cannot be deleted")
        }
        do {
            let activity = WorkshopAgentActivity(agentId: "child", name: "Pascal", action: "started", task: "检查", state: "running", summary: "")
            let first = WorkshopEntry(kind: "subagents", id: "start", text: "", role: "", state: "", truncated: false, turnId: "round", agents: [activity])
            var update = first; update.agents?[0].state = "completed"
            var entries: [WorkshopEntry] = [], stream: [String: String] = [:]
            WorkshopTranscriptMerge.apply([first, update], entries: &entries, streamText: &stream)
            precondition(entries.count == 1 && entries[0].agents?[0].state == "completed")
            let history = WorkshopTranscriptPresentation(entries: entries, followups: []).history
            precondition(history.count == 1 && history[0].id == "agents-round" && history[0].kind == "subagentGroup")
            var later = first; later.turnId = "other-round"
            precondition(WorkshopTranscriptPresentation(entries: [first, later], followups: []).history.count == 2)
            let terminal = WorkshopEntry(kind: "turn", id: "turn-round", text: "", role: "", state: "", truncated: false,
                turnId: "round", turn: WorkshopTurn(id: "round", state: "completed", startedAt: 100, completedAt: 110, durationMs: 10000))
            let queued = entry("queued", "后续问题", kind: "followup", role: "user", state: "queued")
            let merged = WorkshopTranscriptMerge.history([queued, first], page: [update, terminal])
            precondition(merged.contains { $0.id == first.id && $0.agents?[0].state == "completed" },
                "History merging must retain raw child task records instead of a display anchor")
            precondition(merged.contains(terminal) && merged.last?.id == queued.id,
                "Moving queued messages must preserve native terminal metadata")
            precondition(!merged.contains { $0.kind == "subagentGroup" })
            precondition(WorkshopAgentGroup.groups(in: merged).first?.completedCount == 1)
            var withFollowup = merged
            WorkshopTranscriptMerge.apply(queued, entries: &withFollowup, streamText: &stream)
            precondition(withFollowup.contains(terminal) && withFollowup.contains { $0.agents != nil },
                "Queue updates must not strip subagents or turn markers")
            let replayed = WorkshopTranscriptMerge.history(withFollowup, page: [update, terminal])
            let cards = WorkshopTranscriptPresentation(entries: replayed, followups: []).history.filter { $0.kind == "subagentGroup" }
            precondition(cards.count == 1 && cards[0].id == "agents-round", "Repeated synchronization produces one child task card")
        }
        do {
            var planEntries: [WorkshopEntry] = []
            var planStream: [String: String] = [:]
            var plan = entry("plan-round", "", kind: "plan", role: "")
            plan.turnId = "round"
            plan.plan = [WorkshopPlanStep(step: "测试", status: "inProgress")]
            WorkshopTranscriptMerge.apply(plan, entries: &planEntries, streamText: &planStream)
            plan.plan = [WorkshopPlanStep(step: "测试", status: "completed")]
            WorkshopTranscriptMerge.apply(plan, entries: &planEntries, streamText: &planStream)
            precondition(planEntries.count == 1 && planEntries[0].plan?[0].status == "completed", "Plan updates must refresh their original row")
            plan.plan = []
            WorkshopTranscriptMerge.apply(plan, entries: &planEntries, streamText: &planStream)
            precondition(WorkshopTranscriptPresentation(entries: planEntries, followups: []).history.isEmpty, "Cleared plans must not leave empty rows")
        }
        do {
        var timedEntries: [WorkshopEntry] = []
        var timedStream: [String: String] = [:]
        let started = WorkshopEntry(kind: "item", id: "timed", text: "", role: "assistant", state: "", truncated: false,
            turnId: "turn", startedAtMs: 1_800_000_000_125)
        let delta = WorkshopEntry(kind: "delta", id: "timed", text: "Reply", role: "assistant", state: "", truncated: false, turnId: "turn")
        let completed = WorkshopEntry(kind: "item", id: "timed", text: "Reply", role: "assistant", state: "", truncated: false,
            turnId: "turn", completedAtMs: 1_800_000_028_875)
        WorkshopTranscriptMerge.apply([started, delta, completed], entries: &timedEntries, streamText: &timedStream)
        precondition(timedEntries[0].text == "Reply" && timedEntries[0].startedAtMs == started.startedAtMs &&
            timedEntries[0].completedAtMs == completed.completedAtMs, "Start/delta/completion must retain both time boundaries")
        let replay = WorkshopEntry(kind: "item", id: "timed", text: "", role: "assistant", state: "", truncated: false, turnId: "turn")
        WorkshopTranscriptMerge.apply(replay, entries: &timedEntries, streamText: &timedStream)
        precondition(timedEntries[0].text == "Reply" && timedEntries[0].elapsedText(at: .distantFuture, running: false) == "28 秒")
        let historical = WorkshopEntry(kind: "item", id: "timed", text: "Rep", role: "assistant", state: "", truncated: false, turnId: "turn")
        let mergedTiming = WorkshopTranscriptMerge.history(timedEntries, page: [historical])
        precondition(mergedTiming == timedEntries, "Lagging history must not erase live text or native timestamps")
        let timedCache = WorkshopTranscript(key: .init(agentId: "a", applicationId: "p", threadId: "t"),
            entries: timedEntries, artifacts: [], followups: [], historyCursor: nil, operationId: nil,
            eventCursor: 3, streamText: timedStream, savedAt: .now)
        let restoredTiming = try JSONDecoder().decode(WorkshopTranscript.self, from: timedCache.encodedForCache()!)
        precondition(restoredTiming.entries == timedEntries, "Returning to a cached conversation must preserve timing")
        }
        do {
            let questions = [WorkshopAsyncQuestion(title: "保留原有配置？", options: ["保留", "重置"])]
            let cached = WorkshopEntry(kind: "item", id: "first-observed-start", text: "Hello cached reply", role: "assistant",
                state: "", truncated: false, questions: questions, questionId: "first-observed-question",
                turnId: "first-observed-round", startedAtMs: 100)
            let historical = WorkshopEntry(kind: "item", id: cached.id, text: "Hello", role: "assistant", state: "",
                truncated: false, turnId: cached.turnId, startedAtMs: 130)
            let history = WorkshopTranscriptMerge.history([cached], page: [historical])
            precondition(history.count == 1 && history[0].text == cached.text && history[0].startedAtMs == 100,
                "A shorter history snapshot must preserve both the longer cached reply and its first observed start")
            precondition(history[0].questions == questions && history[0].questionId == cached.questionId,
                "Protecting a longer cached reply must also retain its existing question metadata when short history omits it")

            let replay = WorkshopEntry(kind: "delta", id: cached.id, text: "Hello", role: "assistant", state: "",
                truncated: false, turnId: cached.turnId, startedAtMs: 130)
            var entries = [cached], stream: [String: String] = [:]
            WorkshopTranscriptMerge.apply(replay, entries: &entries, streamText: &stream)
            precondition(entries.count == 1 && entries[0].text == cached.text && entries[0].startedAtMs == 100,
                "A short delta replay catching up to cached text must not replace the first observed start with a later one")

            let first = WorkshopEntry(kind: "delta", id: "batched-start", text: "Hel", role: "assistant", state: "",
                truncated: false, turnId: "batched-round", startedAtMs: 100)
            let second = WorkshopEntry(kind: "delta", id: first.id, text: "lo", role: "assistant", state: "",
                truncated: false, turnId: first.turnId, startedAtMs: 130)
            var batched: [WorkshopEntry] = [], batchedStream: [String: String] = [:]
            WorkshopTranscriptMerge.apply([first, second], entries: &batched, streamText: &batchedStream)
            precondition(batched.count == 1 && batched[0].text == "Hello" && batched[0].startedAtMs == 100 &&
                batchedStream[first.id] == "Hello",
                "Combining adjacent deltas must concatenate text while retaining the first fragment's observed start")
        }
        let context = WorkshopContextUsage(usedTokens: 67200, modelContextWindow: 160000, updatedAt: 1800000000000)
        var contextSnapshot = WorkshopTranscript(key: WorkshopTranscriptKey(agentId: "agent", applicationId: "app", threadId: "thread"),
            entries: [], artifacts: [], followups: [], historyCursor: nil, operationId: nil, eventCursor: 0, streamText: [:], savedAt: .now)
        let previousContextSnapshot = contextSnapshot
        contextSnapshot.contextUsage = context
        precondition(!contextSnapshot.hasSameContent(as: previousContextSnapshot), "Context-only updates must be saved")
        let contextCache = try JSONDecoder().decode(WorkshopTranscript.self, from: contextSnapshot.encodedForCache()!)
        precondition(contextCache.contextUsage == context, "Offline transcript lost the latest context statistics")
        let pendingRequest = WorkshopReceipt(id: "local-first", agentId: "agent", applicationId: "app", originalThreadId: "thread",
            threadId: "thread", title: "Session", message: "立即显示", createdAt: .now, state: "pending", imageIds: ["photo"])
        var optimisticEntries = [pendingRequest.entry]
        var optimisticStream: [String: String] = [:]
        let acceptedRequest = entry("local-first", "立即显示\n[图片 × 1]", role: "user", state: "sent")
        WorkshopTranscriptMerge.apply(acceptedRequest, entries: &optimisticEntries, streamText: &optimisticStream)
        optimisticEntries = WorkshopTranscriptMerge.history(optimisticEntries, page: [acceptedRequest])
        precondition(optimisticEntries == [acceptedRequest], "Live acknowledgement and history must replace the optimistic message by request ID")
        let questionEntry = WorkshopEntry(kind: "item", id: "async-card", text: "请选择升级方式", role: "assistant", state: "", truncated: false,
            questions: [WorkshopAsyncQuestion(title: "如何升级？", options: ["同步升级"])])
        var questionEntries: [WorkshopEntry] = []
        var questionStream: [String: String] = [:]
        WorkshopTranscriptMerge.apply(questionEntry, entries: &questionEntries, streamText: &questionStream)
        precondition(questionEntries.first?.questions?.first?.options == ["同步升级"])
        let answerEntry = WorkshopEntry(kind: "followup", id: "answer-request", text: "同步升级", role: "user", state: "queued", truncated: false, questionId: "async-card")
        let answering = WorkshopTranscriptPresentation(entries: [questionEntry, answerEntry], followups: [WorkshopFollowupState(id: "answer-request", state: "steered", revision: 1, imageIds: [])])
        precondition(answering.history.last?.questionId == "async-card" && answering.history.last?.state == "steered")
        let questionCache = try! JSONEncoder().encode([questionEntry, answerEntry])
        let restoredQuestions = try! JSONDecoder().decode([WorkshopEntry].self, from: questionCache)
        precondition(restoredQuestions == [questionEntry, answerEntry])

        precondition(WorkshopWatchStep.next(operationId: "done", observedTerminal: "done", needsRecovery: true, busy: false) == .synchronize,
            "A connection failure after a completed turn must still reconnect")
        precondition(WorkshopWatchStep.next(operationId: "cached", observedTerminal: "cached", needsRecovery: true, busy: false) == .synchronize,
            "Unconfirmed cached operation state must be rechecked to unlock the composer")
        precondition(WorkshopWatchStep.next(operationId: nil, observedTerminal: nil, needsRecovery: true, busy: false) == .synchronize)
        precondition(WorkshopWatchStep.next(operationId: "live", observedTerminal: "previous", needsRecovery: false, busy: false) == .poll("live"))
        precondition(WorkshopWatchStep.next(operationId: "done", observedTerminal: "done", needsRecovery: false, busy: false) == .idle)
        precondition(WorkshopWatchStep.next(operationId: "live", observedTerminal: nil, needsRecovery: true, busy: true) == .idle)
        precondition(WorkshopWatchStep.delayMilliseconds(hasMoreEvents: true, failures: 0) == 30)
        precondition(WorkshopWatchStep.delayMilliseconds(hasMoreEvents: true, failures: 1) == 3000,
            "Buffered pages must not trigger a 30ms reconnect loop while disconnected")
        precondition(WorkshopWatchStep.delayMilliseconds(hasMoreEvents: false, failures: 1) == 3000)
        precondition(WorkshopWatchStep.delayMilliseconds(hasMoreEvents: true, failures: 20) == 15000)
        let staleNotice = WorkshopEntry(kind: "notice", id: "error-recovered", text: "Unknown old result", role: "", state: "", truncated: false)
        let otherNotice = WorkshopEntry(kind: "notice", id: "error-other", text: "Still unknown", role: "", state: "", truncated: false)
        let compacting = WorkshopEntry(kind: "notice", id: "recovered", text: "正在压缩上下文…", role: "", state: "", truncated: false)
        let compacted = WorkshopEntry(kind: "notice", id: "recovered-completed", text: "上下文压缩已完成。", role: "", state: "", truncated: false)
        for state in ["completed", "interrupted", "failed"] {
            precondition(WorkshopTranscriptMerge.withoutRecoveredNotices([staleNotice, otherNotice], operationId: "recovered", state: state, followups: []) == [otherNotice])
            precondition(WorkshopTranscriptMerge.withoutRecoveredNotices([compacting, compacted, otherNotice], operationId: "recovered", state: state, followups: []) == [compacted, otherNotice],
                "Finishing an operation must clear its progress notice while preserving the completion and unrelated notices")
        }
        for state in ["running", "queued", "unknown"] {
            precondition(WorkshopTranscriptMerge.withoutRecoveredNotices([compacting], operationId: "recovered", state: state, followups: []) == [compacting],
                "Progress must remain visible until the operation outcome is confirmed")
        }
        precondition(WorkshopTranscriptMerge.withoutRecoveredNotices([staleNotice], operationId: "recovered", state: "unknown", followups: []) == [staleNotice],
            "A history refresh alone cannot remove a genuinely unknown outcome")
        let generatedPicture = WorkshopEntry(kind: "imageGeneration", id: "image-output", text: "[图片 × 1]", role: "assistant", state: "completed", truncated: false)
        let imageHistory = WorkshopTranscriptMerge.history([], page: [generatedPicture])
        precondition(imageHistory == [generatedPicture], "Generated picture items must remain in canonical history")
        let restoredPicture = try! JSONDecoder().decode([WorkshopEntry].self, from: JSONEncoder().encode(imageHistory))
        precondition(restoredPicture.first?.kind == "imageGeneration" && restoredPicture.first?.id == "image-output")
        let resumeNow = Date(timeIntervalSince1970: 1000)
        precondition(WorkshopWatchStep.onEntry(lastVerifiedAt: resumeNow.addingTimeInterval(-59), now: resumeNow,
            operationId: "live", observedTerminal: nil, needsRecovery: false, busy: false) == .poll("live"),
            "Reopening a recently verified running conversation must resume incremental polling without full history synchronization")
        precondition(WorkshopWatchStep.onEntry(lastVerifiedAt: resumeNow, now: resumeNow,
            operationId: "done", observedTerminal: "done", needsRecovery: false, busy: false) == .idle,
            "An unchanged completed conversation must be immediately usable on a quick return")
        for verified in [Date?.none, resumeNow.addingTimeInterval(-60), resumeNow.addingTimeInterval(1)] {
            precondition(WorkshopWatchStep.onEntry(lastVerifiedAt: verified, now: resumeNow,
                operationId: "live", observedTerminal: nil, needsRecovery: false, busy: false) == .synchronize,
                "Cold, expired or clock-adjusted conversations must verify history before trusting cached operation state")
        }
        precondition(WorkshopWatchStep.onEntry(lastVerifiedAt: resumeNow, now: resumeNow,
            operationId: "live", observedTerminal: nil, needsRecovery: true, busy: false) == .synchronize,
            "A recent timestamp must not bypass connection recovery or an uncertain send result")
        precondition(WorkshopWatchStep.onEntry(lastVerifiedAt: nil, now: resumeNow,
            operationId: "live", observedTerminal: nil, needsRecovery: true, busy: true) == .idle,
            "Reentry must not start overlapping reads while a send or synchronization is already running")
        func session(_ time: Int64, state: String = "running", operation: String = "live", completion: String? = nil) -> WorkshopSession {
            WorkshopSession(id: "thread", title: "Session", applicationId: "app", cwd: "project", preview: "Reply",
                updatedAt: time, state: state, operationId: operation, completionId: completion, lastSentAt: time)
        }
        let catalogBefore = session(1)
        precondition(!WorkshopWatchStep.catalogNeedsSynchronization(previous: catalogBefore, current: session(2),
            operationId: "live", operationActive: true, completionId: nil),
            "Updates from the same live worker can be read from the saved event cursor")
        precondition(WorkshopWatchStep.catalogNeedsSynchronization(previous: catalogBefore, current: session(2, operation: "other"),
            operationId: "live", operationActive: true, completionId: nil), "A different worker must force history reconciliation")
        let finishedCatalog = session(2, state: "completed", completion: "turn-two")
        precondition(!WorkshopWatchStep.catalogNeedsSynchronization(previous: catalogBefore, current: finishedCatalog,
            operationId: "live", operationActive: false, completionId: "turn-two"),
            "A completion already read inside the conversation must not cause another full sync on return")
        precondition(WorkshopWatchStep.catalogNeedsSynchronization(previous: catalogBefore, current: finishedCatalog,
            operationId: "live", operationActive: false, completionId: "turn-one"),
            "A completion received while away must be reconciled before reusing the conversation")
        precondition(WorkshopWatchStep.catalogNeedsSynchronization(previous: catalogBefore,
            current: session(2, state: "completed", operation: "new-worker", completion: "turn-two"),
            operationId: "live", operationActive: false, completionId: "turn-two"),
            "A changed worker cannot be ignored even when the last completion is unchanged")
        var scrolling = ConversationScrollFollowing()
        precondition(scrolling.shouldFollowUpdates, "Opening a conversation must follow its first asynchronously laid-out messages")
        scrolling.observe(nearBottom: false)
        precondition(scrolling.followsBottom, "A growing reply must not disable its own bottom anchor")
        precondition(scrolling.shouldFollowUpdates, "Initial estimated geometry must not disable the persistent bottom target")
        scrolling.observe(nearBottom: true)
        scrolling.beginInteraction()
        precondition(!scrolling.shouldFollowUpdates, "Streaming updates must not interrupt a user's scroll gesture")
        scrolling.endInteraction(atBottom: true)
        precondition(scrolling.followsBottom, "Touching a list at the bottom must not permanently disable following")
        scrolling.beginInteraction(); scrolling.observe(nearBottom: false); scrolling.endInteraction(atBottom: false)
        precondition(!scrolling.followsBottom, "Reading older messages must suspend following")
        precondition(!scrolling.shouldFollowUpdates)
        scrolling.observe(nearBottom: false)
        precondition(!scrolling.followsBottom)
        scrolling.beginInteraction(); scrolling.observe(nearBottom: true); scrolling.endInteraction(atBottom: true)
        precondition(scrolling.followsBottom, "Returning to the bottom must restore streaming response following")
        precondition(scrolling.shouldFollowUpdates)
        var layoutFollowing = ConversationScrollFollowing()
        func layout(_ content: Double, _ viewport: Double, _ bottom: Double) -> ConversationScrollFollowing.Layout {
            .init(contentHeight: content, viewportHeight: viewport, visibleBottom: bottom)
        }
        precondition(layout(2400, 600, 1000) == layout(2400, 600, 1001),
            "Scrolling within the same bottom thresholds must not invalidate the whole transcript for every pixel")
        precondition(!layoutFollowing.observe(layout(0, 0, 0)), "Do not resolve a bottom offset before a viewport exists")
        precondition(layoutFollowing.observe(layout(2400, 600, 600)),
            "Opening cached history must correct the initial measured position without a new message revision")
        precondition(!layoutFollowing.observe(layout(2400, 600, 2400)), "Reaching the bottom must not trigger a scroll loop")
        for _ in 0..<20 {
            precondition(!layoutFollowing.presentationUpdated { _ in true },
                "A redraw or retry at the measured bottom must not issue another bottom scroll")
        }
        var elasticScroll = ConversationScrollFollowing()
        precondition(elasticScroll.observe(layout(2400, 600, 2700)))
        precondition(!elasticScroll.observe(layout(2400, 600, 2700)),
            "The same overscroll geometry must not create a correction loop")
        precondition(!elasticScroll.presentationUpdated { _ in true },
            "Rendering must not duplicate an outstanding geometry correction")
        _ = elasticScroll.observe(layout(2400, 600, 2400))
        precondition(elasticScroll.observe(layout(2400, 600, 2700)),
            "A later, separate overscroll still gets corrected")
        var readingNearBottom = ConversationScrollFollowing()
        _ = readingNearBottom.observe(layout(2400, 600, 2400))
        readingNearBottom.beginInteraction()
        _ = readingNearBottom.observe(layout(2400, 600, 2360))
        readingNearBottom.endInteraction(atBottom: false)
        precondition(!readingNearBottom.shouldFollowUpdates,
            "Reading even the last few lines must not be mistaken for returning to the bottom")
        precondition(!readingNearBottom.presentationUpdated { _ in true })
        precondition(!readingNearBottom.observe(layout(2600, 600, 2360)))
        var sendingScroll = ConversationScrollFollowing()
        _ = sendingScroll.observe(layout(9000, 600, 9000))
        sendingScroll.messageAppended("new-message")
        precondition(!sendingScroll.presentationUpdated { $0 == "old-message" },
            "A send must wait for its own rendered message before scrolling")
        precondition(!sendingScroll.observe(layout(8500, 900, 9000)),
            "Keyboard dismissal and footer removal must not scroll the stale layout while rendering")
        precondition(sendingScroll.presentationUpdated { $0 == "new-message" },
            "Render completion must release the pending send scroll")
        precondition(sendingScroll.observe(layout(8500, 900, 9500)),
            "Recover a viewport past the content even when only the offset changed")
        precondition(!sendingScroll.observe(layout(8500, 900, 8500)), "Correction must stop at the content edge")
        precondition(!sendingScroll.observe(layout(8500, 900, 8530)), "Ignore a small native scroll bounce")
        precondition(sendingScroll.observe(layout(5000, 900, 8500)),
            "Shrinking content after send must correct an old bottom offset")
        var shortScroll = ConversationScrollFollowing()
        precondition(!shortScroll.observe(layout(100, 900, 900)),
            "Short conversations must not repeatedly scroll to fill an empty viewport")
        sendingScroll.messageAppended("queued-message")
        sendingScroll.beginInteraction()
        precondition(!sendingScroll.presentationUpdated { $0 == "queued-message" },
            "A rendered send must not interrupt a new user scroll gesture")
        precondition(layoutFollowing.observe(layout(2800, 600, 2400)),
            "A late image or Markdown layout must move the bottom target even when message data is unchanged")
        precondition(!layoutFollowing.observe(layout(2800, 600, 2800)))
        precondition(layoutFollowing.observe(layout(2800, 300, 2500)),
            "A smaller viewport must keep the latest message above the keyboard")
        precondition(!layoutFollowing.observe(layout(2800, 300, 2800)))
        layoutFollowing.beginInteraction()
        precondition(!layoutFollowing.observe(layout(2800, 300, 1800)))
        precondition(!layoutFollowing.observe(layout(3200, 300, 1800)), "Layout corrections must not interrupt a drag")
        layoutFollowing.endInteraction(atBottom: false)
        precondition(!layoutFollowing.observe(layout(3600, 300, 1800)), "Late content must preserve reading older messages")
        precondition(!layoutFollowing.observe(layout(3600, 300, 1700)), "Offset changes alone must not request another scroll")
        layoutFollowing.beginInteraction()
        precondition(!layoutFollowing.observe(layout(3600, 300, 3600)))
        layoutFollowing.endInteraction(atBottom: true)
        precondition(layoutFollowing.observe(layout(4000, 300, 3600)), "Returning to the bottom must resume layout following")
        layoutFollowing = ConversationScrollFollowing()
        precondition(layoutFollowing.observe(layout(4000, 600, 1700)), "Reopening a retained conversation starts at its latest message")

        var delayedGeometry = ConversationScrollFollowing()
        _ = delayedGeometry.observe(layout(2400, 600, 2400))
        delayedGeometry.beginInteraction()
        // Idle can arrive before the geometry observer reports the drag. Its
        // own geometry must take precedence over the previous bottom reading.
        delayedGeometry.endInteraction(atBottom: false)
        _ = delayedGeometry.observe(layout(2400, 600, 1600))
        precondition(!delayedGeometry.shouldFollowUpdates)
        precondition(!delayedGeometry.presentationUpdated { _ in true },
            "A late drag geometry callback must not let the next message scroll")
        precondition(!delayedGeometry.observe(layout(2600, 600, 1600)))

        var pausedReading = ConversationScrollFollowing()
        _ = pausedReading.observe(layout(2400, 600, 2400))
        pausedReading.beginInteraction()
        _ = pausedReading.observe(layout(2400, 600, 1600))
        pausedReading.endInteraction(atBottom: false)
        for measured in [layout(1600, 600, 1600), layout(2600, 600, 1600),
                         layout(100, 900, 900), layout(2600, 300, 1600),
                         layout(2600, 600, 2900)] {
            precondition(!pausedReading.observe(measured),
                "Layout changes, short content and elastic offsets must not resume paused following")
            precondition(!pausedReading.presentationUpdated { _ in true })
            precondition(!pausedReading.shouldFollowUpdates)
        }
        pausedReading.endInteraction(atBottom: true)
        precondition(!pausedReading.shouldFollowUpdates,
            "A programmatic idle event without a user gesture must not resume following")
        pausedReading.beginInteraction()
        // The final geometry can also arrive before the observer when returning
        // to the bottom; the idle snapshot must resume following in that case.
        pausedReading.endInteraction(atBottom: true)
        _ = pausedReading.observe(layout(2600, 600, 2600))
        precondition(pausedReading.shouldFollowUpdates)
        precondition(pausedReading.observe(layout(2800, 600, 2600)),
            "User return to the bottom must restore streamed-message following")
        pausedReading.beginInteraction()
        pausedReading.endInteraction(atBottom: false)
        pausedReading.messageAppended("explicit-send")
        precondition(pausedReading.presentationUpdated { $0 == "explicit-send" },
            "Explicit local sending must retain its intentional bottom jump")
        let queuedFirst = entry("queue-one", "Next request", kind: "followup", role: "user", state: "pending")
        let queuedSecond = entry("queue-two", "Another request", kind: "followup", role: "user", state: "queued")
        let beforeQueue = entry("before-queue", "Working")
        let laterRecord = entry("later-record", "Command", kind: "commandExecution", role: "")
        let laterReply = entry("later-reply", "Still working")
        let mixed = [beforeQueue, queuedFirst, laterRecord, queuedSecond, laterReply]
        let waiting = WorkshopTranscriptPresentation(entries: mixed, followups: [])
        precondition(waiting.history.map(\.id) == [beforeQueue.id, laterRecord.id, laterReply.id])
        precondition(waiting.queued.map(\.id) == [queuedFirst.id, queuedSecond.id],
            "Queued messages must remain below newer responses and tools in their original queue order")
        let growing = WorkshopTranscriptPresentation(entries: mixed + [entry("newest", "New response")], followups: [])
        precondition(growing.history.last?.id == "newest" && growing.queued == waiting.queued,
            "Additional streamed messages must not appear after waiting messages")
        precondition(mixed[1] == queuedFirst && mixed[3] == queuedSecond,
            "Presentation must not rewrite stored chronological history")
        for state in ["queued", "paused", "steering", "unknown"] {
            let presentation = WorkshopTranscriptPresentation(entries: mixed,
                followups: [WorkshopFollowupState(id: queuedFirst.id, state: state, revision: 1, imageIds: [])])
            precondition(presentation.queued.map(\.id) == waiting.queued.map(\.id), "Unconsumed messages must stay at the bottom: " + state)
            precondition(presentation.queued.first?.state == state && presentation.queued.last == queuedSecond,
                "Pending rows must receive their current state without changing the next queued message")
        }
        for state in ["starting", "running", "waiting", "finishing", "sent", "completed", "steered"] {
            let presentation = WorkshopTranscriptPresentation(entries: mixed,
                followups: [WorkshopFollowupState(id: queuedFirst.id, state: state, revision: 2, imageIds: [])])
            precondition(presentation.queued == [queuedSecond] && presentation.history.map(\.id) ==
                [beforeQueue.id, queuedFirst.id, laterRecord.id, laterReply.id],
                "Current operation state must release consumed messages from the queue even if cached entry state lags: " + state)
            precondition(presentation.history.count + presentation.queued.count == mixed.count,
                "State transitions must render every message exactly once")
            precondition(presentation.history.first(where: { $0.id == queuedFirst.id })?.state == state,
                "A consumed message must display its acknowledged state: " + state)
        }
        let ordinaryUser = entry("ordinary-user", "Already sent", role: "user", state: "queued")
        let localImageIDs = [UUID().uuidString, UUID().uuidString]
        let steerAcknowledgement = WorkshopFollowupState(id: queuedFirst.id, state: "steered", revision: 1, imageIds: localImageIDs)
        let staleQueueSnapshot = WorkshopFollowupState(id: queuedFirst.id, state: "queued", revision: 0, imageIds: [])
        let acceptedEvent = WorkshopEntry(kind: "followup", id: queuedFirst.id, text: queuedFirst.text,
            role: "user", state: "steered", truncated: false)
        let eventFirst = WorkshopFollowupState.reconciling([staleQueueSnapshot], with: [acceptedEvent])
        precondition(eventFirst.first?.state == "steered" && eventFirst.first?.editable == false,
            "An accepted stream receipt must override lagging queued metadata and disable queue actions")
        precondition(WorkshopTranscriptPresentation(entries: [acceptedEvent, laterReply], followups: [staleQueueSnapshot]).queued.isEmpty,
            "Rendering must not downgrade an accepted raw receipt using stale metadata")
        let nativeInput = WorkshopEntry(kind: "item", id: queuedFirst.id, text: queuedFirst.text, role: "user",
            state: "", truncated: false, turnId: "same-turn")
        let canonicalStatuses = WorkshopFollowupState.reconciling([staleQueueSnapshot], with: [nativeInput, laterReply])
        precondition(canonicalStatuses.first?.state == "sent" && canonicalStatuses.first?.editable == false,
            "A canonical user item with the request ID must settle a stale queue summary without resending")
        precondition(WorkshopFollowupState.reconciling([staleQueueSnapshot], with: [laterReply]) == [staleQueueSnapshot],
            "An assistant reply alone cannot prove a particular queued message was consumed")
        let acknowledged = WorkshopFollowupState.merging([staleQueueSnapshot], into: [steerAcknowledgement])
        let afterSteer = WorkshopTranscriptPresentation(entries: mixed, followups: acknowledged)
        precondition(afterSteer.queued == [queuedSecond] && afterSteer.history.contains(where: { $0.id == queuedFirst.id }),
            "Late queued metadata must not send an acknowledged Steer message back to the pending queue")
        precondition(afterSteer.history.first(where: { $0.id == queuedFirst.id })?.state == "steered",
            "A Steer acknowledgement must change the row's displayed value immediately, even when its cached event still says queued")
        var linkedFollowup = queuedFirst
        linkedFollowup.questionId = "question"
        linkedFollowup.replacesId = "canonical-message"
        linkedFollowup.questions = [WorkshopAsyncQuestion(title: "Question", options: ["Yes"])]
        let resolved = WorkshopTranscriptPresentation(entries: [linkedFollowup], followups: [steerAcknowledgement]).history[0]
        precondition(resolved.state == "steered" && resolved.id == linkedFollowup.id && resolved.text == linkedFollowup.text &&
            resolved.questionId == linkedFollowup.questionId && resolved.replacesId == linkedFollowup.replacesId && resolved.questions == linkedFollowup.questions,
            "Resolving the visible state must preserve the message identity, content and question metadata")
        let cachedStatuses = try JSONDecoder().decode([WorkshopFollowupState].self, from: JSONEncoder().encode(acknowledged))
        precondition(cachedStatuses.first(where: { $0.id == queuedFirst.id })?.imageIds == localImageIDs,
            "Accepted follow-ups must retain ordered local attachment IDs after the pending send is removed and history is restored")
        precondition(WorkshopFollowupState.merging([staleQueueSnapshot], into: cachedStatuses) == [steerAcknowledgement],
            "Restoring a conversation must preserve acknowledgement against a stale snapshot")
        precondition(WorkshopTranscriptPresentation(entries: [ordinaryUser], followups: []).queued.isEmpty,
            "An ordinary historical user message must not be mistaken for a pending follow-up")
        let prototype = WorkshopArtifact(id: "prototype", name: "demo", path: #"C:\Code\hako\docs\demo.html"#, threadId: "thread")
        let other = WorkshopArtifact(id: "other", name: "demo", path: #"C:\Code\hako\other\demo.html"#, threadId: "thread")
        let missing = WorkshopArtifact(id: "older", name: "older", path: #"C:\Code\hako\docs\older.html"#, threadId: "thread")
        func reference(_ path: String) -> String {
            "\u{E200}visualize\u{E202}" + String(data: try! JSONSerialization.data(withJSONObject: ["path": path]), encoding: .utf8)! + "\u{E201}"
        }
        let delivery = [
            entry("user", prototype.path, role: "user"),
            entry("change", prototype.path, kind: "fileChange", role: ""),
            entry("similar", "docs/demo.html.backup " + reference("other/demo.html")),
            entry("reply", reference("/C:/Code/hako/docs/demo.html")),
            entry("later", "继续修改"),
            entry("repeat", prototype.path)
        ]
        let placement = WorkshopArtifactPlacement.group([prototype, other, missing], entries: delivery, projectPath: #"C:\Code\hako"#)
        precondition(placement["reply"] == [prototype] && placement["similar"] == [other])
        precondition(placement.count == 2, "Cards belong to their delivered reply once, never to later messages or unrelated paths")
        let changedOnly = WorkshopArtifactPlacement.group([prototype], entries: [delivery[1]], projectPath: #"C:\Code\hako"#)
        precondition(changedOnly.isEmpty, "Editing ordinary HTML source must not create a prototype card")
        for path in [#"C:\Code\hako\docs\demo.html"#, "C%3A%5CCode%5Chako%5Cdocs%5Cdemo.html", "docs/demo.html", "C:/CODE/HAKO/docs/demo.html"] {
            let grouped = WorkshopArtifactPlacement.group([prototype], entries: [entry("reply", reference(path))], projectPath: #"C:\Code\hako"#)
            precondition(grouped["reply"] == [prototype], "Windows, visualization JSON, encoded and relative references must match")
        }
        let sourceOnly = WorkshopArtifactPlacement.group([prototype], entries: [entry("file", prototype.path, kind: "fileChange", role: ""),
            entry("explain", "修改页面源码 " + prototype.path), entry("json", #"{"path":"C:\\Code\\hako\\docs\\demo.html"}"#)], projectPath: #"C:\Code\hako"#)
        precondition(sourceOnly.isEmpty, "HTML extensions, ordinary links and JSON path examples are not explicit prototype deliveries")
        let noMatch = WorkshopArtifactPlacement.group([prototype], entries: [entry("wrong", "other/docs/demo.html docs/demo.html.backup")], projectPath: #"C:\Code\hako"#)
        precondition(noMatch.isEmpty, "A path fragment must not attach an unrelated prototype")

        do {
            var refresh = WorkshopHistoryRefresh()
            refresh.request()
            let inFlight = refresh.revision
            refresh.request() // The task finishes while the head read is running.
            refresh.complete(inFlight, missingCanonicalUsers: false)
            precondition(refresh.pending, "A pre-completion history read must not clear the final refresh")
            refresh.complete(refresh.revision, missingCanonicalUsers: false)
            precondition(!refresh.pending, "One post-completion head read satisfies the refresh")
            let loaded = refresh.revision
            refresh.request() // Completion is observed after the first read finishes.
            refresh.complete(loaded, missingCanonicalUsers: false)
            precondition(refresh.pending, "The other completion/read ordering must also retain the refresh")
        }
        do {
            let progress = entry("progress", "Tests running")
            let tool = entry("late-command", "Check results", kind: "commandExecution", role: "")
            let final = entry("final", "Submitted and pushed")
            let next = entry("next-user", "Check CI", role: "user")
            let restored = WorkshopTranscriptMerge.history([progress, final, next], page: [progress, tool])
            precondition(restored.map(\.id) == [progress.id, tool.id, final.id, next.id],
                "A late history-page suffix belongs before the already-visible final reply and next request")
            let completed = WorkshopTranscriptMerge.history([progress, next], page: [progress, tool, final])
            precondition(completed.map(\.id) == [progress.id, tool.id, final.id, next.id],
                "Recovering the final reply must not append it after a later user message")
            precondition(WorkshopTranscriptMerge.history(completed, page: [progress, tool, final]) == completed,
                "Repeating final-history synchronization must neither duplicate nor move records")
            let previous = entry("previous-turn", "Earlier request", role: "user")
            precondition(WorkshopTranscriptMerge.history(completed, page: [previous], older: true).map(\.id)
                == [previous.id] + completed.map(\.id), "An older disjoint page must prepend, not follow the latest reply")
            // Exhaust all partial histories/page windows for a small transcript.
            let ordered = (0..<7).map { entry("ordered-\($0)", "Record \($0)") }
            for mask in 1..<(1 << ordered.count) {
                let cached = ordered.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
                for start in ordered.indices {
                    for end in start..<ordered.count {
                        let page = Array(ordered[start...end])
                        guard page.contains(where: { row in cached.contains { $0.id == row.id } }) else { continue }
                        let ids = Set((cached + page).map(\.id))
                        let expected = ordered.filter { ids.contains($0.id) }
                        precondition(WorkshopTranscriptMerge.history(cached, page: page) == expected,
                            "Every overlapping page must preserve canonical order across cached gaps")
                    }
                }
            }
        }
        do {
            var progress = entry("first-progress", "Working")
            progress.turnId = "first"
            var boundary = entry("turn-first", "", kind: "turn", role: "")
            boundary.turnId = "first"
            var next = entry("second-user", "Next request", role: "user")
            next.turnId = "second"
            var command = entry("late-old-command", "Command output", kind: "commandExecution", role: "")
            command.turnId = "first"
            var rows = [progress, boundary, next], fragments: [String: String] = [:]
            WorkshopTranscriptMerge.apply(command, entries: &rows, streamText: &fragments)
            precondition(rows.map(\.id) == [progress.id, command.id, boundary.id, next.id],
                "An older turn's late tool event must stay before its boundary and the newer turn")
            let completedCommand = WorkshopEntry(kind: command.kind, id: command.id, text: command.text, role: command.role,
                state: "completed", truncated: false, turnId: command.turnId)
            WorkshopTranscriptMerge.apply(completedCommand, entries: &rows, streamText: &fragments)
            precondition(rows.count == 4 && rows[1].state == "completed", "Tool updates replace the row in place")
        }
        let original = [entry("a", "Old"), entry("b", "Partial"), entry("c", "Recent")]
        var canonical = entry("request", "Same", role: "user")
        canonical.replacesId = "codex-item"
        let aliases = WorkshopTranscriptMerge.history([entry("request", "Same", role: "user"),
            entry("codex-item", "Same", role: "user"), entry("second-request", "Same", role: "user")], page: [canonical])
        precondition(aliases.map(\.id) == ["request", "second-request"], "Merge explicit aliases while preserving genuinely repeated messages")
        var liveAliases = [entry("codex-item", "Same", role: "user")]
        var aliasStream: [String: String] = [:]
        WorkshopTranscriptMerge.apply(canonical, entries: &liveAliases, streamText: &aliasStream)
        precondition(liveAliases.map(\.id) == ["request"])
        let steeredReceipt = entry("request", "Same", kind: "followup", role: "user", state: "steered")
        var duplicateSteer = WorkshopTranscriptMerge.history([steeredReceipt,
            entry("codex-item", "Same", role: "user"), entry("second-request", "Same", role: "user")], page: [canonical])
        precondition(duplicateSteer.map(\.id) == ["request", "second-request"] && duplicateSteer[0].kind == "item",
            "A Steer receipt and its canonical bubble must merge while a genuinely repeated request remains distinct")
        WorkshopTranscriptMerge.apply(entry("request", "Same", kind: "followup", role: "user", state: "queued"),
            entries: &duplicateSteer, streamText: &aliasStream)
        precondition(duplicateSteer.map(\.id) == ["request", "second-request"] && duplicateSteer[0].kind == "item",
            "Replaying a queued receipt after canonical history must not recreate the duplicate card")
        let merged = WorkshopTranscriptMerge.history(original, page: [entry("b", "Updated"), entry("c", "Recent"), entry("d", "New")])
        precondition(merged.map(\.id) == ["a", "b", "c", "d"])
        precondition(merged[1].text == "Updated", "A refresh must update existing content without dropping older pages")
        let older = WorkshopTranscriptMerge.history(merged, page: [entry("0", "Earlier"), entry("a", "Old")])
        precondition(older.map(\.id) == ["0", "a", "b", "c", "d"])
        precondition(WorkshopTranscriptMerge.history(older, page: older).count == older.count)

        let oldPrompt = entry("old-prompt", "First request", role: "user")
        let oldProgress = entry("old-progress", "Working on the first request")
        let oldTool = entry("old-tool", "Run command", kind: "commandExecution", role: "")
        let oldFinal = entry("old-final", "First request completed")
        let nextPrompt = entry("next-prompt", "Second request", kind: "followup", role: "user", state: "queued")
        let lastPrompt = entry("last-prompt", "Third request", kind: "followup", role: "user", state: "queued")
        var turns = [oldPrompt, oldProgress]
        var turnStream: [String: String] = [:]
        WorkshopTranscriptMerge.apply(nextPrompt, entries: &turns, streamText: &turnStream)
        WorkshopTranscriptMerge.apply(oldTool, entries: &turns, streamText: &turnStream)
        WorkshopTranscriptMerge.apply(lastPrompt, entries: &turns, streamText: &turnStream)
        WorkshopTranscriptMerge.apply(oldFinal, entries: &turns, streamText: &turnStream)
        precondition(turns.map(\.id) == [oldPrompt.id, oldProgress.id, oldTool.id, oldFinal.id, nextPrompt.id, lastPrompt.id],
            "Tools and the final reply of the current request must precede later queued requests")
        let startingPrompt = entry(nextPrompt.id, nextPrompt.text, kind: "followup", role: "user", state: "starting")
        WorkshopTranscriptMerge.apply(startingPrompt, entries: &turns, streamText: &turnStream)
        WorkshopTranscriptMerge.apply(entry("next-reply", "Second response", kind: "delta"), entries: &turns, streamText: &turnStream)
        precondition(turns.map(\.id) == [oldPrompt.id, oldProgress.id, oldTool.id, oldFinal.id, nextPrompt.id, "next-reply", lastPrompt.id],
            "Consuming a queued request must place it after the previous complete response and before its own response")
        let canonicalPrompt = entry(nextPrompt.id, nextPrompt.text, role: "user")
        let interleaved = [oldPrompt, oldProgress, nextPrompt, oldTool, oldFinal, entry("next-reply", "Second response, streamed further")]
        let reconciled = WorkshopTranscriptMerge.history(interleaved,
            page: [oldFinal, canonicalPrompt, entry("next-reply", "Second response")])
        precondition(reconciled.map(\.id) == [oldPrompt.id, oldProgress.id, oldTool.id, oldFinal.id, nextPrompt.id, "next-reply"],
            "Canonical turn order must move an optimistic request out of the middle of the preceding response")
        precondition(reconciled.last?.text == "Second response, streamed further", "Correcting turn order must not shorten a live response")
        precondition(WorkshopTranscriptMerge.history(reconciled,
            page: [oldFinal, canonicalPrompt, entry("next-reply", "Second response")]).map(\.id) == reconciled.map(\.id),
            "Repeated history refreshes must keep corrected turn order stable")
        var replayedTurns = reconciled
        WorkshopTranscriptMerge.apply(nextPrompt, entries: &replayedTurns, streamText: &turnStream)
        WorkshopTranscriptMerge.apply(startingPrompt, entries: &replayedTurns, streamText: &turnStream)
        precondition(replayedTurns == reconciled,
            "Replayed queue/start events must not move a canonical sent request behind its already-rendered reply")
        var startedTurns = [oldPrompt, oldFinal, startingPrompt, entry("next-reply", "Partial second response")]
        WorkshopTranscriptMerge.apply(nextPrompt, entries: &startedTurns, streamText: &turnStream)
        precondition(startedTurns[2] == startingPrompt && startedTurns[3].id == "next-reply",
            "An older queued receipt cannot downgrade a request that has already started")
        var consumedWithoutHistory = interleaved
        WorkshopTranscriptMerge.apply(canonicalPrompt, entries: &consumedWithoutHistory, streamText: &turnStream)
        precondition(consumedWithoutHistory.firstIndex { $0.id == nextPrompt.id }! > consumedWithoutHistory.firstIndex { $0.id == oldFinal.id }!,
            "A canonical user event must never restore the old optimistic insertion position")

        var entries = [entry("answer", "Hello")]
        var stream: [String: String] = [:]
        WorkshopTranscriptMerge.apply(entry("answer", "He", kind: "delta"), entries: &entries, streamText: &stream)
        precondition(entries[0].text == "Hello", "Replaying a new operation must not shrink cached/canonical text")
        WorkshopTranscriptMerge.apply(entry("answer", "llo", kind: "delta"), entries: &entries, streamText: &stream)
        precondition(entries[0].text == "Hello", "History followed by operation replay must not double the reply")
        WorkshopTranscriptMerge.apply(entry("answer", "!", kind: "delta"), entries: &entries, streamText: &stream)
        precondition(entries[0].text == "Hello!")
        let key = WorkshopTranscriptKey(agentId: "computer", applicationId: "app", threadId: "thread")
        var snapshot = WorkshopTranscript(key: key, entries: entries, artifacts: [], followups: acknowledged, historyCursor: "24",
            operationId: "operation", eventCursor: 300, streamText: stream, savedAt: .now)
        let restored = try JSONDecoder().decode(WorkshopTranscript.self, from: JSONEncoder().encode(snapshot))
        var restoredEntries = restored.entries, restoredStream = restored.streamText
        WorkshopTranscriptMerge.apply(entry("answer", "?", kind: "delta"), entries: &restoredEntries, streamText: &restoredStream)
        precondition(restoredEntries[0].text == "Hello!?" && restored.eventCursor == 300)
        let lagging = WorkshopTranscriptMerge.history(restoredEntries, page: [entry("answer", "Hello")])
        precondition(lagging[0].text == "Hello!?", "An asynchronously refreshed history must not shorten a live reply")

        entries.append(entry("queued", "Pending", kind: "followup", role: "user", state: "queued"))
        WorkshopTranscriptMerge.apply(entry("queued", "", kind: "followup", role: "user", state: "cancelled"), entries: &entries, streamText: &stream)
        precondition(!entries.contains { $0.id == "queued" })
        precondition(WorkshopTranscriptPresentation(entries: entries, followups: []).queued.isEmpty,
            "Cancelled messages must disappear from the queue area as well as from history")
        snapshot.entries = older
        let bounded = try JSONDecoder().decode(WorkshopTranscript.self, from: snapshot.encodedForCache(maxEntries: 2)!)
        precondition(bounded.entries.map(\.id) == ["c", "d"] && bounded.historyCursor == nil)
        precondition(bounded.followups.first(where: { $0.id == queuedFirst.id })?.imageIds == localImageIDs,
            "Trimming cached transcript entries must preserve the local image association for accepted follow-ups")
        snapshot.streamText = ["large": String(repeating: "x", count: 8000)]
        let reset = try JSONDecoder().decode(WorkshopTranscript.self, from: snapshot.encodedForCache(maxBytes: 2000)!)
        precondition(reset.eventCursor == 0 && reset.streamText.isEmpty, "Dropping a replay accumulator must also reset its cursor")
        var differentDate = snapshot; differentDate.savedAt = .distantPast
        precondition(snapshot.hasSameContent(as: differentDate), "Unchanged polling should not rewrite cache files")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hako-transcript-" + UUID().uuidString, isDirectory: true)
        defer {
            if directory.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL,
               directory.lastPathComponent.hasPrefix("hako-transcript-") { try? FileManager.default.removeItem(at: directory) }
        }
        let url = directory.appendingPathComponent(String(repeating: "a", count: 64) + ".json")
        let disk = WorkshopTranscriptDisk()
        disk.write(snapshot, to: url)
        let pendingCache = await disk.read(url, key: key)
        precondition(pendingCache?.key == key, "A subsequent read must see earlier queued writes")
        let otherComputer = await disk.read(url, key: WorkshopTranscriptKey(agentId: "other-computer", applicationId: "app", threadId: "thread"))
        let otherApplication = await disk.read(url, key: WorkshopTranscriptKey(agentId: "computer", applicationId: "other-app", threadId: "thread"))
        precondition(otherComputer == nil && otherApplication == nil)
        await disk.flush()
        try Data("broken cache".utf8).write(to: url, options: .atomic)
        let brokenCache = await disk.read(url, key: key)
        precondition(brokenCache == nil, "Invalid cache contents must not prevent online loading")
        var newest = url
        for index in 0..<55 {
            newest = directory.appendingPathComponent(String(format: "%064x", index) + ".json")
            disk.write(snapshot, to: newest)
        }
        await disk.flush()
        let newestCache = await disk.read(newest, key: key)
        precondition(newestCache != nil, "Eviction must retain the just-written conversation")
        let retained = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(retained.filter { $0.pathExtension == "json" }.count <= 50)
        print("PASS: complete turn ordering, queued-request consumption, canonical/replay stability, warm resume and cache isolation")
    }
}
