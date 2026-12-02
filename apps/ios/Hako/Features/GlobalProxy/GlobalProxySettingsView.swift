import SwiftUI

struct GlobalProxySettingsView: View {
    @ObservedObject var store: GlobalProxyStore
    @State private var draft: ProxyConfiguration
    @State private var scope: ProxyScope
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    init(store: GlobalProxyStore) {
        self.store = store; _draft = State(initialValue: store.configuration)
        _scope = State(initialValue: store.selectedScope)
    }
    private var endpoint: Binding<ProxyEndpoint> {
        Binding(get: { draft[scope] }, set: { draft[scope] = $0 })
    }
    var body: some View {
        SettingsSheet(title: "代理设置", hasChanges: draft != store.configuration,
            saveEnabled: draft != store.configuration, onSave: save) {
            Form {
                Section {
                    HakoUnderlineTabs(title: "配置入口", options: ProxyScope.allCases, selection: $scope) { $0.title }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                Section {
                    HakoFormTextInput(title: "代理地址", placeholder: scope == .local ? "192.168.0.2" : "mihomo.example.com", text: endpoint.host, keyboard: .URL)
                    HakoFormTextInput(title: "端口", placeholder: "7890", text: endpoint.port, keyboard: .numberPad)
                } header: { Text(scope.title + " SOCKS5") } footer: {
                    Text(scope == .local ? "自动模式下，连接可信 Wi-Fi 时使用此配置。" : "自动模式下，离开可信 Wi-Fi 后使用此配置。")
                }
                Section {
                    Toggle("身份认证", isOn: endpoint.authentication)
                    if draft[scope].authentication {
                        HakoFormTextInput(title: "用户名", placeholder: "SOCKS5 用户名", text: endpoint.username)
                        ProxyPasswordRow(text: endpoint.password)
                    }
                } header: { Text("认证") }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
        }
    }
    private func save() {
        do { try store.save(draft); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct ProxyPasswordRow: View {
    @Binding var text: String
    @State private var revealed = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("密码").font(.subheadline).foregroundStyle(.secondary)
                Group {
                    if revealed { TextField("SOCKS5 密码", text: $text) }
                    else { SecureField("SOCKS5 密码", text: $text) }
                }.focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("密码")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
            Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 44, height: 44) }
                .buttonStyle(.borderless).accessibilityLabel(revealed ? "隐藏密码" : "显示密码")
        }.padding(.horizontal, 20).listRowInsets(EdgeInsets())
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            .onChange(of: enabled) { _, value in if !value { focused = false } }
    }
}
