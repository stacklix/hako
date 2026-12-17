import SwiftUI
import UniformTypeIdentifiers

struct EditAgentSheet: View {
    let agent: ConsoleAgent
    @ObservedObject private var client = DeviceManagementClient.serverOnly
    @Environment(\.dismiss) private var dismiss
    @State private var original: ConsoleAgentDetails?
    @State private var name = ""
    @State private var publicKeyPEM = ""
    @State private var loading = false
    @State private var submitting = false
    @State private var importingKey = false
    let registered: Bool
    let active: Bool
    let onActivate: (String) -> Void
    @ObservedObject private var control = DeviceManagementClient.shared
    @State private var profile: KageProfile
    @State private var pairing = false
    @State private var forgetting = false
    private let initial: KageProfile
    @State private var errorMessage: String?

    init(agent: ConsoleAgent, registered: Bool, active: Bool, onActivate: @escaping (String) -> Void) {
        self.agent = agent
        self.registered = registered
        self.active = active
        self.onActivate = onActivate
        let value = DeviceManagementClient.shared.connection(agent.id)
            ?? KageProfile(id: agent.id, name: agent.name, direct: false)
        initial = value
        _profile = State(initialValue: value)
        _name = State(initialValue: agent.name)
    }

    private var canPair: Bool {
        profile.paired || agent.supportsWorkshop || !agent.supportsCommands ||
            agent.capabilities?.contains { $0.name == AgentLanDescriptor.command || $0.name == "query.system.metrics" } == true
    }
    private var serverChanged: Bool {
        original?.hasChanges(name: name, publicKeyPEM: publicKeyPEM) ?? false
    }
    private var hasChanges: Bool {
        profile.direct != initial.direct || (profile.direct ? profile != initial : serverChanged)
    }
    private var canSave: Bool {
        guard hasChanges else { return false }
        if profile.direct { return profile.paired && !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if registered && !serverChanged { return true }
        return !client.busy && client.authenticated && !client.logoutPending
            && (try? ConsoleAgentRegistration(name: name, publicKeyPEM: publicKeyPEM)) != nil
    }

    var body: some View {
        SettingsSheet(title: "编辑 " + (initial.direct ? initial.name : agent.name),
                      hasChanges: hasChanges, isBusy: submitting, saveEnabled: canSave,
                      onSave: { Task { await save() } }, saveAccessibilityLabel: "保存设备信息") {
            Form {
                Section {
                    HakoFormTextInput(title: "设备名称", placeholder: "输入设备名称",
                                      text: profile.direct ? $profile.name : $name, lineLimit: 1...1)
                        .disabled(!profile.direct && registered && original == nil)
                    LabeledContent("设备 ID", value: agent.id).textSelection(.enabled)
                    LabeledContent("连接状态", value: status)
                }
                if canPair {
                    Section("连接方式") {
                        Picker("连接方式", selection: $profile.direct) {
                            Label("直连", systemImage: "link").tag(true)
                            Label("服务器转发", systemImage: "server.rack").tag(false)
                        }.pickerStyle(.segmented)
                        Text(connectionHint)
                            .font(.footnote).foregroundStyle(.secondary)
                        if profile.direct {
                            Button { pairing = true } label: {
                                HStack {
                                    Label("直连配对", systemImage: "desktopcomputer")
                                    Spacer()
                                    Text(profile.paired ? profile.networkLabel : "未配对").foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .hakoFormRow()
                            HakoRouteAppIDField(identity: profile.identity)
                        }
                    }
                }
                if !profile.direct { authentication }
                if let errorMessage { Section { Text(errorMessage).font(.footnote).foregroundStyle(.red) } }
                if profile.direct && profile.paired {
                    Section {
                        Button("移除直连配对", role: .destructive) { forgetting = true }
                            .confirmationDialog("移除手机上的直连凭据和地址？再次直连需要重新配对。服务器登记不受影响。",
                                                isPresented: $forgetting, titleVisibility: .visible) {
                                Button("移除直连配对", role: .destructive) { forget() }
                            }
                    }
                }
            }.disabled(submitting)
        }
        .task(id: profile.direct) {
            errorMessage = nil
            if !profile.direct && registered { await load() }
        }
        .sheet(isPresented: $pairing) {
            KagePairingSheet(profile: profile) { value in profile = value }
        }
        .fileImporter(isPresented: $importingKey, allowedContentTypes: [.plainText, .data]) {
            importPublicKey($0)
        }
    }

    private var connectionHint: String {
        if !profile.direct { return registered ? "通过服务器远程连接设备。" : "请先核对服务器列表，确认尚未登记后填写公钥。" }
        if !profile.paired { return "在「直连配对」中配置内网或公网地址，两种网络共用一次配对。" }
        if profile.localAddress.isEmpty { return "已配置公网直连，可在「直连配对」中添加内网地址。" }
        return profile.publicEnabled ? "可信 Wi-Fi 下使用内网，其他网络使用公网。" : "已配置内网直连，可在「直连配对」中开启公网。"
    }

    private var status: String {
        if profile.direct {
            guard profile.paired else { return "未配对" }
            return control.profile?.id == agent.id ? control.connectionState(for: agent.id).title : "已配对"
        }
        guard registered else { return "未登记" }
        return (control.isPairedMode ? client : control).connectionState(for: agent.id).title
    }

    private var authentication: some View {
        Section {
            if !registered || original != nil {
                AgentKeyInput(text: $publicKeyPEM)
                Button { importingKey = true } label: { Label("导入公钥文件", systemImage: "doc") }
            } else if loading {
                ProgressView("正在读取设备信息…")
            } else {
                Button("重新读取") { Task { await load() } }
            }
        } header: { Text(registered ? "服务器认证" : "登记到服务器") } footer: {
            if registered { Text("更换公钥后，Agent 需使用对应私钥重新连接。请保留完整的 BEGIN 和 END 标记。") }
            else if !client.authenticated { Text("请先登录服务器。直连配对无需登录。") }
            else { Text("服务器会分配设备 ID。若 ID 发生变化，请用新 ID 重新配对。") }
        }
    }

    private func load() async {
        guard !loading, original == nil else { return }
        loading = true; errorMessage = nil
        defer { loading = false }
        do {
            let details = try await client.agentDetails(agentID: agent.id)
            try Task.checkCancellation()
            original = details; name = details.name; publicKeyPEM = details.publicKeyPEM
        } catch is CancellationError { }
        catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
    }

    private func save() async {
        guard canSave, !submitting else { return }
        submitting = true; errorMessage = nil
        defer { submitting = false }
        do {
            if !profile.direct && !registered {
                let id = try await client.addAgent(name: name, publicKeyPEM: publicKeyPEM)
                dismiss()
                if let id, !id.isEmpty { onActivate(id) }
                return
            }
            if !profile.direct, serverChanged, let original {
                try await client.updateAgent(original, name: name, publicKeyPEM: publicKeyPEM)
            }
            if profile.paired { try control.configure(profile, select: active) }
            dismiss()
            if active && profile.direct != initial.direct { onActivate(agent.id) }
        } catch is CancellationError {
            errorMessage = "保存结果尚未确认，请关闭并重新打开编辑页，核对信息后再操作。"
        } catch { errorMessage = error.localizedDescription }
    }

    private func forget() {
        do {
            try control.configure(KageProfile(id: agent.id, direct: false), select: false)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }

    private func importPublicKey(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 16 * 1024 {
                throw ConsoleAgentRegistrationError.tooLarge
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= 16 * 1024 else { throw ConsoleAgentRegistrationError.tooLarge }
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConsoleAgentRegistrationError.invalidPublicKey
            }
            publicKeyPEM = try ConsoleAgentRegistration.validatePublicKey(text)
            errorMessage = nil
        } catch let error as CocoaError where error.code == .userCancelled { }
        catch { errorMessage = error.localizedDescription }
    }
}
