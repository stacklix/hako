import SwiftUI

struct KagePairingSheet: View {
    private let original: KageProfile
    private let onSave: (KageProfile) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var client = DeviceManagementClient.shared
    @State private var draft: KageProfile
    @State private var code = ""
    @State private var local: Bool
    @State private var testing = false
    @State private var tokenConfigured = false
    @State private var feedback: [Bool: String] = [:]
    @State private var error: String?

    init(profile: KageProfile, onSave: @escaping (KageProfile) throws -> Void) {
        original = profile
        self.onSave = onSave
        _draft = State(initialValue: profile)
        _local = State(initialValue: !profile.publicEnabled || !profile.localAddress.isEmpty)
    }

    private var validID: Bool { (try? draft.identity.validated()) != nil }
    private var canTest: Bool {
        (code.isEmpty ? draft.paired : KagePairingCode.decode(code) != nil)
            && (local ? !draft.localAddress.isEmpty : draft.publicEnabled && validID && tokenConfigured)
    }
    private var canSave: Bool {
        draft.paired && code.isEmpty && (draft.publicEnabled || !draft.localAddress.isEmpty)
    }

    var body: some View {
        SettingsSheet(title: "直连配对", hasChanges: draft != original || !code.isEmpty, isBusy: testing,
                      saveEnabled: canSave, onSave: save, saveAccessibilityLabel: "保存直连配置") {
            Form {
                Section {
                    HakoFormTextInput(title: "设备名称", placeholder: "可留空，配对后自动读取", text: $draft.name, lineLimit: 1...1)
                    if original.id.isEmpty && !draft.paired {
                        HakoFormTextInput(title: "设备 ID", placeholder: "内网可留空，公网必填", text: $draft.id,
                                          keyboard: .asciiCapable, lineLimit: 1...1)
                    } else {
                        LabeledContent("设备 ID", value: draft.id).textSelection(.enabled)
                    }
                    if validID { HakoRouteAppIDField(identity: draft.identity) }
                    else { LabeledContent("App ID", value: draft.id.isEmpty ? "等待设备 ID" : "请检查设备 ID") }
                }
                Section {
                    LabeledContent("配对状态", value: draft.paired ? "已配对" : "未配对")
                    if !draft.paired {
                        HakoFormTextInput(title: "设备管理配对码", placeholder: "例如 ABCD-1234",
                                          text: Binding(get: { code }, set: { code = KagePairingCode.format($0, previous: code) }),
                                          keyboard: .asciiCapable, lineLimit: 1...1)
                    }
                } header: { Text("直连配对") } footer: {
                    Text("在 Kage 的「服务器设置」中生成 8 位设备管理配对码，按 ABCD-1234 格式输入。3 分钟内有效，配对成功后作废。任选一个地址测试成功即保存配对，内网和公网共用授权。")
                }
                Section {
                    HakoUnderlineTabs(title: "网络地址配置", options: [true, false], selection: $local) { $0 ? "内网" : "公网" }
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                if local {
                    Section {
                        HakoFormTextInput(title: "内网访问地址", placeholder: "填写协议、主机和设备端口",
                                          text: $draft.localAddress, keyboard: .URL)
                    } footer: { Text("连接可信 Wi-Fi 时优先使用此地址。可单独测试内网连接。") }
                } else {
                    publicSettings
                }
                Section {
                    Button { Task { await test() } } label: {
                        Text(testing ? "正在测试…" : (local ? "测试内网连接" : "测试公网连接"))
                    }
                    .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                    .disabled(!canTest)
                    .hakoFormRow(alignment: .center)
                    if let message = feedback[local] { Text(message).font(.footnote).hakoFormRow() }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote).hakoFormRow() }
                }
            }.disabled(testing)
        }
        .onAppear(perform: refreshToken)
        .onChange(of: draft.id) { _, _ in refreshToken() }
        .onChange(of: draft.localAddress) { _, _ in feedback[true] = nil; error = nil }
        .onChange(of: draft.publicEnabled) { _, _ in feedback[false] = nil; error = nil }
        .onChange(of: local) { _, _ in error = nil }
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refreshToken() }
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in feedback[false] = nil }
    }

    private var publicSettings: some View {
        Section {
            Toggle("使用公网连接", isOn: $draft.publicEnabled)
            if draft.publicEnabled {
                HakoPublicConnectionFields()
                LabeledContent("App Token", value: tokenConfigured ? "已配置" : "未配置")
                if !tokenConfigured {
                    Button("登记路由 App ID") {
                        do {
                            try client.registerRoute(draft)
                            feedback[false] = "已登记，请在 Caddy 配置并应用 App Token。"
                        } catch { self.error = error.localizedDescription }
                    }.disabled(!validID)
                }
            }
        } footer: {
            Text("公网直连使用「公网连接管理」中的 HTTPS 地址。通过设备 ID 路由，需在 Caddy 配置对应的 App Token。")
        }
    }

    private func refreshToken() {
        tokenConfigured = validID && (try? HakoRouteTokens.shared.read(draft.identity.appID)) != nil
    }

    private func test() async {
        guard canTest, !testing else { return }
        testing = true; error = nil; feedback[local] = nil
        defer { testing = false }
        do {
            let pairing = !code.isEmpty
            let result = try await client.testDirect(draft, local: local, code: code)
            draft = result
            if pairing {
                code = ""
                // Pairing replaces the one-time grant on the computer immediately.
                // Keep it even if the enclosing editor is dismissed without changing modes.
                var stored = result
                stored.direct = client.connection(result.id)?.direct ?? original.id.isEmpty
                try client.configure(stored, select: false)
            }
            feedback[local] = pairing ? "配对成功，内网和公网共用此授权。" : "连接成功"
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        do {
            if !draft.localAddress.isEmpty { _ = try draft.endpoint(local: true) }
            if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.name = draft.id }
            try onSave(draft)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
