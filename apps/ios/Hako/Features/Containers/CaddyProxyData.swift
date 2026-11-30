import Foundation
import Combine

@MainActor final class CaddyProxyData: ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var loading = false
    @Published private(set) var applying = false
    @Published private(set) var error: String?
    @Published private(set) var message: String?
    @Published private(set) var uncertain = false
    @Published private(set) var document: CaddyProxyDocument?
    @Published private(set) var importPlan: CaddyImportPlan?
    @Published private(set) var pendingImport = false
    @Published var configuration = CaddyProxyConfiguration()
    private var context: String?
    private var projectID: String?
    private var workingDirectory: String?
    private var ticket: UUID?
    var dirty: Bool { pendingImport || (document.map { configuration != $0.configuration } ?? false) }
    var editable: Bool { document != nil && !loading && !applying && !uncertain }

    static func scope(connection: String, agent: String, details: ArcaneContainerDetails) -> String {
        [connection, agent, details.id, details.project ?? "", details.labels?["com.docker.compose.service"] ?? ""].joined(separator: "\u{1f}")
    }

    func load(client: ArcaneClient, agent: String, details: ArcaneContainerDetails, discard: Bool = false, importExisting: Bool = false) async {
        let scope = Self.scope(connection: client.connection.id, agent: agent, details: details)
        guard !applying else { return }
        if context == scope && !discard && (dirty || uncertain) { return }
        let current = UUID(); ticket = current
        if context != scope { document = nil; available = false; configuration = .init(); context = scope; uncertain = false; importPlan = nil; pendingImport = false }
        if discard { document = nil; importPlan = nil; pendingImport = false }
        loading = true; error = nil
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
            available = CaddyProxyDocument.optedIn(content)
            guard available || importExisting else { document = nil; return }
            guard loaded.2.editable else { throw CaddyProxyError("Caddyfile 已被设为只读或由 Git 同步管理，不能在此接管。") }
            let project = try await HTTPTransport.metadataOnly.withValue(true) { try await client.projectDocument(agent, project: loaded.0.id) }
            try Task.checkCancellation()
            guard ticket == current else { return }
            guard project.name == name else { throw CaddyProxyError("Arcane 返回的项目名称不一致，请重新读取。") }
            guard project.isArchived != true, project.gitOpsManagedBy?.isEmpty != false else { throw CaddyProxyError("项目已归档或由 Git 同步管理，不能应用配置。") }
            if importExisting {
                if let managed = try? CaddyProxyDocument(source: content), content.contains(CaddyProxyDocument.metadata) {
                    document = managed; configuration = managed.configuration; importPlan = nil; pendingImport = false; available = true
                } else {
                    let plan = try CaddyFileImporter.plan(source: content)
                    importPlan = plan; pendingImport = true; document = plan.document; configuration = plan.configuration; available = false
                }
            } else {
                let parsed = try CaddyProxyDocument(source: content)
                document = parsed; configuration = parsed.configuration; importPlan = nil; pendingImport = false
            }
            projectID = loaded.0.id
            workingDirectory = loaded.1; uncertain = false
            message = importExisting && !pendingImport ? "文件已由 Hako 管理，可在反向代理页核对。未重复执行导入或重载。" : nil
        } catch is CancellationError { }
        catch {
            guard ticket == current else { return }
            document = nil
            // Never render source or API error bodies, which may contain secrets.
            self.error = (error as? CaddyProxyError)?.message ?? (error as? ArcaneFailure)?.message ?? "无法读取 Caddy 配置。"
        }
    }

    func apply(store: ArcaneStore, agent: String, details: ArcaneContainerDetails) async {
        guard editable, dirty, let document, let projectID else { return }
        applying = true; error = nil; message = "正在检查文件与容器…"
        defer { applying = false }
        do {
            let client = try store.client()
            guard let workingDirectory else { throw CaddyProxyError("容器未提供 Compose 工作目录，无法可靠核对 Caddyfile 挂载。") }
            guard context == Self.scope(connection: client.connection.id, agent: agent, details: details) else {
                throw CaddyProxyError("连接、Agent 或容器已改变，请重新读取。")
            }
            let proposed = try document.generated(configuration)
            let lease = try store.beginTerminalSession()
            defer { store.endTerminalSession(lease) }
            try await HTTPTransport.metadataOnly.withValue(true) {
                let current = try await client.details(agent, id: details.id)
                guard Self.scope(connection: client.connection.id, agent: agent, details: current) == context,
                      current.state?.status == "running", current.state?.running != false else { throw CaddyProxyError("容器身份或运行状态已改变，请刷新后再应用。") }
                try CaddyProxyApply.checkMounts(current, workingDirectory: workingDirectory)
                let project = try await client.projectDocument(agent, project: projectID)
                guard project.name == current.project else { throw CaddyProxyError("Compose 项目归属已改变，尚未写入。") }
                guard project.isArchived != true, project.gitOpsManagedBy?.isEmpty != false else { throw CaddyProxyError("项目已归档或由 Git 同步管理。") }
                let file = try await client.workspaceFile(agent, project: projectID, path: "Caddyfile")
                guard file.editable, file.content == document.source else { throw CaddyProxyError("Caddyfile 已被外部修改或设为只读，尚未写入。请重新读取后核对。") }
                let token = UUID().uuidString.lowercased()
                let command = try CaddyProxyApply.script(baseline: document.source, proposed: proposed, token: token)
                let channel = try ArcaneSocketTerminal(client: client, environment: agent, container: current.id)
                message = "正在校验、备份、写入并重载 Caddy…"
                // Shell echo is disabled by the executor. Never retain command
                // output, Caddy diagnostics or encoded configuration in logs.
                let code = try await ArcaneCommandExecutor.run(channel: channel, command: command, maxScriptBytes: 900_000) { _ in }
                guard code == 0 else { throw CaddyProxyApply.failure(code, token: token) }
                self.document = try CaddyProxyDocument(source: proposed)
                self.configuration = self.document!.configuration
                available = true; pendingImport = false; importPlan = nil
                message = "配置已校验、备份并写入，Caddy 重载成功。\n备份：\(CaddyProxyApply.backupRoot)/\(token).Caddyfile"
            }
        } catch {
            uncertain = (error as? ArcaneFailure)?.outcomeUnknown == true
            self.error = (error as? CaddyProxyError)?.message ?? (error as? ArcaneFailure)?.message ?? "配置应用未能确认，请先核查文件与运行状态。"
            message = nil
        }
    }

    func cancelImport() {
        guard !applying, !uncertain else { return }
        if pendingImport { document = nil; configuration = .init(); importPlan = nil; pendingImport = false }
    }
}
