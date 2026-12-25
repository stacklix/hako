import Foundation

struct WorkshopImageAnnotation: Codable, Equatable, Sendable {
    enum Ink: String, Codable, CaseIterable, Sendable {
        case red, yellow, blue, green
        var rgb: UInt32 {
            switch self { case .red: 0xf04452; case .yellow: 0xf5b72c; case .blue: 0x3885ef; case .green: 0x38a56c }
        }
        var title: String {
            switch self { case .red: "红色"; case .yellow: "黄色"; case .blue: "蓝色"; case .green: "绿色" }
        }
    }
    struct Point: Codable, Equatable, Sendable {
        let x: Double
        let y: Double
        init(x: Double, y: Double) {
            self.x = x.isFinite ? min(1, max(0, x)) : 0
            self.y = y.isFinite ? min(1, max(0, y)) : 0
        }
    }
    struct Stroke: Codable, Equatable, Sendable {
        var points: [Point]
        let ink: Ink
        // Width is relative to image width, so preview and export use the same geometry.
        let width: Double
        var isValid: Bool {
            !points.isEmpty && points.count <= 100_000 && width.isFinite && width > 0 && width <= 0.1 &&
                points.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }
        }
    }
    var strokes: [Stroke] = []
    var isValid: Bool { strokes.count <= 1_000 && strokes.reduce(0, { $0 + $1.points.count }) <= 100_000 && strokes.allSatisfy(\.isValid) }
}

struct WorkshopAnnotationHistory {
    private(set) var annotation: WorkshopImageAnnotation
    private var undone: [WorkshopImageAnnotation.Stroke] = []
    init(_ annotation: WorkshopImageAnnotation = .init()) { self.annotation = annotation }
    var canUndo: Bool { !annotation.strokes.isEmpty }
    var canRedo: Bool { !undone.isEmpty }
    @discardableResult mutating func append(_ stroke: WorkshopImageAnnotation.Stroke) -> Bool {
        var next = annotation; next.strokes.append(stroke)
        guard next.isValid else { return false }
        annotation = next; undone = []; return true
    }
    mutating func undo() { if let stroke = annotation.strokes.popLast() { undone.append(stroke) } }
    mutating func redo() { if let stroke = undone.popLast() { annotation.strokes.append(stroke) } }
}

struct WorkshopPhotoMarkup: Codable, Sendable {
    let original: Data
    let annotation: WorkshopImageAnnotation
}

private extension String {
    var hasDraftText: Bool {
        unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}

struct WorkshopComposerText: Equatable {
    private(set) var text = ""
    private(set) var editorID = UUID()

    var hasContent: Bool { text.hasDraftText }

    mutating func update(_ text: String, editorID: UUID) {
        guard self.editorID == editorID else { return }
        self.text = text
    }

    mutating func clearAfterSending() { self = WorkshopComposerText() }
}

#if canImport(Combine)
import Combine

@MainActor final class WorkshopComposerInput: ObservableObject {
    private var value = WorkshopComposerText()
    private(set) var replacementRevision = 0
    @Published private(set) var predictionState = WorkshopComposerPrediction()
    var prediction: WorkshopInputPrediction? { predictionState.suggestion }
    var text: String {
        get { value.text }
        set { updateText(newValue, editorID: editorID, fromEditor: false) }
    }
    var editorID: UUID { value.editorID }
    var snapshot: WorkshopComposerText { value }
    var onChange: (() -> Void)?

    func updateText(_ value: String, editorID: UUID, fromEditor: Bool = true) {
        var next = self.value
        next.update(value, editorID: editorID)
        guard next != self.value else { return }
        // UIKit already owns the edited text. Publish only changes to the
        // placeholder/send state, or an external replacement of the buffer.
        if !fromEditor || next.text.isEmpty != self.value.text.isEmpty || next.hasContent != self.value.hasContent {
            objectWillChange.send()
        }
        if !fromEditor { replacementRevision += 1 }
        self.value = next
        if !value.isEmpty { dismissPrediction() }
        onChange?()
    }

    func receivePrediction(_ prediction: WorkshopInputPrediction?, sourceTurnId: String?, ready: Bool) {
        var next = predictionState
        next.receive(prediction, sourceTurnId: sourceTurnId, ready: ready)
        if !text.isEmpty { next.dismiss() }
        if next != predictionState { predictionState = next }
    }

    func dismissPrediction() {
        guard prediction != nil else { return }
        predictionState.dismiss()
    }

    @discardableResult func acceptPrediction() -> Bool {
        guard text.isEmpty, let prediction else { return false }
        dismissPrediction()
        text = prediction.text
        return true
    }

    func clearAfterSending() {
        // Publish the empty value and its new identity together. An old editor
        // cannot observe a new identity paired with the previously sent text.
        var next = value
        next.clearAfterSending()
        objectWillChange.send()
        value = next
        onChange?()
    }
}
#endif

struct WorkshopDraftInput: Codable, Equatable, Sendable {
    var text: String
    var imageIds: [String]
}

struct WorkshopComposerDraft: Codable, Equatable, Sendable {
    var input: WorkshopDraftInput
    var editingMessageID: String?
    var originalInput: WorkshopDraftInput?
    var sendingMessageID: String?

    var isEmpty: Bool {
        input.text.isEmpty && input.imageIds.isEmpty && editingMessageID == nil && originalInput == nil
    }

    var hasUnsentInput: Bool {
        guard sendingMessageID == nil else { return false }
        return input.hasContent || originalInput?.hasContent == true
    }

    func matchesSentMessage(_ text: String, imageIds: [String], id: String) -> Bool {
        sendingMessageID == id && editingMessageID == nil && input.text.trimmingCharacters(in: .whitespacesAndNewlines) == text
            && input.imageIds == imageIds
    }
}

private extension WorkshopDraftInput {
    var hasContent: Bool {
        !imageIds.isEmpty || text.hasDraftText
    }
}

// All writes are ordered on one queue. A short, bounded window coalesces typing
// without postponing persistence indefinitely during continuous input.
final class WorkshopDraftWriter: @unchecked Sendable {
    private struct Pending {
        var draft: WorkshopComposerDraft
        var obsolete: Set<URL>
        var completion: @Sendable (Result<Void, Error>) -> Void
    }

    private let queue = DispatchQueue(label: "me.stackli.hako.workshop.drafts", qos: .utility)
    private let delay: TimeInterval
    private let writeFile: @Sendable (WorkshopComposerDraft, URL) throws -> Void
    private var pending: [URL: Pending] = [:]
    private var scheduled = false
    private var generation = 0

    init(delay: TimeInterval = 0.25,
         writeFile: @escaping @Sendable (WorkshopComposerDraft, URL) throws -> Void = { try WorkshopDraftDisk.write($0, to: $1) }) {
        self.delay = delay
        self.writeFile = writeFile
    }

    func write(_ draft: WorkshopComposerDraft, to file: URL, removing previous: URL? = nil,
               completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        queue.async {
            // A new composer can reuse an old key before migration is flushed.
            // Its newer input must survive the older migration's cleanup.
            for key in Array(self.pending.keys) where key != file {
                self.pending[key]?.obsolete.remove(file)
            }
            var obsolete = self.pending[file]?.obsolete ?? []
            if let previous, previous != file {
                obsolete.formUnion(self.pending.removeValue(forKey: previous)?.obsolete ?? [])
                obsolete.insert(previous)
            }
            obsolete.remove(file)
            self.pending[file] = Pending(draft: draft, obsolete: obsolete, completion: completion)
            guard !self.scheduled else { return }
            self.scheduled = true
            let generation = self.generation
            self.queue.asyncAfter(deadline: .now() + self.delay) {
                guard self.generation == generation else { return }
                self.drain()
            }
        }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.drain()
                continuation.resume()
            }
        }
    }

    private func drain() {
        generation += 1
        scheduled = false
        let writes = pending
        pending.removeAll()
        for (file, value) in writes {
            do {
                try writeFile(value.draft, file)
                // Remove old session keys only after their replacement is saved.
                for previous in value.obsolete {
                    try writeFile(WorkshopComposerDraft(input: WorkshopDraftInput(text: "", imageIds: [])), previous)
                }
                value.completion(.success(()))
            } catch {
                // Keep failed migrations and their cleanup keys for the next
                // explicit flush or edit instead of resurrecting an old draft.
                pending[file] = value
                value.completion(.failure(error))
            }
        }
    }
}

enum WorkshopDraftDisk {
    static func read(_ file: URL) throws -> WorkshopComposerDraft? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(WorkshopComposerDraft.self, from: Data(contentsOf: file))
    }

    static func write(_ draft: WorkshopComposerDraft, to file: URL) throws {
        if draft.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(draft)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        var url = file
        var flags = URLResourceValues(); flags.isExcludedFromBackup = false
        try url.setResourceValues(flags)
        var directory = file.deletingLastPathComponent()
        try directory.setResourceValues(flags)
    }
}
