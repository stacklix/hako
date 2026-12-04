import SwiftUI

struct RouterSettingsView: View {
    @ObservedObject var store: RouterStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = RouterConnection()
    @State private var original = RouterConnection()
    @State private var error: String?
    @State private var testing = false
    @State private var local = false
    @State private var testResults: [Bool: String] = [:]
    @State private var testErrors: [Bool: String] = [:]
    @State private var testFeedback: [Bool: HakoConnectionTestFeedback] = [:]
    @State private var editingHeader: HakoConnectionHeaderSelection?
    private var validation: String? {
        do { _ = try connectionDraft.normalized(); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        SettingsSheet(title: "路由器连接设置", hasChanges: connectionDraft != original, isBusy: testing || store.busy,
                      saveEnabled: connectionDraft != original && validation == nil && !store.pending && store.configurationError == nil,
                      onSave: save, saveAccessibilityLabel: "保存路由器连接") {
            Form {
                Section { HakoRouteAppIDField(identity: draft.routeIdentity) }
                Section {
                    RouterField(title: "管理员密码") {
                        HakoConnectionSecretInput(text: $draft.password, label: "路由器管理员密码")
                    }
                } header: { Text("路由器登录") } footer: {
                    Text("TP-LINK · TL-XDR5480 易展 Turbo 版。公网和内网共用管理员密码，保存在本机钥匙串。")
                }
                .disabled(store.configurationError != nil)
                Section {
                    HakoUnderlineTabs(title: "网络地址配置", options: [false, true], selection: $local) {
                        $0 ? "内网" : "公网"
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                if !local {
                    Section {
                        Toggle("使用公网连接", isOn: Binding(get: { draft.usesPublicConnection }, set: { draft.publicEnabled = $0 }))
                        if draft.usesPublicConnection {
                            HakoPublicConnectionFields()
                            HakoRouteAuthenticationFields(enabled: $draft.routeAuthenticationEnabled, appID: "router")
                            HakoConnectionHTTPFields(headers: headerBinding(local: false), scope: "公网") {
                                editingHeader = HakoConnectionHeaderSelection(header: $0, local: false)
                            }
                        } else {
                            Text("已停用 · 已保留地址、认证与请求头").font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(draft.usesPublicConnection ? "认证信息与请求头仅发送到公网地址。关闭公网连接会保留全部配置。" : "公网已停用，地址、认证和请求头均保留；再次开启即可使用。")
                    }
                    .disabled(store.configurationError != nil)
                } else {
                    Section {
                        RouterField(title: "访问地址（可选）") {
                            TextField("http://192.168.0.1", text: Binding(get: { draft.localAddress ?? "" }, set: { draft.localAddress = $0 })).keyboardType(.URL)
                                .accessibilityLabel("路由器内网访问地址")
                        }
                        Toggle("可用代理", isOn: Binding(get: { draft.localUsesProxy ?? false }, set: { draft.localUsesProxy = $0 }))
                            .accessibilityLabel("内网连接使用主应用 FRP / SOCKS5 代理")
                        HakoConnectionHTTPFields(headers: headerBinding(local: true), scope: "内网") {
                            editingHeader = HakoConnectionHeaderSelection(header: $0, local: true)
                        }
                    } footer: {
                        Text("在可信内网时始终直连。离开内网后优先使用已开启的公网；仅在公网未配置或已关闭且开启代理时，通过主应用 FRP / SOCKS5 访问内网。失败不切换或重发，内网请求头不继承公网认证。")
                    }
                    .disabled(store.configurationError != nil)
                }
                VStack(spacing: 0) {
                    Button { Task { await test() } } label: {
                        HakoConnectionTestLabel(local: local, testing: testing, feedback: testFeedback[local])
                    }
                        .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                        .disabled(testing || store.busy || store.pending || (try? connectionDraft.forConnectionTest(local: local)) == nil || store.configurationError != nil)
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                Text(local ? "只测试内网地址；按当前网络与代理条件连接，不发送公网认证。" : "直接测试公网地址，使用上方凭据和公网认证。测试不保存配置。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                if let testResult = testResults[local] {
                    Text(testResult).font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if let error = error ?? testErrors[local] ?? store.configurationError ?? (connectionDraft != original ? validation : nil) {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if store.pending { Section { Text("请返回路由器页面刷新，核对上次操作结果后再修改连接。") } }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
                .disabled(testing || store.busy)
                // One stable presenter for both sections, outside Form's dynamic rows.
                .sheet(item: $editingHeader) { selection in
                    HakoConnectionHeaderEditor(initial: selection.header, scope: selection.local ? "内网" : "公网",
                        headers: headerBinding(local: selection.local),
                        reservedNames: RouterConnection.reservedHeaderNames.union(HakoConnectionHeader.authenticationNames))
                }
        }
        .onAppear {
            store.load()
            if store.configurationError == nil { populateConfiguration() }
        }
        .onChange(of: store.configurationError) { previous, current in
            if previous != nil && current == nil { populateConfiguration() }
        }
        .onChange(of: connectionDraft) { _, _ in testResults = [:]; testErrors = [:]; testFeedback = [:]; error = nil }
    }
    private func populateConfiguration() {
        draft = store.connection ?? RouterConnection()
        original = draft
        error = nil
        testResults = [:]; testErrors = [:]; testFeedback = [:]
    }
    private var connectionDraft: RouterConnection { draft }
    private func headerBinding(local: Bool) -> Binding<[HakoConnectionHeader]> {
        Binding(get: {
            (local ? draft.localHeaders ?? [] : draft.headers ?? []).map {
                HakoConnectionHeader(id: $0.id, name: $0.name, value: $0.value)
            }
        }, set: { values in
            let headers = values.map { RouterHeader(id: $0.id, name: $0.name, value: $0.value) }
            if local { draft.localHeaders = headers } else { draft.headers = headers }
        })
    }
    private func save() {
        error = nil
        do { try store.configure(connectionDraft); original = connectionDraft; dismiss() }
        catch { self.error = error.localizedDescription }
    }
    private func test() async {
        let selectedLocal = local
        testing = true; error = nil; testResults[selectedLocal] = nil; testErrors[selectedLocal] = nil; testFeedback[selectedLocal] = nil
        defer { testing = false }
        do {
            let route = try await RouterStore.testConnection(connectionDraft.forConnectionTest(local: selectedLocal))
            testResults[selectedLocal] = "\(route ?? "当前地址") · 连接成功，已完成登录和状态读取。本次测试未保存配置。"
            testFeedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: true)
        } catch {
            testErrors[selectedLocal] = error.localizedDescription
            testFeedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: false)
        }
    }
}

struct RouterBindingEditor: View {
    @ObservedObject var store: RouterStore
    let original: RouterBinding?
    let initial: RouterBindingDraft
    @Environment(\.dismiss) private var dismiss
    @State private var draft = RouterBindingDraft()
    @State private var error: String?
    @State private var confirming = false
    private var bindingStatus: RouterBindingStatus {
        .init(ip: draft.ip, mac: draft.mac, bindings: store.snapshot?.bindings ?? [])
    }
    private var bindingVerified: Bool { store.fresh && !store.pending && !store.busy }
    private var validation: String? {
        guard let snapshot = store.snapshot else { return "请先刷新路由器状态。" }
        do { _ = try draft.validated(in: snapshot, replacing: original?.id); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        SettingsSheet(title: original == nil ? "新增 IP/MAC 绑定" : "编辑 IP/MAC 绑定",
                      hasChanges: draft != initial, isBusy: store.busy,
                      saveEnabled: store.bindingsWritable && validation == nil && (original == nil || draft != initial),
                      onSave: { confirming = true }, saveAccessibilityLabel: "确认 IP/MAC 绑定") {
            Form {
                Section("路由器当前记录") {
                    LabeledContent("绑定状态", value: store.busy ? "正在核对" : bindingVerified ? bindingStatus.title : "待核对")
                    if bindingVerified {
                        ForEach(bindingStatus.records) { record in
                            LabeledContent("已绑定 IP", value: record.ip).textSelection(.enabled)
                        }
                    } else {
                        Text("读取最新绑定表后确认当前状态。").font(.footnote).foregroundStyle(.secondary)
                    }
                    if original == nil {
                        Text("当前为新增配置，保存成功前不会新增绑定。").font(.footnote).foregroundStyle(.secondary)
                    } else if draft != initial {
                        Text("本次修改尚未保存；上方显示该 MAC 在路由器中的绑定记录。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    HakoFormTextInput(title: "设备名称（可选）", placeholder: "例如：客厅电视", text: $draft.name)
                    HakoFormTextInput(title: "IP 地址", placeholder: "192.168.0.100", text: $draft.ip, keyboard: .decimalPad)
                    HakoFormTextInput(title: "MAC 地址", placeholder: "02:11:22:33:44:55", text: $draft.mac)
                } footer: { Text("保存会修改路由器的 IP/MAC 绑定。使用随机 Wi-Fi 地址的设备需保持该网络的 MAC 地址稳定。") }
                if let validation { Section { Text(validation).font(.footnote).foregroundStyle(.secondary) } }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
                if !store.fresh || store.pending {
                    Section {
                        Button("刷新并核对绑定") { Task { await store.refresh() } }.disabled(store.busy)
                    }
                }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .onAppear { draft = initial }
        .task { await store.refresh() }
        .alert("保存此 IP/MAC 绑定？", isPresented: $confirming) {
            Button("取消", role: .cancel) { }
            Button("确认保存") {
                Task {
                    do { try await store.save(draft, replacing: original); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("\(draft.ip)\n\(draft.mac)\n保存后会回查路由器上的绑定记录。") }
    }
}

struct RouterField<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
