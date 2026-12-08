import Foundation
import Combine

@MainActor final class MihomoGroupWorkspace: ObservableObject {
    @Published private(set) var draft: MihomoGroupDraft?
    @Published private(set) var baseline: MihomoGroupDraft?
    @Published private(set) var working = false
    @Published private(set) var editable = false
    @Published var error: String?
    @Published var message: String?
    @Published private(set) var previewReady = false
    @Published private(set) var previewSource: String?
    private var connectionID: String?
    private var previewPatch: MihomoJSON?
    private var uncertain = false
    private var applyVerification: MihomoGroupApplyVerification?
    private var submittedDraft: MihomoGroupDraft?
    private var submittedPatch: MihomoJSON?
    var instanceID: String? { connectionID }
    var document: MihomoGroupDocument { draft?.document ?? .init(data: .object([:])) }
    var changes: [String] { draft?.changes ?? [] }
    var canApply: Bool { editable && !working && !changes.isEmpty && !uncertain }

    var canDiscard: Bool { !working && baseline != nil && (!changes.isEmpty || !editable) }
    var canRecheck: Bool { !working && uncertain && applyVerification != nil && submittedDraft != nil && submittedPatch != nil }

    func load(_ store: MihomoStore) async {
        guard !working, let id = store.connection?.id else { return }
        if connectionID != id {
            draft = nil; baseline = nil; previewPatch = nil; previewReady = false; uncertain = false
            applyVerification = nil; submittedDraft = nil; submittedPatch = nil
        }
        working = true; editable = false; error = nil; previewSource = nil; previewReady = false; previewPatch = nil
        defer { working = false }
        do {
            let remote = try await store.withGroupAccess { try await $0.groupSnapshot() }
            guard store.connection?.id == id else { throw MihomoFailure(message: "连接实例已变化，请重新打开。") }
            baseline = remote; connectionID = id
            let saved = try MihomoCredentials.loadGroupDraft(connectionID: id, profileID: remote.profileID)
            if let saved, !saved.changes.isEmpty {
                draft = saved
                if saved.revision != remote.revision {
                    error = "远端配置已更新；旧草稿保留但不能直接应用。请核对后丢弃草稿，重新编辑。"
                    return
                }
            } else { draft = remote }
            editable = true
            if uncertain { message = "已重新读取保存内容；请重新核对应用结果，确认运行状态。" }
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
    private func persist(_ next: MihomoGroupDraft) throws {
        guard editable, !working, let id = connectionID else { throw MihomoFailure(message: "草稿尚未成功读取或正在执行操作。") }
        var value = next
        if value.document == baseline?.document { value.changes = [] }
        try MihomoCredentials.saveGroupDraft(value, connectionID: id)
        draft = value; previewSource = nil; previewPatch = nil; previewReady = false; error = nil; message = nil
    }
    func save(_ form: MihomoGroupForm) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取当前配置。") }
        try next.document.save(form)
        next.changes.append((form.originalName == nil ? "新建 " : "修改 ") + form.name.trimmingCharacters(in: .whitespacesAndNewlines) + " · " + form.type.rawValue)
        if let old = form.originalName, old != form.name { next.changes.append("重命名 " + old + "，同步更新引用") }
        try persist(next)
    }
    func remove(_ name: String, replacement: String?) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取当前配置。") }
        try next.document.remove(name, replacement: replacement)
        next.changes.append("删除 " + name + (replacement.map { "，引用替换为 " + $0 } ?? ""))
        try persist(next)
    }
    func saveRule(_ form: MihomoRuleForm) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取当前配置。") }
        try next.document.saveRule(form)
        next.changes.append(form.originalRule.map { "修改规则：\n" + $0 + "\n→ " + form.preview } ?? "新增规则：" + form.preview)
        try persist(next)
    }
    func removeRule(at index: Int, expected: String) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取当前配置。") }
        try next.document.removeRule(at: index, expected: expected)
        next.changes.append("删除规则：" + expected)
        try persist(next)
    }
    func moveRules(from offsets: IndexSet, to destination: Int) throws {
        guard var next = draft else { throw MihomoFailure(message: "请先读取当前配置。") }
        let before = next.document.ruleValues
        try next.document.moveRules(from: offsets, to: destination)
        guard before != next.document.ruleValues else { return }
        next.changes.append("调整规则匹配顺序")
        try persist(next)
    }
    func discard() throws {
        guard !working, let baseline else { return }
        try clearDraft(baseline); uncertain = false; editable = true; error = nil; message = nil
    }
    private func clearDraft(_ remote: MihomoGroupDraft) throws {
        guard let id = connectionID else { return }
        try MihomoCredentials.clearGroupDraft(connectionID: id, profileID: remote.profileID)
        draft = remote; previewSource = nil; previewPatch = nil; previewReady = false
        uncertain = false; applyVerification = nil; submittedDraft = nil; submittedPatch = nil
    }
    func preview(_ store: MihomoStore) async {
        guard canApply, let draft, store.connection?.id == connectionID else { return }
        working = true; error = nil; previewReady = false
        defer { working = false }
        do {
            let patch = try MihomoGroupEngine.patch(draft)
            guard patch["operations"].array?.isEmpty == false else { throw MihomoFailure(message: "草稿与远端配置一致，没有需要应用的变更。") }
            let result = try await store.withGroupAccess { try await $0.previewGroups(draft, patch: patch) }
            guard !result["editableYaml"].text.isEmpty else { throw MihomoFailure(message: "服务端未返回完整配置预览。") }
            previewSource = result["editableYaml"].text
            previewPatch = patch; previewReady = true
        } catch { self.error = error.localizedDescription }
    }
    func apply(_ store: MihomoStore) async {
        guard canApply, previewReady, let draft, let patch = previewPatch, store.connection?.id == connectionID else { return }
        working = true; error = nil
        defer { working = false }
        do {
            let remote = try await store.withGroupAccess { operation in
                let verification = try await operation.prepareGroupApply(draft, patch: patch)
                applyVerification = verification; submittedDraft = draft; submittedPatch = patch
                return try await operation.submitGroups(draft, patch: patch, verification: verification)
            }
            try clearDraft(remote); baseline = remote
            message = "配置已应用，保存内容、内核、分组与变更规则已回查。"
            await store.refresh(.routing)
        } catch {
            uncertain = (error as? MihomoFailure)?.outcomeUnknown == true
            errorMessage(error)
        }
    }
    func recheck(_ store: MihomoStore) async {
        guard canRecheck, let verification = applyVerification, let submittedDraft, let submittedPatch,
              store.connection?.id == connectionID else { return }
        working = true; error = nil
        defer { working = false }
        do {
            let remote = try await store.withGroupAccess {
                try await $0.verifyAppliedGroups(submittedDraft, patch: submittedPatch, verification: verification)
            }
            try clearDraft(remote); baseline = remote
            message = "保存内容、内核和运行配置已重新核对通过；未重复保存或重启。"
            await store.refresh(.routing)
        } catch { self.error = "重新核对未通过：" + error.localizedDescription }
    }
    private func errorMessage(_ failure: Error) {
        error = failure.localizedDescription; previewReady = false; previewPatch = nil; previewSource = nil
    }
}
