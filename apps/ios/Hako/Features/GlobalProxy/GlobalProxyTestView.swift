import SwiftUI

struct GlobalProxyTestView: View {
    @ObservedObject var store: GlobalProxyStore
    @StateObject private var tests = GlobalProxyTestStore()
    @State private var selectedID: UUID?
    @State private var editor: ProxyConnectivityAddress?

    init(store: GlobalProxyStore) {
        self.store = store
        _selectedID = State(initialValue: store.selectedClient?.id ?? store.configuration.clients.first?.id)
    }
    private var client: ProxyClient? { store.configuration.clients.first { $0.id == selectedID } }

    var body: some View {
        SettingsSheet(title: "代理测试") {
            Form {
                Section {
                    Picker("测试客户端", selection: $selectedID) {
                        Text("请选择").tag(Optional<UUID>.none)
                        ForEach(store.configuration.clients) { client in
                            Text(client.name + " · " + client.endpoint.protocolKind.title).tag(Optional(client.id))
                        }
                    }.disabled(tests.running).hakoFormRow()
                } footer: {
                    Text("仅测试选中的客户端，不切换当前代理，也不影响连接时的尝试顺序。无需先连接全局代理。")
                }
                Section {
                    if tests.configuration.addresses.isEmpty {
                        Text("添加 HTTPS 检测地址后开始测试。").foregroundStyle(.secondary).hakoFormRow()
                    }
                    ForEach(tests.configuration.addresses) { address in
                        Button { editor = address } label: { addressRow(address) }
                            .buttonStyle(.plain).disabled(tests.running).hakoFormRow()
                            .swipeActions {
                                Button("删除", role: .destructive) {
                                    do { try tests.delete(address) } catch { tests.error = error.localizedDescription }
                                }.disabled(tests.running)
                            }
                    }
                    Button { editor = .init() } label: { Label("添加检测地址", systemImage: "plus") }
                        .disabled(tests.running || tests.configuration.addresses.count >= 32).hakoFormRow()
                } header: { Text("检测地址 · \(tests.configuration.addresses.count)") } footer: {
                    Text("所有代理共用这些地址，最多同时测试 \(ProxyConnectivityBatch.concurrencyLimit) 个。请求经过所选代理并校验 HTTPS 证书，收到响应即为连通，HTTP 状态码仅供参考。")
                }
                Section {
                    Group {
                        if tests.running {
                            Button("停止测试") { tests.stop() }.buttonStyle(HakoActionButtonStyle(primary: false)).hakoFormRow()
                        } else {
                            Button("开始测试") { if let client { tests.start(client: client, session: store.connectivitySession) } }
                                .buttonStyle(HakoActionButtonStyle())
                                .disabled(client == nil || tests.configuration.addresses.isEmpty || store.starting || store.status == .disconnecting || (store.active && !store.connected)).hakoFormRow()
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
                }
                if let error = tests.error {
                    Section {
                        Text(error).foregroundStyle(.red).hakoFormRow()
                        Button("重新读取检测地址") { tests.load() }.disabled(tests.running).hakoFormRow()
                    }
                }
            }
            .sheet(item: $editor) { address in ProxyTestAddressEditor(tests: tests, original: address) }
            .onAppear { tests.load() }
            .onDisappear { tests.stop() }
            .onChange(of: selectedID) { _, _ in tests.resetResults() }
            .onChange(of: store.connected) { _, _ in tests.resetResults() }
            .onChange(of: store.configuration.clients) { _, clients in
                tests.resetResults()
                if !clients.contains(where: { $0.id == selectedID }) { selectedID = clients.first?.id }
            }
        }
    }

    private func addressRow(_ address: ProxyConnectivityAddress) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(address.address).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                if let result = tests.results[address.id] {
                    if result.running {
                        HStack { ProgressView(); Text("正在测试…").foregroundStyle(.secondary) }.font(.footnote)
                    } else if result.queued {
                        Text("等待测试").font(.footnote).foregroundStyle(.secondary)
                    } else if let status = result.status, let milliseconds = result.milliseconds {
                        Label("通过 · HTTP \(status) · \(milliseconds) ms", systemImage: "checkmark.circle")
                            .font(.footnote).foregroundStyle(.green)
                    } else if let error = result.error {
                        Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else { Text("尚未测试").font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).contentShape(Rectangle())
    }
}

private struct ProxyTestAddressEditor: View {
    @ObservedObject var tests: GlobalProxyTestStore
    let original: ProxyConnectivityAddress
    @State private var address: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(tests: GlobalProxyTestStore, original: ProxyConnectivityAddress) {
        self.tests = tests; self.original = original
        _address = State(initialValue: original.address)
    }
    var body: some View {
        SettingsSheet(title: original.address.isEmpty ? "添加检测地址" : "编辑检测地址",
                      hasChanges: address != original.address, saveEnabled: !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      onSave: save, saveAccessibilityLabel: "保存检测地址") {
            Form {
                Section {
                    HakoFormTextInput(title: "HTTPS 检测地址", placeholder: "输入完整的 HTTPS 地址", text: $address, keyboard: .URL)
                } footer: { Text("填写可访问的 HTTPS 地址，不填写账号或密码。最多保存 32 个地址。") }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
                if !original.address.isEmpty {
                    Section {
                        Button("删除检测地址", role: .destructive) {
                            do { try tests.delete(original); dismiss() } catch { self.error = error.localizedDescription }
                        }.buttonStyle(HakoActionButtonStyle(destructive: true)).hakoFormRow()
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
    }
    private func save() {
        do { try tests.save(.init(id: original.id, address: address)); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
