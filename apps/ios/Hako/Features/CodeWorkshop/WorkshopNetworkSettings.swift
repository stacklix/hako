import SwiftUI

struct WorkshopConnectionsSettings: View {
    @ObservedObject var store: WorkshopStore
    @Binding var editing: WorkshopConnectionProfile?
    @State private var removing: WorkshopConnectionProfile?
    @State private var error: String?

    var body: some View {
        Section("执行电脑连接") {
            ForEach(store.connectionProfiles) { profile in
                HStack(spacing: 0) {
                    Button { Task { await store.selectAgent(profile.id) } } label: {
                        Label(profile.name, systemImage: store.selectedAgentID == profile.id ? "checkmark.circle.fill" : "server.rack")
                            .foregroundStyle(.primary)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("切换到" + profile.name)
                    Button { editing = profile } label: {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.borderless).accessibilityLabel("编辑" + profile.name + "连接")
                }
                .frame(maxWidth: .infinity)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("移除连接", role: .destructive) { removing = profile }
                }
            }
            Button("添加执行电脑", systemImage: "plus") { editing = WorkshopConnectionProfile() }
            if let issue = store.connectionConfigurationError { Text(issue).foregroundStyle(.red) }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .confirmationDialog("移除此电脑连接？电脑上的会话和手机缓存仍保留。", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("移除连接", role: .destructive) {
                guard let target = removing else { return }; removing = nil
                Task { do { try await store.removeConnection(target.id) } catch { self.error = error.localizedDescription } }
            }
        }
        if !store.migrationSources.isEmpty {
            Section("导入旧工坊数据") {
                ForEach(store.migrationSources) { source in
                    Button(source.title) {
                        Task { do { try await store.importLegacyData(source) } catch { self.error = error.localizedDescription } }
                    }
                }
            }
        }
    }
}

struct WorkshopConnectionEditor: View {
    @ObservedObject var store: WorkshopStore
    let initial: WorkshopConnectionProfile
    let onSaved: () -> Void
    @State private var draft: WorkshopConnectionProfile
    @State private var local = false
    @State private var busy = false
    @State private var feedback: [Bool: HakoConnectionTestFeedback] = [:]
    @State private var error: String?
    @State private var tokenConfigured = false

    init(store: WorkshopStore, initial: WorkshopConnectionProfile, onSaved: @escaping () -> Void) {
        self.store = store; self.initial = initial; self.onSaved = onSaved; _draft = State(initialValue: initial)
        _local = State(initialValue: !initial.publicEnabled)
    }
    var body: some View {
        SettingsSheet(title: "工坊连接设置", hasChanges: draft != initial, isBusy: busy,
                      saveEnabled: (try? draft.normalized()) != nil && (try? draft.routeDefinitions()) != nil && !draft.computerID.isEmpty, onSave: save) {
            Form {
                Section {
                    HakoFormTextInput(title: "连接名称", placeholder: "例如 Windows（可选）", text: $draft.name)
                    HakoRouteInstanceIDField(value: $draft.routeInstanceID)
                    HakoRouteAppIDField(identity: draft.routeIdentity)
                } footer: { Text("可留空，保存时自动使用连接地址的主机名或 IP。") }
                Section {
                    HakoUnderlineTabs(title: "网络地址配置", options: [false, true], selection: $local) { $0 ? "内网" : "外网" }
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                if local {
                    Section {
                        HakoFormTextInput(title: "内网访问地址", placeholder: "填写内网访问地址", text: $draft.localAddress, keyboard: .URL)
                    } footer: { Text("连接已登记的可信 Wi-Fi 时使用此地址。内网免认证，不发送外网 App ID 和 Token。") }
                } else {
                    Section {
                        Toggle("使用外网连接", isOn: $draft.publicEnabled)
                        if draft.publicEnabled {
                            HakoPublicConnectionFields()
                            LabeledContent("App Token", value: tokenConfigured ? "已配置" : "未配置")
                        }
                    } footer: { Text("外网地址由主应用「公网连接管理」统一提供。Token 由 Caddy 反向代理更新；Caddy 上游指向电脑的工坊端口 8005。") }
                }
                Section {
                    Button(action: test) { HakoConnectionTestLabel(local: local, testing: busy, feedback: feedback[local]) }
                        .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                        .disabled(busy || (!local && !draft.publicEnabled) || (try? draft.baseURL(local: local)) == nil)
                        .hakoFormRow(alignment: .center)
                    if !draft.computerID.isEmpty {
                        LabeledContent("电脑身份", value: draft.computerID).font(.caption).textSelection(.enabled)
                            .hakoFormRow()
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).hakoFormRow() }
                } footer: { Text("新连接先测试一个可用地址，确认电脑身份。两个地址必须指向同一台电脑；连接失败不会自动换线重发。") }
            }.disabled(busy)
        }
        .onAppear(perform: refreshToken)
        .onChange(of: draft.routeIdentity.appID) { _, _ in refreshToken(); feedback = [:]; error = nil }
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refreshToken() }
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in feedback[false] = nil }
    }
    private func refreshToken() { tokenConfigured = (try? HakoRouteTokens.shared.read(draft.routeIdentity.appID)) != nil }
    private func test() {
        let selectedLocal = local, candidate = draft
        busy = true; error = nil; feedback[selectedLocal] = nil
        Task {
            defer { busy = false }
            do {
                let (socket, data) = try await WorkshopLocalSocket.open(candidate, local: selectedLocal)
                defer { socket.closeWorkshop() }
                struct Identity: Decodable { let computerId: String; let legacyComputerId: String? }
                let identity = try JSONDecoder().decode(Identity.self, from: data)
                guard !identity.computerId.isEmpty else { throw CocoaError(.coderReadCorrupt) }
                draft.computerID = identity.computerId; draft.legacyComputerID = identity.legacyComputerId
                feedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: true)
            } catch {
                feedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: false)
                self.error = WorkshopNetworkConfiguration.connectionFailureMessage(error)
            }
        }
    }
    private func save() {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await store.saveConnection(draft); onSaved() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct WorkshopComputerSettingsRow: View {
    @ObservedObject var store: WorkshopStore
    let agent: WorkshopAgent

    var body: some View {
        Button { Task { await store.selectAgent(agent.id) } } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(agent.name).foregroundStyle(.primary)
                    Text(agent.online ? "在线" : "离线").font(.caption).foregroundStyle(.secondary)
                    if let endpoint = store.localEndpoint(for: agent.id) {
                        Text("局域网直连 · " + endpoint.address).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if agent.id == store.selectedAgentID { Image(systemName: "checkmark") }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(store.loading)
        .accessibilityLabel("选择执行电脑" + agent.name)
        .accessibilityAddTraits(agent.id == store.selectedAgentID ? .isSelected : [])
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
