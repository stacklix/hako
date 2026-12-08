import SwiftUI

// Both lists use the same status precedence as well as the same ordering.
struct WorkshopSessionStatusIcon: View {
    let item: WorkshopSessionListItem
    var symbol: String? = nil

    var body: some View {
        Image(systemName: item.session.access?.state == "occupied" ? "lock" :
            symbol ?? (item.hasDraft || item.session.inProgress || item.isUnread ? "terminal.fill" : "terminal"))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(item.hasDraft ? Color.orange : item.session.inProgress ? Color.green :
                item.isUnread ? Color.blue : HakoStyle.text)
            .accessibilityHidden(true)
    }
}

// This flow owns its selection so opening it never changes the main workshop's
// current computer or project.
private struct WorkshopQuickSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = WorkshopRuntime.shared.store
    @StateObject private var worktrees = WorkshopWorktrees()
    @State private var agentID = ""
    @State private var applicationID = ""
    @State private var applications: [WorkshopApplication] = []
    @State private var loading = false
    @State private var catalogRequest = UUID()
    @State private var failure: String?
    @State private var name = ""
    @State private var conversation: WorkshopConversation?
    @FocusState private var nameFocused: Bool

    private var agents: [WorkshopAgent] { store.agents.filter { $0.online && $0.supported } }
    private var agent: WorkshopAgent? { agents.first { $0.id == agentID } }
    private var application: WorkshopApplication? { applications.first { $0.id == applicationID } }
    private var availableWorktrees: [WorkshopWorktree] {
        guard !loading, let agent, let application,
              worktrees.matches(store: store, agent: agent, application: application) else { return [] }
        return worktrees.values.filter { !$0.missing }
    }
    private var tree: WorkshopWorktree? {
        WorkshopWorktree.defaultWorkspace(selectedID: worktrees.selectedID, in: availableWorktrees)
    }
    private var ready: Bool {
        guard !loading, !worktrees.busy,
              let agent, let application, worktrees.matches(store: store, agent: agent, application: application) else { return false }
        return tree != nil
    }

    var body: some View {
        Group {
            if let conversation {
                SettingsSheet(title: conversation.title, edgeDismissEnabled: true, closePlacement: .topBarTrailing) {
                    WorkshopConversationView(conversation: conversation)
                        .environment(\.hakoPinPreview, true)
                }
            } else {
                selection
            }
        }
        .onChange(of: store.scope) { _, _ in dismiss() }
    }

    private var selection: some View {
        SettingsSheet(title: "新建会话", hasChanges: !name.isEmpty || worktrees.selectedID != nil,
            saveEnabled: ready, onSave: create, saveAccessibilityLabel: "开始会话") {
            Form {
                Section {
                    Picker("电脑", selection: $agentID) {
                        Text("请选择电脑").tag("")
                        ForEach(agents) { Text($0.name).tag($0.id) }
                    }
                    Picker("项目", selection: $applicationID) {
                        Text("请选择项目").tag("")
                        ForEach(applications) { Text($0.name).tag($0.id) }
                    }.disabled(loading || agent == nil)
                    if let agent, let application {
                        WorkshopSessionWorktreePicker(model: worktrees, store: store, agent: agent, application: application,
                            selection: Binding(get: { tree?.id ?? "" }, set: { worktrees.selectedID = $0 }))
                            .disabled(loading)
                    } else {
                        LabeledContent("工作区", value: "未选择工作区")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("工作目录").font(.subheadline).foregroundStyle(.secondary)
                        Text(tree?.path ?? "未选择工作区").font(.caption.monospaced()).textSelection(.enabled)
                    }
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
                }
                VStack(alignment: .leading, spacing: 12) {
                    if agents.isEmpty {
                        Text("暂无在线且支持代码工坊的电脑，请先连接电脑后重试。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("刷新电脑") { Task { await store.loadComputers() } }
                    } else if loading || worktrees.busy {
                        ProgressView(loading ? "正在读取项目…" : "正在读取工作区…")
                    } else if let error = failure ?? worktrees.error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                        Button("重新读取") { Task { await refreshSelection() } }
                    } else if agent != nil && applications.isEmpty {
                        Text("此电脑尚未发现项目。").font(.footnote).foregroundStyle(.secondary)
                    } else if application != nil && !ready {
                        Text("此项目没有可用的工作区。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("创建会话", action: create)
                        .buttonStyle(HakoActionButtonStyle()).disabled(!ready)
                    Text("默认使用主工作区。会话创建后固定绑定该目录。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("找不到项目或工作区？刷新列表") { Task { await refreshSelection() } }
                        .font(.footnote).disabled(loading || worktrees.busy || agent == nil)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .onAppear {
            if agentID.isEmpty {
                agentID = agents.first { $0.id == store.selectedAgentID }?.id ?? agents.first?.id ?? ""
            }
        }
        .task(id: agentID) { await loadApplications() }
        .task(id: agentID + "|" + applicationID + "|\(loading)") {
            guard !loading, let agent, let application else { return }
            await worktrees.load(store: store, agent: agent, application: application, preferCache: true)
        }
    }

    private func loadApplications(refresh: Bool = false) async {
        let request = UUID()
        catalogRequest = request
        let requestAgentID = agentID
        let previousID = applicationID
        failure = nil
        guard let agent else { applications = []; applicationID = ""; loading = false; return }
        applications = store.cachedSessionApplications(for: agent)
        applicationID = applications.first { $0.id == previousID }?.id
            ?? (agentID == store.selectedAgentID ? applications.first { $0.id == store.selectedApplicationID }?.id : nil)
            ?? applications.first?.id ?? ""
        if !refresh, !applications.isEmpty { loading = false; return }
        loading = true
        defer { if catalogRequest == request { loading = false } }
        do {
            let values = try await store.sessionApplications(for: agent, refresh: refresh)
            try Task.checkCancellation()
            guard catalogRequest == request, agentID == requestAgentID else { return }
            applications = values
            applicationID = applications.first { $0.id == previousID }?.id
                ?? (agentID == store.selectedAgentID ? applications.first { $0.id == store.selectedApplicationID } : nil)?.id
                ?? applications.first?.id ?? ""
        } catch is CancellationError { }
        catch { if catalogRequest == request, agentID == requestAgentID { failure = error.localizedDescription } }
    }

    private func refreshSelection() async {
        guard !loading, !worktrees.busy else { return }
        let requestAgentID = agentID
        await loadApplications(refresh: true)
        guard !Task.isCancelled, agentID == requestAgentID, failure == nil, let agent, let application else { return }
        await worktrees.load(store: store, agent: agent, application: application)
    }

    private func create() {
        guard conversation == nil, ready, let agent, var application, let tree else { return }
        application.worktrees = worktrees.values
        conversation = WorkshopRuntime.shared.create(agent: agent, application: application,
            title: name.trimmingCharacters(in: .whitespacesAndNewlines), worktree: tree)
    }
}

struct WorkshopPinnedSessionIcon: View {
    let page: HakoPinnedPage
    @ObservedObject private var store = WorkshopRuntime.shared.store

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            if page.parameters["namespace"] == store.networkNamespace.consoleDigest,
               let agentID = page.parameters["computerID"], let threadID = page.parameters["threadID"],
               let item = store.quickAccessItem(agentID: agentID, threadID: threadID, at: timeline.date) {
                WorkshopSessionStatusIcon(item: item)
            } else { Image(systemName: page.symbol) }
        }
    }
}

struct WorkshopQuickAccessView: View {
    let select: (HakoPinnedPage) -> Void
    @ObservedObject private var store = WorkshopRuntime.shared.store
    @ObservedObject private var pins = HakoPinStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshing = false
    @State private var loadingMore = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("新建会话", systemImage: "plus") {
                    HakoPinPresenter.shared.presentAfterClosingDrawer {
                        WorkshopQuickSessionView().id(store.scope)
                    }
                }
                    .font(.subheadline).frame(minHeight: 44)
                    .disabled(!store.authenticated)
                    .accessibilityLabel("新建工坊会话")
            }.padding(.horizontal, 20)
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let items = store.quickAccessItems(at: timeline.date)
                List {
                    if items.isEmpty {
                        if refreshing {
                            ProgressView("正在读取工坊会话…").frame(maxWidth: .infinity, minHeight: 120)
                                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        } else {
                            ContentUnavailableView(store.authenticated ? "暂无工坊会话" : "请先登录服务器",
                                systemImage: "terminal", description: Text(store.authenticated ?
                                    "电脑在线后会显示各项目的会话。" : "在主应用设置中连接服务器后查看工坊会话。"))
                                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        }
                    } else {
                        Section {
                            ForEach(items) { value in
                                if let page = WorkshopPinContributor.page(for: value.item.session, agent: value.agent,
                                    application: value.application, namespace: store.networkNamespace.consoleDigest) {
                                    row(value, page: page)
                                }
                            }
                        }
                    }
                    if let failure {
                        Section {
                            Text(failure).font(.footnote).foregroundStyle(.secondary)
                            Button("重新加载") { Task { await refresh(discover: true) } }.disabled(refreshing || loadingMore)
                        }.listRowBackground(HakoStyle.card)
                    }
                    if store.quickAccessHasMore {
                        Button {
                            Task { await refresh(more: true) }
                        } label: {
                            HStack {
                                Text("加载更早的会话")
                                Spacer()
                                if loadingMore { ProgressView() }
                            }.frame(minHeight: 44)
                        }
                        .disabled(refreshing || loadingMore)
                        .listRowBackground(HakoStyle.card)
                    }
                }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden)
                .contentMargins(.top, 8, for: .scrollContent)
                .refreshable { await refresh(discover: true) }
            }
        }
        .task(id: store.scope + "|\(scenePhase == .active)") {
            failure = nil; refreshing = false; loadingMore = false
            guard scenePhase == .active else { return }
            await store.prepareNetwork()
            store.beginVisit()
            if !store.authenticated { await store.restore() }
            else { await store.loadComputers() }
            var discoveredAt = Date.now
            while !Task.isCancelled {
                let discover = Date.now.timeIntervalSince(discoveredAt) >= 30
                await refresh(discover: discover)
                if discover { discoveredAt = .now }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private func row(_ value: WorkshopQuickAccessItem, page: HakoPinnedPage) -> some View {
        let item = value.item
        let occupied = item.session.access?.state == "occupied"
        return HStack(spacing: 0) {
            Button { select(page) } label: {
                HStack(spacing: 12) {
                    WorkshopSessionStatusIcon(item: item).font(.title3).frame(width: 38, height: 38)
                        .background(HakoStyle.background, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.session.listTitle).font(.subheadline.weight(.medium)).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(value.application.name + (store.agents.count > 1 ? " · " + value.agent.name : ""))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(minHeight: 60).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue((occupied ? "其他客户端占用，" : "") + (item.hasDraft ? "有未发送的草稿" :
                item.session.inProgress ? (item.session.state == "waiting" ? "等待确认" : "处理中") : item.isUnread ? "未读" : "已读"))
            Button {
                if pins.contains(page) { pins.remove([page.id]) } else { pins.pin(page) }
            } label: {
                Image(systemName: pins.contains(page) ? "pin.fill" : "pin")
                    .font(.subheadline).foregroundStyle(pins.contains(page) ? HakoStyle.text : HakoStyle.muted)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel((pins.contains(page) ? "取消固定" : "固定") + page.title)
        }
        .listRowBackground(HakoStyle.card)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }

    private func refresh(more: Bool = false, discover: Bool = false) async {
        guard !refreshing, !loadingMore, store.authenticated else { return }
        let ticket = store.scope
        if more { loadingMore = true } else { refreshing = true }
        defer { if ticket == store.scope { refreshing = false; loadingMore = false } }
        do {
            if discover {
                store.beginVisit()
                await store.loadComputers()
                try Task.checkCancellation()
                guard ticket == store.scope else { return }
            }
            try await store.refreshQuickAccess(more: more)
            try Task.checkCancellation()
            guard ticket == store.scope else { return }
            failure = nil
        } catch is CancellationError { }
        catch { if ticket == store.scope, !Task.isCancelled { failure = error.localizedDescription } }
    }
}
