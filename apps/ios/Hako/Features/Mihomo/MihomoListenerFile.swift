import Foundation

extension MihomoOperation {
    func listenerFileSnapshot() async throws -> MihomoListenerFileSnapshot {
        let profiles = try await profiles()
        guard let base = profiles.first(where: { $0.active && !$0.layer }) else { throw MihomoFailure(message: "请先启用基础配置。") }
        let editor = try await call(.control, ["profiles", base.id, "editor"])
        guard editor["profile"]["id"].text == base.id, editor["active"].flag,
              editor["conflicts"].array?.isEmpty == true, !editor["revision"].text.isEmpty,
              !editor["composedYaml"].text.isEmpty else { throw MihomoFailure(message: "基础配置合成存在冲突或尚未成功读取。") }
        let named = profiles.filter { $0.name == "listeners" && $0.raw["baseProfileId"].text == base.id }
        guard named.count <= 1, named.allSatisfy({ $0.raw["type"].text == "merge" && $0.raw["managedBy"].text.isEmpty }) else {
            throw MihomoFailure(message: "已有同名 listeners 配置不适合写入，请先在配置管理端处理。")
        }
        var file: MihomoJSON?, content = ""
        if let target = named.first {
            let detail = try await call(.control, ["profiles", target.id])
            guard detail["meta"]["id"].text == target.id, detail["meta"]["name"].text == "listeners",
                  detail["meta"]["type"].text == "merge", detail["meta"]["managedBy"].text.isEmpty,
                  detail["meta"]["baseProfileId"].text == base.id, case .string(let text) = detail["content"] else {
                throw MihomoFailure(message: "listeners 文件内容未成功读取。")
            }
            file = detail["meta"]; content = text
        }
        var document = try MihomoGroupEngine.document(editor["composedYaml"].text)
        if file != nil {
            let stored = try MihomoGroupEngine.document(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : content)
            guard stored.data["listeners"] == .null || stored.data["listeners"].array != nil else { throw MihomoFailure(message: "listeners 文件中的监听器列表格式无效。") }
            var root = document.data.object
            if stored.data["listeners"] != .null { root["listeners"] = stored.data["listeners"] }
            document.data = .object(root)
        }
        guard document.data["listeners"] == .null || document.data["listeners"].array != nil else {
            throw MihomoFailure(message: "合成配置中的监听器列表格式无效。")
        }
        let fingerprint = try MihomoListenerFileSnapshot.json(.object([
            "baseRevision": editor["revision"], "composition": editor["composition"],
            "composed": try MihomoGroupEngine.document(editor["composedYaml"].text).data,
            "file": file ?? .null, "content": .string(content)
        ]))
        return .init(baseRevision: editor["revision"].text, profileID: base.id, profileName: base.name,
                     file: file, content: content, revision: try MihomoGroupEngine.revision(fingerprint), document: document)
    }
    func previewListenerFile(_ snapshot: MihomoListenerFileSnapshot, draft: MihomoGroupDraft) async throws -> String {
        let current = try await listenerFileSnapshot()
        guard current.revision == snapshot.revision, current.profileID == draft.profileID, draft.revision == snapshot.revision else {
            throw MihomoFailure(message: "远端配置或 listeners 文件已变化，草稿保留，请重新读取后核对。")
        }
        return try MihomoGroupEngine.listenerFile(snapshot.content, listeners: draft.document.listeners)
    }
    func applyListenerFile(_ snapshot: MihomoListenerFileSnapshot, draft: MihomoGroupDraft, content: String) async throws -> MihomoListenerFileSnapshot {
        guard try await previewListenerFile(snapshot, draft: draft) == content else { throw MihomoFailure(message: "文件预览已变化，请重新预览。") }
        let before = try await call(.control, ["kernel", "status"])
        var dispatched = false
        do {
            var target = snapshot.file
            if target == nil {
                dispatched = true
                let created = try await call(.control, ["profiles"], method: "POST", body: .fields([
                    "name": "listeners", "type": "merge", "content": "{}\n", "baseProfileId": snapshot.profileID
                ]))
                guard !created["id"].text.isEmpty, created["name"].text == "listeners", created["type"].text == "merge",
                      created["baseProfileId"].text == snapshot.profileID else {
                    throw MihomoFailure(message: "新建文件的类型或关联基础配置未确认。")
                }
                target = created
            }
            guard let target else { throw MihomoFailure(message: "listeners 文件尚未创建。") }
            dispatched = true
            _ = try await call(.control, ["profiles", target["id"].text], method: "PUT", body: .object(["content": .string(content), "enabled": .bool(true)]))
            let saved = try await listenerFileSnapshot()
            guard saved.file?["id"].text == target["id"].text, saved.file?["enabled"] != .bool(false), saved.content == content else {
                throw MihomoFailure(message: "listeners 文件保存回查不匹配。")
            }
            try await verifyListenerComposition(draft)
            _ = try await call(.control, ["profiles", snapshot.profileID, "activate"], method: "POST")
            try await verifyKernel(command: "restart", before: before)
            try await verifyListenerComposition(draft)
            return try await listenerFileSnapshot()
        } catch {
            if dispatched {
                // Never replay a create/update/activation after an uncertain response.
                throw MihomoFailure(message: "listeners 文件的保存或应用未全部确认，草稿已保留。请重新读取并核对文件与内核状态，勿直接重复提交。", outcomeUnknown: true)
            }
            throw error
        }
    }
    private func verifyListenerComposition(_ draft: MihomoGroupDraft) async throws {
        let editor = try await call(.control, ["profiles", draft.profileID, "editor"])
        guard editor["active"].flag, editor["profile"]["id"].text == draft.profileID,
              editor["conflicts"].array?.isEmpty == true,
              let diagnostics = editor["diagnostics"].array, !diagnostics.contains(where: { $0["severity"].text == "error" }),
              try MihomoGroupEngine.document(editor["composedYaml"].text).listeners == draft.document.listeners else {
            throw MihomoFailure(message: "其他合并文件或脚本改变了监听器内容，尚未确认应用。")
        }
    }
}
