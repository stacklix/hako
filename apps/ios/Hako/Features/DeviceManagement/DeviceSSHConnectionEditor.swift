import SwiftUI

struct DeviceSSHConnectionEditor: View {
    let agent: ConsoleAgent
    @ObservedObject var store: DeviceSSHTerminalStore
    let initial: DeviceSSHConnection
    let onSave: (DeviceSSHConnection, Bool) -> Void
    @State private var draft: DeviceSSHConnection
    @State private var port: String
    @State private var isDefault: Bool
    @State private var originalDefault: Bool
    @State private var error: String?
    @State private var powerShell: Bool
    @StateObject private var probe = DeviceSSHTerminal()
    @State private var probed: DeviceSSHCredentials?
    @State private var probeTrust: DeviceSSHProbeTrust?

    init(agent: ConsoleAgent, store: DeviceSSHTerminalStore, initial: DeviceSSHConnection,
         onSave: @escaping (DeviceSSHConnection, Bool) -> Void) {
        self.agent = agent; self.store = store; self.initial = initial; self.onSave = onSave
        _draft = State(initialValue: initial); _port = State(initialValue: String(initial.credentials.port))
        _powerShell = State(initialValue: initial.isPowerShell)
        let selected = store.configuration.defaultID == initial.id || store.configuration.connections.isEmpty
        _isDefault = State(initialValue: selected); _originalDefault = State(initialValue: selected)
    }
    private var isNew: Bool { !store.configuration.connections.contains { $0.id == initial.id } }
    private var autoConnect: Bool { isNew && normalized.canConnect && store.liveSessions.isEmpty && agent.online }
    private var normalized: DeviceSSHConnection {
        var value = draft
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.credentials.host = value.credentials.host.trimmingCharacters(in: .whitespacesAndNewlines)
        value.credentials.username = value.credentials.username.trimmingCharacters(in: .whitespacesAndNewlines)
        value.credentials.privateKeyPath = value.credentials.privateKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        value.credentials.port = Int(port) ?? 0
        if powerShell {
            value.shell = .powershell
            value.credentials = DeviceSSHCredentials()
            return value
        }
        value.shell = nil
        if value.credentials.host != initial.credentials.host || value.credentials.port != initial.credentials.port {
            // A confirmed probe belongs to the edited endpoint, otherwise its
            // previous endpoint's key must never be reused.
            if probed?.host != value.credentials.host || probed?.port != value.credentials.port {
                value.credentials.fingerprint = ""
            }
        }
        return value
    }

    var body: some View {
        SettingsSheet(title: isNew ? "新增连接" : "编辑连接",
            hasChanges: draft != initial || powerShell != initial.isPowerShell || port != String(initial.credentials.port) || isDefault != originalDefault,
            saveEnabled: normalized.isValid, onSave: save,
            saveAccessibilityLabel: autoConnect ? "保存并连接" : "保存连接") {
            Form {
                Section {
                    HakoFormTextInput(title: "名称", placeholder: "例如：本机 SSH", text: $draft.name)
                    Picker("连接方式", selection: $powerShell) {
                        Text("SSH").tag(false)
                        Text("本机 PowerShell").tag(true)
                    }.sshEditorRow()
                }
                if !powerShell {
                Section {
                    HakoFormTextInput(title: "主机", placeholder: "主机名或 IP 地址", text: $draft.credentials.host)
                    HakoFormTextInput(title: "端口", placeholder: "22", text: $port, keyboard: .numberPad)
                    HakoFormTextInput(title: "用户名", placeholder: "SSH 登录用户名", text: $draft.credentials.username)
                    Button("使用本机 SSH · 127.0.0.1") { draft.credentials.host = "127.0.0.1" }
                } header: { Text("连接目标") } footer: {
                    Text("由「\(agent.name)」连接此主机，127.0.0.1 指向这台 Kage 设备。")
                }
                Section {
                    Picker("认证方式", selection: $draft.credentials.authentication) {
                        ForEach(DeviceSSHAuthentication.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.sshEditorRow()
                    if draft.credentials.authentication == .password {
                        HakoConnectionSecretInput(text: $draft.credentials.password, label: "SSH 密码", wholeRowFocus: true)
                            .listRowInsets(EdgeInsets()).sshEditorRow()
                    } else {
                        HakoFormTextInput(title: "设备上的私钥路径", placeholder: "~/.ssh/id_ed25519", text: $draft.credentials.privateKeyPath)
                        HakoConnectionSecretInput(text: $draft.credentials.privateKeyPassphrase, label: "私钥口令（可选）", wholeRowFocus: true)
                            .listRowInsets(EdgeInsets()).sshEditorRow()
                    }
                } header: { Text("身份认证") } footer: {
                    Text(draft.credentials.authentication == .privateKey ? "私钥文件由 Kage 在设备上读取，不上传私钥内容。" :
                        "密码保存在安全存储中。首次连接先核对主机指纹，再进行密码认证。")
                }
                } else {
                    Section {
                        Text("在「\(agent.name)」上打开 PowerShell，使用 Kage 当前运行账号，无需 SSH 服务或密码。")
                            .font(.footnote).foregroundStyle(.secondary).sshEditorRow()
                    }
                }
                Section {
                    Toggle("设为默认连接", isOn: $isDefault)
                        .disabled(isDefault && store.configuration.connections.allSatisfy { $0.id == initial.id })
                        .sshEditorRow()
                }
                if !powerShell, !normalized.credentials.fingerprint.isEmpty {
                    Section("已信任主机") {
                        Text(normalized.credentials.fingerprint).font(.footnote.monospaced()).textSelection(.enabled)
                        Button("清除已信任指纹", role: .destructive) { draft.credentials.fingerprint = ""; probed = nil }
                    }
                }
                if !powerShell {
                Section {
                    Button(probe.connecting ? "正在测试…" : "测试连接", action: test)
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                        .disabled(!normalized.canConnect || !agent.online || probe.connecting)
                        .sshEditorRow()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                Section {
                    if probe.testSucceeded, probed == normalized.credentials {
                        Label("连接测试通过", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                            .sshEditorRow()
                    } else if let message = probe.message {
                        Text(message).font(.footnote).foregroundStyle(.orange)
                            .sshEditorRow()
                    }
                }
                }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange).sshEditorRow() } }
            }.background(HakoFormKeyboardDismissal())
        }
        .privacySensitive()
        .onChange(of: powerShell) { _, _ in probe.disconnect(); probed = nil; probeTrust = nil }
        .onChange(of: probe.pendingHostKey) { _, fingerprint in
            if let fingerprint, let probed { probeTrust = .init(fingerprint: fingerprint, credentials: probed) }
        }
        .sheet(item: $probeTrust) { trust in
            SettingsSheet(title: "确认 SSH 主机身份", onSave: {
                guard normalized.credentials == trust.credentials,
                      probe.pendingHostKey == trust.fingerprint else { error = "连接目标已改变，请重新测试。"; probeTrust = nil; return }
                draft.credentials.fingerprint = trust.fingerprint
                probed = normalized.credentials
                probeTrust = nil; test()
            }, saveAccessibilityLabel: "信任并测试连接") {
                List {
                    Section { Text(trust.credentials.address) }
                    Section("主机指纹") { Text(trust.fingerprint).font(.footnote.monospaced()).textSelection(.enabled) }
                    Section { Text("核对目标主机后确认。测试不会打开终端 Shell。").font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .onDisappear { probe.disconnect() }
    }
    private func test() {
        let value = normalized
        guard value.isValid else { return }
        error = nil; probe.disconnect(); probed = value.credentials
        probe.connect(agentID: agent.id, credentials: value.credentials, probe: true)
    }
    private func save() {
        let value = normalized
        do { try store.saveConnection(value, asDefault: isDefault); onSave(value, autoConnect) }
        catch { self.error = "连接无法保存，请解锁设备后重试。" }
    }
}

private struct DeviceSSHProbeTrust: Identifiable {
    let id = UUID()
    let fingerprint: String
    let credentials: DeviceSSHCredentials
}

struct DeviceSSHAccountPasswordView: View {
    @ObservedObject var store: DeviceSSHTerminalStore
    let session: DeviceSSHSession
    let prompt: DeviceSSHPasswordPrompt
    @State private var adding = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsSheet(title: "选择账号") {
            List {
                Section {
                    let targets = store.passwordTargets(for: session, prompt: prompt)
                    ForEach(targets, id: \.self) { target in
                        Button {
                            if store.submitSavedPassword(target, session: session, promptID: prompt.id) { dismiss() }
                            else { error = "此密码提示已结束或密码暂时无法输入，请返回终端重试。" }
                        } label: {
                            Text(target.username).font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.sshEditorRow()
                    }
                    if targets.isEmpty { Text("当前服务器还没有可用的账号密码。").foregroundStyle(.secondary).sshEditorRow() }
                } header: {
                    Text(session.connection.credentials.host + ":" + String(session.connection.credentials.port))
                } footer: { Text("选择账号后立即输入密码。") }
                Section {
                    Button("添加账号密码") { adding = true }.sshEditorRow()
                        .disabled(prompt.host != nil && prompt.host?.lowercased() != session.connection.credentials.host.lowercased())
                }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange).sshEditorRow() } }
            }
        }.privacySensitive()
            .sheet(isPresented: $adding, onDismiss: {
                if session.terminal.passwordPrompt?.id != prompt.id { dismiss() }
            }) {
                DeviceSSHAccountPasswordEditor(store: store, session: session, prompt: prompt) { adding = false }
            }
            .onChange(of: store.revision) { _, _ in
                if !adding, session.terminal.passwordPrompt?.id != prompt.id { dismiss() }
            }
    }
}

private struct DeviceSSHAccountPasswordEditor: View {
    @ObservedObject var store: DeviceSSHTerminalStore
    let session: DeviceSSHSession
    let prompt: DeviceSSHPasswordPrompt
    let onSubmitted: () -> Void
    @State private var username: String
    @State private var password = ""
    @State private var error: String?

    init(store: DeviceSSHTerminalStore, session: DeviceSSHSession, prompt: DeviceSSHPasswordPrompt,
         onSubmitted: @escaping () -> Void) {
        self.store = store; self.session = session; self.prompt = prompt; self.onSubmitted = onSubmitted
        let known = store.passwordTarget(for: session)
        _username = State(initialValue: known?.username ?? prompt.username ?? "")
        _password = State(initialValue: known.flatMap(store.password(for:)) ?? "")
    }
    private var target: DeviceSSHPasswordTarget {
        let credentials = session.connection.credentials
        return .init(connectionID: session.connection.id, host: credentials.host,
            port: credentials.port, username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            fingerprint: store.fingerprint(for: session))
    }
    var body: some View {
        SettingsSheet(title: "账号密码", hasChanges: password != (store.password(for: target) ?? ""),
            saveEnabled: target.isValid && DeviceSSHAccountPassword.validPassword(password), onSave: save,
            saveAccessibilityLabel: "保存并输入密码") {
            Form {
                Section {
                    LabeledContent("服务器", value: target.host + ":" + String(target.port)).sshEditorRow()
                    HakoFormTextInput(title: "账号", placeholder: "密码提示对应的账号", text: $username)
                    HakoConnectionSecretInput(text: $password, label: "账号密码", wholeRowFocus: true)
                        .listRowInsets(EdgeInsets()).sshEditorRow()
                } footer: { Text("仅用于当前服务器。确认后保存并立即输入密码。") }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange) } }
            }.background(HakoFormKeyboardDismissal())
        }.privacySensitive()
            .onChange(of: target) { _, next in password = store.password(for: next) ?? "" }
            .onDisappear { password = "" }
    }
    private func save() {
        guard session.terminal.passwordPrompt?.id == prompt.id, session.terminal.connected else {
            error = "此密码提示已结束，请返回当前会话重试。"; return
        }
        do {
            try store.saveAccountPassword(target: target, password: password)
            guard store.submitSavedPassword(target, session: session, promptID: prompt.id) else {
                error = "密码已保存，但此密码提示已结束或暂时无法输入，请返回终端重试。"; return
            }
            password = ""; onSubmitted()
        } catch { self.error = "账号密码无法保存，请解锁设备后重试。" }
    }
}

private extension View {
    func sshEditorRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
