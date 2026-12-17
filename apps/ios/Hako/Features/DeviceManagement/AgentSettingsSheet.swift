import SwiftUI

struct DeviceAgentList<AdditionalSections: View>: View {
    let selectedID: String?
    let onSelect: (String) -> Void
    @ViewBuilder let additionalSections: () -> AdditionalSections
    private enum Editor: Identifiable {
        case add, edit(ConsoleAgent, Bool), pair
        var id: String {
            switch self {
            case .add: "add"
            case .pair: "pair"
            case .edit(let agent, _): "edit-" + agent.id
            }
        }
    }
    @ObservedObject private var client = DeviceManagementClient.shared
    @ObservedObject private var server = DeviceManagementClient.serverOnly
    @State private var editor: Editor?
    @State private var adding = false
    @State private var error: String?

    private var catalog: DeviceManagementClient { client.isPairedMode ? server : client }
    private var registered: [ConsoleAgent] {
        guard !server.logoutPending, server.authenticated || server.hasSavedSession else { return [] }
        return catalog.agents
    }
    private var devices: [ConsoleAgent] {
        let agents = registered
        return agents + client.connections.profiles.compactMap { profile in
            guard !agents.contains(where: { $0.id == profile.id }) else { return nil }
            return ConsoleAgent(id: profile.id, name: profile.name, online: false, lastSeen: "", capabilities: nil)
        }
    }
    var body: some View {
        // Present once from the list. SwiftUI can recycle a Section's rows and
        // headers while the editor is loading or the device catalog refreshes.
        List {
            deviceSection
            additionalSections()
        }
        .task(id: server.requestContext) { await refresh() }
        .sheet(item: $editor, onDismiss: { Task { await refresh() } }) { item in
            switch item {
            case .add: AddAgentSheet(onAdded: select)
            case .pair:
                KagePairingSheet(profile: KageProfile()) { profile in
                    try client.configure(profile, select: true)
                    onSelect(profile.id)
                }
            case .edit(let agent, let isRegistered):
                EditAgentSheet(agent: agent, registered: isRegistered, active: agent.id == selectedID, onActivate: select)
            }
        }
        .onChange(of: server.serverURL + "\n" + server.username) { _, _ in
            if case .pair = editor { return }
            editor = nil
        }
    }

    private var deviceSection: some View {
        Section {
            ForEach(devices) { agent in
                row(agent, registered: registered.contains { $0.id == agent.id })
            }
            Button { adding = true } label: {
                Label("添加 Agent", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .confirmationDialog("添加 Agent", isPresented: $adding, titleVisibility: .visible) {
                Button("登记到服务器") { editor = .add }.disabled(!server.authenticated || server.logoutPending)
                Button("直连配对") { editor = .pair }
                Button("取消", role: .cancel) {}
            }
        } header: {
            HStack {
                Text("设备")
                Spacer()
                Button { Task { await refresh() } } label: {
                    Label("刷新列表", systemImage: "arrow.clockwise")
                }.disabled(catalog.busy)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("轻点设备切换，点右侧编辑按钮选择连接方式。")
                if !server.authenticated {
                    Text("直连配对无需登录。登记到服务器前，请先在「服务器与登录」中登录。")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private func select(_ id: String) {
        do {
            try client.selectDevice(id)
            onSelect(id)
        } catch { self.error = error.localizedDescription }
    }

    private func row(_ agent: ConsoleAgent, registered: Bool) -> some View {
        let profile = client.connection(agent.id)
        let direct = profile?.direct == true
        let name = direct ? profile?.name ?? agent.name : agent.name
        let active = selectedID == agent.id
        let state = direct ? client.connectionState(for: agent.id) : catalog.connectionState(for: agent.id)
        let status = direct && client.profile?.id != agent.id ? "已配对" : state.title
        return HStack(spacing: 12) {
            Button { select(agent.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                        Text("设备 ID · " + agent.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(direct ? "直连" : "服务器转发").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(status).font(.caption).foregroundStyle(state == .online ? Color.green : Color.secondary)
                    if active { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换到 " + name)
            .accessibilityAddTraits(active ? .isSelected : [])
            .disabled(!direct && !registered)
            Button { editor = .edit(agent, registered) } label: {
                Image(systemName: "square.and.pencil").frame(width: 44, height: 44)
            }.buttonStyle(.borderless).accessibilityLabel("编辑 " + name)
        }.hakoFormRow()
    }

    private func refresh() async {
        error = nil
        if client.isPairedMode && !client.busy { Task { await client.fetchAgents() } }
        if !server.authenticated && server.hasSavedSession { await server.restore() }
        let source = catalog
        guard server.authenticated, !server.logoutPending, !source.busy else { return }
        if !(await source.fetchAgents()), !Task.isCancelled { error = source.message ?? "无法刷新设备列表。" }
    }
}
