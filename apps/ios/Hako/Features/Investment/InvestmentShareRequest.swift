import Foundation

struct InvestmentShareRequest: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case recognizing, recognized, preparing, needsInput, ready, failed, completed, discarded

        var pending: Bool { self != .completed && self != .discarded }
        var title: String {
            switch self {
            case .recognizing: "识别中"
            case .recognized, .preparing: "核对中"
            case .needsInput: "需补充"
            case .ready: "待确认"
            case .failed: "需重试"
            case .completed: "已记账"
            case .discarded: "已放弃"
            }
        }
    }
    let id: UUID
    let scope: String
    let createdAt: Date
    var title: String
    var preview: String
    var state: State
    var issue: String?
    var updatedAt: Date

    static func ordered(_ records: [Self]) -> [Self] {
        records.sorted {
            if $0.state.pending != $1.state.pending { return $0.state.pending }
            return $0.updatedAt == $1.updatedAt ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt > $1.updatedAt
        }
    }
}

struct InvestmentShareRequestFiles: Sendable {
    let directory: URL

    func conversation(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString.lowercased() + ".plist") }
    private func metadata(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString.lowercased() + ".request") }

    func list(scope: String) throws -> [InvestmentShareRequest] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])
        return try InvestmentShareRequest.ordered(files.filter { $0.pathExtension == "request" }.map { url in
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
            let request = try PropertyListDecoder().decode(InvestmentShareRequest.self, from: Data(contentsOf: url))
            guard request.scope == scope, UUID(uuidString: url.deletingPathExtension().lastPathComponent) == request.id else {
                throw CocoaError(.coderReadCorrupt)
            }
            return request
        })
    }

    func save(_ request: InvestmentShareRequest) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        #if os(iOS)
        try encoder.encode(request).write(to: metadata(request.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try encoder.encode(request).write(to: metadata(request.id), options: .atomic)
        #endif
    }
}
