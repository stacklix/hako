import SwiftUI

struct ArcaneContainerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.hakoPinPreview) private var pinPreview
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var store: ArcaneStore
    let environment: ArcaneEnvironment
    let container: ArcaneContainer
    @StateObject private var live = ArcaneLiveData()
    @StateObject private var data = ArcaneContainerData()
    @StateObject private var caddy = CaddyProxyData()
    @State private var importingCaddy = false
    @State private var containerID: String
    @State private var update: ArcaneContainerUpdate?
    @State private var error: String?
    @State private var checkingUpdate = false
    @State private var visible = false
    @State private var following = true
    @State private var showVariableValues = false
    @State private var tab = "overview"
    @State private var revision = UUID()
    @State private var confirming: ArcaneAction?
    @State private var confirmingDeletion = false
    @State private var exportedLog: URL?
    @State private var exporting = false
    @State private var fileEditor: ArcaneFileEditorSession?
    @State private var fileChanged = false
    @State private var fileMutation: ArcaneFileMutationSession?
    @State private var terminalSession: ArcaneTerminalPresentation?
    @State private var composeDeploymentDetails: ArcaneContainerDetails?
    @State private var containerConfirmation: ArcaneContainerConfirmationSession?
    @State private var caddyRuleDraft: CaddyProxyRuleDraft?
    @State private var caddySiteDraft: CaddyProxySite?
    @State private var selectedCaddySite = ""
    @State private var caddyGlobalDraft: CaddyProxyGlobalDraft?
    @State private var confirmingCaddyReload = false
    @State private var caddyMatchTest: CaddyProxyMatchTestSession?
    @State private var caddyPreviewing = false
    @State private var applyCaddyAfterPreview = false
    @State private var confirmingCaddyApply = false

    init(store: ArcaneStore, environment: ArcaneEnvironment, container: ArcaneContainer, initialTab: String = "overview") {
        self.store = store; self.environment = environment; self.container = container
        _containerID = State(initialValue: container.id)
        _update = State(initialValue: container.update)
        _tab = State(initialValue: ArcanePinRoute.tabs.contains(initialTab) ? initialTab : "overview")
    }
    private var details: ArcaneContainerDetails? { data.details }
    private var loading: Bool { data.loading }
    private var resourceSample: ArcaneResourceSample? {
        live.sample ?? (containerID == container.id ? container.resourceSample : nil)
    }
    private var active: Bool { visible && scenePhase == .active && !store.operationRunning && composeDeploymentDetails == nil && containerConfirmation == nil }
    private var taskKey: String { "\(active)-\(containerID)" }
    private var status: String { details?.state?.status ?? container.state ?? "" }
    private var isRunning: Bool { details?.state?.running ?? (status == "running") }
    private var isAbnormal: Bool {
        guard let state = details?.state else { return container.abnormal }
        return state.health?.status == "unhealthy" || ["dead", "restarting"].contains(status)
    }
    private var statsKey: String { taskKey + "-\(isRunning)-\(revision)" }
    private var logsKey: String { taskKey + "-\(tab)-\(following)-\(revision)" }
    private var managementProtected: Bool { details?.redeployDisabled ?? container.redeployDisabled ?? false }
    private var canAct: Bool { details?.id == containerID && !managementProtected && !loading && !store.operationRunning && !store.fileSaveRunning && store.terminalSessionID == nil && store.pending == nil && store.projectPending == nil && !checkingUpdate && !exporting }
    private var operationStatus: ArcaneOperationStatus? {
        store.operationStatus(environmentID: environment.id, containerID: containerID)
    }
    private var composeDeploying: Bool {
        guard store.operationRunning, let record = store.activeComposeDeployment,
              record.connectionID == store.connection?.id, record.agentID == environment.id else { return false }
        return record.projectName == (details?.project ?? container.project)
    }
    private func actionRunning(_ action: ArcaneAction, source: ArcaneOperationSource = .management) -> Bool {
        operationStatus?.action == action && operationStatus?.running == true && store.activeOperationSource == source
    }

    private var content: some View {
        ScrollViewReader { proxy in
            detailList { proxy.scrollTo($0, anchor: .top) }
        }
    }

    private func detailList(scrollToFile: @escaping (String) -> Void) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 7) {
                    Text(details?.displayName ?? container.name).font(.title2.bold())
                    Label(environment.displayName, systemImage: "server.rack").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        statusBadge
                        if let operationStatus, operationStatus.action == .redeploy {
                            ArcaneOperationBadge(status: operationStatus)
                        } else if update?.hasUpdate == true, update?.error?.isEmpty != false {
                            updateBadge
                        }
                    }
                    if let operationStatus, operationStatus.action != .redeploy {
                        ArcaneOperationBadge(status: operationStatus)
                    }
                }.padding(.vertical, 6).arcaneRowSeparators()
            }.listSectionSpacing(12)
            Section {
                detailTabs
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }.listSectionSpacing(12)
            if loading && details == nil { Section { ProgressView("正在读取容器…").arcaneRowSeparators() } }
            if let error = error ?? data.error { Section { Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() } }
            if tab == "commands" && store.operationRunning {
                Section {
                    Text("有容器操作正在执行，完成后可执行新的操作。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .arcaneRowSeparators()
                }
            }
            if tab == "overview" { overview }
            else if tab == "logs" { logs }
            else if tab == "files" {
                ArcaneProjectFilesSection(store: store, environment: environment.id,
                    projectName: details?.project ?? container.project,
                    workingDir: details?.composeInfo?.workingDir ?? container.labels?["com.docker.compose.project.working_dir"], refreshID: revision,
                    scrollToFile: scrollToFile, openEditor: { fileEditor = $0 }, openMutation: { fileMutation = $0 })
            } else if tab == "proxy", caddy.available, let details {
                CaddyProxySection(store: store, data: caddy, agent: environment.id, details: details,
                    selectedSite: $selectedCaddySite,
                    openRule: { caddyRuleDraft = $0 }, openPreview: { caddyPreviewing = true }, openMatchTest: { caddyMatchTest = $0 },
                    openSite: { caddySiteDraft = $0 }, openGlobal: {
                        do { caddyGlobalDraft = .init(options: try CaddyProxyDocument.globalOptions(caddy.configuration),
                                                     protectedRequestHeaders: caddy.configuration.protectedRequestHeaders) }
                        catch { self.error = error.localizedDescription }
                    })
            } else if tab == "commands", let details {
                if details.labels?["com.docker.compose.service"] == "caddy", details.project != nil {
                    Section("Caddy 配置") {
                        if caddy.available, caddy.document != nil, !caddy.pendingImport, !caddy.uncertain {
                            Button { tab = "proxy" } label: { Label("打开反向代理配置", systemImage: "arrow.triangle.branch") }.arcaneRowSeparators()
                        } else {
                            Button { importingCaddy = true } label: {
                                Label(caddy.pendingImport || caddy.uncertain ? "继续核对 Caddyfile 导入" : "导入现有 Caddyfile", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.disabled(caddy.applying || caddy.loading || (caddy.dirty && !caddy.pendingImport)).arcaneRowSeparators()
                        }
                    }
                }
                ArcaneCommandsSection(store: store, environment: environment, details: details) { snapshot, connectionID in
                    terminalSession = ArcaneTerminalPresentation(details: snapshot, connectionID: connectionID)
                }
                imageUpdateSection(details)
            }
            if tab == "commands", let details, !managementProtected {
                Section {
                    if details.state?.status == "running" {
                        HStack(spacing: 12) {
                            Button { containerConfirmation = .init(action: .restart, container: details) } label: {
                                ArcaneActionProgressLabel(title: "重启", systemImage: "arrow.clockwise", running: actionRunning(.restart), progressTitle: "重启中…")
                                    .frame(maxWidth: .infinity)
                            }.buttonStyle(ArcaneActionButtonStyle())
                            Button(role: .destructive) { containerConfirmation = .init(action: .stop, container: details) } label: {
                                ArcaneActionProgressLabel(title: "停止", systemImage: "stop", running: actionRunning(.stop), progressTitle: "停止中…")
                                    .frame(maxWidth: .infinity)
                            }.buttonStyle(ArcaneActionButtonStyle(destructive: true)).disabled(details.blockedReason(for: .stop) != nil)
                        }
                        .disabled(!canAct)
                        .arcaneRowSeparators()
                        .listRowSeparator(.visible, edges: .bottom)
                    } else if ["exited", "created"].contains(details.state?.status ?? "") {
                        Button { confirming = .start } label: {
                            Label("启动", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(ArcaneActionButtonStyle())
                        .disabled(!canAct)
                        .arcaneRowSeparators()
                        .listRowSeparator(.visible, edges: .bottom)
                    } else {
                        Text("请在 Arcane 中处理当前容器状态。").foregroundStyle(.secondary)
                            .arcaneRowSeparators()
                            .listRowSeparator(.visible, edges: .bottom)
                    }
                    if details.project != nil {
                        ArcaneComposeRedeployRow(store: store, enabled: canAct, running: composeDeploying) { composeDeploymentDetails = details }
                    } else {
                        Button { containerConfirmation = .init(action: .redeploy, container: details) } label: {
                            ArcaneActionProgressLabel(title: "拉取镜像并重建此容器", systemImage: "arrow.triangle.2.circlepath", running: actionRunning(.redeploy), progressTitle: "重新部署中…")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(ArcaneActionButtonStyle())
                        .disabled(!canAct || details.redeployDisabled == true)
                        .arcaneRowSeparators()
                        .listRowSeparator(.visible, edges: .bottom)
                    }
                    Button(role: .destructive) { confirmingDeletion = true } label: {
                        Label("删除容器", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                        .buttonStyle(ArcaneActionButtonStyle(destructive: true))
                        .disabled(!canAct || !["exited", "created", "dead"].contains(details.state?.status ?? ""))
                        .arcaneRowSeparators()
                    if let message = store.operationMessage {
                        Text(message).font(.footnote).arcaneRowSeparators()
                    }
                } header: {
                    Text("管理")
                } footer: {
                    if let reason = details.blockedReason(for: .stop) { Text(reason) }
                    Text(details.redeployDisabled == true ? "Arcane 禁止重新部署此容器，请使用服务端对应的管理入口。" : "删除前需先停止容器；删除时保留数据卷。所有操作以 Arcane 实际授权和状态校验为准。")
                }
            }
        }
    }

    private var detailTabs: some View {
        HakoUnderlineTabs(title: "详情页签", options: caddy.available ? ["overview", "logs", "files", "proxy", "commands"] : ["overview", "logs", "files", "commands"], selection: $tab) {
            switch $0 {
            case "overview": return "概览"
            case "logs": return "日志"
            case "files": return "文件"
            case "proxy": return "反向代理"
            default: return "操作"
            }
        }
    }

    private var statusBadge: some View {
        let text = ArcaneContainerState.text(status)
        let title = isAbnormal ? "\(text) · 不健康或异常" : text
        let icon = isAbnormal ? "exclamationmark.circle.fill" : isRunning ? "circle.fill" : "stop.circle"
        let color: Color = isAbnormal ? .red : isRunning ? .green : .gray
        return HStack(spacing: 2) {
            Image(systemName: icon)
            Text(title)
        }.font(.caption).foregroundStyle(color)
            .accessibilityElement(children: .combine)
    }

    private var updateBadge: some View {
        Button(action: openImageUpdate) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle")
                Text("有更新")
            }.font(.caption).foregroundStyle(.orange)
        }
        .buttonStyle(.borderless)
        .disabled(!canAct)
        .accessibilityLabel("有更新，更新并重启容器")
    }

    private func openImageUpdate() {
        guard canAct, let details, update?.hasUpdate == true,
              update?.error?.isEmpty != false else { return }
        containerConfirmation = .init(action: .redeploy, container: details, source: .imageUpdate)
    }

    var body: some View {
        content
        .navigationTitle(details?.displayName ?? container.name)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $composeDeploymentDetails) { details in
            ArcaneComposeDeploymentConfirmation(store: store, agent: environment, details: details) { composeDeploymentDetails = nil }
                .presentationBackground(.clear)
        }
        .fullScreenCover(item: $containerConfirmation) { session in
            ArcaneContainerActionConfirmation(store: store, agent: environment, session: session) { containerConfirmation = nil }
                .presentationBackground(.clear)
        }
        .sheet(item: $caddySiteDraft) { draft in
            CaddyProxySiteSheet(initial: draft, existing: caddy.configuration.sites) { value in
                var next = caddy.configuration
                if let i = next.sites.firstIndex(where: { $0.id == value.id }) { next.sites[i] = value }
                else { next.sites.append(value) }
                try await caddy.saveConfiguration(next)
                selectedCaddySite = value.id; caddySiteDraft = nil
            } remove: {
                var next = caddy.configuration; next.sites.removeAll { $0.id == draft.id }
                try await caddy.saveConfiguration(next); caddySiteDraft = nil
            }
        }
        .sheet(item: $caddyGlobalDraft) { draft in
            CaddyProxyGlobalSheet(initial: draft) { value in
                var next = caddy.configuration
                let nodes = try CaddyMapParser.tree(value)
                next.trustedProxyServers = try? CaddyMapParser.trustedProxyServers(nodes[0])
                next.globalOptions = value
                _ = try next.validated()
                try await caddy.saveConfiguration(next)
                caddyGlobalDraft = nil
            }
        }
        .sheet(item: $caddyRuleDraft) { draft in
            CaddyProxyRuleSheet(initial: draft.rule, existing: caddy.configuration.sites.first { $0.id == draft.site }?.rules ?? []) { value in
                var next = caddy.configuration
                guard let i = next.sites.firstIndex(where: { $0.id == draft.site }) else { throw CaddyProxyError("监听入口已改变，请重新打开规则。") }
                if let r = next.sites[i].rules.firstIndex(where: { $0.id == value.id }) { next.sites[i].rules[r] = value }
                else { next.sites[i].rules.append(value) }
                try await caddy.saveConfiguration(next)
                caddyRuleDraft = nil
            } remove: {
                var next = caddy.configuration
                if let i = next.sites.firstIndex(where: { $0.id == draft.site }) { next.sites[i].rules.removeAll { $0.id == draft.rule.id } }
                try await caddy.saveConfiguration(next)
                caddyRuleDraft = nil
            }
        }
        .sheet(item: $caddyMatchTest) { session in
            CaddyProxyMatchTest(site: session.site)
        }
        .sheet(isPresented: $caddyPreviewing, onDismiss: {
            if applyCaddyAfterPreview { applyCaddyAfterPreview = false; confirmingCaddyApply = true }
        }) {
            CaddyProxyPreview(data: caddy, prepare: {
                if let details { await caddy.preparePreview(store: store, agent: environment.id, details: details) }
            }) { applyCaddyAfterPreview = true; caddyPreviewing = false }
        }
        .toolbar {
            if !pinPreview {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if tab == "proxy", caddy.available {
                            Button("重新读取服务器配置", systemImage: "arrow.clockwise") { confirmingCaddyReload = true }
                                .disabled(caddy.applying || caddy.loading)
                        }
                        if let connection = store.connection, let name = details?.name ?? container.names?.first {
                            HakoPinButton(page: ArcanePinRoute(connectionID: connection.id,
                                environmentID: environment.id,
                                containerName: name.trimmingCharacters(in: CharacterSet(charactersIn: "/")), tab: tab)
                                .page(environmentName: environment.displayName))
                        }
                    } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel("更多容器功能").disabled(store.connection == nil)
                }
            }
        }
        .fullScreenCover(item: $terminalSession) { session in
            ArcaneTerminalScreen(store: store, environment: environment, details: session.details, connectionID: session.connectionID)
        }
        .fullScreenCover(item: $fileEditor, onDismiss: {
            if fileChanged { fileChanged = false; revision = UUID() }
        }) { session in
            ArcaneProjectFileEditor(store: store, environment: session.environment, project: session.project,
                initialFile: session.initialFile) { fileChanged = true }
        }
        .sheet(item: $fileMutation, onDismiss: {
            if fileChanged { fileChanged = false; revision = UUID() }
        }) { session in
            ArcaneWorkspaceMutationView(store: store, session: session) { fileChanged = true }
        }
        .sheet(isPresented: $importingCaddy, onDismiss: { caddy.cancelImport() }) {
            if let details { CaddyProxyImportSheet(store: store, data: caddy, agent: environment.id, details: details) }
        }
        .refreshable {
            if tab != "files" { await refreshDetails() }
            revision = UUID()
        }
        .alert("重新读取服务器配置？", isPresented: $confirmingCaddyReload) {
            Button("重新读取", role: caddy.dirty ? .destructive : nil) {
                guard let details else { return }
                Task { do { await caddy.load(client: try store.client(), agent: environment.id, details: details, discard: true) } catch { } }
            }.disabled(details == nil || caddy.applying || caddy.loading)
            Button("取消", role: .cancel) { }
        } message: { Text(caddy.dirty ? "这会丢弃当前未应用草稿。" : "若此前应用结果未确认，还需核对 Caddy 的实际运行状态。") }
        .alert("检查并应用配置？", isPresented: $confirmingCaddyApply) {
            Button("应用") { if let details { Task { await caddy.apply(store: store, agent: environment.id, details: details) } } }.disabled(details == nil || !caddy.canApply)
            Button("取消", role: .cancel) { }
        } message: {
            Text("Agent：\(environment.displayName)\n项目：\(details?.project ?? "未知")\n文件：Caddyfile\n将检查外部修改，校验完整配置，然后备份、写入并重载。不会重启或停止容器。")
        }
        .alert(confirming?.confirmationTitle ?? "确认容器操作", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { action in
            if let details {
                Button(action.title, role: action == .stop ? .destructive : nil) {
                    store.start(action, container: details, environment: environment)
                    confirming = nil
                }
            }
            Button("取消", role: .cancel) { confirming = nil }
        } message: { action in
            Text(verbatim: confirmationMessage(action))
        }
        .hakoDeleteConfirmation(Text(ArcaneAction.delete.confirmationTitle), isPresented: $confirmingDeletion,
                                message: Text(verbatim: confirmationMessage(.delete)),
                                disabled: !canAct) {
            guard canAct, let details else { return }
            store.start(.delete, container: details, environment: environment)
        }
        .onAppear { visible = true }
        .onDisappear { visible = false; removeExport() }
        .onChange(of: caddy.available) { _, available in if !available && tab == "proxy" { tab = "overview" } }
        .onChange(of: store.lastChange?.id) { _, _ in
            guard let change = store.lastChange, change.environmentID == environment.id, change.originalID == containerID else { return }
            guard let replacement = change.replacementID else { dismiss(); return }
            if replacement != containerID {
                containerID = replacement; data.reset(keepingDetails: true); update = nil; showVariableValues = false
                live.reset()
            }
            revision = UUID()
        }
        .task(id: taskKey) {
            guard active else { return }
            while !Task.isCancelled {
                await refreshDetails()
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        .task(id: "\(store.connection?.id ?? "")-\(environment.id)-\(containerID)-\(details?.project ?? "")-\(revision)") {
            guard let details, let client = try? store.client() else { return }
            await caddy.load(client: client, agent: environment.id, details: details)
            if !caddy.available, tab == "proxy" { tab = "overview" }
        }
        .task(id: statsKey) {
            guard active, isRunning else { return }
            do { await live.stats(client: try store.client(), environment: environment.id, container: containerID) }
            catch { self.error = error.localizedDescription }
        }
        .task(id: logsKey) {
            guard active, tab == "logs", following else { return }
            do { await live.logStream(client: try store.client(), environment: environment.id, container: containerID) }
            catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var overview: some View {
        resourceSection
        if let details {
            if details.state?.health?.status == "unhealthy" {
                Section { Label("健康检查未通过，建议先查看日志。", systemImage: "exclamationmark.circle").foregroundStyle(.red).arcaneRowSeparators() }
            }
            Section("容器信息") {
                LabeledContent("镜像", value: details.image ?? "未知").arcaneRowSeparators()
                imageVersionRows
                LabeledContent("容器 ID", value: String(details.id.prefix(12))).arcaneRowSeparators()
                if let project = details.project { LabeledContent("Compose 项目", value: project).arcaneRowSeparators() }
                if let policy = details.hostConfig?.restartPolicy { LabeledContent("重启策略", value: policy).arcaneRowSeparators() }
                if let started = details.state?.startedAt, !started.hasPrefix("0001") { LabeledContent("启动时间", value: started).arcaneRowSeparators() }
                if let exit = details.state?.exitCode, !isRunning { LabeledContent("退出码", value: String(exit)).arcaneRowSeparators() }
                if let ports = details.portsText {
                    HakoAdaptiveValueRow(title: "端口", value: ports).arcaneRowSeparators()
                }
            }.font(.subheadline).textSelection(.enabled)
            Section("配置") {
                DisclosureGroup("挂载与存储（\(details.mounts?.count ?? 0)）") {
                    ForEach(Array((details.mounts ?? []).enumerated()), id: \.offset) { _, mount in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(mount.destination ?? "未知路径")
                            Text(mount.name ?? mount.source ?? "临时挂载").foregroundStyle(.secondary)
                            Text(mount.rw == true ? "读写" : "只读").font(.caption).foregroundStyle(.secondary)
                        }.textSelection(.enabled).arcaneRowSeparators()
                    }
                }.arcaneRowSeparators()
                DisclosureGroup("网络") {
                    ForEach(Array((details.networkSettings?.networks ?? [:]).keys).sorted(), id: \.self) { name in
                        let network = details.networkSettings?.networks?[name]
                        HakoAdaptiveValueRow(title: name, value: [network?.ipAddress, network?.globalIPv6Address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")).arcaneRowSeparators()
                    }
                }.arcaneRowSeparators()
                DisclosureGroup("环境变量（\(details.config?.env?.count ?? 0)）") {
                    Toggle("显示变量值", isOn: $showVariableValues).arcaneRowSeparators()
                    ForEach(Array((details.config?.env ?? []).enumerated()), id: \.offset) { _, variable in
                        let parts = variable.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(parts.first ?? "")).font(.caption.monospaced())
                            Text(showVariableValues ? String(parts.dropFirst().first ?? "") : "••••••••")
                                .foregroundStyle(.secondary).textSelection(.enabled).privacySensitive()
                        }.arcaneRowSeparators()
                    }
                }.arcaneRowSeparators()
            }.font(.subheadline)
        } else {
            Section("容器信息") {
                LabeledContent("镜像", value: container.image ?? "未知").arcaneRowSeparators()
                imageVersionRows
                LabeledContent("容器 ID", value: String(containerID.prefix(12))).arcaneRowSeparators()
                if let project = container.project { LabeledContent("Compose 项目", value: project).arcaneRowSeparators() }
                Text(data.error == nil ? "正在读取完整配置…" : "完整配置读取失败，请下拉重试。")
                    .font(.caption).foregroundStyle(.secondary).arcaneRowSeparators()
            }.font(.subheadline).textSelection(.enabled)
        }
    }

    private var imageVersionRows: some View {
        Group {
            LabeledContent("版本号", value: update?.currentVersion.flatMap { $0.isEmpty ? nil : $0 } ?? "未知").arcaneRowSeparators()
            LabeledContent("摘要") {
                Text(update?.currentDigest.flatMap { $0.isEmpty ? nil : $0 } ?? "未知")
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }.arcaneRowSeparators()
        }
    }

    private func formattedCheckTime(_ value: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: value)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: value)
        }
        return date?.formatted(.dateTime.year().month().day().hour().minute()) ?? value
    }

    private func imageUpdateSection(_ details: ArcaneContainerDetails) -> some View {
        Section("镜像更新") {
            LabeledContent("更新状态", value: update?.text ?? "尚未检查").arcaneRowSeparators()
            if let current = update?.currentVersion, !current.isEmpty { LabeledContent("当前版本", value: current).arcaneRowSeparators() }
            if let latest = update?.latestVersion, !latest.isEmpty { LabeledContent("可用版本", value: latest).arcaneRowSeparators() }
            if let digest = update?.latestDigest, !digest.isEmpty {
                LabeledContent("可用摘要", value: String(digest.prefix(24)) + "…").arcaneRowSeparators()
            }
            if let time = update?.checkTime { Text("上次检查 \(formattedCheckTime(time))").font(.caption).foregroundStyle(.secondary).arcaneRowSeparators() }
            if let connection = store.connection, let reason = update?.errorDetail(apiKey: connection.apiKey) {
                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .arcaneRowSeparators()
            }
            VStack(alignment: .leading, spacing: 12) {
                if update?.hasUpdate != true || update?.error?.isEmpty == false {
                    Button {
                        Task { await checkUpdate() }
                    } label: {
                        HStack(spacing: 6) {
                            if checkingUpdate { ProgressView() }
                            else { Image(systemName: "arrow.clockwise") }
                            Text(checkingUpdate ? "检查中…" : "检查更新")
                        }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ArcaneActionButtonStyle())
                    .disabled(checkingUpdate || store.operationRunning)
                }
                if update?.hasUpdate == true, update?.error?.isEmpty != false, !managementProtected {
                    Button(action: openImageUpdate) {
                        ArcaneActionProgressLabel(title: "更新并重启", systemImage: "arrow.down.circle", running: actionRunning(.redeploy, source: .imageUpdate), progressTitle: "更新中…")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ArcaneActionButtonStyle())
                    .disabled(!canAct)
                    .accessibilityHint("确认后拉取最新镜像并重新部署，服务会短暂中断")
                }
            }
            .arcaneRowSeparators()
        }
    }


    private var resourceSection: some View {
        Section("资源") {
            if let sample = resourceSample, isRunning {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 16) { resourceMetrics(sample) }.arcaneRowSeparators()
                } else {
                    HStack(alignment: .top, spacing: 12) { resourceMetrics(sample) }.arcaneRowSeparators()
                }
                if let traffic = live.networkTraffic, let received = traffic.receivedBytes, let sent = traffic.transmittedBytes {
                    DisclosureGroup("网络累计流量") {
                        LabeledContent("上行", value: ByteCountFormatter.string(fromByteCount: sent, countStyle: .decimal)).arcaneRowSeparators()
                        LabeledContent("下行", value: ByteCountFormatter.string(fromByteCount: received, countStyle: .decimal)).arcaneRowSeparators()
                    }.font(.caption).arcaneRowSeparators()
                }
                if let date = live.sampleAt {
                    Text("最近采样：\(date.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary).arcaneRowSeparators()
                } else {
                    Text("列表采样 · 正在连接实时数据…").font(.caption).foregroundStyle(.secondary).arcaneRowSeparators()
                }
            } else {
                Text(isRunning ? "等待资源采样…" : "容器未运行").foregroundStyle(.secondary).arcaneRowSeparators()
            }
            if let error = live.statsError { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() }
        }
    }

    @ViewBuilder private func resourceMetrics(_ sample: ArcaneResourceSample) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("CPU").font(.caption).foregroundStyle(.secondary)
            Text(sample.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "采样中")
                .font(.headline).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: 7) {
            Text("内存使用率").font(.caption).foregroundStyle(.secondary)
            Text(sample.memoryPercent.map { String(format: "%.1f%%", $0) } ?? "不可用")
                .font(.headline).monospacedDigit()
            Text(sample.memoryUsageBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) } ?? "—")
                .font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: 7) {
            Text("网络").font(.caption).foregroundStyle(.secondary)
            if sample.networkRxBytes == nil || sample.networkTxBytes == nil {
                Text("未提供网络计数").foregroundStyle(.secondary)
            } else {
                Label(ArcaneNetworkTraffic.speed(live.networkTraffic?.uploadBytesPerSecond), systemImage: "arrow.up")
                    .accessibilityLabel("上行速率，\(ArcaneNetworkTraffic.speed(live.networkTraffic?.uploadBytesPerSecond))")
                Label(ArcaneNetworkTraffic.speed(live.networkTraffic?.downloadBytesPerSecond), systemImage: "arrow.down")
                    .accessibilityLabel("下行速率，\(ArcaneNetworkTraffic.speed(live.networkTraffic?.downloadBytesPerSecond))")
            }
        }.font(.caption.monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var logs: some View {
        Section {
            Toggle("实时跟随", isOn: $following).arcaneRowSeparators()
            if let error = live.logsError { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() }
            if live.logs.isEmpty {
                Text(live.logsConnected ? "暂时没有日志输出。" : following ? "等待日志输出…" : "已暂停跟随。")
                    .foregroundStyle(.secondary).arcaneRowSeparators()
            } else {
                ForEach(live.logs) { line in
                    Text(line.text).font(.caption.monospaced()).textSelection(.enabled)
                        .listRowSeparator(.hidden)
                }
            }
            Button("重新连接日志") { revision = UUID(); following = true }.arcaneRowSeparators()
            Button {
                Task { await exportLogs() }
            } label: {
                HStack { Label("导出日志", systemImage: "square.and.arrow.up"); Spacer(); if exporting { ProgressView() } }
            }.disabled(exporting).arcaneRowSeparators()
            if let exportedLog { ShareLink("分享日志文件", item: exportedLog).arcaneRowSeparators() }
        } header: {
            Text(live.logsConnected && following ? "容器日志 · 已连接" : "容器日志")
        } footer: {
            Text("重连读取最近 100 行，最多保留 500 行。导出包含 Docker 仍保留的完整日志，可能包含敏感信息。")
        }
    }

    private func refreshDetails() async {
        guard !store.operationRunning, composeDeploymentDetails == nil, containerConfirmation == nil else { return }
        do {
            if let value = await data.refresh(client: try store.client(), environment: environment.id, container: containerID) {
                update = value.updateInfo?.forContainer(value.id); error = nil
            }
        } catch { self.error = error.localizedDescription }
    }

    private func checkUpdate() async {
        guard let image = details?.image, !image.isEmpty, !checkingUpdate else { return }
        checkingUpdate = true
        defer { checkingUpdate = false }
        do {
            update = try await store.client().checkUpdate(environment.id, image: image, containerID: containerID)
            error = nil
            await store.refresh()
        } catch { self.error = error.localizedDescription }
    }

    private func exportLogs() async {
        exporting = true
        defer { exporting = false }
        do {
            let url = try await store.client().downloadLogs(environment.id, id: containerID)
            guard visible else { try? FileManager.default.removeItem(at: url); return }
            removeExport(); exportedLog = url
        } catch { self.error = error.localizedDescription }
    }

    private func removeExport() {
        if let exportedLog { try? FileManager.default.removeItem(at: exportedLog) }
        exportedLog = nil
    }

    private func confirmationMessage(_ action: ArcaneAction) -> String {
        let name: String = details?.displayName ?? container.name
        let target: String = "\(environment.displayName) · \(name)"
        return target + "\n" + confirmationText(action)
    }

    private func confirmationText(_ action: ArcaneAction) -> String {
        switch action {
        case .start: return "按现有配置启动容器。"
        case .stop:
            return details?.hostConfig?.autoRemove == true ? "停止此容器。此容器启用了自动移除，Docker 可能删除容器及其匿名卷。" : "停止此容器，服务将中断，数据卷保留。"
        case .restart:
            return details?.hostConfig?.autoRemove == true ? "重启此容器。此容器启用了自动移除，重启过程中的停止可能导致 Docker 删除容器及其匿名卷。" : "重启此容器，服务会短暂中断，数据卷保留。"
        case .delete: return "删除容器，保留数据卷。此操作不能撤销。"
        case .redeploy: return details?.project == nil ? "拉取镜像并重建容器，服务会短暂中断。" : "由 Arcane 依据 Compose 项目配置更新此服务，关联副本也可能重建，服务会短暂中断。"
        }
    }
}
