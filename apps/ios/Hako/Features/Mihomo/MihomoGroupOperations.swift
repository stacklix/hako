import Foundation

extension MihomoOperation {
    func groupSnapshot() async throws -> MihomoGroupDraft {
        guard let profile = try await profiles().first(where: { $0.active && !$0.layer }) else {
            throw MihomoFailure(message: "当前没有启用的基础配置。")
        }
        let snapshot = try await call(.control, ["profiles", profile.id, "editor"])
        guard snapshot["profile"]["id"].text == profile.id, snapshot["active"].flag,
              let conflicts = snapshot["conflicts"].array, conflicts.isEmpty,
              !snapshot["revision"].text.isEmpty, !snapshot["editableYaml"].text.isEmpty else {
            throw MihomoFailure(message: "可视化配置存在冲突或基础配置已变化，请先在配置管理端处理后刷新。")
        }
        let source = snapshot["editableYaml"].text
        let document = try MihomoGroupEngine.document(source, revision: snapshot["revision"].text)
        if document.data["rules"] != .null {
            guard let rules = document.data["rules"].array, rules.allSatisfy({ if case .string = $0 { return true }; return false }) else {
                throw MihomoFailure(message: "配置中的规则列表格式无效，原配置未改动。")
            }
        }
        return MihomoGroupDraft(profileID: profile.id, profileName: profile.name, revision: snapshot["revision"].text, source: source, document: document)
    }
    func previewGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON) async throws -> MihomoJSON {
        let current = try await call(.control, ["profiles", draft.profileID, "editor"])
        guard current["active"].flag, current["revision"].text == draft.revision,
              current["conflicts"].array?.isEmpty == true else {
            throw MihomoFailure(message: "远端配置已变化；草稿已保留，请重新读取后调整。")
        }
        let result = try await call(.control, ["profiles", draft.profileID, "editor", "preview"], method: "POST", body: .object(["patch": patch]))
        guard result["active"].flag, result["profile"]["id"].text == draft.profileID,
              result["conflicts"].array?.isEmpty == true, let diagnostics = result["diagnostics"].array,
              !diagnostics.contains(where: { $0["severity"].text == "error" }) else {
            throw MihomoFailure(message: "服务端配置预览发现冲突或无效引用。草稿已保留，尚未应用。")
        }
        // Other enabled overlays can replace groups/rules. Refuse an apparently successful edit
        // if the composed candidate does not actually contain all requested changes.
        let editable = try MihomoGroupEngine.document(result["editableYaml"].text)
        let composed = try MihomoGroupEngine.document(result["composedYaml"].text)
        for operation in patch["operations"].array ?? [] {
            guard let key = operation["target"]["path"].array?.first?.text,
                  editable.data[key] == draft.document.data[key], composed.data[key] == draft.document.data[key] else {
                throw MihomoFailure(message: "其他覆盖层改变了本次编辑的配置区段，请先处理覆盖顺序。尚未应用。")
            }
        }
        return result
    }
    func prepareGroupApply(_ draft: MihomoGroupDraft, patch: MihomoJSON) async throws -> MihomoGroupApplyVerification {
        _ = try await previewGroups(draft, patch: patch)
        let changesRules = patch["operations"].array?.contains { $0["target"]["path"].array?.first?.text == "rules" } == true
        var ruleVerification: MihomoRuleVerification?
        if changesRules {
            let original = try MihomoGroupEngine.document(draft.source)
            guard let rules = try await call(.core, ["rules"])["rules"].array else {
                throw MihomoFailure(message: "无法读取运行规则，尚未提交修改。")
            }
            ruleVerification = try MihomoRuleVerification(original: original.ruleValues, intended: draft.document.ruleValues, runtime: rules)
        }
        return .init(beforeKernel: try await call(.control, ["kernel", "status"]), rules: ruleVerification)
    }
    func applyGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON) async throws {
        let verification = try await prepareGroupApply(draft, patch: patch)
        _ = try await submitGroups(draft, patch: patch, verification: verification)
    }
    func submitGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON, verification: MihomoGroupApplyVerification) async throws -> MihomoGroupDraft {
        var acknowledged = false
        do {
            let result = try await call(.control, ["profiles", draft.profileID, "editor"], method: "PUT", body: .object(["patch": patch]))
            guard result["activeId"].text == draft.profileID else { throw MihomoFailure(message: "服务端未确认本次应用的配置。") }
            acknowledged = true
            return try await verifyAppliedGroups(draft, patch: patch, verification: verification)
        } catch {
            if !acknowledged, let status = (error as? MihomoFailure)?.status, (400..<500).contains(status) { throw error }
            let reason = (error as? MihomoFailure)?.message ?? "保存或状态回查的网络请求未完成。"
            throw MihomoFailure(message: (acknowledged ? "服务端已确认应用，但后续核对未通过：" : "保存与重启请求的最终结果未确认：")
                + reason + " 草稿已保留，可重新核对；不会重复保存或重启。", outcomeUnknown: true)
        }
    }
    /// Read-only recovery after a response is lost or a post-apply check fails.
    /// Reuses the original kernel/rule evidence instead of submitting the patch again.
    func verifyAppliedGroups(_ draft: MihomoGroupDraft, patch: MihomoJSON, verification: MihomoGroupApplyVerification) async throws -> MihomoGroupDraft {
        let saved: MihomoGroupDraft
        do { saved = try await groupSnapshot() }
        catch { throw MihomoFailure(message: "已保存配置读取失败：" + error.localizedDescription) }
        guard saved.profileID == draft.profileID else { throw MihomoFailure(message: "当前基础配置已变化。") }
        for operation in patch["operations"].array ?? [] {
            let key = operation["target"]["path"].array?.first?.text ?? ""
            guard saved.document.data[key] == draft.document.data[key] else { throw MihomoFailure(message: "已保存配置的「\(key)」与草稿不一致。") }
        }
        do { try await verifyKernel(command: "restart", before: verification.beforeKernel) }
        catch { throw MihomoFailure(message: "保存内容一致，但内核重启或内核 API 可用状态尚未确认。") }
        let runtime: MihomoJSON
        do { runtime = try await call(.core, ["proxies"])["proxies"] }
        catch { throw MihomoFailure(message: "运行分组读取失败：" + error.localizedDescription) }
        let original = try MihomoGroupEngine.document(draft.source)
        guard original.names.filter({ !draft.document.names.contains($0) }).allSatisfy({ runtime[$0] == .null }) else {
            throw MihomoFailure(message: "已删除分组仍在运行配置中。")
        }
        for group in draft.document.groups {
            let actual = runtime[group["name"].text]
            let type = ["select": "Selector", "url-test": "URLTest", "fallback": "Fallback", "load-balance": "LoadBalance"][group["type"].text]
            guard actual["all"].array != nil, type == nil || actual["type"].text == type else {
                throw MihomoFailure(message: "运行分组「\(group["name"].text)」未找到或类型与草稿不一致。")
            }
        }
        if let rules = verification.rules {
            let runtimeRules: [MihomoJSON]?
            do { runtimeRules = try await call(.core, ["rules"])["rules"].array }
            catch { throw MihomoFailure(message: "运行规则读取失败：" + error.localizedDescription) }
            guard let runtimeRules, rules.matches(runtimeRules) else {
                throw MihomoFailure(message: "运行规则内容或顺序与草稿不一致。")
            }
        }
        return saved
    }
}
