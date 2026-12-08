import SwiftUI

struct BuildCenterApplicationView: View {
    let initialApplication: BuildCenterApplication
    var noticeTask: ServiceBuildTask? = nil
    @ObservedObject private var store = BuildCenterStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var source: BuildCenterSource
    @State private var visible = false
    @State private var expanded = false
    @State private var expandedWorkflows: Set<String> = []
    @State private var selectedWorkflowID: String
    @State private var editing = false
    @State private var selectedTask: TaskRoute?
    @State private var alertMessage: String?
    @State private var handledNoticeID: String?
    @State private var submittingBuild = false
    @State private var configuringBuildService = false
    @State private var needsBuildService = false

    init(initialApplication: BuildCenterApplication, noticeTask: ServiceBuildTask? = nil,
         initialSource: BuildCenterSource? = nil) {
        self.initialApplication = initialApplication
        self.noticeTask = noticeTask
        _source = State(initialValue: initialSource ?? initialApplication.sources.first ?? .service)
        _selectedWorkflowID = State(initialValue: initialApplication.githubWorkflows.first!.id)
    }

    private enum TaskRoute: Identifiable {
        case service(ServiceBuildTask), github(BuildStatusClient.Run, BuildCenterGitHubWorkflow)
        var id: String {
            switch self {
            case .service(let task): "service-" + task.id
            case .github(let run, let workflow): "github-\(workflow.id)-\(run.id)-\(run.runAttempt)"
            }
        }
    }
    private var application: BuildCenterApplication { store.applications.first { $0.id == initialApplication.id } ?? initialApplication }
    private var temporary: Bool { !store.applications.contains { $0.id == initialApplication.id } }
    private var state: BuildCenterSourceState { store.state(application, source) }
    private var selectedGitHubBuild: BuildCenterGitHubState? {
        state.githubBuilds?.first { $0.id == selectedWorkflowID } ?? state.githubBuilds?.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if temporary {
                    Button { editing = true } label: { Label("添加应用", systemImage: "plus") }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                }
                Picker("构建来源", selection: $source) {
                    ForEach(application.sources) { source in
                        Text(source == .service ? store.configuration.connection.displayName : "GitHub Actions").tag(source)
                    }
                }
                .pickerStyle(.segmented)
                if source == .service && !store.configuration.connection.isConfigured {
                    BuildCenterErrorText(message: "请先在应用与来源中配置构建服务。")
                } else {
                    publication
                    if source == .github && application.githubWorkflows.count > 1 { workflowTabs }
                    HStack {
                        sectionTitle("当前构建")
                        Spacer()
                        if source == .service {
                            Button {
                                if store.configuration.connection.buildTriggerURL == nil { needsBuildService = true }
                                else { submittingBuild = true }
                            } label: { Label("发起构建", systemImage: "plus") }
                            .buttonStyle(HakoActionButtonStyle())
                            .frame(width: 118)
                            .disabled(store.submitting.contains(application.bundleID) || (state.hasActiveBuilds && state.local?.isStale == false))
                            .accessibilityLabel("为\(application.name)发起本机构建")
                        }
                    }
                    currentBuilds
                    sectionTitle("最近构建")
                    history
                    if let error = state.buildError { BuildCenterErrorText(message: error) }
                    if let snapshot = state.local, snapshot.isStale || state.buildError != nil {
                        Text("当前显示上次任务状态 · \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let checked = state.checkedAt {
                        Text("上次检查 \(checked.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 22)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(application.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await store.refresh(extra: application) } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(store.refreshing).accessibilityLabel("刷新应用状态")
                if !application.isBuiltin {
                    Button { editing = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("编辑应用")
                }
            }
        }
        .refreshable { await store.refresh(extra: application) }
        .sheet(isPresented: $editing) {
            BuildCenterApplicationEditor(application: application, onRemoved: { dismiss() })
        }
        .sheet(isPresented: $submittingBuild) {
            BuildCenterSubmissionEditor(application: application) { _ in
                Task { await store.refresh(extra: application) }
            }
        }
        .sheet(isPresented: $configuringBuildService, onDismiss: {
            if store.configuration.connection.buildTriggerURL != nil { submittingBuild = true }
        }) { BuildCenterConnectionEditor() }
        .alert("尚未配置构建触发地址", isPresented: $needsBuildService) {
            Button("去配置") { configuringBuildService = true }
            Button("取消", role: .cancel) { }
        } message: { Text("请先在构建服务中配置，所有应用共用。") }
        .sheet(item: $selectedTask) { task in
            switch task {
            case .service(let task): BuildServiceTaskView(application: application, initialTask: task)
            case .github(let run, let workflow): BuildGitHubTaskView(application: application, workflow: workflow, run: run)
            }
        }
        .onAppear { visible = true; if !application.sources.contains(source), let first = application.sources.first { source = first } }
        .onDisappear { visible = false }
        .onChange(of: application.sources) { _, sources in if !sources.contains(source), let first = sources.first { source = first } }
        .modifier(BuildCenterPolling(visible: visible && !editing && !submittingBuild && !configuringBuildService && selectedTask == nil, extra: temporary ? application : nil))
        .task(id: noticeTask?.id) {
            guard let noticeTask, handledNoticeID != noticeTask.id else { return }
            handledNoticeID = noticeTask.id
            selectedTask = .service(noticeTask)
        }
        .alert("构建与更新", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) { alertMessage = nil }
        } message: { Text(alertMessage ?? "") }
    }

    private var header: some View {
        HStack(spacing: 13) {
            BuildCenterApplicationIcon(application: application)
            VStack(alignment: .leading, spacing: 4) {
                Text(application.name).font(.title2.weight(.semibold))
                Text(application.isBuiltin ? "已安装 \(BuildCenterInstalled.version)（\(BuildCenterInstalled.build)）" : application.bundleID)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var workflowTabs: some View {
        HStack(spacing: 0) {
            ForEach(application.githubWorkflows) { workflow in
                let selected = selectedWorkflowID == workflow.id
                Button { selectedWorkflowID = workflow.id } label: {
                    VStack(spacing: 0) {
                        Text(workflow.name)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        Capsule().fill(selected ? Color.primary : Color.clear)
                            .frame(height: 2).padding(.horizontal, 16)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(workflow.name) 构建")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var publication: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最新发布版本").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let release = state.release {
                    BuildCenterBadge(text: application.isBuiltin ? (BuildCenterInstalled.updateAvailable(release) ? "可更新" : "无需更新") : "已发布", tint: .green)
                }
            }
            if let release = state.release {
                Text(release.version).font(.title.weight(.semibold))
                Text("构建 \(release.build) · \(release.builtAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                if let summary = release.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    Text(summary).font(.subheadline).padding(.vertical, 4)
                }
                HStack(spacing: 12) {
                    Button { install(release) } label: { Label("安装此版本", systemImage: "arrow.down.circle") }
                        .buttonStyle(HakoActionButtonStyle(backgroundColor: application.isBuiltin && BuildCenterInstalled.updateAvailable(release) ? .green : nil))
                        .disabled(release.manifestName == nil)
                    if let url = application.releaseURL(source, connection: store.configuration.connection) {
                        Link(destination: url) { Label("下载页", systemImage: "arrow.up.right.square") }
                            .buttonStyle(HakoActionButtonStyle(primary: false))
                    }
                }
            } else {
                Text(state.checkedAt == nil ? "正在读取发布版本…" : "暂无发布版本")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let url = application.releaseURL(source, connection: store.configuration.connection) {
                    Link("打开下载页", destination: url).font(.subheadline)
                }
            }
            if let error = state.releaseError {
                BuildCenterErrorText(message: error)
                if let date = state.releaseCheckedAt { Text("上次成功读取 \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(18).buildCenterCard()
    }

    @ViewBuilder private var currentBuilds: some View {
        if source == .service, let snapshot = state.local {
            if snapshot.active.isEmpty { emptyBuilds("暂无进行中的构建") }
            else { ForEach(snapshot.active) { task in serviceRow(task, current: true) } }
        } else if source == .github, let build = selectedGitHubBuild {
            VStack(alignment: .leading, spacing: 8) {
                if let runs = build.runs {
                    let active = runs.filter(\.isActive)
                    if active.isEmpty { emptyBuilds("暂无进行中的构建") }
                    else { ForEach(active) { githubRow($0, workflow: build.workflow) } }
                } else { emptyBuilds(build.error == nil ? "正在读取构建进度…" : "构建进度暂不可用") }
                if let error = build.error { BuildCenterErrorText(message: error) }
            }
        } else { emptyBuilds(state.buildError == nil ? "正在读取构建进度…" : "构建进度暂不可用") }
    }

    @ViewBuilder private var history: some View {
        if source == .service, let snapshot = state.local {
            if snapshot.history.isEmpty { emptyBuilds("暂无历史构建") }
            else {
                VStack(spacing: 0) {
                    ForEach(Array(snapshot.history.prefix(expanded ? 10 : 3).enumerated()), id: \.element.id) { index, task in
                        if index > 0 { Divider().padding(.horizontal, 15) }
                        serviceRow(task)
                    }
                    historyToggle(snapshot.history.count)
                }.buildCenterCard()
            }
        } else if source == .github, let build = selectedGitHubBuild {
            if let runs = build.runs {
                let history = runs.filter { !$0.isActive }
                if history.isEmpty { emptyBuilds("暂无历史构建") }
                else {
                    VStack(spacing: 0) {
                        ForEach(Array(history.prefix(expandedWorkflows.contains(build.id) ? 10 : 3).enumerated()), id: \.element.id) { index, run in
                            if index > 0 { Divider().padding(.horizontal, 15) }
                            githubRow(run, workflow: build.workflow)
                        }
                        if history.count > 3 {
                            Divider().padding(.horizontal, 15)
                            Button(expandedWorkflows.contains(build.id) ? "收起" : "查看全部 \(min(history.count, 10)) 条记录") {
                                if !expandedWorkflows.insert(build.id).inserted { expandedWorkflows.remove(build.id) }
                            }
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }.buildCenterCard()
                }
            } else { emptyBuilds(build.error == nil ? "正在读取构建记录…" : "构建记录暂不可用") }
        } else { emptyBuilds(state.buildError == nil ? "正在读取构建记录…" : "构建记录暂不可用") }
    }

    private func serviceRow(_ task: ServiceBuildTask, current: Bool = false) -> some View {
        Button { selectedTask = .service(task) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: task.state == "succeeded" ? "checkmark.circle" : task.state == "failed" ? "xmark.circle" : "clock").foregroundStyle(task.tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.build.map { "构建 \($0)" } ?? task.target).font(.subheadline.weight(.medium))
                        Text(task.submitted).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    BuildCenterBadge(text: task.statusText, tint: task.tint)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                if current {
                    if let summary = task.summary { Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                    HStack(spacing: 5) {
                        ForEach(task.orderedPhases, id: \.self) { phase in
                            Capsule().fill(task.stages[phase] == "succeeded" ? Color.green : task.stages[phase] == "running" ? Color.blue : Color(uiColor: .separator))
                                .frame(height: 4)
                        }
                    }
                    if let duration = buildDuration(task.elapsedSeconds) { Text("已运行 \(duration)").font(.caption2).foregroundStyle(.secondary) }
                }
                if let detail = task.statusDetail {
                    Text(detail).font(.caption).foregroundStyle(task.state == "failed" || task.state == "interrupted" ? .red : .secondary)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).buildCenterCard()
    }

    private func githubRow(_ run: BuildStatusClient.Run, workflow: BuildCenterGitHubWorkflow) -> some View {
        Button { selectedTask = .github(run, workflow) } label: {
            HStack(spacing: 10) {
                Image(systemName: run.isActive ? "clock" : run.conclusion == "success" ? "checkmark.circle" : "xmark.circle").foregroundStyle(run.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("#\(run.runNumber)").font(.subheadline.weight(.medium))
                    Text(run.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                BuildCenterBadge(text: BuildStatusClient.statusText(run.status, conclusion: run.conclusion), tint: run.tint)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).buildCenterCard()
    }

    @ViewBuilder private func historyToggle(_ count: Int) -> some View {
        if count > 3 {
            Divider().padding(.horizontal, 15)
            Button(expanded ? "收起" : "查看全部 \(min(count, 10)) 条记录") { expanded.toggle() }
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
        }
    }
    private func sectionTitle(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4) }
    private func emptyBuilds(_ text: String) -> some View { Text(text).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(16).buildCenterCard() }
    private func install(_ release: AppUpdateRelease) {
        guard let name = release.manifestName, let base = application.releaseURL(source, connection: store.configuration.connection) else { return }
        var manifest = URLComponents(url: base.appendingPathComponent(name), resolvingAgainstBaseURL: false)!
        manifest.queryItems = [URLQueryItem(name: "t", value: UUID().uuidString)]
        var installation = URLComponents()
        installation.scheme = "itms-services"; installation.host = ""
        installation.queryItems = [URLQueryItem(name: "action", value: "download-manifest"), URLQueryItem(name: "url", value: manifest.url!.absoluteString)]
        guard let url = installation.url else { return }
        openURL(url) { accepted in if !accepted { alertMessage = "无法打开系统安装入口，请从下载页安装。" } }
    }
}

struct BuildCenterSubmissionEditor: View {
    let application: BuildCenterApplication
    var onSubmitted: (ServiceBuildTask) -> Void
    @ObservedObject private var store = BuildCenterStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var summary = ""
    @State private var requestID = UUID()
    @State private var errorMessage: String?

    private var submitting: Bool { store.submitting.contains(application.bundleID) }
    private var validSummary: Bool {
        !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary.utf16.count <= 300
    }

    var body: some View {
        SettingsSheet(title: "发起构建", hasChanges: !summary.isEmpty, isBusy: submitting,
                      saveEnabled: validSummary && store.configuration.connection.buildTriggerURL != nil,
                      onSave: submit, saveInProgress: submitting, saveAccessibilityLabel: "提交构建") {
            Form {
                Section("构建目标") {
                    LabeledContent("应用", value: application.name).hakoFormRow()
                    LabeledContent("Bundle ID", value: application.bundleID).hakoFormRow()
                    LabeledContent("来源", value: store.configuration.connection.displayName).hakoFormRow()
                }
                Section {
                    HakoFormTextInput(title: "本次改动", placeholder: "描述本次新增、调整或修复的内容",
                                      text: $summary, lineLimit: 5...8)
                    Text("\(summary.utf16.count) / 300").font(.caption).foregroundStyle(summary.utf16.count > 300 ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing).hakoFormRow()
                } header: { Text("变更摘要（必填）") } footer: {
                    Text("摘要会显示在构建记录和发布版本中，仅填写本次实际改动。")
                }
                if let errorMessage { Section { Text(errorMessage).font(.footnote).foregroundStyle(.red).hakoFormRow() } }
            }
            .disabled(submitting)
            .background { HakoFormKeyboardDismissal().allowsHitTesting(false) }
        }
        .onChange(of: summary) { old, new in
            if old.trimmingCharacters(in: .whitespacesAndNewlines) != new.trimmingCharacters(in: .whitespacesAndNewlines) { requestID = UUID() }
            errorMessage = nil
        }
    }

    private func submit() {
        guard validSummary, !submitting else { return }
        errorMessage = nil
        let summary = summary, requestID = requestID
        Task {
            do {
                let task = try await store.submit(application, summary: summary, requestID: requestID)
                onSubmitted(task)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

struct BuildServiceTaskView: View {
    let application: BuildCenterApplication
    let initialTask: ServiceBuildTask
    @ObservedObject private var store = BuildCenterStore.shared
    @State private var visible = false
    private var state: BuildCenterSourceState { store.state(application, .service) }
    private var current: ServiceBuildTask? { state.local?.active.first { $0.representsSameBuild(as: initialTask) } ?? state.local?.history.first { $0.representsSameBuild(as: initialTask) } }
    private var task: ServiceBuildTask { current ?? initialTask }
    var body: some View {
        SettingsSheet(title: "任务详情") {
            Form {
                Section {
                    LabeledContent(application.name) { BuildCenterBadge(text: task.statusText, tint: task.tint) }
                    LabeledContent("来源", value: store.configuration.connection.displayName)
                    LabeledContent("提交时间", value: task.submitted)
                    if let build = task.build { LabeledContent("构建号", value: build) }
                    LabeledContent("总耗时", value: buildDuration(task.elapsedSeconds) ?? "暂无记录")
                    if let summary = task.summary { Text(summary).font(.subheadline).textSelection(.enabled) }
                    if let detail = task.statusDetail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("阶段进度") {
                    ForEach(task.orderedPhases, id: \.self) { phase in LabeledContent(task.phaseTitle(phase), value: task.stageDetail(phase)) }
                }
                Section("任务标识") { Text(task.id).font(.footnote.monospaced()).textSelection(.enabled) }
                if let project = task.project { Section("工程") { Text(project).font(.footnote).textSelection(.enabled) } }
                if let replacement = task.replacedBy { Section("替代任务") { Text(replacement).font(.footnote.monospaced()).textSelection(.enabled) } }
                if task.state == "running", current != nil, state.buildError == nil, state.local?.isStale == false,
                   let usage = state.local?.hostUsage?.description { Section("构建机资源") { Text(usage).font(.footnote) } }
                if current == nil || state.buildError != nil || state.local?.isStale == true {
                    Section { Text("暂时无法更新，当前显示上次任务状态。").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await store.refresh(extra: application) } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(store.refreshing).accessibilityLabel("刷新任务状态")
            } }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .modifier(BuildCenterPolling(visible: visible, extra: application))
    }
}

struct BuildGitHubTaskView: View {
    let application: BuildCenterApplication
    let workflow: BuildCenterGitHubWorkflow
    let run: BuildStatusClient.Run
    @Environment(\.scenePhase) private var phase
    @State private var jobs: [BuildStatusClient.Job]?
    @State private var errorMessage: String?
    @State private var refreshID = 0
    var body: some View {
        SettingsSheet(title: "任务详情") {
            Form {
                Section {
                    LabeledContent(workflow.name, value: "#\(run.runNumber) · 第 \(run.runAttempt) 次")
                    LabeledContent("提交时间", value: run.createdAt.formatted(date: .abbreviated, time: .shortened))
                }
                Section("构建阶段") {
                    if let jobs {
                        ForEach(jobs) { job in
                            VStack(alignment: .leading, spacing: 6) {
                                LabeledContent(job.name, value: BuildStatusClient.statusText(job.status, conclusion: job.conclusion))
                                if let step = job.activeStep { Text(step).font(.caption).foregroundStyle(.secondary) }
                            }.buildCenterFullRow()
                        }
                    } else { Text("正在读取阶段…").foregroundStyle(.secondary) }
                    if let errorMessage { Text(errorMessage).font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    Link("在 GitHub 查看", destination: URL(string: "https://github.com/\(application.githubRepository)/actions/runs/\(run.id)/attempts/\(run.runAttempt)")!)
                }
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新 GitHub 阶段")
            } }
            .task(id: "\(phase == .active)-\(refreshID)") {
                guard phase == .active else { return }
                repeat {
                    do {
                        let client = BuildCenterClient(token: try TokenStore.read())
                        let value = try await client.github(application, workflow: workflow.file).jobs(for: run)
                        try Task.checkCancellation()
                        jobs = value; errorMessage = nil
                    } catch is CancellationError { return }
                    catch { errorMessage = "无法更新构建阶段，已保留上次记录。" }
                    guard run.isActive, jobs?.contains(where: { $0.status != "completed" }) != false else { return }
                    do { try await Task.sleep(for: .seconds(errorMessage == nil ? 5 : 30)) }
                    catch { return }
                } while !Task.isCancelled
            }
        }
    }
}
