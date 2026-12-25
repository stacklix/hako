import Foundation

/// A request is durable before the extension hands its transfer to the system.
/// The transfer contains no ledger writes; confirmation stays in the main app.
struct HakoShareAssistantJob: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case prepared, recognizing, recognized, failed }
    let id: UUID
    let scope: String
    let modelKey: String
    let format: String
    var state: State
    var issue: String?
    var updatedAt: Date

    static let sessionPrefix = "me.stackli.hako.share.investment."
    static let recognitionTimeout: TimeInterval = 30
    var sessionIdentifier: String { Self.sessionPrefix + id.uuidString.lowercased() }

    func recognitionExpired(at now: Date = .now) -> Bool {
        state == .recognizing && now.timeIntervalSince(updatedAt) >= Self.recognitionTimeout
    }

    static func requestID(_ identifier: String) -> UUID? {
        guard identifier.hasPrefix(sessionPrefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(sessionPrefix.count)))
    }
}

extension HakoShareItem {
    var investmentMessage: String { text.isEmpty ? "请核对截图中的支出或投资交易并准备记账预览" : text }
}

extension HakoShareInbox {
    func assistantJob(for id: UUID) throws -> HakoShareAssistantJob? {
        try readRecord(HakoShareAssistantJob.self, name: "assistant-job.json", id: id)
    }

    func saveAssistantJob(_ job: HakoShareAssistantJob) throws {
        try writeRecord(job, name: "assistant-job.json", id: job.id)
    }
}
