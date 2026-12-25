import SwiftUI
import UIKit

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
                    Text(agent.name + " · " + (store.selected?.connection.address ?? "选择终端连接"))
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
                } description: { Text("本机 PowerShell、SSH、WSL 或远程服务器") } actions: {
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
                        if terminal.connecting { ProgressView("正在连接终端…") }
                        else {
                            Image(systemName: "terminal").font(.largeTitle)
                            Text(terminal.message ?? "SSH 会话已断开").font(.subheadline).multilineTextAlignment(.center)
                            Button("重新连接") { store.reconnect(session) }.buttonStyle(HakoActionButtonStyle())
                        }
                    }.padding(24).frame(maxWidth: 360).environment(\.colorScheme, .dark)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @Environment(\.dismiss) private var dismiss
    @State private var editing: DeviceSSHConnection?
    @State private var connectAfterEditing: DeviceSSHConnection?
    @State private var openingID: UUID?
    @State private var trusting: DeviceSSHHostTrust?
    @State private var confirmingTrust = false
    @State private var actionConnection: DeviceSSHConnection?
    @State private var actionSession: DeviceSSHSession?
    @State private var actions = false
    @State private var confirmingDelete = false
    @State private var afterActions: (() -> Void)?
    @State private var error: String?
    @State private var backupOperation: DeviceSSHTerminalStore.BackupOperation?

    private var connections: [DeviceSSHConnection] {
        store.liveSessions.reduce(into: store.configuration.connections) { result, session in
            if !result.contains(where: { $0.id == session.connection.id }) { result.append(session.connection) }
        }
    }

    var body: some View {
        DeviceSSHBottomSheet {
            HStack(alignment: .center, spacing: 12) {
                Text("已保存的连接").font(.headline).foregroundStyle(DeviceSSHSheetStyle.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !connections.isEmpty {
                    Text("\(connections.count) 个").font(.caption).foregroundStyle(DeviceSSHSheetStyle.muted)
                }
                Button(store.liveSessions.isEmpty ? "取消" : "完成") { dismiss() }
                    .font(.subheadline).foregroundStyle(DeviceSSHSheetStyle.accent)
                    .frame(minWidth: 44, minHeight: 44).buttonStyle(.plain)
            }.padding(.horizontal, 20).padding(.top, 3).padding(.bottom, 13)

            VStack(spacing: 0) {
                if connections.isEmpty {
                    emptyConnections
                } else {
                    ForEach(Array(connections.enumerated()), id: \.element.id) { index, connection in
                        if index > 0 { separator }
                        connectionRow(connection)
                    }
                    Rectangle().fill(DeviceSSHSheetStyle.line).frame(height: 1)
                    Button { editing = DeviceSSHConnection() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus").font(.system(size: 22, weight: .regular)).frame(width: 22)
                            Text("新增连接").font(.subheadline)
                        }.foregroundStyle(DeviceSSHSheetStyle.accent)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .padding(.horizontal, 20).padding(.vertical, 16).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.background(DeviceSSHSheetStyle.panel, in: RoundedRectangle(cornerRadius: 17))
                .padding(.horizontal, 20)

            Text("通过当前 Kage 设备打开 PowerShell 或访问 SSH 目标。\n127.0.0.1 指向「\(agent.name)」，连接备份按目标设备与 Sora Web 共用。")
                .font(.caption2).foregroundStyle(DeviceSSHSheetStyle.muted).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 26).padding(.top, 12)
            VStack(alignment: .leading, spacing: 10) {
                Text(store.syncStatus).font(.caption2).foregroundStyle(DeviceSSHSheetStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("从后台拉取") { backupOperation = .pull }
                    Button("保存配置到后台") { backupOperation = .save }
                }.buttonStyle(HakoActionButtonStyle(primary: false)).disabled(store.synchronizing)
            }.padding(.horizontal, 26).padding(.top, 12)
            if let message = error ?? store.error ?? store.selected?.terminal.message {
                Text(message).font(.footnote).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26).padding(.top, 12)
            }
            if store.error != nil {
                Button("重新读取连接") { store.load() }.font(.subheadline)
                    .foregroundStyle(DeviceSSHSheetStyle.accent).padding(.horizontal, 26).padding(.top, 12)
            }
        }
        .privacySensitive().task { store.load() }
        .onAppear {
            if let session = store.selected, session.terminal.pendingHostKey != nil { openingID = session.id; handleOpening() }
        }
        .onDisappear {
            if !actions, !confirmingTrust, trusting == nil, editing == nil, let openingID { store.close(openingID) }
        }
        .onChange(of: store.revision) { _, _ in handleOpening() }
        .sheet(item: $backupOperation) { operation in
            DeviceTerminalBackupSheet(store: store, operation: operation)
        }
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
        .sheet(isPresented: $actions, onDismiss: {
            let action = afterActions; afterActions = nil; confirmingDelete = false
            action?()
        }) { actionSheet }
    }

    private var separator: some View {
        Rectangle().fill(DeviceSSHSheetStyle.line).frame(height: 1).padding(.horizontal, 14)
    }

    private var emptyConnections: some View {
        VStack(spacing: 12) {
            Text("›_").font(.system(size: 32, design: .monospaced)).foregroundStyle(DeviceSSHSheetStyle.muted)
                .accessibilityHidden(true)
            Text("还没有终端连接").font(.headline).foregroundStyle(DeviceSSHSheetStyle.text)
            Text("添加本机 PowerShell、SSH、WSL 或远程服务器。\n连接成功后会打开全屏终端。")
                .font(.subheadline).foregroundStyle(DeviceSSHSheetStyle.muted).multilineTextAlignment(.center)
            Button("添加连接") { editing = DeviceSSHConnection() }
                .buttonStyle(HakoActionButtonStyle()).padding(.top, 4)
        }.padding(24).frame(maxWidth: .infinity)
    }

    private func connectionRow(_ connection: DeviceSSHConnection) -> some View {
        let live = store.liveSessions.filter { $0.connection.id == connection.id && $0.terminal.connected }
        let pending = store.liveSessions.first { $0.connection.id == connection.id && !$0.terminal.connected }
        let isDefault = store.configuration.defaultID == connection.id
        return HStack(spacing: 0) {
            Button { start(connection, newSession: false) } label: {
                HStack(spacing: 10) {
                    Text("⌁").font(.system(size: 20, weight: .medium, design: .monospaced))
                        .foregroundStyle(isDefault ? DeviceSSHSheetStyle.accent : DeviceSSHSheetStyle.muted)
                        .frame(width: 39, height: 39)
                        .background(isDefault ? DeviceSSHSheetStyle.soft : DeviceSSHSheetStyle.background,
                                    in: RoundedRectangle(cornerRadius: 12)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text(connection.name).font(.subheadline.weight(.semibold)).foregroundStyle(DeviceSSHSheetStyle.text)
                                .fixedSize(horizontal: false, vertical: true)
                            if isDefault {
                                Text("默认").font(.caption2.weight(.medium)).foregroundStyle(DeviceSSHSheetStyle.accent)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(DeviceSSHSheetStyle.soft, in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                            }
                        }
                        address(connection.address)
                        if let pending {
                            HStack(spacing: 6) {
                                if pending.terminal.connecting { ProgressView().controlSize(.small) }
                                Text(pending.terminal.connecting ? "正在连接…" : "等待确认主机")
                                    .font(.caption2).foregroundStyle(DeviceSSHSheetStyle.accent)
                            }.padding(.top, 2)
                        }
                        if !live.isEmpty {
                            HStack(spacing: 5) {
                                status(live.count > 1 ? "已连接 · \(live.count) 个会话" : "已连接", online: true)
                                if live.contains(where: { $0.id == store.selectedID }) {
                                    Text("当前").font(.caption2).foregroundStyle(DeviceSSHSheetStyle.accent)
                                }
                            }.padding(.top, 2)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                }.padding(.leading, 14).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(DeviceSSHConnectionButtonStyle())
                .disabled(openingID != nil || pending != nil || (!agent.online && live.isEmpty))
                .accessibilityValue(pending?.stateTitle ?? (live.isEmpty ? "未连接" : "已连接"))
                .opacity(openingID != nil && pending == nil ? 0.55 : 1)
            moreButton("管理连接 " + connection.name) {
                actionSession = nil; actionConnection = connection; confirmingDelete = false; actions = true
            }
        }.padding(.trailing, 5)
    }

    private func address(_ value: String) -> some View {
        Text(value).font(.caption.monospaced()).foregroundStyle(DeviceSSHSheetStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func moreButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "ellipsis").font(.system(size: 19)).frame(width: 40, height: 48) }
            .foregroundStyle(DeviceSSHSheetStyle.muted).buttonStyle(.plain).accessibilityLabel(label)
    }

    private func status(_ title: String, online: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(online ? DeviceSSHSheetStyle.green : DeviceSSHSheetStyle.muted).frame(width: 4, height: 4)
            Text(title)
        }.font(.caption2).foregroundStyle(online ? DeviceSSHSheetStyle.green : DeviceSSHSheetStyle.muted)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background((online ? DeviceSSHSheetStyle.green : DeviceSSHSheetStyle.muted).opacity(0.12), in: Capsule())
    }

    private var actionSheet: some View {
        DeviceSSHBottomSheet {
            VStack(alignment: .leading, spacing: 5) {
                Text(confirmingDelete ? "删除「\(actionConnection?.name ?? "连接")」？" : actionSession?.title ?? actionConnection?.name ?? "终端操作")
                    .font(.headline).foregroundStyle(DeviceSSHSheetStyle.text)
                Text(confirmingDelete ? "删除保存的连接配置，已打开的会话会继续保留。" :
                    actionSession != nil ? "切换不会断开连接，结束此会话不影响其他在线会话。" : actionConnection?.address ?? "")
                    .font(.caption.monospaced()).foregroundStyle(DeviceSSHSheetStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 16)
            VStack(spacing: 0) {
                if confirmingDelete, let connection = actionConnection {
                    actionRow("确认删除", symbol: "trash", destructive: true) {
                        finishActions {
                            do { try store.deleteConnection(connection.id) }
                            catch { self.error = "连接配置无法删除，请解锁设备后重试。" }
                        }
                    }
                } else if let session = actionSession {
                    actionRow("切换到此会话", symbol: "arrow.up.right") { finishActions { choose(session) } }
                    actionSeparator
                    actionRow("新建独立会话", symbol: "plus", enabled: agent.online) { finishActions { start(session.connection, newSession: true) } }
                    actionSeparator
                    actionRow("断开此会话", symbol: "xmark", destructive: true) { finishActions { store.close(session.id) } }
                } else if let connection = actionConnection {
                    let online = store.liveSessions.contains { $0.connection.id == connection.id }
                    actionRow("打开终端", symbol: "arrow.up.right", enabled: agent.online || online) {
                        finishActions { start(connection, newSession: false) }
                    }
                    if online {
                        actionSeparator
                        actionRow("新建独立会话", symbol: "plus", enabled: agent.online) { finishActions { start(connection, newSession: true) } }
                        ForEach(store.liveSessions.filter { $0.connection.id == connection.id }) { session in
                            actionSeparator
                            actionRow("管理会话 · " + session.title, symbol: "terminal") {
                                actionConnection = nil; actionSession = session
                            }
                        }
                    }
                    actionSeparator
                    actionRow("编辑连接", symbol: "chevron.right") { finishActions { editing = connection } }
                    let saved = store.configuration.connections.contains { $0.id == connection.id }
                    if saved && store.configuration.defaultID != connection.id {
                        actionSeparator
                        actionRow("设为默认连接", symbol: "star") {
                            finishActions {
                                do { try store.setDefault(connection.id) }
                                catch { self.error = "默认连接无法保存。" }
                            }
                        }
                    }
                    if saved {
                        actionSeparator
                        actionRow("删除连接", symbol: "minus", destructive: true) { confirmingDelete = true }
                    }
                }
            }.background(DeviceSSHSheetStyle.panel, in: RoundedRectangle(cornerRadius: 14)).padding(.horizontal, 20)
            Button("取消") { actions = false }
                .font(.subheadline).foregroundStyle(DeviceSSHSheetStyle.accent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(DeviceSSHSheetStyle.panel, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DeviceSSHSheetStyle.line, lineWidth: 1))
                .contentShape(Rectangle()).buttonStyle(.plain).padding(.horizontal, 20).padding(.top, 15)
        }
    }

    private var actionSeparator: some View { Rectangle().fill(DeviceSSHSheetStyle.line).frame(height: 1) }

    private func actionRow(_ title: String, symbol: String, destructive: Bool = false, enabled: Bool = true,
                           action: @escaping () -> Void) -> some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            HStack(spacing: 12) {
                Text(title).font(.subheadline)
                Spacer(minLength: 8)
                Image(systemName: symbol).font(.subheadline).accessibilityHidden(true)
            }.foregroundStyle(destructive ? DeviceSSHSheetStyle.red : DeviceSSHSheetStyle.text)
                .padding(.horizontal, 16).padding(.vertical, 15)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }

    private func finishActions(_ action: @escaping () -> Void) { afterActions = action; actions = false }

    private func choose(_ session: DeviceSSHSession) {
        store.selectedID = session.id
        if session.terminal.connected { openingID = nil; onOpen() }
        else { openingID = session.id; handleOpening() }
    }
    private func start(_ connection: DeviceSSHConnection, newSession: Bool) {
        guard openingID == nil else { return }
        error = nil
        guard connection.canConnect else { editing = connection; return }
        guard let session = store.open(connection, newSession: newSession) else { return }
        choose(session)
    }
    private func handleOpening() {
        guard let openingID else { return }
        guard let session = store.sessions.first(where: { $0.id == openingID }) else { self.openingID = nil; return }
        if session.terminal.connected {
            guard !confirmingTrust else { return }
            self.openingID = nil; onOpen()
        } else if let fingerprint = session.terminal.pendingHostKey, trusting == nil, !confirmingTrust {
            confirmingTrust = true
            trusting = .init(sessionID: session.id, fingerprint: fingerprint)
        } else if !session.isLive {
            self.openingID = nil
        }
    }
}

private struct DeviceSSHHostTrust: Identifiable { let id = UUID(); let sessionID: UUID; let fingerprint: String }

private struct DeviceSSHConnectionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? DeviceSSHSheetStyle.soft : .clear,
                        in: RoundedRectangle(cornerRadius: 12))
    }
}

// The confirmed prototype uses compact, content-sized bottom sheets instead of
// a navigation bar or the system's floating confirmation dialog.
private struct DeviceSSHBottomSheet<Content: View>: View {
    @State private var contentHeight: CGFloat = 420
    @State private var availableHeight: CGFloat = 800
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    private var height: CGFloat { min(max(contentHeight, 180), max(180, availableHeight * 0.86)) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Capsule().fill(DeviceSSHSheetStyle.muted.opacity(0.35)).frame(width: 32, height: 5)
                    .frame(maxWidth: .infinity).padding(.top, 10).padding(.bottom, 2).accessibilityHidden(true)
                content
            }.padding(.bottom, 18).frame(maxWidth: .infinity)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: DeviceSSHSheetHeight.self, value: proxy.size.height)
                    }
                }
        }.frame(height: height).scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(DeviceSSHSheetHeight.self) { next in
                if next > 0, abs(contentHeight - next) > 1 { contentHeight = next.rounded(.up) }
            }
            .background(DeviceSSHSheetStyle.background)
            .background(DeviceSSHSheetViewport { availableHeight = $0 })
            .presentationDetents([.height(height)])
            .presentationDragIndicator(.hidden).presentationCornerRadius(24)
            .presentationBackground(DeviceSSHSheetStyle.background).presentationCompactAdaptation(.sheet)
    }
}

private struct DeviceSSHSheetViewport: UIViewRepresentable {
    let onHeight: (CGFloat) -> Void
    func makeUIView(context: Context) -> Probe {
        let view = Probe(); view.isUserInteractionEnabled = false; view.onHeight = onHeight
        return view
    }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.onHeight = onHeight; uiView.reportHeight() }
    final class Probe: UIView {
        var onHeight: ((CGFloat) -> Void)?
        private var lastHeight: CGFloat = 0
        override func didMoveToWindow() { super.didMoveToWindow(); reportHeight() }
        override func layoutSubviews() { super.layoutSubviews(); reportHeight() }
        func reportHeight() {
            guard let height = window?.bounds.height, height > 0, abs(height - lastHeight) > 1 else { return }
            lastHeight = height
            DispatchQueue.main.async { [weak self] in self?.onHeight?(height) }
        }
    }
}

private enum DeviceSSHSheetHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private enum DeviceSSHSheetStyle {
    static let background = adaptive(0xf3f4f7, 0x121318)
    static let panel = adaptive(0xffffff, 0x202127)
    static let text = adaptive(0x20222a, 0xf0f1f5)
    static let muted = adaptive(0x6f7481, 0xa0a5b1)
    static let line = adaptive(0xe9ebf0, 0x34363e)
    static let accent = adaptive(0x5269e8, 0x8ab4f8)
    static let soft = adaptive(0xedf0ff, 0x303957)
    static let green = adaptive(0x268367, 0x65cfab)
    static let red = adaptive(0xc3444e, 0xff8790)
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}
