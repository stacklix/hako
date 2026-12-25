import Foundation

@main
struct InvestmentShareRequestTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("investment-share-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = HakoShareInbox(root: directory.appendingPathComponent("inbox"))
        let image = HakoSharedImage(id: UUID(), data: Data([1, 2, 3]))
        let first = try inbox.save(images: [image], text: "第一笔交易", destination: .investment)
        let second = try inbox.save(images: [image], text: "第二笔交易", destination: .investment)
        precondition(first.id != second.id, "Repeated screenshots must create independent conversations")
        let job = HakoShareAssistantJob(id: first.id, scope: "account-a", modelKey: "model-key", format: "openAI",
            state: .recognizing, updatedAt: .now)
        try inbox.saveAssistantJob(job)
        let reopenedInbox = HakoShareInbox(root: inbox.root)
        let savedJob = try reopenedInbox.assistantJob(for: first.id)
        let savedImages = try reopenedInbox.images(for: first)
        let savedReply = try reopenedInbox.reply(for: first.id)
        precondition(savedJob == job)
        precondition(!job.recognitionExpired(at: job.updatedAt.addingTimeInterval(29.9)))
        precondition(job.recognitionExpired(at: job.updatedAt.addingTimeInterval(30)))
        precondition(!job.recognitionExpired(at: job.updatedAt.addingTimeInterval(-1)))
        for state in [HakoShareAssistantJob.State.prepared, .recognized, .failed] {
            var terminal = job; terminal.state = state
            precondition(!terminal.recognitionExpired(at: job.updatedAt.addingTimeInterval(600)),
                         "Only an active recognition can expire; completed responses must remain available")
        }
        precondition(savedImages == [image], "The raw message survives before any model response")
        precondition(savedReply == nil)
        precondition(HakoShareAssistantJob.requestID(job.sessionIdentifier) == first.id)
        precondition(HakoShareAssistantJob.requestID("other-session") == nil)
        let uploadBody = Data("{\"stream\":false}".utf8)
        let upload = try inbox.saveAssistantUpload(uploadBody, for: first.id)
        let savedBody = try Data(contentsOf: upload)
        precondition(savedBody == uploadBody, "System uploads require a durable raw file, not an encoded wrapper")

        let files = InvestmentShareRequestFiles(directory: directory.appendingPathComponent("account-a"))
        var request = InvestmentShareRequest(id: first.id, scope: "account-a", createdAt: first.createdAt,
            title: first.text, preview: "已保存", state: .recognizing, updatedAt: .now)
        try files.save(request)
        let other = InvestmentShareRequest(id: second.id, scope: "account-a", createdAt: second.createdAt,
            title: second.text, preview: "待确认", state: .ready, updatedAt: .now)
        try files.save(other)
        precondition(files.conversation(first.id) != files.conversation(second.id))
        let pendingStates: [InvestmentShareRequest.State] = [.recognizing, .recognized, .preparing, .needsInput, .ready, .failed]
        for state in pendingStates {
            request.state = state; try files.save(request)
            let restored = try InvestmentShareRequestFiles(directory: files.directory).list(scope: "account-a")
            precondition(restored.filter { $0.state.pending }.count == 2,
                         "Opening, recognition, missing information and failures must not clear the request count")
        }
        request.state = .completed; try files.save(request)
        var restored = try files.list(scope: "account-a")
        precondition(restored.filter { $0.state.pending }.count == 1)
        precondition(restored.first?.id == other.id, "Pending requests stay above completed history")
        request.state = .discarded; try files.save(request)
        restored = try files.list(scope: "account-a")
        precondition(restored.filter { $0.state.pending }.count == 1)
        do { _ = try files.list(scope: "account-b"); preconditionFailure("Account scope mismatches must fail closed") }
        catch is CocoaError { }
        try inbox.remove(first.id)
        let remaining = try reopenedInbox.items().map(\.id)
        let appHistory = try files.list(scope: "account-a")
        precondition(remaining == [second.id], "Consuming one share must not remove a neighboring request")
        precondition(appHistory.count == 2, "Completed app history is independent of the transfer inbox")
        print("Investment shared request persistence and badge lifecycle tests passed")
    }
}
