import SwiftUI

struct GlobalProxySettingsView: View {
    @ObservedObject var store: GlobalProxyStore
    @State private var scope: ProxyScope
    @State private var editor: ProxyClientEditorRequest?
    @State private var error: String?

    init(store: GlobalProxyStore) {
        self.store = store; _scope = State(initialValue: store.selectedScope)
    }
    var body: some View {
        SettingsSheet(title: "代理客户端") {
            Form {
                Section {
                    HakoUnderlineTabs(title: "配置入口", options: ProxyScope.allCases, selection: $scope) { $0.title }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                Section {
                    if clients.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "arrow.left.arrow.right").font(.title2).foregroundStyle(.secondary)
                            Text("还没有客户端").font(.headline)
                            Text("为\(scope.title)添加一个代理客户端。").font(.subheadline).foregroundStyle(.secondary)
                            Button("添加客户端") { editor = .init(client: nil, initialScope: scope) }.buttonStyle(HakoActionButtonStyle())
                        }.padding(.vertical, 16).hakoFormRow(alignment: .center)
                    } else {
                        ForEach(clients) { client in clientRow(client) }
                    }
                } header: {
                    HStack { Text(scope.title + "客户端"); Spacer(); Text("\(clients.count) 个") }
                } footer: {
                    Text(scope == .local ? "自动模式下，连接可信 Wi-Fi 时使用所选的内网客户端。" : "自动模式下，离开可信 Wi-Fi 后使用所选的公网客户端。")
                }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editor = .init(client: nil) } label: { Image(systemName: "plus") }.accessibilityLabel("添加代理客户端")
                }
            }
            .sheet(item: $editor) { request in
                GlobalProxyClientEditor(store: store, client: request.client, initialScope: request.initialScope) { savedScope in scope = savedScope }
            }
        }
    }
    private var clients: [ProxyClient] { store.configuration.clients(in: scope) }
    private func clientRow(_ client: ProxyClient) -> some View {
        let selected = store.configuration.selectedClient(in: scope)?.id == client.id
        return HStack(spacing: 8) {
            Button {
                do { try store.selectClient(client); error = nil } catch { self.error = error.localizedDescription }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(client.name).font(.headline).foregroundStyle(.primary)
                            if selected { Text("已选").font(.caption).foregroundStyle(Color.accentColor) }
                        }
                        Text(client.endpoint.address).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { protocolLabel(client); riskLabel(client) }
                            VStack(alignment: .leading, spacing: 5) { protocolLabel(client); riskLabel(client) }
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, minHeight: 70, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("选择 \(client.name)，\(client.endpoint.protocolKind.title)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button("编辑") { editor = .init(client: client) }.font(.subheadline).buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44).accessibilityLabel("编辑 " + client.name)
        }.hakoFormRow()
            .listRowBackground(selected ? Color.accentColor.opacity(0.05) : Color(uiColor: .secondarySystemGroupedBackground))
    }
    private func protocolLabel(_ client: ProxyClient) -> some View {
        Text(client.endpoint.protocolKind.title).font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 5))
    }
    @ViewBuilder private func riskLabel(_ client: ProxyClient) -> some View {
        if client.endpoint.hasInsecurePassword(in: client.scope) {
            Label("密码传输不安全", systemImage: "exclamationmark.triangle").font(.caption)
                .foregroundStyle(HakoStyle.adaptive(0x8b4e00, 0xffd293))
        }
    }
}

private struct ProxyClientEditorRequest: Identifiable {
    let id = UUID()
    let client: ProxyClient?
    var initialScope: ProxyScope? = nil
}
