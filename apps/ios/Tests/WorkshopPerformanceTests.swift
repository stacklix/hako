import Foundation

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}

@main struct WorkshopPerformanceTests {
    static func entry(_ id: String, _ text: String, kind: String = "item", role: String = "assistant", state: String = "") -> WorkshopEntry {
        WorkshopEntry(kind: kind, id: id, text: text, role: role, state: state, truncated: false)
    }

    static func main() async throws {
        let burst = (0..<65).map { entry("cmd-\($0)", "命令 \($0)\n详情", kind: "commandExecution", role: "") }
        let notice = entry("error-task", "待确认", kind: "notice", role: "")
        let layout = WorkshopTranscriptLayout.initial(entries: burst + [notice], followups: [], revision: 1)
        precondition(layout.groups.allSatisfy { $0.entries.count <= 16 })
        precondition(layout.visibleGroups(excludingNotice: nil).flatMap(\.entries) == burst + [notice])
        precondition(layout.visibleGroups(excludingNotice: notice.id).flatMap(\.entries) == burst)
        precondition(layout.visibleGroups(excludingNotice: burst[0].id) == layout.groups)
        precondition(entry("log", "\r\n\n首行\n" + String(repeating: "长日志\n", count: 5000)).recordSummary == "首行")
        precondition(entry("empty", "\n\n").recordSummary == "查看详情")
        let activity = WorkshopAgentActivity(agentId: "child", name: "Pascal", action: "spawnAgent",
            task: "核对价格精度", state: "running", summary: "")
        let assignment = WorkshopEntry(kind: "subagents", id: "assignment", text: "", role: "", state: "", truncated: false,
            turnId: "parent-round", agents: [activity])
        let childRenderer = WorkshopTranscriptRenderer()
        let initialChildren = WorkshopTranscriptLayout.initial(entries: [assignment], followups: [], revision: 1)
        let renderedChildren = await childRenderer.render(entries: [assignment], followups: [], artifacts: [], projectPath: "/project", revision: 1)
        precondition(initialChildren.agentGroups == renderedChildren.agentGroups && renderedChildren.agentGroups.count == 1)
        precondition(renderedChildren.agentGroups.first?.rows.first?.activity.task == "核对价格精度")
        let clearedChildren = await childRenderer.render(entries: [], followups: [], artifacts: [], projectPath: "/project", revision: 2)
        precondition(clearedChildren.agentGroups.isEmpty && renderedChildren.agentGroups.first?.anchorID == "agents-parent-round",
            "Each rendered anchor must keep its own task snapshot when the raw conversation changes")
        let completedTurn = WorkshopTurn(id: "round", state: "completed", startedAt: 1000, completedAt: 1383, durationMs: 383000)
        let progressReply = WorkshopEntry(kind: "item", id: "progress", text: "Checking", role: "assistant", state: "", truncated: false, turnId: "round")
        let finalReply = WorkshopEntry(kind: "item", id: "final", text: "Done", role: "assistant", state: "", truncated: false, turnId: "round")
        let turnEvent = WorkshopEntry(kind: "turn", id: "turn-round", text: "", role: "", state: "", truncated: false,
            turnId: "round", turn: completedTurn)
        let turnRenderer = WorkshopTranscriptRenderer()
        let runningTurn = await turnRenderer.render(entries: [progressReply, finalReply], followups: [], artifacts: [], projectPath: "/project", revision: 1)
        precondition(runningTurn.turnFooters.isEmpty)
        let liveCard = WorkshopArtifact(id: "live-card", name: "demo", path: #"C:\Code\hako\docs\live.html"#, threadId: "thread")
        let reference = "\u{E200}visualize\u{E202}" + #"{"path":"C:\\Code\\hako\\docs\\live.html"}"# + "\u{E201}"
        let split = reference.index(reference.startIndex, offsetBy: reference.count / 2)
        var streamingEntries: [WorkshopEntry] = [], streamingText: [String: String] = [:]
        let liveRenderer = WorkshopTranscriptRenderer()
        WorkshopTranscriptMerge.apply([entry("live-reply", String(reference[..<split]), kind: "delta")],
            entries: &streamingEntries, streamText: &streamingText)
        let incompleteCard = await liveRenderer.render(entries: streamingEntries, followups: [], artifacts: [],
            projectPath: #"C:\Code\hako"#, revision: 1)
        precondition(incompleteCard.artifactsByEntry.isEmpty)
        WorkshopTranscriptMerge.apply([entry("live-reply", String(reference[split...]), kind: "delta")],
            entries: &streamingEntries, streamText: &streamingText)
        let streamingCard = await liveRenderer.render(entries: streamingEntries, followups: [], artifacts: [liveCard],
            projectPath: #"C:\Code\hako"#, revision: 2)
        precondition(streamingCard.turnFooters.isEmpty && streamingCard.artifactsByEntry == ["live-reply": [liveCard]],
            "A fully referenced prototype must render while its reply and turn are still streaming")
        WorkshopTranscriptMerge.apply([entry("live-reply", reference)], entries: &streamingEntries, streamText: &streamingText)
        let deliveredCard = await liveRenderer.render(entries: streamingEntries, followups: [], artifacts: [liveCard],
            projectPath: #"C:\Code\hako"#, revision: 3)
        precondition(deliveredCard.artifactsByEntry == streamingCard.artifactsByEntry,
            "Completing the reply must not duplicate or move an already visible card")
        let finishedTurn = await turnRenderer.render(entries: [progressReply, finalReply, turnEvent], followups: [], artifacts: [], projectPath: "/project", revision: 2)
        precondition(finishedTurn.turnFooters == ["final": completedTurn] && finishedTurn.groups.flatMap(\.entries).count == 2,
                     "A turn event reveals exactly one footer without becoming a visible tool record")
        let cachedTurn = WorkshopTranscriptLayout.initial(entries: [progressReply, finalReply, turnEvent], followups: [], revision: 3)
        precondition(cachedTurn.turnFooters == finishedTurn.turnFooters)
        do {
            // Both the final tool and an earlier assistant item may be emitted
            // after the final reply in native completion-ordered history.
            let timelineTurn = WorkshopTurn(id: "timeline-round", state: "completed", startedAt: 1,
                completedAt: 6, durationMs: 5000)
            let prompt = WorkshopEntry(kind: "item", id: "timeline-user", text: "start", role: "user", state: "",
                truncated: false, turnId: timelineTurn.id, startedAtMs: 1000)
            let final = WorkshopEntry(kind: "item", id: "timeline-final", text: "Done", role: "assistant", state: "",
                truncated: false, turnId: timelineTurn.id, startedAtMs: 4000, completedAtMs: 4500, turn: timelineTurn)
            let progress = WorkshopEntry(kind: "item", id: "timeline-progress", text: "Checking", role: "assistant", state: "",
                truncated: false, turnId: timelineTurn.id, startedAtMs: 2000, completedAtMs: 4800, turn: timelineTurn)
            let command = WorkshopEntry(kind: "commandExecution", id: "timeline-command", text: "build", role: "",
                state: "completed", truncated: false, turnId: timelineTurn.id, startedAtMs: 3000, completedAtMs: 5000,
                turn: timelineTurn)
            let child = WorkshopEntry(kind: "subagents", id: "timeline-child", text: "", role: "", state: "",
                truncated: false, turnId: timelineTurn.id, agents: [activity])
            let boundary = WorkshopEntry(kind: "turn", id: "timeline-boundary", text: "", role: "", state: "completed",
                truncated: false, turnId: timelineTurn.id, turn: timelineTurn)
            let queued = WorkshopEntry(kind: "followup", id: "timeline-queued", text: "next", role: "user", state: "queued",
                truncated: false, turnId: timelineTurn.id, startedAtMs: 500)
            let source = [prompt, final, child, progress, command, boundary, queued]
            let expectedIDs = [prompt.id, progress.id, "agents-" + timelineTurn.id, command.id, final.id]
            let initial = WorkshopTranscriptLayout.initial(entries: source, followups: [], revision: 1)
            let renderer = WorkshopTranscriptRenderer()
            let rendered = await renderer.render(entries: source, followups: [], artifacts: [], projectPath: "/project", revision: 1)
            precondition(initial.groups.flatMap(\.entries).map(\.id) == expectedIDs &&
                rendered.groups.flatMap(\.entries).map(\.id) == expectedIDs,
                "Cached first frame and full rendering must put the long command before the final reply and preserve the child anchor")
            precondition(initial.turnFooters == [final.id: timelineTurn] && rendered.turnFooters == initial.turnFooters,
                "The completion footer must belong to the last assistant in start order, never a late-completed earlier reply")
            precondition(initial.queued == [queued] && rendered.queued == initial.queued)
            precondition(initial.agentGroups == rendered.agentGroups && rendered.agentGroups.count == 1)
            precondition(rendered.groups.first(where: { $0.isRecords })?.entries.map(\.id) == [command.id],
                "Tool grouping must consume the normalized timeline instead of leaving a trailing group after completion")
            let replayed = await renderer.render(entries: source, followups: [], artifacts: [], projectPath: "/project", revision: 2)
            precondition(replayed.groups == rendered.groups && replayed.turnFooters == rendered.turnFooters,
                "Metadata replay must not revert normalized message order or footer ownership")
        }
        let question = WorkshopAsyncQuestion(title: "如何更新？", options: ["立即更新"])
        let questionEntry = WorkshopEntry(kind: "item", id: "question", text: "请选择", role: "assistant", state: "",
            truncated: false, questions: [question])
        let answerText = WorkshopAsyncQuestion.replyMessage([question], answers: [0: "立即更新\n保留我的设置"])!
        let answerEntry = WorkshopEntry(kind: "followup", id: "answer", text: answerText, role: "user", state: "queued",
            truncated: false, questionId: questionEntry.id)
        let questionRenderer = WorkshopTranscriptRenderer()
        let queuedReply = await questionRenderer.render(entries: [questionEntry, answerEntry], followups: [],
            artifacts: [], projectPath: "/project", revision: 1)
        precondition(queuedReply.containsMessage(answerEntry.id) && !queuedReply.containsMessage("not-rendered"),
            "Pending send scrolling must distinguish rendered queued messages from missing messages")
        let canonical = WorkshopEntry(kind: "item", id: "confirmed-user", text: answerText, role: "user", state: "sent",
            truncated: false, replacesId: answerEntry.id)
        let replacedReply = await questionRenderer.render(entries: [questionEntry, canonical], followups: [],
            artifacts: [], projectPath: "/project", revision: 2)
        precondition(replacedReply.containsMessage(answerEntry.id) && replacedReply.containsMessage(canonical.id),
            "A fast acknowledgement replacing an optimistic row must release the pending scroll")
        precondition(replacedReply.groups.flatMap(\.entries).map(\.id) == [questionEntry.id, canonical.id],
            "Send acknowledgement must retain prior conversation rows")
        let expectedReply = [WorkshopQuestionReply(question: question.title, answer: "立即更新\n保留我的设置")]
        precondition(queuedReply.questionReplies[answerEntry.id] == expectedReply && queuedReply.queued.count == 1)
        let acceptedReply = await questionRenderer.render(entries: [questionEntry, answerEntry],
            followups: [WorkshopFollowupState(id: answerEntry.id, state: "steered", revision: 1, imageIds: [])],
            artifacts: [], projectPath: "/project", revision: 2)
        precondition(acceptedReply.questionReplies[answerEntry.id] == expectedReply && acceptedReply.queued.isEmpty,
            "Question/answer sections must survive the queued-to-accepted transition")
        let unlinked = await questionRenderer.render(entries: [entry("ordinary", answerText, role: "user")],
            followups: [], artifacts: [], projectPath: "/project", revision: 3)
        precondition(unlinked.questionReplies.isEmpty, "Ordinary user text must not be reclassified as a linked answer")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hako-workshop-performance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = WorkshopTranscriptKey(agentId: "agent", applicationId: "app", threadId: "thread")
        var snapshot = WorkshopTranscript(key: key, entries: [], artifacts: [], followups: [], eventCursor: 0, streamText: [:], savedAt: .now)
        let file = directory.appendingPathComponent("transcript.json")

        let writes = Counter()
        let disk = WorkshopTranscriptDisk(delay: 60) { value, url in
            writes.increment()
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        }
        for cursor in 1...100 {
            snapshot.eventCursor = Int64(cursor)
            snapshot.entries = [entry("reply", "Fragment \(cursor)")]
            snapshot.streamText = ["reply": "Fragment \(cursor)"]
            disk.write(snapshot, to: file)
        }
        let pending = await disk.read(file, key: key)
        precondition(pending?.eventCursor == 100 && pending?.streamText["reply"] == "Fragment 100")
        precondition(writes.value == 0, "Opening a pending transcript must not force synchronous persistence")
        await disk.flush()
        precondition(writes.value == 1, "100 streaming updates must coalesce into one snapshot write")
        let saved = await disk.read(file, key: key)
        precondition(saved == snapshot, "Cursor, accumulated text and entries must persist together")

        // Simulate a stalled filesystem: enqueue updates while an earlier write
        // is running, then verify opening the latest snapshot still completes.
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let blockedWrites = Counter(), reads = Counter()
        let blocked = WorkshopTranscriptDisk(delay: 60) { value, url in
            blockedWrites.increment()
            if blockedWrites.value == 1 { started.signal(); release.wait() }
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        }
        blocked.write(snapshot, to: file)
        let firstFlush = Task { await blocked.flush() }
        let didStart = await Task.detached { started.wait(timeout: .now() + 5) == .success }.value
        precondition(didStart)
        let otherKey = WorkshopTranscriptKey(agentId: "agent", applicationId: "app", threadId: "other")
        let otherSnapshot = WorkshopTranscript(key: otherKey, entries: [entry("cached", "Cached history")], artifacts: [],
            followups: [], eventCursor: 0, streamText: [:], savedAt: .now)
        let otherFile = directory.appendingPathComponent("other.json")
        try JSONEncoder().encode(otherSnapshot).write(to: otherFile, options: .atomic)
        let coldReadFinished = DispatchSemaphore(value: 0)
        let coldRead = Task {
            let value = await blocked.read(otherFile, key: otherKey)
            precondition(value == otherSnapshot)
            coldReadFinished.signal()
        }
        let independentRead = await Task.detached { coldReadFinished.wait(timeout: .now() + 5) == .success }.value
        for cursor in 101...200 { snapshot.eventCursor = Int64(cursor); blocked.write(snapshot, to: file) }
        let read = Task {
            let value = await blocked.read(file, key: key)
            if value?.eventCursor == 200 { reads.increment() }
        }
        for _ in 0..<100 where reads.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let completedBeforeDisk = reads.value == 1
        release.signal()
        await firstFlush.value; await read.value; await coldRead.value; await blocked.flush()
        precondition(independentRead, "Writing another conversation must not delay cold disk-cache reads")
        precondition(completedBeforeDisk, "A slow write must not block opening the newest cached conversation")
        precondition(blockedWrites.value == 2, "Updates during a slow write must retain only the latest waiting snapshot")

        let state = WorkshopPersistence()
        let stateFile = directory.appendingPathComponent("state.json")
        state.schedule(["state": "pending"], to: stateFile) { _ in }
        try state.write(["state": "new durable send"], to: stateFile)
        await state.flush()
        let durable = try state.read([String: String].self, from: stateFile)
        precondition(durable["state"] == "new durable send",
            "An old background acknowledgement must not overwrite a new durable send")
        let failed = Counter()
        state.schedule(["state": "invalid"], to: stateFile.appendingPathComponent("child.json")) { result in
            if case .failure = result { failed.increment() }
        }
        await state.flush()
        precondition(failed.value == 1, "Background persistence failures must be reported")

        let stateWrites = Counter(), stateCompletions = Counter()
        let coalescing = WorkshopPersistence(delay: 60) { data, file in
            stateWrites.increment()
            try data.write(to: file, options: .atomic)
        }
        for revision in 1...100 {
            coalescing.schedule(["revision": revision], to: stateFile) { result in
                if case .success = result { stateCompletions.increment() }
            }
        }
        await coalescing.flush()
        let latestState = try await coalescing.readAsync([String: Int].self, from: stateFile)
        precondition(stateWrites.value == 1 && stateCompletions.value == 100 && latestState["revision"] == 100,
            "Rapid list refreshes must persist only the latest state and complete all waiting callbacks")
        coalescing.schedule(["revision": 101], to: stateFile) { _ in }
        try coalescing.write(["revision": 102], to: stateFile)
        await coalescing.flush()
        let afterDurableSend = try await coalescing.readAsync([String: Int].self, from: stateFile)
        let quotaFile = directory.appendingPathComponent("quota.json")
        coalescing.schedule(["quota": 42], to: quotaFile) { _ in }
        try await coalescing.remove(quotaFile)
        await coalescing.flush()
        precondition(!FileManager.default.fileExists(atPath: quotaFile.path),
            "Clearing quota must not be undone by a previously scheduled cache write")
        try await coalescing.remove(quotaFile)
        let preservedState = try await coalescing.readAsync([String: Int].self, from: stateFile)
        precondition(preservedState == afterDurableSend, "Clearing quota must preserve conversation state")
        precondition(afterDurableSend["revision"] == 102, "A delayed list save must never overwrite a later durable write")

        let parses = Counter()
        let renderer = WorkshopTranscriptRenderer { text in parses.increment(); return WorkshopMessage.parts(text) }
        var history = (0..<300).map { entry("message-\($0)", "Message \($0): **text** and `code`.") }
        let artifact = WorkshopArtifact(id: "prototype", name: "Preview", path: "C:/Code/app/docs/demo.html", threadId: "thread")
        history.append(entry("file", "C:/Code/app/docs/demo.html\n+contents", kind: "fileChange", role: ""))
        let deliveredSource = "See docs/demo.html" + "\u{E200}visualize\u{E202}" + #"{"path":"docs/demo.html"}"# + "\u{E201}"
        history.append(entry("live", deliveredSource))
        let localFrame = WorkshopTranscriptLayout.initial(entries: history, followups: [], revision: 2)
        precondition(parses.value == 0 && localFrame.containsMessage("live") && localFrame.containsMessage("message-0"),
            "Local cached entries must be present without awaiting the rich renderer")
        precondition(localFrame.messageParts["live"] == [.text(deliveredSource)])
        precondition(!WorkshopTranscriptLayout(revision: 1).canReplace(localFrame, latestRevision: 2),
            "An in-flight empty render must not blank a newly restored cache")
        precondition(WorkshopTranscriptLayout(revision: 3).canReplace(localFrame, latestRevision: 3),
            "A current empty transcript must still be able to clear removed messages")
        let local = WorkshopTranscriptLayout.initial(entries: history, followups: [], revision: 2)
        precondition(!local.isEmpty && local.containsMessage("live") && local.messageParts["live"] == [.text(deliveredSource)])
        precondition(parses.value == 0, "Cached history must appear before expensive rich-message parsing")
        let staleProgress = WorkshopTranscriptLayout.initial(entries: [entry("progress-only", "Still testing")], followups: [], revision: 1)
        precondition(!staleProgress.canReplace(local, latestRevision: 3),
            "A delayed nonempty render must not replace a newer transcript containing the final reply")
        precondition(!local.canReplace(local, latestRevision: 3), "An obsolete equal-revision render cannot replay over itself")
        let oldEmpty = WorkshopTranscriptLayout(revision: 1)
        precondition(!oldEmpty.canReplace(local, latestRevision: 2), "An old empty render must not blank restored cache")
        precondition(WorkshopTranscriptLayout(revision: 3).canReplace(local, latestRevision: 3), "A current empty history must still clear removed content")
        let first = await renderer.render(entries: history, followups: [], artifacts: [artifact], projectPath: "C:/Code/app", revision: 1)
        precondition(parses.value == 301 && first.artifactsByEntry["live"] == [artifact])
        history[history.count - 1].text += "\n\n```swift\nlet value = 1\n```"
        let updated = await renderer.render(entries: history, followups: [], artifacts: [artifact], projectPath: "C:/Code/app", revision: 2)
        precondition(parses.value == 302, "Streaming one reply must not reparse the 300 unchanged replies")
        precondition(updated.messageParts["live"]?.contains(.code("let value = 1", language: "swift")) == true)
        _ = await renderer.render(entries: history, followups: [], artifacts: [artifact], projectPath: "C:/Code/app", revision: 3)
        precondition(parses.value == 302, "Metadata updates must reuse parsed messages")
        history.removeLast()
        let removed = await renderer.render(entries: history, followups: [], artifacts: [artifact], projectPath: "C:/Code/app", revision: 4)
        precondition(removed.artifactsByEntry.isEmpty && removed.messageParts["live"] == nil,
            "Removing an explicit delivery must not relocate its prototype onto an ordinary HTML file change")
        let renamed = WorkshopArtifact(id: artifact.id, name: artifact.name, path: "C:/Code/app/docs/new.html", threadId: artifact.threadId)
        let moved = await renderer.render(entries: history, followups: [], artifacts: [renamed], projectPath: "C:/Code/app", revision: 5)
        precondition(moved.artifactsByEntry.isEmpty, "A changed artifact path must invalidate old matches")

        var sequential = [entry("reply", "Hello"), entry("queued", "Next", kind: "followup", role: "user", state: "queued")]
        var batched = sequential
        var sequentialText: [String: String] = [:], batchedText: [String: String] = [:]
        let events = [entry("reply", "He", kind: "delta"), entry("reply", "llo", kind: "delta"),
            entry("reply", " 中文 👋", kind: "delta"), entry("reply", "Hello 中文 👋", state: "completed"),
            entry("tool", "run", kind: "commandExecution", role: ""), entry("next", "First", kind: "delta"),
            entry("next", " second", kind: "delta"), entry("queued", "Next", kind: "followup", role: "user", state: "running")]
        for event in events { WorkshopTranscriptMerge.apply(event, entries: &sequential, streamText: &sequentialText) }
        WorkshopTranscriptMerge.apply(events, entries: &batched, streamText: &batchedText)
        precondition(batched == sequential && batchedText == sequentialText,
            "Batching must preserve replay deduplication, Unicode, item boundaries and queue consumption")
        print("PASS: 100-to-1 snapshot coalescing, nonblocking reads during stalled writes, persistence ordering, 300 unchanged message parses reused, batched replay")
    }
}
