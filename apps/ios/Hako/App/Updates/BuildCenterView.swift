import SwiftUI

struct BuildCenterView: View {
    @State private var notice: BuildCenterNotice?
    init(notice: BuildCenterNotice? = nil) { _notice = State(initialValue: notice) }
    @ObservedObject private var store = BuildCenterStore.shared
    @State private var showingManagement = false
    @State private var visible = false
    @State private var noticeApplication: BuildCenterApplication?
    @State private var verifiedNoticeTask: ServiceBuildTask?
    @State private var noticeMessage: String?
    @State private var handledNoticeID: String?
    @State private var noticeRefreshID = UUID()

    private struct NoticeRouteIdentity: Hashable {
        let noticeID: String?
        let connection: BuildServiceConnection
        let refreshID: UUID
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack {
                    Text("\(store.applications.count) 个应用").foregroundStyle(.secondary)
                    Spacer()
                    let count = store.applications.filter { app in app.sources.contains { store.state(app, $0).hasActiveBuilds } }.count
                    if count > 0 { Label("\(count) 个正在构建", systemImage: "circle.fill").foregroundStyle(.blue) }
                }
                .font(.caption)
                if let error = store.configurationError { BuildCenterErrorText(message: error) }
                ForEach(store.applications) { app in
                    applicationCard(app)
                }
                if let checked = store.states.values.compactMap(\.checkedAt).max() {
                    Label("上次更新 \(checked.formatted(date: .omitted, time: .shortened))", systemImage: "arrow.clockwise")
                        .font(.caption2).foregroundStyle(.secondary).padding(.top, 4)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 22)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("构建与更新")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(store.applications.allSatisfy { app in app.sources.allSatisfy { store.isRefreshing(app, $0) } }).accessibilityLabel("刷新构建与更新")
                Button { showingManagement = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("应用与来源设置")
            }
        }
        .refreshable { await refresh() }
        .sheet(isPresented: $showingManagement) { BuildCenterManagementView() }
        .navigationDestination(item: $noticeApplication) { app in
            BuildCenterApplicationView(initialApplication: app, noticeTask: verifiedNoticeTask)
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: NoticeRouteIdentity(noticeID: notice?.id, connection: store.configuration.connection, refreshID: noticeRefreshID)) {
            guard let notice, handledNoticeID != notice.id else { return }
            BuildPushSubscription.shared.consumeBuildNotice(notice.id)
            let connection = store.configuration.connection
            noticeMessage = nil
            do {
                let destination = try await BuildCenterClient().notificationDestination(notice, applications: store.applications,
                    connection: connection, preferLocal: AppNetworkService.shared.isLocal)
                try Task.checkCancellation()
                guard store.configuration.connection == connection else { return }
                handledNoticeID = notice.id
                verifiedNoticeTask = destination.task
                noticeApplication = destination.application
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, store.configuration.connection == connection else { return }
                noticeMessage = error.localizedDescription
            }
        }
        .alert("构建通知", isPresented: Binding(get: { noticeMessage != nil }, set: { if !$0 { noticeMessage = nil } })) {
            Button("重新检查") { noticeMessage = nil; noticeRefreshID = UUID() }
            Button("好", role: .cancel) { noticeMessage = nil }
        } message: { Text(noticeMessage ?? "") }
    }

    private func refresh() async {
        noticeRefreshID = UUID()
        await withTaskGroup(of: Void.self) { group in
            for app in store.applications {
                for source in app.sources where !store.isRefreshing(app, source) {
                    group.addTask { await store.refresh(app, source: source) }
                }
            }
        }
    }

    private func applicationCard(_ app: BuildCenterApplication) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink {
                BuildCenterApplicationView(initialApplication: app)
            } label: {
                applicationOverview(app)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看发布版本、当前构建和历史记录")
            ForEach(app.sources) { source in
                Divider()
                let state = store.state(app, source)
                NavigationLink {
                    BuildCenterApplicationView(initialApplication: app, initialSource: source)
                } label: {
                    BuildCenterSourceSummary(application: app, source: source, state: state, connection: store.configuration.connection)
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看对应来源的构建进度")
                .modifier(BuildCenterPolling(visible: visible && !showingManagement, application: app, source: source))
            }
        }
        .padding(.horizontal, 16).buildCenterCard()
        .accessibilityElement(children: .contain)
    }

    private func applicationOverview(_ app: BuildCenterApplication) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                BuildCenterApplicationIcon(application: app)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.headline)
                        if app.isBuiltin { Text("内置").font(.caption2).foregroundStyle(.secondary) }
                    }
                    Text(app.isBuiltin ? "已安装 \(BuildCenterInstalled.version)" : app.bundleID)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            if let release = app.sources.compactMap({ store.state(app, $0).release })
                .max(by: { $0.buildVersion! < $1.buildVersion! }) {
                HStack(spacing: 8) {
                    Text("最新发布").font(.caption).foregroundStyle(.secondary)
                    Text(release.version).font(.subheadline.weight(.semibold))
                    if app.isBuiltin, BuildCenterInstalled.updateAvailable(release) {
                        BuildCenterBadge(text: "可更新", tint: .green)
                    }
                }
            } else {
                Text(app.sources.contains { store.isRefreshing(app, $0) } ? "正在读取发布版本…" : "暂无发布版本")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

enum BuildCenterInstalled {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知" }
    static func updateAvailable(_ release: AppUpdateRelease) -> Bool {
        guard let installed = AppBuildVersion(version: version, build: build), let published = release.buildVersion else { return false }
        return published > installed
    }
}

struct BuildCenterPolling: ViewModifier {
    let visible: Bool
    let application: BuildCenterApplication
    let source: BuildCenterSource
    @ObservedObject private var store = BuildCenterStore.shared
    @Environment(\.scenePhase) private var phase
    private struct Identity: Hashable {
        let active: Bool
        let application: BuildCenterApplication
        let source: BuildCenterSource
        let connection: BuildServiceConnection?
        let publicRevision: UUID?
    }
    func body(content: Content) -> some View {
        let identity = Identity(active: visible && phase == .active, application: application, source: source,
                                connection: source == .service ? store.configuration.connection : nil,
                                publicRevision: source == .service ? store.publicRevision : nil)
        return content.task(id: identity) {
            guard identity.active else { return }
            if source == .service { await AppNetworkService.shared.refresh() }
            while !Task.isCancelled {
                await store.refresh(application, source: source)
                let active = store.state(application, source).hasActiveBuilds
                do { try await Task.sleep(for: .seconds(active ? 5 : 30)) }
                catch { return }
            }
        }
    }
}

struct BuildCenterSourceSummary: View {
    let application: BuildCenterApplication
    let source: BuildCenterSource
    let state: BuildCenterSourceState
    let connection: BuildServiceConnection
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(source == .service ? connection.displayName : "GitHub Actions", systemImage: source == .service ? "server.rack" : "chevron.left.forwardslash.chevron.right")
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if source == .service && !connection.isConfigured {
                Text("未配置").foregroundStyle(.secondary)
            } else if state.buildError != nil || (state.local?.isStale == true && state.local?.active.contains(where: \.isPendingSubmission) != true) {
                Text("进度暂未更新").foregroundStyle(.secondary)
            } else if source == .service, let snapshot = state.local {
                if let task = snapshot.active.first ?? snapshot.history.first {
                    summaryStatus(task.statusText, tint: task.tint, finishedAt: task.state == "succeeded" ? snapshot.lastCompletedAt : nil)
                } else { Text("暂无构建").foregroundStyle(.secondary) }
            } else if source == .github, let builds = state.githubBuilds {
                if let build = state.summaryGitHubBuild, build.hasActiveBuilds,
                   let run = build.runs?.first(where: \.isActive) {
                    Text("\(build.workflow.name) · \(BuildStatusClient.statusText(run.status, conclusion: run.conclusion))")
                        .foregroundStyle(run.tint)
                } else if builds.contains(where: { $0.error != nil }) {
                    Text("部分进度暂未更新").foregroundStyle(.secondary)
                } else if let build = state.summaryGitHubBuild, let run = build.runs?.first {
                    summaryStatus("\(build.workflow.name) · \(BuildStatusClient.statusText(run.status, conclusion: run.conclusion)) · #\(run.runNumber)",
                                  tint: run.tint, finishedAt: run.status == "completed" && run.conclusion == "success" ? run.completedAt : nil)
                } else { Text("暂无构建").foregroundStyle(.secondary) }
            } else { Text("正在读取…").foregroundStyle(.secondary) }
        }
        .font(.caption)
    }

    private func summaryStatus(_ text: String, tint: Color, finishedAt: Date?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(text).foregroundStyle(tint)
            if let finishedAt {
                Text(finishedAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel("最近完成于 \(finishedAt.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct BuildCenterApplicationIcon: View {
    let application: BuildCenterApplication
    private static let hakoIcon: UIImage? = {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let name = (primary["CFBundleIconFiles"] as? [String])?.last else { return nil }
        return UIImage(named: name, in: .main, compatibleWith: nil)
    }()
    var body: some View {
        Group {
            if application.isBuiltin, let image = Self.hakoIcon {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let data = application.iconData, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "app")
                    .font(.system(size: 25, weight: .regular))
            }
        }
        .frame(width: 46, height: 46)
        .background(Color(uiColor: .tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct BuildCenterBadge: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct BuildCenterErrorText: View {
    let message: String
    var body: some View { Text(message).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
}

extension View {
    func buildCenterCard() -> some View {
        background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
    }
    func buildCenterFullRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}

extension ServiceBuildTask {
    var tint: Color {
        switch state {
        case "succeeded": .green
        case "failed", "interrupted": .red
        case "queued", "stalled": .orange
        case "running": cancellationRequested == true ? .orange : .blue
        default: .secondary
        }
    }
}

extension BuildStatusClient.Run {
    var tint: Color { isActive ? .blue : conclusion == "success" ? .green : conclusion == "failure" || conclusion == "timed_out" ? .red : .secondary }
}
