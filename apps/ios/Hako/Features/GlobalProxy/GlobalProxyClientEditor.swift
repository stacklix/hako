import SwiftUI

struct GlobalProxyClientEditor: View {
    @ObservedObject var store: GlobalProxyStore
    let original: ProxyClient?
    @State private var draft: ProxyEndpoint
    @State private var scope: ProxyScope?
    @State private var addressType: ProxyAddressType?
    @State private var name: String
    @State private var error: String?
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss
    init(store: GlobalProxyStore, client: ProxyClient?) {
        self.store = store; original = client
        var fresh = ProxyEndpoint(); fresh.protocolKind = .trojan
        _draft = State(initialValue: client?.endpoint ?? fresh)
        _scope = State(initialValue: client?.scope)
        _addressType = State(initialValue: client?.addressType)
        _name = State(initialValue: client?.name ?? "")
    }
    private var endpoint: Binding<ProxyEndpoint> {
        $draft
    }
    private var hasChanges: Bool {
        if let original { return name != original.name || draft != original.endpoint || addressType != original.addressType }
        var fresh = ProxyEndpoint(); fresh.protocolKind = .trojan
        return scope != nil || addressType != nil || !name.isEmpty || draft != fresh
    }
    var body: some View {
        SettingsSheet(title: original == nil ? "添加客户端" : "编辑客户端", hasChanges: hasChanges,
            saveEnabled: original == nil || hasChanges, onSave: save, saveAccessibilityLabel: "保存客户端") {
            Form {
                Section {
                    if let original {
                        HStack { Text("网络归属"); Spacer(); Text(original.scope.title).foregroundStyle(.secondary) }.hakoFormRow()
                    } else {
                        Picker("网络归属", selection: $scope) {
                            Text("请选择").tag(Optional<ProxyScope>.none)
                            Text("公网").tag(Optional(ProxyScope.publicServer))
                            Text("内网").tag(Optional(ProxyScope.local))
                        }.hakoFormRow()
                    }
                    Picker("地址类型", selection: $addressType) {
                        Text("请选择").tag(Optional<ProxyAddressType>.none)
                        ForEach(ProxyAddressType.allCases) { Text($0.title).tag(Optional($0)) }
                    }.hakoFormRow()
                }
                Section { HakoFormTextInput(title: "客户端名称", placeholder: "例如：香港 · 日常", text: $name) }
                Section {
                    Picker("代理协议", selection: endpoint.protocolKind) {
                        ForEach(ProxyProtocol.allCases) { Text($0.title).tag($0) }
                    }.hakoFormRow()
                    Text(draft.protocolKind.detail).font(.footnote).foregroundStyle(.secondary).hakoFormRow()
                } header: { Text("代理协议") }
                Section {
                    HakoFormTextInput(title: "代理地址", placeholder: "输入代理服务器地址", text: endpoint.host, keyboard: .URL)
                    HakoFormTextInput(title: "端口", placeholder: "1–65535", text: endpoint.connectionPort, keyboard: .numberPad)
                } header: { Text("服务器") } footer: {
                    Text("支持 IP 地址或域名；域名只使用所选地址类型。")
                }
                Section {
                    if draft.protocolKind == .socks5 {
                        Toggle("身份认证", isOn: endpoint.authentication).hakoFormRow()
                    }
                    if draft.protocolKind == .shadowsocks {
                        Picker("加密方式", selection: endpoint.shadowsocks.cipher) {
                            ForEach(ProxyShadowsocksCipher.allCases) { Text($0.rawValue).tag($0) }
                        }.hakoFormRow()
                    }
                    if draft.protocolKind == .socks5 && draft.authentication {
                        HakoFormTextInput(title: "用户名", placeholder: "SOCKS5 用户名", text: endpoint.username)
                    }
                    if draft.authenticationEnabled {
                        ProxyPasswordRow(text: endpoint.connectionPassword).id(draft.protocolKind)
                    }
                } header: { Text(draft.protocolKind == .shadowsocks ? "加密与认证" : "认证") } footer: {
                    if draft.protocolKind == .shadowsocks { Text("加密方式与密码须与服务端一致。") }
                }
                if scope == .publicServer && draft.hasInsecurePassword(in: .publicServer) {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("公网 SOCKS5 密码传输不安全", systemImage: "exclamationmark.triangle").font(.subheadline.weight(.medium))
                            Text("用户名和密码以明文传输，可能被窃取。建议改用 Trojan 或 Shadowsocks。")
                                .font(.footnote).fixedSize(horizontal: false, vertical: true)
                            Button { draft.protocolKind = .trojan } label: {
                                Label("改用 Trojan", systemImage: "arrow.right")
                            }.buttonStyle(.borderless).font(.subheadline)
                        }.foregroundStyle(HakoStyle.adaptive(0x8b4e00, 0xffd293)).hakoFormRow()
                    }.listRowBackground(HakoStyle.adaptive(0xfff3df, 0x3b2c18))
                }
                if draft.protocolKind == .trojan {
                    Section {
                        HakoFormTextInput(title: "服务器名称（SNI）", placeholder: "默认使用代理地址", text: endpoint.trojan.serverName, keyboard: .URL)
                        HStack { Text("证书校验"); Spacer(); Text("已开启").foregroundStyle(.green) }.hakoFormRow()
                    } header: { Text("TLS") } footer: {
                        Text("使用 TLS 加密连接，并校验服务器证书。服务器名称需与证书匹配。")
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
                if original != nil {
                    Section {
                        Button("删除客户端", role: .destructive) { confirmingDelete = true }
                            .buttonStyle(HakoActionButtonStyle(destructive: true)).hakoFormRow()
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .alert("删除此客户端？", isPresented: $confirmingDelete) {
                Button("取消", role: .cancel) { }
                Button("删除", role: .destructive) { delete() }
            } message: { Text(deleteMessage) }
        }
    }
    private func save() {
        do {
            guard let selectedScope = original?.scope ?? scope else { throw ProxyFailure("请选择公网或内网。") }
            guard let addressType else { throw ProxyFailure("请选择 IPv4 或 IPv6。") }
            let client = ProxyClient(id: original?.id ?? UUID(), scope: selectedScope, name: name, endpoint: draft, addressType: addressType)
            try store.saveClient(client, editing: original != nil); dismiss()
        } catch { self.error = error.localizedDescription }
    }
    private var deleteMessage: String {
        guard let original else { return "" }
        return store.configuration.mode == .specified && store.configuration.selectedID == original.id
            ? "此客户端已被指定。删除后需要重新指定客户端。"
            : "将从代理列表移除「\(original.name)」。"
    }
    private func delete() {
        guard let original else { return }
        do { try store.deleteClient(original); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct ProxyPasswordRow: View {
    @Binding var text: String
    @State private var revealed = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("密码").font(.subheadline).foregroundStyle(.secondary)
                Group {
                    if revealed { TextField("输入代理密码", text: $text, axis: .vertical).lineLimit(1...) }
                    else { SecureField("输入代理密码", text: $text) }
                }.focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("密码")
                    .privacySensitive()
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).padding(.leading, 20).padding(.trailing, 12)
                .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
            Button { revealed.toggle() } label: {
                Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 44, height: 44).padding(.trailing, 20).contentShape(Rectangle())
            }
                .buttonStyle(.borderless).accessibilityLabel(revealed ? "隐藏密码" : "显示密码")
        }.listRowInsets(EdgeInsets())
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            .onChange(of: enabled) { _, value in if !value { focused = false } }
    }
}
