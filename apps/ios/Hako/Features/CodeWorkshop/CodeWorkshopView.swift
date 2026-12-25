import SwiftUI

struct WorkshopNotificationPreview: View {
    let notice: WorkshopPushNotice
    let onSwitch: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var conversation: WorkshopConversation?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let conversation {
                    WorkshopConversationView(conversation: conversation, onSwitch: onSwitch)
                } else {
                    VStack(spacing: 16) {
                        if let failure {
                            Text(failure).font(.subheadline).foregroundStyle(HakoStyle.muted)
                            Button("重试") { attempt += 1 }.buttonStyle(HakoActionButtonStyle())
                        } else { ProgressView("正在打开会话…") }
                    }
                    .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HakoStyle.background)
                    .navigationTitle(notice.subtitle.isEmpty ? "会话预览" : notice.subtitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("切换", systemImage: "arrow.up.right", action: onSwitch).disabled(true)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭会话预览")
                        }
                    }
                }
            }
        }
        .tint(.primary)
        .presentationDetents([.large]).presentationDragIndicator(.visible)
        .task(id: attempt) {
            failure = nil
            do {
                let target = try await WorkshopRuntime.shared.notificationConversation(notice)
                try Task.checkCancellation()
                conversation = target
            } catch is CancellationError { }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}

struct CodeWorkshopView: View {
    @ObservedObject private var store = WorkshopRuntime.shared.store
    @ObservedObject private var push = BuildPushSubscription.shared
    // State belongs to this particular stack instance. Reconstructing a View
    // value must not let the old list claim the replacement stack's request.
    @State private var navigationOwner = BuildPushSubscription.shared.workshopNavigationID
    @State private var synchronizationOwner = UUID()
    @State private var settingsPresented = false
    @State private var usagePresented = false
    @State private var creating = false
    @State private var worktreesPresented = false
    @State private var newWorktreeID: String?
    @State private var pendingNewWorktreeID: String?
    @StateObject private var worktrees = WorkshopWorktrees()
    @State private var conversation: WorkshopConversation?
    @State private var pendingArchive: WorkshopSession?
    @StateObject private var quotaState = WorkshopQuotaState()
    @State private var quotaVisit = UUID()
    @State private var quotaPageVisible = false
    @State private var displayedAt = Date.now
    private var worktreeValues: [WorkshopWorktree] {
        guard let application = store.selectedApplication, let agent = store.selectedAgent,
              worktrees.matches(store: store, agent: agent, application: application) else { return [] }
        return worktrees.values
    }

    private func updateWorktrees() {
        if let application = store.selectedApplication, let agent = store.selectedAgent {
            worktrees.useCatalog(store: store, agent: agent, application: application)
        }
    }

    private var quotaRefreshID: String {
        store.scope + "|" + store.selectedAgentID + "|\(quotaVisit)|\(quotaPageVisible && store.authenticated && store.selectedAgent?.supported == true && conversation == nil && !creating && !settingsPresented)"
    }

    var body: some View {
        page(at: displayedAt)
        .task(id: push.workshopNavigation) {
            guard let link = push.workshopLink,
                  push.workshopNavigation.accepts(ownerID: navigationOwner, noticeID: link.id) else { return }
            await openNotification(link)
        }
        .alert("归档会话", isPresented: Binding(
            get: { pendingArchive != nil },
            set: { if !$0 { pendingArchive = nil } }
        ), presenting: pendingArchive) { session in
            Button("取消", role: .cancel) { pendingArchive = nil }
            Button("确认归档") { archive(session) }
        } message: { session in
            Text("确定归档「\(session.title)」吗？归档后可在「已归档」列表中查看和恢复。")
        }
        .task(id: quotaPageVisible) {
            guard quotaPageVisible else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                displayedAt = .now
            }
        }
        .onAppear {
            guard !quotaPageVisible else { return }
            displayedAt = .now; quotaVisit = UUID(); quotaPageVisible = true
            WorkshopRuntime.shared.enter(synchronizationOwner)
        }
        .onDisappear {
            guard quotaPageVisible else { return }
            quotaPageVisible = false
            WorkshopRuntime.shared.leave(synchronizationOwner)
        }
    }

    private func openNotification(_ link: WorkshopPushNotice) async {
        func isCurrent() -> Bool {
            !Task.isCancelled && push.workshopNavigation.accepts(ownerID: navigationOwner, noticeID: link.id)
        }
        do {
            let target = try await WorkshopRuntime.shared.notificationConversation(link)
            guard isCurrent() else { return }
            await store.selectAgent(target.agent.id)
            guard isCurrent(), target.scope == store.scope else { return }
            store.selectApplication(target.application.id)
            settingsPresented = false; creating = false; pendingArchive = nil
            conversation = target
        } catch is CancellationError { }
        catch { if isCurrent() { store.error = error.localizedDescription } }
    }

    private func page(at date: Date) -> some View {
        let selected = worktreeValues.first { $0.id == worktrees.selectedID }
        let items = store.sessionListItems(at: date).filter { selected?.contains($0.session.cwd) ?? true }
        // A live quota reply can arrive after this minute's page timestamp.
        // Validate it against the state update time rather than a stale tick.
        let quotaDate = max(date, quotaState.displayedAt)
        return List {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    heading
                    if store.restoringLocalState {
                        Text("正在恢复本地会话…").font(.subheadline).foregroundStyle(HakoStyle.muted)
                    } else if !store.authenticated {
                        ContentUnavailableView("请添加执行电脑", systemImage: "server.rack",
                            description: Text("在右上角工坊设置中配置电脑的内网或外网地址。"))
                    } else if let agent = store.selectedAgent {
                        if !agent.supported {
                            Text("此电脑的 Agent 尚不支持代码工坊，请更新 Windows Agent 后重新连接。")
                                .font(.subheadline).foregroundStyle(HakoStyle.muted)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                applicationTabs
                                HStack(spacing: 12) {
                                    worktreePicker.layoutPriority(-1)
                                    sessionFilter(count: items.count)
                                        .fixedSize(horizontal: true, vertical: false)
                                    Spacer()
                                    if !store.showingArchived {
                                        Button { newWorktreeID = worktrees.selectedID; creating = true } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "plus")
                                                Text("新建会话")
                                            }.font(.subheadline)
                                        }
                                            .fixedSize(horizontal: true, vertical: false)
                                            .frame(minHeight: 44).disabled(store.selectedApplication == nil || !agent.online)
                                    }
                                }
                                if let application = store.selectedApplication,
                                   worktrees.matches(store: store, agent: agent, application: application),
                                   let error = worktrees.error {
                                    Button { worktreesPresented = true } label: {
                                        HStack(spacing: 8) {
                                            Text(error)
                                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            Image(systemName: "chevron.right").accessibilityHidden(true)
                                        }
                                        .font(.footnote).foregroundStyle(.red)
                                        .padding(12)
                                        .background(.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                                    }
                                    .accessibilityHint("打开工作区管理并刷新")
                                }
                            }
                        }
                    } else {
                        ContentUnavailableView("尚无可用电脑", systemImage: "desktopcomputer",
                            description: Text("请先在「设备管理」添加 Windows Agent。"))
                    }
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if store.authenticated, let agent = store.selectedAgent, agent.supported {
                sessionList(agent, items: items)
            }
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if store.authenticated, let agent = store.selectedAgent {
                        if store.hasMore && agent.supported {
                            Button { Task { await store.loadMore() } } label: {
                                HStack(spacing: 8) {
                                    if store.loadingMore { ProgressView() }
                                    Text(store.loadingMore ? "正在加载更早的会话…" : "加载更早的会话")
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                                .font(.subheadline)
                                .disabled(store.loadingMore || store.archivingSessionID != nil)
                        }
                        if !agent.online { Text("电脑当前离线，联网后下拉刷新。已发送的任务由电脑端继续执行。")
                            .font(.footnote).foregroundStyle(HakoStyle.muted) }
                    }
                    if let error = store.error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let cachedAt = store.cachedAt {
                        HStack(spacing: 4) {
                            Text(store.loading ? "显示缓存，正在刷新 ·" : "显示上次内容 ·")
                            Text(cachedAt, style: .relative)
                        }.font(.caption2).foregroundStyle(HakoStyle.muted)
                    }
                    if store.sessions.isEmpty { Text(store.loading ? "正在读取会话…" : "连接后显示会话").font(.footnote).foregroundStyle(HakoStyle.muted) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 16, trailing: 12))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(8)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(HakoStyle.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    if store.authenticated, let agent = store.selectedAgent, agent.supported {
                        Button { usagePresented = true } label: {
                            WorkshopUsageIndicator(window: quotaState.identity == store.settingsAccount + "|" + agent.id
                                ? quotaState.cached?.snapshot(at: quotaDate)?.weeklyWindow : nil, date: quotaDate)
                        }
                        .accessibilityLabel("Codex 用量详情")
                    }
                    Button { settingsPresented = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("代码工坊设置")
                        .disabled(store.restoringLocalState)
                }
                .font(.system(size: 19, weight: .medium))
                .buttonStyle(WorkshopToolbarButtonStyle())
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .refreshable { await store.refresh() }
        .sheet(isPresented: $settingsPresented) { WorkshopSettingsView(store: store) }
        .sheet(isPresented: $usagePresented) {
            if let agent = store.selectedAgent {
                WorkshopUsageSheet(store: store, agent: agent, state: quotaState)
            }
        }
        .sheet(isPresented: $creating) {
            if let application = store.selectedApplication, let agent = store.selectedAgent {
                WorkshopNewSessionView(store: store, agent: agent, application: application, model: worktrees, selectedID: newWorktreeID) { name, tree in
                    creating = false
                    var current = application; current.worktrees = worktreeValues
                    conversation = WorkshopRuntime.shared.create(agent: agent, application: current, title: name, worktree: tree)
                }
            }
        }
        .sheet(isPresented: $worktreesPresented, onDismiss: {
            if let id = pendingNewWorktreeID { pendingNewWorktreeID = nil; newWorktreeID = id; creating = true }
        }) {
            if let application = store.selectedApplication, let agent = store.selectedAgent {
                WorkshopWorktreesSheet(model: worktrees, store: store, agent: agent, application: application,
                    open: { session in
                        worktreesPresented = false
                        conversation = WorkshopRuntime.shared.open(session, agent: agent, application: application, archived: store.showingArchived)
                    }, create: { tree in pendingNewWorktreeID = tree.id; worktreesPresented = false })
            }
        }
        .onChange(of: store.scope + "|" + store.selectedAgentID + "|" + store.selectedApplicationID, initial: true) {
            updateWorktrees()
        }
        .onChange(of: store.selectedApplication) { updateWorktrees() }
        .navigationDestination(isPresented: Binding(get: { conversation != nil }, set: { if !$0 { conversation = nil } })) {
            if let conversation {
                WorkshopConversationView(conversation: conversation).id(conversation.id)
                    .onAppear {
                        push.workshopDestinationDisplayed(ownerID: navigationOwner, computerID: store.computerID(forAgentID: conversation.agent.id),
                            threadID: conversation.threadId, operationID: conversation.notificationOperationID)
                    }
            }
        }
        .onChange(of: store.scope) { _, _ in
            conversation = nil; creating = false; settingsPresented = false; usagePresented = false; pendingArchive = nil
            worktreesPresented = false; pendingNewWorktreeID = nil
        }
        .onChange(of: store.selectedAgentID) { _, _ in
            pendingArchive = nil; usagePresented = false; creating = false; worktreesPresented = false; pendingNewWorktreeID = nil
        }
        .onChange(of: store.selectedApplicationID) { _, _ in
            pendingArchive = nil; creating = false; worktreesPresented = false; pendingNewWorktreeID = nil
        }
        .onChange(of: store.showingArchived) { _, _ in pendingArchive = nil }
        .task(id: quotaRefreshID) {
            guard quotaPageVisible, conversation == nil, !creating, !settingsPresented, store.authenticated,
                  let agent = store.selectedAgent, agent.supported else { return }
            await quotaState.refresh(store: store, agent: agent, clearCache: false)
        }
    }

    private func archive(_ session: WorkshopSession) {
        pendingArchive = nil
        guard let agent = store.selectedAgent, !store.showingArchived else { return }
        guard let current = store.visibleSessions.first(where: { $0.id == session.id }) else {
            store.error = "会话列表已更新，请刷新后核对归档状态。"
            return
        }
        guard !current.inProgress, current.state != "paused" else {
            store.error = "会话当前有任务正在处理或暂停，请结束任务后再归档。"
            return
        }
        Task { await store.setArchived(session.id, archived: true, agent: agent) }
    }

    private var heading: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("代码工坊").font(.system(size: 28, weight: .semibold))
            Spacer(minLength: 4)
            Button { settingsPresented = true } label: {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "desktopcomputer")
                        Text(store.selectedAgent?.name ?? "选择电脑").lineLimit(1)
                        Circle().fill(store.selectedAgent?.online == true ? Color.green : HakoStyle.muted).frame(width: 5, height: 5)
                    }
                      Text(store.selectedAgent == nil ? "请选择执行电脑" : store.selectedAgent?.online == true ? store.transportLabel : "离线").foregroundStyle(HakoStyle.muted)
                }
                .font(.caption).frame(minHeight: 44)
            }
            .buttonStyle(.plain).accessibilityLabel("选择执行电脑")
            .disabled(store.restoringLocalState)
        }
    }

    private var applicationTabs: some View {
        WorkshopApplicationTabs(applications: store.orderedApplications, selectedID: store.selectedApplicationID) {
            store.selectApplication($0)
        }
    }

    private var worktreePicker: some View {
        Menu {
            Button("全部工作区") { worktrees.selectedID = nil }
            ForEach(worktreeValues) { tree in
                Button(tree.name + (tree.isMain ? " · 主工作区" : "")) { worktrees.selectedID = tree.id }.disabled(tree.missing)
            }
            Divider()
            Button { worktreesPresented = true } label: {
                Label("管理工作区（\(worktreeValues.count)）", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch")
                Text(worktreeValues.first { $0.id == worktrees.selectedID }?.name ?? "全部工作区")
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2)
            }.font(.caption).frame(minHeight: 44)
        }
        .disabled(store.selectedApplication == nil || store.selectedAgent?.online != true)
        .accessibilityLabel("筛选工作区")
        .accessibilityValue(worktreeValues.first { $0.id == worktrees.selectedID }?.name ?? "全部工作区")
    }

    private func sessionFilter(count: Int) -> some View {
        Menu {
            Button { Task { await store.selectArchiveMode(false) } } label: {
                Label("会话", systemImage: store.showingArchived ? "bubble.left.and.bubble.right" : "checkmark")
            }
            Button { Task { await store.selectArchiveMode(true) } } label: {
                Label("已归档", systemImage: store.showingArchived ? "checkmark" : "archivebox")
            }.disabled(store.selectedAgent?.supportsArchiving != true)
        } label: {
            HStack(spacing: 4) {
                Text(store.showingArchived ? "已归档 · \(count) 个会话" : "\(count) 个会话")
                Image(systemName: "chevron.down").font(.caption2)
            }.font(.caption).foregroundStyle(HakoStyle.text).frame(minHeight: 44)
        }
        .disabled(store.loadingMore || store.archivingSessionID != nil)
        .accessibilityLabel("当前已加载 \(count) 个\(store.showingArchived ? "已归档" : "")会话，切换列表")
    }

    @ViewBuilder private func sessionList(_ agent: WorkshopAgent, items: [WorkshopSessionListItem]) -> some View {
        if items.isEmpty {
            ContentUnavailableView(store.showingArchived ? "暂无已归档会话" : "暂无会话",
                systemImage: store.showingArchived ? "archivebox" : "bubble.left.and.text.bubble.right",
                description: Text(store.showingArchived ? "归档后的会话会显示在这里，可随时取消归档。" :
                    store.applications.isEmpty ? "此电脑的 Code 目录中尚未发现项目。" : "在当前应用中新建会话，或加载更早的会话。"))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            Section {
                ForEach(items) { item in
                    let session = item.session
                    let hasDraft = item.hasDraft
                    let isOccupied = session.access?.state == "occupied"
                    Button {
                        guard let application = store.applications.first(where: { $0.id == session.applicationId }) else { return }
                        conversation = WorkshopRuntime.shared.open(session, agent: agent,
                            application: application, archived: store.showingArchived)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            WorkshopSessionStatusIcon(item: item)
                                .font(.subheadline).padding(.top, 3)
                            VStack(alignment: .leading, spacing: 9) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(session.listTitle).font(.subheadline.weight(.medium))
                                        .lineLimit(2).truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if let tree = worktreeValues.filter({ $0.contains(session.cwd) }).max(by: { $0.path.count < $1.path.count }) {
                                        Label(tree.name, systemImage: "arrow.triangle.branch")
                                            .font(.caption2).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                            .frame(maxWidth: 100, alignment: .trailing)
                                            .accessibilityLabel("工作区：\(tree.name)")
                                    }
                                }
                                Text(session.preview).font(.caption).foregroundStyle(HakoStyle.muted).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if store.archivingSessionID == session.id {
                                ProgressView().accessibilityLabel(store.showingArchived ? "正在取消归档" : "正在归档")
                            }
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityValue((isOccupied ? "其他客户端占用，" : "") + (hasDraft ? "有未发送的草稿" : session.inProgress ? (session.state == "waiting" ? "等待确认" : "处理中") : item.isUnread ? "未读" : "已读"))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(HakoStyle.card)
                    .listRowSeparatorTint(HakoStyle.line)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if agent.supportsArchiving, UUID(uuidString: session.id) != nil {
                            Button {
                                if store.showingArchived {
                                    Task { await store.setArchived(session.id, archived: false, agent: agent) }
                                } else {
                                    pendingArchive = session
                                }
                            } label: {
                                Image(systemName: store.showingArchived ? "tray.and.arrow.up" : "archivebox")
                            }
                            .accessibilityLabel(store.showingArchived ? "取消归档" : "归档")
                            .tint(.orange)
                            .disabled(!agent.online || store.archivingSessionID != nil ||
                                (!store.showingArchived && (session.inProgress || session.state == "paused")))
                        }
                    }
                }
            }
        }
    }
}

private struct WorkshopToolbarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 44, height: 44)
            .foregroundStyle(HakoStyle.text)
            .background(HakoStyle.card, in: Circle())
            .contentShape(Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

// Read the offered width without feeding the measured layout back into State.
private struct WorkshopApplicationTabs: View {
    let applications: [WorkshopApplication]
    let selectedID: String
    let select: (String) -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let capacity = CGFloat(applications.count * 78) <= width
                ? applications.count : max(1, Int((width - 64) / 78))
            tabs(capacity: capacity)
        }
        .frame(height: 44)
    }

    private func tabs(capacity: Int) -> some View {
        let visible = Array(applications.prefix(capacity))
        let overflow = Array(applications.dropFirst(capacity))
        let overflowSelection = overflow.first { $0.id == selectedID }
        return HStack(spacing: 4) {
            ForEach(visible) { application in
                Button { select(application.id) } label: {
                    tabLabel(application.name, selected: application.id == selectedID)
                }.buttonStyle(.plain).accessibilityAddTraits(application.id == selectedID ? .isSelected : [])
            }
            if !overflow.isEmpty {
                Menu {
                    ForEach(overflow) { application in
                        Button { select(application.id) } label: {
                            if application.id == selectedID { Label(application.name, systemImage: "checkmark") }
                            else { Text(application.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(overflowSelection?.name ?? "更多").lineLimit(1).minimumScaleFactor(0.85)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.subheadline).frame(minWidth: 48, maxWidth: 90, minHeight: 44)
                    .foregroundStyle(overflowSelection == nil ? HakoStyle.muted : HakoStyle.text)
                    .overlay(alignment: .bottom) { if overflowSelection != nil { Rectangle().frame(height: 2) } }
                }
                .menuOrder(.fixed).accessibilityLabel("更多应用，当前为\(overflowSelection?.name ?? "未选择")")
            }
        }
        .background(alignment: .bottom) { HakoStyle.line.frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel("应用")
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
    }

    private func tabLabel(_ name: String, selected: Bool) -> some View {
        Text(name).font(.subheadline.weight(selected ? .semibold : .regular))
            .lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? HakoStyle.text : HakoStyle.muted)
            .overlay(alignment: .bottom) { if selected { Rectangle().fill(HakoStyle.text).frame(height: 2) } }
    }

}

private struct WorkshopSettingsView: View {
    @ObservedObject var store: WorkshopStore
    @State private var editingConnection: WorkshopConnectionProfile?
    @State private var showingGenerationDefaults = false
    @State private var editingOriginsFor: WorkshopAgent?
    @State private var authorizingBrowsersFor: WorkshopAgent?
    @State private var editingSystemPrompt = false
    @State private var deliveryError: String?
    var body: some View {
        SettingsSheet(title: "代码工坊设置") {
            Form {
                WorkshopConnectionsSettings(store: store, editing: $editingConnection)
                Section {
                    Picker("任务中发送新消息", selection: Binding(get: { store.messageDelivery }, set: { value in
                        do { try store.saveMessageDelivery(value); deliveryError = nil }
                        catch { deliveryError = error.localizedDescription }
                    })) {
                        ForEach(WorkshopMessageDelivery.allCases) { mode in Text(mode.title).tag(mode) }
                    }.pickerStyle(.menu).hakoFormRow()
                    if let deliveryError { Text(deliveryError).font(.footnote).foregroundStyle(.red) }
                } header: { Text("消息发送") } footer: {
                    Text(store.messageDelivery.detail + "适用于当前账号在这台手机上的全部工坊会话；会话可单独设置。")
                }
                if let agent = store.selectedAgent {
                    Section("执行电脑") {
                        computerSetting("允许的网页来源") { editingOriginsFor = agent }
                        computerSetting("网页授权") { authorizingBrowsersFor = agent }
                    }
                }
                Section("Codex") {
                    if let agent = store.selectedAgent {
                        Button { showingGenerationDefaults = true } label: {
                            HStack {
                                Text("默认生成设置").foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        .sheet(isPresented: $showingGenerationDefaults) {
                            WorkshopDefaultGenerationSettings(store: store, agent: agent)
                        }
                    }
                    Button { editingSystemPrompt = true } label: {
                        HStack {
                            Text("系统提示词").foregroundStyle(.primary)
                            Spacer()
                            Text("编辑").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    Text("使用电脑上已登录的 Codex。默认自动审批，也可在会话中选择请求确认、完全访问或跟随电脑配置。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                WorkshopPushSettings(store: store)
                Section {
                    Text("手机断线后，任务保留在电脑端。回到会话会继续读取进度。桌面版仍持有写锁时，需要先由桌面版释放会话。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .sheet(isPresented: $editingSystemPrompt) { WorkshopSystemPromptSheet(store: store) }
        }
        // Keep editors outside the Form so connection updates cannot remove their presenter.
        .sheet(item: $editingOriginsFor) { agent in
            WorkshopOriginSettings(store: store, agent: agent)
        }
        .sheet(item: $authorizingBrowsersFor) { agent in
            WorkshopBrowserGrants(store: store, agent: agent)
        }
        .sheet(item: $editingConnection) { profile in
            WorkshopConnectionEditor(store: store, initial: profile) { editingConnection = nil }
        }
    }

    private func computerSetting(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .hakoFormRow()
    }
}

private struct WorkshopOriginSettings: View {
    @ObservedObject var store: WorkshopStore
    let agent: WorkshopAgent
    @Environment(\.dismiss) private var dismiss
    @State private var origins = ""
    @State private var original = ""
    @State private var loading = true
    @State private var loaded = false
    @State private var busy = false
    @State private var error: String?
    private struct Result: Decodable { let origins: String }

    var body: some View {
        SettingsSheet(title: "允许的网页来源", hasChanges: origins != original, isBusy: busy || loading,
                      saveEnabled: loaded && !loading && origins != original, onSave: save) {
            Form {
                Section {
                    HakoFormTextInput(title: "HTTPS 来源", placeholder: "填写允许的来源，多个来源以逗号分隔", text: $origins)
                        .disabled(!loaded || loading || busy)
                    if loading { ProgressView("正在读取电脑配置…") }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                } footer: { Text("支持 HTTPS 根地址和通配子域名。规则保存在执行电脑上，服务器地址始终允许。") }
            }.task { await load() }
        }
    }
    private func load() async {
        do { let value: Result = try await store.call(agent, "settings.origins.read"); origins = value.origins; original = value.origins; loaded = true }
        catch { self.error = error.localizedDescription }
        loading = false
    }
    private func save() {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                let value: Result = try await store.call(agent, "settings.origins.update", ["origins": origins])
                original = value.origins; dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct WorkshopNewSessionView: View {
    @ObservedObject var store: WorkshopStore
    let agent: WorkshopAgent
    let application: WorkshopApplication
    @ObservedObject var model: WorkshopWorktrees
    let selectedID: String?
    let create: (String, WorkshopWorktree) -> Void
    @State private var name = ""
    @State private var worktreeID = ""
    @FocusState private var nameFocused: Bool
    private var worktrees: [WorkshopWorktree] {
        model.matches(store: store, agent: agent, application: application) ? model.values : []
    }
    private var tree: WorkshopWorktree? { worktrees.first { $0.id == worktreeID && !$0.missing } }
    private var valid: Bool {
        tree != nil && !model.mutating && store.selectedApplicationID == application.id &&
            store.selectedAgent?.id == agent.id && store.selectedAgent?.online == true
    }
    private func save() { if valid, let tree { create(name.trimmingCharacters(in: .whitespacesAndNewlines), tree) } }
    var body: some View {
        SettingsSheet(title: "新建会话", hasChanges: !name.isEmpty, saveEnabled: valid,
            onSave: save, saveAccessibilityLabel: "开始会话") {
            Form {
                Section("应用") {
                    Text(application.name)
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("会话名称").font(.subheadline).foregroundStyle(.secondary)
                        TextField("选填，根据对话内容自动命名", text: $name).accessibilityLabel("会话名称，选填")
                            .focused($nameFocused)
                            .onChange(of: name) { _, value in
                                var shortened = String(value.prefix(120))
                                while shortened.utf16.count > 120 { shortened.removeLast() }
                                if shortened != value { name = shortened }
                            }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { nameFocused = true })
                    WorkshopSessionWorktreePicker(model: model, store: store, agent: agent,
                        application: application, selection: $worktreeID)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("工作目录").font(.subheadline).foregroundStyle(.secondary)
                        Text(tree?.path ?? "未选择工作区").font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    if model.busy {
                        ProgressView(model.loading ? "正在刷新工作区…" : "正在更新工作区…")
                    } else if let error = model.error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                        Button("重新读取工作区") { Task { await model.load(store: store, agent: agent, application: application) } }
                    } else if worktrees.allSatisfy(\.missing) {
                        Text("此项目没有可用的工作区。").font(.footnote).foregroundStyle(.secondary)
                        Button("刷新工作区") { Task { await model.load(store: store, agent: agent, application: application) } }
                    }
                    Button("创建会话", action: save)
                        .buttonStyle(HakoActionButtonStyle())
                        .disabled(!valid)
                    Text("默认使用当前选中的工作区；未选择时使用主工作区。会话创建后固定绑定该目录。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .onChange(of: worktrees, initial: true) { _, values in
                if worktreeID.isEmpty {
                    worktreeID = WorkshopWorktree.defaultWorkspace(selectedID: selectedID, in: values)?.id ?? ""
                }
            }
        }
    }
}
