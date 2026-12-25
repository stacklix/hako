import Foundation

/// Keep room for tool definitions, images, and a reply. Once a provider
/// reports input usage, use that count as the baseline for the next call.
struct AssistantWindow {
    let capacity: Int
    init(_ tokens: Int? = nil) { capacity = min(2_000_000, max(1, tokens ?? 64_000)) }
    let imageCost = 1400
    var pageBytes: Int { min(8192, capacity / 4) }
    var summaryLimit: Int { min(AssistantCompaction.summaryBytes, capacity / 4) }
    var ceiling: Int { capacity - min(capacity / 2, max(4096, capacity / 5)) }
    var history: Int { capacity * 5 / 4 }
    var recent: Int { history / 3 }
    var batch: Int { min(AssistantCompaction.batchBytes, capacity) }

    func shouldFold(reported: Int?, priorBytes: Int, addedBytes: Int, images: Int) -> Bool {
        let used = reported ?? (priorBytes * 2 / 5 + images * imageCost)
        let ratio = reported.map { min(0.9, max(0.35, Double($0) / Double(max(1, priorBytes)))) } ?? 0.4
        return used + Int(Double(addedBytes) * ratio) >= ceiling
    }
}

enum AssistantCompaction {
    static let batchBytes = 64_000
    static let summaryBytes = 12_000
    struct InvalidSummary: LocalizedError {
        var errorDescription: String? { "模型未能生成有效的会话摘要，原始记录已保留，请重试。" }
    }
    static let invalid = InvalidSummary()
    typealias Row = [String: Any]
    typealias Material = (text: String, images: [Row])
    typealias Summarize = @MainActor (_ previous: String, _ material: String) async throws -> String
    typealias Multimodal = @MainActor (_ previous: String, _ material: String, _ images: [Row]) async throws -> String

    @MainActor static func summarize(_ records: [String], previous: String, window: AssistantWindow = .init(),
                                     using model: Summarize) async throws -> String {
        try await fold(records.map { ($0, []) }, previous: previous, window: window) { prior, text, _ in
            try await model(prior, text)
        }
    }

    /// Never publish a partial summary. Keep image references local to their own batch.
    @MainActor static func fold(_ records: [Material], previous: String, window: AssistantWindow,
                                using model: Multimodal) async throws -> String {
        var summary = previous
        var text = ""
        var images: [Row] = []
        let batch = window.batch
        let imageBytes = window.imageCost * 2
        @MainActor func flush() async throws {
            guard !text.isEmpty || !images.isEmpty else { return }
            try Task.checkCancellation()
            let next = try await model(summary, text, images).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !next.isEmpty, next.utf8.count <= window.summaryLimit else { throw invalid }
            summary = next
            text = ""
            images.removeAll()
        }
        for part in records {
            let size = part.text.utf8.count + part.images.count * imageBytes
            if text.utf8.count + 1 + images.count * imageBytes + size > batch ||
                (!part.images.isEmpty && !images.isEmpty) { try await flush() }
            if !text.isEmpty { text += "\n" }
            if part.text.utf8.count <= batch { text += part.text }
            else {
                for scalar in part.text.unicodeScalars {
                    if text.utf8.count + scalar.utf8.count > batch { try await flush() }
                    text.unicodeScalars.append(scalar)
                }
            }
            for image in part.images {
                if text.utf8.count + (images.count + 1) * imageBytes > batch { try await flush() }
                images.append(image)
            }
        }
        try await flush()
        return summary
    }
}

/// Opaque offsets are returned by the host. Callers select the data and units their tool permits.
enum AssistantPage {
    static func read(_ text: String, offset: Int, limit: Int, bytes: Bool) -> (text: String, next: Int?)? {
        guard offset >= 0, limit > 0 else { return nil }
        if !bytes {
            guard let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex),
                  start < text.endIndex else { return nil }
            let part = text[start...].prefix(limit)
            return (String(part), part.endIndex < text.endIndex ? offset + part.count : nil)
        }
        let data = text.utf8
        guard offset < data.count, let start = data.index(data.startIndex, offsetBy: offset).samePosition(in: text.unicodeScalars) else { return nil }
        var end = data.index(start, offsetBy: min(max(4, limit), data.count - offset))
        while end.samePosition(in: text.unicodeScalars) == nil { end = data.index(before: end) }
        return (String(decoding: data[start..<end], as: UTF8.self),
                end < data.endIndex ? data.distance(from: data.startIndex, to: end) : nil)
    }
}
