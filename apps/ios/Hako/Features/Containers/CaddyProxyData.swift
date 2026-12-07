import Foundation
import Combine

@MainActor final class CaddyProxyData: ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var loading = false
    @Published private(set) var applying = false
    @Published private(set) var formatting = false
    @Published private(set) var previewError: String?
    @Published private(set) var preparedPreview: CaddyProxyPreparedPreview?
    private var preparedScope: String?
    @Published private(set) var error: String?
    @Published private(set) var message: String?
    @Published private(set) var uncertain = false
    @Published private(set) var document: CaddyProxyDocument?
    @Published private(set) var importPlan: CaddyImportPlan?
    @Published private(set) var pendingImport = false
    @Published private(set) var draftMessage: String?
    @Published private(set) var draftError: String?
    @Published private(set) var draftConflict = false
    @Published private(set) var savingDraft = false
    @Published private(set) var pendingRouteUpdate: HakoRouteTokenVault.Pending?
    @Published private(set) var routeStorageError: String?
    @Published var configuration = CaddyProxyConfiguration() { didSet { preparedPreview = nil; scheduleDraftSave() } }
    private var context: String?
    private var projectID: String?
    private var workingDirectory: String?
    private var ticket: UUID?
    private var draftReadFailed = false
    private var draftRevision = UUID()
    private let drafts = CaddyProxyDraftPersistence.shared
    private let routeTokens: HakoRouteTokenVault
    init(routeTokens: HakoRouteTokenVault = HakoRouteTokens.shared) { self.routeTokens = routeTokens }
    var dirty: Bool { pendingImport || (document.map { configuration != $0.configuration } ?? false) }
    var editable: Bool { document != nil && !loading && !applying && !formatting && !uncertain && !draftReadFailed && pendingRouteUpdate == nil && routeStorageError == nil }
    var previewReady: Bool {
        guard let document, let preparedPreview else { return false }
        return preparedScope == context && preparedPreview.matches(document: document, configuration: configuration)
    }
    var canApply: Bool { editable && dirty && !draftConflict && !savingDraft && previewReady && preparedPreview?.hasChanges == true }
    var canRecoverRouteUpdate: Bool {
        guard let pendingRouteUpdate, let context, document != nil, projectID != nil, workingDirectory != nil else { return false }
        return pendingRouteUpdate.scope == context && !loading && !applying && routeStorageError == nil
    }
    var routeUpdateApplications: [String] {
        guard let entries = try? routeTokens.snapshot().entries, let tokens = try? CaddyRouteTokenPlan.tokens(configuration) else { return [] }
        return tokens.keys.filter { tokens[$0] != entries[$0]?.token }.sorted()
    }

    private func refreshRouteState() {
        do { pendingRouteUpdate = try routeTokens.snapshot().pending; routeStorageError = nil }
        catch { routeStorageError = "无法读取路由凭据更新状态，请重新读取后重试。" }
    }

    func rotateRouteTokenDraft() async -> Bool {
        guard editable else { return false }
        do {
            let next = try CaddyRouteTokenPlan.rotated(configuration)
            try await saveConfiguration(next)
            message = "已为当前配置的各 App ID 生成候选 Token。核对预览并应用后，才会更新主应用。"
            error = nil
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func ruleHasDraft(_ rule: CaddyProxyRule, siteID: String) -> Bool {
        guard let document else { return true }
        return CaddyProxySavedDraft.ruleHasChanges(rule, siteID: siteID, baseline: document.configuration, current: configuration)
    }

    private func enqueueDraft() throws -> Task<Void, Error>? {
        guard !loading, !applying, !pendingImport, pendingRouteUpdate == nil, let context, let document else { return nil }
        guard !draftReadFailed else { throw CaddyProxyError("无法读取已有本地草稿，原记录未改动，请重新读取后重试。") }
        let snapshot = dirty || uncertain ? CaddyProxySavedDraft(scope: context, baseline: document.source,
            configuration: configuration, uncertain: uncertain, savedAt: .now) : nil
        let revision = UUID(); draftRevision = revision
        let task = try drafts.write(snapshot, scope: context)
        savingDraft = true
        Task { [weak self] in
            do {
                try await task.value
                guard let self, self.context == context, self.draftRevision == revision else { return }
                self.savingDraft = false; self.draftError = nil
                self.draftMessage = snapshot == nil ? nil : self.draftConflict ?
                    "草稿已保存在本机；服务器 Caddyfile 已变化，禁止直接应用。请先核对，或重新读取并丢弃草稿。" :
                    self.uncertain ? "草稿已保存在本机，但应用结果未确认，请先核对 Caddyfile 与运行状态。" :
                    "草稿已保存在本机，尚未应用到 Caddyfile。"
            } catch {
                guard let self, self.context == context, self.draftRevision == revision else { return }
                self.savingDraft = false
                self.draftError = "本地草稿保存失败，修改仍在当前页面，请重试保存。"
            }
        }
        return task
    }
    private func scheduleDraftSave() {
        do { _ = try enqueueDraft() }
        catch { savingDraft = false; draftError = "本地草稿尚未保存，请检查配置后重试。" }
    }
    func flushDraft() async throws {
        do { try await enqueueDraft()?.value }
        catch { throw CaddyProxyError("无法保存本地草稿，编辑页已保留，请重试。") }
    }
    func saveConfiguration(_ next: CaddyProxyConfiguration) async throws {
        guard editable else { throw CaddyProxyError("当前配置不可编辑，请重新读取后重试。") }
        let previous = configuration
        let next = try next.withoutPathAuthentication().validated()
        configuration = try CaddyRouteTokenPlan.mergingEdit(previous: previous, next: next)
        do { try await flushDraft() }
        catch { configuration = previous; throw error }
    }

    static func scope(connection: String, agent: String, details: ArcaneContainerDetails) -> String {
        [connection, agent, details.id, details.project ?? "", details.labels?["com.docker.compose.service"] ?? ""].joined(separator: "\u{1f}")
    }

    func load(client: ArcaneClient, agent: String, details: ArcaneContainerDetails, discard: Bool = false, importExisting: Bool = false) async {
        let scope = Self.scope(connection: client.connection.id + "\u{1e}" + client.connection.address, agent: agent, details: details)
        guard !applying && !formatting else { return }
        refreshRouteState()
        if context == scope && !discard && (dirty || uncertain) { return }
        let current = UUID(); ticket = current
        preparedPreview = nil; previewError = nil
        loading = true
        if context != scope {
            document = nil; available = false; configuration = .init(); context = scope; uncertain = false; importPlan = nil; pendingImport = false
            draftConflict = false; draftReadFailed = false; draftMessage = nil; draftError = nil; savingDraft = false; draftRevision = UUID()
        }
        if discard { document = nil; importPlan = nil; pendingImport = false }
        error = nil
        defer { if ticket == current { loading = false } }
        guard details.labels?["com.docker.compose.service"] == "caddy", let name = details.project else { available = false; return }
        do {
            let loaded = try await HTTPTransport.metadataOnly.withValue(true) {
                let projects = try await client.projects(agent)
                let directory = details.composeInfo?.workingDir ?? details.labels?["com.docker.compose.project.working_dir"]
                let project = try ArcaneProjectSummary.resolve(projects, name: name, workingDir: directory)
                let file = try await client.workspaceFile(agent, project: project.id, path: "Caddyfile")
                return (project, directory, file)
            }
            try Task.checkCancellation()
            guard ticket == current else { return }
            guard let content = loaded.2.content, loaded.2.viewable else { throw CaddyProxyError("项目根目录 Caddyfile 不可读取。") }
            var savedDraft: CaddyProxySavedDraft?
            if !discard && !importExisting {
                do { savedDraft = try await drafts.read(scope: scope); draftReadFailed = false }
                catch { draftReadFailed = true; draftError = "无法读取本地草稿，原记录未改动；请重新读取后重试。" }
                guard ticket == current else { return }
            }
            available = CaddyProxyDocument.optedIn(content)
            guard available || importExisting || savedDraft != nil || pendingRouteUpdate?.scope == scope else { document = nil; return }
            guard loaded.2.editable else { throw CaddyProxyError("Caddyfile 已被设为只读或由 Git 同步管理，不能在此接管。") }
            let project = try await HTTPTransport.metadataOnly.withValue(true) { try await client.projectDocument(agent, project: loaded.0.id) }
            try Task.checkCancellation()
            guard ticket == current else { return }
            guard project.name == name else { throw CaddyProxyError("Arcane 返回的项目名称不一致，请重新读取。") }
            guard project.isArchived != true, project.gitOpsManagedBy?.isEmpty != false else { throw CaddyProxyError("项目已归档或由 Git 同步管理，不能应用配置。") }
            if let pending = pendingRouteUpdate, pending.scope == scope {
                document = try Self.baselineDocument(pending.baseline)
                configuration = try CaddyProxyDocument(source: pending.proposed).configuration
                uncertain = true; pendingImport = false; importPlan = nil; available = true
                draftConflict = false
                draftMessage = "路由 Token 更新未完成。已恢复同一批候选值，请核查并恢复，勿重新生成。"
            } else if let savedDraft {
                document = try CaddyProxyDocument(source: savedDraft.baseline)
                configuration = savedDraft.configuration
                uncertain = savedDraft.uncertain; pendingImport = false; importPlan = nil; available = true
                draftConflict = savedDraft.conflicts(with: content)
                draftMessage = draftConflict ? "已恢复本地草稿；服务器 Caddyfile 已变化，禁止直接应用。请先核对，或重新读取并丢弃草稿。" :
                    (savedDraft.uncertain ? "已恢复本地草稿，但上次应用结果未确认，请先核对 Caddyfile 与运行状态。" : "已恢复本地草稿，尚未应用到 Caddyfile。")
            } else if importExisting {
                if let managed = try? CaddyProxyDocument(source: content), !managed.configuration.sites.isEmpty {
                    document = managed; configuration = managed.configuration; importPlan = nil; pendingImport = false; available = true
                } else {
                    let plan = try CaddyFileImporter.plan(source: content)
                    importPlan = plan; pendingImport = true; document = plan.document; configuration = plan.configuration; available = false
                }
            } else {
                let parsed = try CaddyProxyDocument(source: content)
                document = parsed; configuration = parsed.configuration; importPlan = nil; pendingImport = false
            }
            if discard && pendingRouteUpdate?.scope != scope {
                try await drafts.write(nil, scope: scope).value
                guard ticket == current else { return }
                draftConflict = false; draftReadFailed = false; draftMessage = nil; draftError = nil
            }
            // Do not alter a journaled transaction while recovering it. Ordinary
            // edits remove path authentication as a visible, unapplied draft.
            if pendingRouteUpdate?.scope != scope {
                configuration = configuration.withoutPathAuthentication()
            }
            projectID = loaded.0.id
            workingDirectory = loaded.1
            if savedDraft == nil && pendingRouteUpdate?.scope != scope { uncertain = false }
            message = importExisting && !pendingImport ? "文件已由 Hako 管理，可在反向代理页核对。未重复执行导入或重载。" : nil
        } catch is CancellationError { }
        catch {
            guard ticket == current else { return }
            document = nil
            // Never render source or API error bodies, which may contain secrets.
            self.error = (error as? CaddyProxyError)?.message ?? (error as? ArcaneFailure)?.message ?? "无法读取 Caddy 配置。"
        }
    }

    func preparePreview(store: ArcaneStore, agent: String, details: ArcaneContainerDetails) async {
        guard editable, let document, let context else { return }
        formatting = true; preparedPreview = nil; previewError = nil
        let snapshot = configuration
        defer { formatting = false }
        do {
            let proposed = try CaddyProxyDocument(source: document.preview(snapshot, scope: .full))
            let client = try store.client()
            guard context == Self.scope(connection: client.connection.id + "\u{1e}" + client.connection.address, agent: agent, details: details) else {
                throw CaddyProxyError("连接、Agent 或容器已改变，请重新读取。")
            }
            let lease = try store.beginTerminalSession()
            defer { store.endTerminalSession(lease) }
            let current = try await HTTPTransport.metadataOnly.withValue(true) { try await client.details(agent, id: details.id) }
            guard Self.scope(connection: client.connection.id + "\u{1e}" + client.connection.address, agent: agent, details: current) == context,
                  current.state?.status == "running", current.state?.running != false else {
                throw CaddyProxyError("容器身份或运行状态已改变，请刷新后重新生成预览。")
            }
            let command = try CaddyProxyFormatting.script(original: document.original(scope: .managed), proposed: proposed.original(scope: .managed))
            let output = CaddyProxyFormattingOutput()
            let code = try await HTTPTransport.metadataOnly.withValue(true) {
                let channel = try ArcaneSocketTerminal(client: client, environment: agent, container: current.id)
                return try await ArcaneCommandExecutor.run(channel: channel, command: command, maxScriptBytes: 900_000) {
                    await output.append($0)
                }
            }
            guard code == 0 else {
                throw CaddyProxyError(code == 42 ? "目标 Caddy 格式化失败，请检查配置语法后重试。" : "无法生成格式化预览，请检查 Caddy 运行状态、配置大小和临时目录权限。")
            }
            try Task.checkCancellation()
            let formatted = try CaddyProxyFormatting.decode(await output.result())
            let preview = try CaddyProxyPreparedPreview(document: document, configuration: snapshot,
                formattedOriginal: formatted.original, formattedProposed: formatted.proposed)
            guard self.context == context, self.document?.source == document.source, configuration == snapshot else {
                throw CaddyProxyError("预览期间配置已变化，请重新生成预览。")
            }
            preparedScope = context; preparedPreview = preview
        } catch is CancellationError { }
        catch {
            // Terminal output may contain credentials; never publish raw diagnostics.
            previewError = (error as? CaddyProxyError)?.message ?? "无法取得目标 Caddy 的格式化结果，请检查连接后重试。"
        }
    }

    private static func baselineDocument(_ source: String) throws -> CaddyProxyDocument {
        if let document = try? CaddyProxyDocument(source: source) { return document }
        return try CaddyFileImporter.plan(source: source).document
    }

    func apply(store: ArcaneStore, agent: String, details: ArcaneContainerDetails, recoverRouteUpdate: Bool = false) async {
        guard (recoverRouteUpdate ? canRecoverRouteUpdate : canApply), let document, let projectID, let context else { return }
        applying = true; error = nil; message = "正在检查文件与容器…"
        var operation: HakoRouteTokenVault.Pending?
        var dispatched = false
        var provenUnwritten = false
        defer { refreshRouteState(); applying = false; scheduleDraftSave() }
        do {
            let proposed: String
            let expected: CaddyProxyConfiguration
            if recoverRouteUpdate {
                guard let pending = try routeTokens.snapshot().pending, pending.scope == context else { throw HakoRouteTokenError.conflict }
                operation = pending
                proposed = pending.proposed
                expected = try CaddyProxyDocument(source: proposed).configuration
                guard try CaddyRouteTokenPlan.tokens(expected) == pending.tokens else { throw HakoRouteTokenError.record }
                guard try CaddyRouteTokenPlan.definitions(expected) == pending.applications else { throw HakoRouteTokenError.record }
            } else {
                guard previewReady, let preview = preparedPreview else {
                    throw CaddyProxyError("请先生成并核对目标 Caddy 的格式化预览。")
                }
                proposed = preview.proposed
                expected = preview.configuration
                let tokens = try CaddyRouteTokenPlan.prepared(configuration: configuration, vault: routeTokens)
                operation = try routeTokens.prepare(scope: context, baseline: document.source, proposed: proposed, tokens: tokens,
                    applications: CaddyRouteTokenPlan.definitions(configuration))
                refreshRouteState()
            }
            let client = try store.client()
            guard let workingDirectory else { throw CaddyProxyError("容器未提供 Compose 工作目录，无法可靠核对 Caddyfile 挂载。") }
            guard context == Self.scope(connection: client.connection.id + "\u{1e}" + client.connection.address, agent: agent, details: details) else {
                throw CaddyProxyError("连接、Agent 或容器已改变，请重新读取。")
            }
            let lease = try store.beginTerminalSession()
            defer { store.endTerminalSession(lease) }
            try await HTTPTransport.metadataOnly.withValue(true) {
                let current = try await client.details(agent, id: details.id)
                guard Self.scope(connection: client.connection.id + "\u{1e}" + client.connection.address, agent: agent, details: current) == context,
                      current.state?.status == "running", current.state?.running != false else { throw CaddyProxyError("容器身份或运行状态已改变，请刷新后再应用。") }
                try CaddyProxyApply.checkMounts(current, workingDirectory: workingDirectory)
                let project = try await client.projectDocument(agent, project: projectID)
                guard project.name == current.project else { throw CaddyProxyError("Compose 项目归属已改变，尚未写入。") }
                guard project.isArchived != true, project.gitOpsManagedBy?.isEmpty != false else { throw CaddyProxyError("项目已归档或由 Git 同步管理。") }
                let file = try await client.workspaceFile(agent, project: projectID, path: "Caddyfile")
                guard file.editable, let source = file.content else { throw CaddyProxyError("Caddyfile 不可读取或写入，尚未执行。") }
                var candidate = proposed
                if recoverRouteUpdate, let operation {
                    // Recovery reuses the exact journaled values. Accept only the
                    // original file or this candidate's formatted equivalent.
                    let matchesCandidate: Bool
                    if let parsed = try? CaddyProxyDocument(source: source), let target = try? CaddyProxyDocument(source: proposed) {
                        let sameRules = try CaddyProxyDocument.managed(parsed.configuration) == CaddyProxyDocument.managed(target.configuration)
                        matchesCandidate = parsed.prefix == target.prefix && parsed.suffix == target.suffix && sameRules
                    } else { matchesCandidate = false }
                    guard source == operation.baseline || matchesCandidate else {
                        throw CaddyProxyError("磁盘配置与更新前、候选配置均不一致，请先核查外部修改，待执行记录已保留。")
                    }
                    if matchesCandidate { candidate = source }
                } else {
                    guard source == document.source else { throw CaddyProxyError("Caddyfile 已被外部修改，尚未写入。请重新读取后核对。") }
                }
                let token = UUID().uuidString.lowercased()
                let command = try CaddyProxyApply.script(baseline: source, proposed: candidate, token: token)
                let channel = try ArcaneSocketTerminal(client: client, environment: agent, container: current.id)
                if let operation { try routeTokens.mark(operation.id, phase: .dispatched) }
                dispatched = true
                message = "正在校验、备份、写入并重载 Caddy…"
                // Shell echo is disabled by the executor. Never retain command
                // output, Caddy diagnostics or encoded configuration in logs.
                let code = try await ArcaneCommandExecutor.run(channel: channel, command: command, maxScriptBytes: 900_000) { _ in }
                guard code == 0 else {
                    let failure = CaddyProxyApply.failure(code, token: token)
                    provenUnwritten = !failure.outcomeUnknown
                    throw failure
                }
                // The confirmed formatted preview is written verbatim. Verify
                // exact bytes as well as the configuration after reload.
                let saved: ArcaneWorkspaceContent
                do { saved = try await client.workspaceFile(agent, project: projectID, path: "Caddyfile") }
                catch { throw ArcaneFailure(message: "配置已写入并重载，但无法重新读取格式化后的文件。请重新读取核对，勿重复应用。", outcomeUnknown: true) }
                guard let content = saved.content, content == candidate,
                      let parsed = try? CaddyProxyDocument(source: content),
                      try CaddyProxyDocument.sameConfiguration(parsed.configuration, expected) else {
                    throw ArcaneFailure(message: "配置已写入并重载，但重新读取的文件与本次规则不一致。请核对文件，勿重复应用。", outcomeUnknown: true)
                }
                if let operation {
                    try routeTokens.mark(operation.id, phase: .reloaded)
                    message = "Caddy 已重载，正在更新主应用路由 Token…"
                    try routeTokens.commit(operation.id)
                }
                self.document = parsed
                self.configuration = self.document!.configuration.withoutPathAuthentication()
                available = true; pendingImport = false; importPlan = nil
                draftConflict = false; uncertain = false
                message = "配置已校验、备份并写入，Caddy 重载成功。" + (operation == nil ? "" : "主应用路由 Token 已同步。") + "\n备份：\(CaddyProxyApply.backupRoot)/\(token).Caddyfile"
            }
        } catch {
            // Recovery preflight failure does not erase a previously dispatched operation.
            if let operation, !recoverRouteUpdate && (!dispatched || provenUnwritten) {
                do { try routeTokens.discardUnwritten(operation.id) }
                catch { routeStorageError = "无法清理待执行记录，请重新读取并核查。" }
            }
            refreshRouteState()
            uncertain = pendingRouteUpdate?.scope == context || (error as? ArcaneFailure)?.outcomeUnknown == true
            self.error = (error as? CaddyProxyError)?.message ?? (error as? ArcaneFailure)?.message ??
                (error as? HakoRouteTokenError)?.localizedDescription ?? "配置或主应用凭据更新未能确认，请核查并恢复。"
            message = nil
        }
    }

    func cancelImport() {
        guard !applying, !uncertain else { return }
        if pendingImport { document = nil; configuration = .init(); importPlan = nil; pendingImport = false }
    }
}
