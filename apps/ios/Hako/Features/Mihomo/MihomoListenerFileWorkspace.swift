import Foundation
import Combine

@MainActor final class MihomoListenerFileWorkspace: ObservableObject {
    @Published private(set) var draft: MihomoGroupDraft?
    @Published private(set) var snapshot: MihomoListenerFileSnapshot?
    @Published private(set) var working = false
    @Published private(set) var editable = false
    @Published private(set) var previewContent: String?
    @Published private(set) var applied = false
    @Published var error: String?
    @Published var message: String?
    private var connectionID: String?
    private var uncertain = false
    private(set) var exportedDraft: MihomoGroupDraft?
    private let sourceDraft: MihomoGroupDraft?
    var document: MihomoGroupDocument { draft?.document ?? .init(data: .object([:])) }
    var changes: [String] { draft?.changes ?? [] }
    var canApply: Bool { editable && !working && !uncertain && !changes.isEmpty }
    var canDiscard: Bool { !working && snapshot != nil && (!changes.isEmpty || !editable) }
    init(sourceDraft: MihomoGroupDraft?) { self.sourceDraft = sourceDraft }

    func load(_ store: MihomoStore) async {
        guard !working, let id = store.connection?.id else { return }
        working = true; editable = false; error = nil; previewContent = nil
        defer { working = false }
        do {
            let remote = try await store.withGroupAccess { try await $0.listenerFileSnapshot() }
            guard store.connection?.id == id else { throw MihomoFailure(message: "连接实例已变化，请重新打开。") }
            connectionID = id; snapshot = remote
            if remote.file == nil, let sourceDraft, !sourceDraft.changes.isEmpty {
                _ = try remote.exporting(sourceDraft)
                exportedDraft = sourceDraft
            }
            let saved = try MihomoCredentials.loadListenerFileDraft(connectionID: id, profileID: remote.profileID)
            if var saved, !saved.changes.isEmpty {
                try saved.updateListenerChanges()
                draft = saved
                guard saved.revision == remote.revision else {
                    error = "远端文件或合并配置已变化，原草稿已保留。请核对文件对比后丢弃草稿并重新编辑。"
                    return
                }
            } else {
                var next = try remote.draft
                if remote.file == nil, let sourceDraft, !sourceDraft.changes.isEmpty {
                    next.document = try remote.exporting(sourceDraft)
                    exportedDraft = sourceDraft
                    try next.updateListenerChanges()
                    try MihomoCredentials.saveListenerFileDraft(next, connectionID: id)
                }
                draft = next
            }
            editable = true
            if uncertain { message = "已重新读取文件；上次应用结果仍需核对。丢弃本机草稿不会撤销服务端文件。" }
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
    private func persist(_ value: MihomoGroupDraft) throws {
        guard editable, !working, let id = connectionID, snapshot != nil else { throw MihomoFailure(message: "请先成功读取 listeners 文件。") }
        var next = value
        try next.updateListenerChanges()
        try MihomoCredentials.saveListenerFileDraft(next, connectionID: id)
        draft = next; previewContent = nil; applied = false; error = nil; message = nil
    }
    func saveListener(_ form: MihomoListenerForm) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取配置。") }
        try next.document.saveListener(form)
        try persist(next)
    }
    func removeListener(_ value: MihomoJSON) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取配置。") }
        try next.document.removeListener(value["name"].text, expected: value)
        try persist(next)
    }
    func discard() throws {
        guard !working, let snapshot, let id = connectionID else { return }
        let next = try snapshot.draft
        try MihomoCredentials.clearListenerFileDraft(connectionID: id, profileID: snapshot.profileID)
        draft = next; previewContent = nil; uncertain = false; editable = true; exportedDraft = nil; error = nil; message = nil
    }
    func preview(_ store: MihomoStore) async {
        guard canApply, let snapshot, let draft, store.connection?.id == connectionID else { return }
        working = true; error = nil; previewContent = nil
        defer { working = false }
        do { previewContent = try await store.withGroupAccess { try await $0.previewListenerFile(snapshot, draft: draft) } }
        catch { self.error = error.localizedDescription }
    }
    func apply(_ store: MihomoStore) async {
        guard canApply, let snapshot, let draft, let content = previewContent, store.connection?.id == connectionID, let id = connectionID else { return }
        working = true; error = nil
        defer { working = false }
        do {
            let saved = try await store.withGroupAccess { try await $0.applyListenerFile(snapshot, draft: draft, content: content) }
            let next = try saved.draft
            try MihomoCredentials.clearListenerFileDraft(connectionID: id, profileID: next.profileID)
            self.snapshot = saved; self.draft = next; previewContent = nil; applied = true
            message = "listeners 文件已保存并参与合并，内核重启与合并结果已回查。"
            await store.refresh(.routing)
        } catch {
            uncertain = (error as? MihomoFailure)?.outcomeUnknown == true
            self.error = error.localizedDescription; previewContent = nil
        }
    }
}
