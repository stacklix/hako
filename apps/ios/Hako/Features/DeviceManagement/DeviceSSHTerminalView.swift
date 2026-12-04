import SwiftUI

struct DeviceSSHTerminalLauncher: View {
    let agent: ConsoleAgent
    @ObservedObject var store: DeviceSSHTerminalStore
    @State private var manager = false
    @State private var workspace = false
    @State private var openAfterDismiss = false

    var body: some View {
        Button {
            store.load()
            if let session = store.selected, session.terminal.connected { workspace = true }
            else if let session = store.liveSessions.first(where: { $0.terminal.connected }) {
                store.selectedID = session.id; workspace = true
            } else { manager = true }
        } label: {
            Image(systemName: "terminal")
                .overlay(alignment: .topTrailing) {
                    if store.onlineCount > 0 {
                        Text(store.onlineCount.formatted()).font(.system(size: 9, weight: .medium))
                            .padding(.horizontal, 3).background(.green, in: Capsule()).foregroundStyle(.white)
                            .offset(x: 9, y: -7).accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel(store.onlineCount > 0 ? "终端，\(store.onlineCount) 个会话在线" : "终端")
        .task { store.load() }
        .sheet(isPresented: $manager, onDismiss: {
            if openAfterDismiss { openAfterDismiss = false; workspace = true }
        }) {
            DeviceSSHConnectionsView(agent: agent, store: store) { openAfterDismiss = true; manager = false }
        }
        .fullScreenCover(isPresented: $workspace) { DeviceSSHTerminalView(agent: agent, store: store) }
    }
}

struct DeviceSSHTerminalView: View {
    let agent: ConsoleAgent
    @ObservedObject var store: DeviceSSHTerminalStore
    @Environment(\.dismiss) private var dismiss
    @State private var manager = false
    private let surface = Color(red: 0.09, green: 0.11, blue: 0.15)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: { Image(systemName: "chevron.left").frame(width: 36, height: 44) }
                    .accessibilityLabel("返回设备详情，保留会话")
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.selected?.title ?? "终端").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(agent.name + " · " + (store.selected?.connection.credentials.address ?? "选择 SSH 连接"))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button { manager = true } label: { Image(systemName: "list.bullet.rectangle").frame(width: 44, height: 44) }
                    .accessibilityLabel("切换会话与管理连接")
            }
            .padding(.horizontal, 8).padding(.vertical, 4).foregroundStyle(.white)
            .background(surface)
            if let session = store.selected {
                DeviceSSHSessionView(agent: agent, store: store, session: session, terminal: session.terminal, onManage: { manager = true })
                    .id(session.id)
            } else {
                ContentUnavailableView {
                    Label("打开一个终端连接", systemImage: "terminal")
                } description: { Text("本机 SSH、WSL 或远程服务器") } actions: {
                    Button("选择连接") { manager = true }.buttonStyle(HakoActionButtonStyle())
                }.frame(maxHeight: .infinity).environment(\.colorScheme, .dark)
            }
        }
        .background(surface.ignoresSafeArea()).privacySensitive().statusBarHidden(true)
        .sheet(isPresented: $manager, onDismiss: { if store.sessions.isEmpty { dismiss() } }) {
            DeviceSSHConnectionsView(agent: agent, store: store) { manager = false }
        }
    }
}

private struct DeviceSSHSessionView: View {
    let agent: ConsoleAgent
    @ObservedObject var store: DeviceSSHTerminalStore
    let session: DeviceSSHSession
    @ObservedObject var terminal: DeviceSSHTerminal
    let onManage: () -> Void
    @State private var secretPrompt: DeviceSSHPasswordPrompt?
    private var target: DeviceSSHPasswordTarget? { store.passwordTarget(for: session) }
    private var password: String? { target.flatMap(store.password(for:)) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HakoNativeTerminal(data: terminal, active: terminal.connected && secretPrompt == nil,
                    logSource: .devices, allowMouseReporting: false)
                    .environment(\.colorScheme, .dark)
                if !terminal.connected {
                    VStack(spacing: 14) {
                        if terminal.connecting { ProgressView("正在连接 SSH…") }
                        else {
                            Image(systemName: "terminal").font(.largeTitle)
                            Text(terminal.message ?? "SSH 会话已断开").font(.subheadline).multilineTextAlignment(.center)
                            Button("重新连接") { store.reconnect(session) }.buttonStyle(HakoActionButtonStyle())
                        }
                    }.padding(24).frame(maxWidth: 360).environment(\.colorScheme, .dark)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Label(session.stateTitle, systemImage: "circle.fill")
                    .foregroundStyle(terminal.connected ? .green : .secondary)
                Spacer()
                Text("\(store.onlineCount) 个会话在线").foregroundStyle(.secondary)
            }.font(.caption2).padding(.horizontal, 14).padding(.vertical, 6).background(.bar)
                .environment(\.colorScheme, .dark)
            if let prompt = terminal.passwordPrompt {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("检测到密码提示").font(.caption.weight(.medium))
                        Text(target?.address ?? "请明确选择此提示对应的主机和账号")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        guard terminal.passwordPrompt?.id == prompt.id else { return }
                        if let password { _ = terminal.submitPassword(password, promptID: prompt.id) }
                        else { secretPrompt = prompt }
                    } label: {
                        Text(password != nil ? "输入 \(target?.username ?? "账号") 的密码" :
                            target == nil ? "选择账号密码" : "设置账号密码")
                            .font(.caption.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 11)
                    }.buttonStyle(.borderedProminent).tint(Color(red: 0.72, green: 0.79, blue: 0.98))
                        .foregroundStyle(Color(red: 0.08, green: 0.12, blue: 0.2))
                }.padding(12).background(Color(red: 0.15, green: 0.20, blue: 0.29)).foregroundStyle(.white)
            }
            HakoShortcutBar {
                Button("Ctrl") { terminal.control.toggle() }
                    .tint(terminal.control ? .blue : .secondary)
                    .accessibilityLabel("Control 修饰键")
                ForEach(["Esc", "Tab", "Ctrl+C", "←", "↑", "↓", "→", "粘贴"], id: \.self) { key in
                    Button(key) { terminal.display.key(key) }
                }
            }.disabled(!terminal.connected).environment(\.colorScheme, .dark)
        }
        .sheet(item: $secretPrompt) { prompt in
            DeviceSSHAccountPasswordView(store: store, session: session, prompt: prompt)
        }
        .onChange(of: terminal.pendingHostKey) { _, value in if value != nil { onManage() } }
    }
}

struct DeviceSSHConnectionsView: View {
    let agent: ConsoleAgent
    @ObservedObject var store: DeviceSSHTerminalStore
    let onOpen: () -> Void
    @State private var editing: DeviceSSHConnection?
    @State private var connectAfterEditing: DeviceSSHConnection?
    @State private var openingID: UUID?
    @State private var trusting: DeviceSSHHostTrust?
    @State private var confirmingTrust = false
    @State private var actionConnection: DeviceSSHConnection?
    @State private var actionSession: DeviceSSHSession?
    @State private var actions = false
    @State private var deleting: DeviceSSHConnection?
    @State private var error: String?

    var body: some View {
        SettingsSheet(title: store.liveSessions.isEmpty ? "选择终端连接" : "终端连接") {
            List {
                if !store.liveSessions.isEmpty {
                    Section {
                        ForEach(store.liveSessions) { session in sessionRow(session) }
                    } header: { Text("在线会话 · \(store.onlineCount) 个已连接") } footer: {
                        Text("切换或返回设备详情时，其他会话继续保持连接。")
                    }
                }
                Section {
                    if store.configuration.connections.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "terminal").font(.largeTitle).foregroundStyle(.secondary)
                            Text("还没有终端连接").font(.headline)
                            Text("添加本机 SSH、WSL 或远程服务器，连接成功后打开全屏终端。")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("添加 SSH 连接") { editing = DeviceSSHConnection() }.buttonStyle(HakoActionButtonStyle())
                        }.padding(.vertical, 18).frame(maxWidth: .infinity)
                    } else {
                        ForEach(store.configuration.connections) { connection in connectionRow(connection) }
                        Button { editing = DeviceSSHConnection() } label: { Label("新增连接", systemImage: "plus") }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).sshFullRow()
                    }
                } header: { if !store.configuration.connections.isEmpty { Text("已保存的连接") } } footer: {
                    Text("通过「\(agent.name)」访问 SSH 目标。127.0.0.1 指向这台 Kage 设备，每台设备独立管理连接。")
                }
                if let message = error ?? store.error ?? store.selected?.terminal.message {
                    Section { Text(message).font(.footnote).foregroundStyle(.orange) }
                }
                if store.error != nil { Section { Button("重新读取连接") { store.load() } } }
            }
        }
        .privacySensitive().task { store.load() }
        .onAppear {
            if let session = store.selected, session.terminal.pendingHostKey != nil { openingID = session.id; handleOpening() }
        }
        .onDisappear {
            if !confirmingTrust, trusting == nil, editing == nil, let openingID { store.close(openingID) }
        }
        .onChange(of: store.revision) { _, _ in handleOpening() }
        .sheet(item: $editing, onDismiss: {
            if let connection = connectAfterEditing {
                connectAfterEditing = nil
                start(connection, newSession: false)
            }
        }) { connection in
            DeviceSSHConnectionEditor(agent: agent, store: store, initial: connection) { saved, shouldConnect in
                if shouldConnect { connectAfterEditing = saved }
                editing = nil
            }
        }
        .sheet(item: $trusting, onDismiss: { confirmingTrust = false; handleOpening() }) { value in
            if let session = store.sessions.first(where: { $0.id == value.sessionID }) {
                SettingsSheet(title: "确认 SSH 主机身份", onSave: {
                    do { try store.trust(value.fingerprint, session: session); trusting = nil }
                    catch { self.error = "无法保存主机信任记录，请解锁设备后重试。" }
                }, saveAccessibilityLabel: "信任并连接") {
                    List {
                        Section { Text(session.connection.credentials.address).font(.subheadline) }
                        Section("主机指纹") { Text(value.fingerprint).font(.footnote.monospaced()).textSelection(.enabled) }
                        Section { Text("请核对目标主机的 SSH 指纹，确认信任后再进行身份认证。").font(.footnote).foregroundStyle(.secondary) }
                    }
                }.onDisappear {
                    if session.terminal.pendingHostKey == value.fingerprint { store.close(session.id); openingID = nil }
                }
            }
        }
        .confirmationDialog(actionSession?.title ?? actionConnection?.name ?? "终端操作", isPresented: $actions, titleVisibility: .visible) {
            if let session = actionSession {
                Button("切换到此会话") { choose(session) }
                Button("新建独立会话") { start(session.connection, newSession: true) }.disabled(!agent.online)
                Button("断开此会话", role: .destructive) { store.close(session.id) }
            } else if let connection = actionConnection {
                Button("打开终端") { start(connection, newSession: false) }.disabled(!agent.online)
                if store.liveSessions.contains(where: { $0.connection.id == connection.id }) {
                    Button("新建独立会话") { start(connection, newSession: true) }.disabled(!agent.online)
                }
                Button("编辑连接") { editing = connection }
                if store.configuration.defaultID != connection.id {
                    Button("设为默认连接") { do { try store.setDefault(connection.id) } catch { self.error = "默认连接无法保存。" } }
                }
                Button("删除连接", role: .destructive) { deleting = connection }
            }
        }
        .alert("删除连接？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                guard let connection = deleting else { return }
                do { try store.deleteConnection(connection.id); deleting = nil }
                catch { self.error = "连接配置无法删除，请解锁设备后重试。" }
            }
        } message: { Text("仅删除保存的连接配置，已经打开的会话会继续保留。") }
    }

    private func sessionRow(_ session: DeviceSSHSession) -> some View {
        HStack(spacing: 8) {
            Button { choose(session) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(session.title).font(.subheadline.weight(.medium))
                        Text(session.connection.credentials.address).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) {
                        status(session.stateTitle, online: session.terminal.connected)
                        if store.selectedID == session.id { Text("当前").font(.caption2).foregroundStyle(.blue) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { actionConnection = nil; actionSession = session; actions = true } label: {
                Image(systemName: "ellipsis").frame(width: 36, height: 44)
            }.buttonStyle(.plain).accessibilityLabel("管理会话 " + session.title)
        }.sshFullRow()
    }
    private func connectionRow(_ connection: DeviceSSHConnection) -> some View {
        let live = store.liveSessions.filter { $0.connection.id == connection.id && $0.terminal.connected }
        return HStack(spacing: 8) {
            Button { start(connection, newSession: false) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "terminal").foregroundStyle(.secondary).frame(width: 26)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(connection.name).font(.subheadline.weight(.medium))
                            if store.configuration.defaultID == connection.id { Text("默认").font(.caption2).foregroundStyle(.blue) }
                        }
                        Text(connection.credentials.address).font(.caption.monospaced()).foregroundStyle(.secondary)
                        if !live.isEmpty {
                            HStack(spacing: 6) {
                                status(live.count > 1 ? "已连接 · \(live.count) 个会话" : "已连接", online: true)
                                if live.contains(where: { $0.id == store.selectedID }) { Text("当前").font(.caption2).foregroundStyle(.blue) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(live.isEmpty ? "连接" : "继续").font(.caption).foregroundStyle(.blue)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!agent.online && live.isEmpty)
            Button { actionSession = nil; actionConnection = connection; actions = true } label: {
                Image(systemName: "ellipsis").frame(width: 36, height: 44)
            }.buttonStyle(.plain).accessibilityLabel("管理连接 " + connection.name)
        }.sshFullRow()
    }
    private func status(_ title: String, online: Bool) -> some View {
        Label(title, systemImage: "circle.fill").font(.caption2)
            .foregroundStyle(online ? .green : .secondary)
    }
    private func choose(_ session: DeviceSSHSession) {
        store.selectedID = session.id
        if session.terminal.connected { openingID = nil; onOpen() }
        else { openingID = session.id; handleOpening() }
    }
    private func start(_ connection: DeviceSSHConnection, newSession: Bool) {
        guard let session = store.open(connection, newSession: newSession) else { return }
        choose(session)
    }
    private func handleOpening() {
        guard let openingID, let session = store.sessions.first(where: { $0.id == openingID }) else { return }
        if session.terminal.connected {
            guard !confirmingTrust else { return }
            self.openingID = nil; onOpen()
        } else if let fingerprint = session.terminal.pendingHostKey, trusting == nil, !confirmingTrust {
            confirmingTrust = true
            trusting = .init(sessionID: session.id, fingerprint: fingerprint)
        }
    }
}

private struct DeviceSSHHostTrust: Identifiable { let id = UUID(); let sessionID: UUID; let fingerprint: String }

private extension View {
    func sshFullRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
