import SwiftUI

struct GlobalProxySettingsView: View {
    @ObservedObject var store: GlobalProxyStore
    @State private var editor: ProxyClientEditorRequest?
    @State private var error: String?

    var body: some View {
        SettingsSheet(title: "代理客户端", closePlacement: .topBarTrailing,
                      closeSystemImage: "checkmark", closeAccessibilityLabel: "完成") {
            Form {
                Section {
                    Picker("连接方式", selection: Binding(get: { store.configuration.mode }, set: { store.setMode($0) })) {
                        ForEach(ProxyConnectionMode.allCases) { Text($0.title).tag($0) }
                    }.hakoFormRow()
                } footer: { Text(store.configuration.mode.detail) }
                Section {
                    if clients.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "arrow.left.arrow.right").font(.title2).foregroundStyle(.secondary)
                            Text("还没有客户端").font(.headline)
                        }.padding(.vertical, 16).hakoFormRow(alignment: .center)
                    } else {
                        ForEach(Array(clients.enumerated()), id: \.element.id) { index, client in
                            clientRow(client, index: index)
                                .hakoReorderRow(showsSeparator: index < clients.count - 1)
                        }.onMove(perform: move)
                    }
                } header: {
                    Text("客户端 · \(clients.count)")
                } footer: {
                    Text("长按拖动调整顺序。点击客户端可将连接方式切换为「指定」。")
                }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button("添加客户端") { editor = .init(client: nil) }
                    .buttonStyle(HakoActionButtonStyle())
                    .padding(20).background(Color(uiColor: .systemGroupedBackground))
            }
            .sheet(item: $editor) { request in GlobalProxyClientEditor(store: store, client: request.client) }
        }
    }
    private var clients: [ProxyClient] { store.configuration.clients }
    private func move(from source: IndexSet, to destination: Int) {
        var ids = clients.map(\.id); ids.move(fromOffsets: source, toOffset: destination)
        do { try store.reorderClients(ids); error = nil } catch { self.error = error.localizedDescription }
    }
    private func clientRow(_ client: ProxyClient, index: Int) -> some View {
        let selected = store.configuration.mode == .specified && store.configuration.selectedID == client.id
        let current = store.active && store.traffic.clientID == client.id
        return HStack(spacing: 8) {
            Button {
                do { try store.selectClient(client); error = nil } catch { self.error = error.localizedDescription }
            } label: {
                HStack(spacing: 12) {
                    Text("\(index + 1)").font(.footnote).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 20)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(client.name).font(.headline).foregroundStyle(.primary)
                            if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            if current { Text(store.connected ? "当前连接" : "尝试中").font(.caption).foregroundStyle(Color.accentColor) }
                        }
                        Text(client.endpoint.address).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text(client.scope.title + " · " + client.addressType.title + " · " + client.endpoint.protocolKind.title)
                            .font(.caption).foregroundStyle(.secondary)
                        if client.endpoint.hasInsecurePassword(in: client.scope) {
                            Label("密码传输不安全", systemImage: "exclamationmark.triangle").font(.caption)
                                .foregroundStyle(HakoStyle.adaptive(0x8b4e00, 0xffd293))
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, minHeight: 70, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("指定客户端 " + client.name)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button { editor = .init(client: client) } label: {
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.borderless).accessibilityLabel("编辑 " + client.name)
        }.hakoFormRow()
    }
}

private struct ProxyClientEditorRequest: Identifiable {
    let id = UUID()
    let client: ProxyClient?
}
