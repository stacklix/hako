import SwiftUI

struct RouterSettingsView: View {
    @ObservedObject var store: RouterStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = RouterConnection()
    @State private var original = RouterConnection()
    @State private var error: String?
    @State private var testing = false
    @State private var testResult: String?
    @State private var headersEnabled = false
    @State private var localHeadersEnabled = false

    var body: some View {
        SettingsSheet(title: "路由器连接设置", hasChanges: connectionDraft != original, isBusy: testing || store.busy,
                      saveEnabled: connectionDraft != original && (try? connectionDraft.normalized()) != nil && !store.pending && store.configurationError == nil,
                      onSave: save, saveAccessibilityLabel: "保存路由器连接") {
            Form {
                Section {
                    LabeledContent("连接方式", value: "直接访问")
                    if let route = store.route { LabeledContent("当前链路", value: route.title) }
                } footer: {
                    Text("可信 Wi-Fi 下使用内网地址，其他网络使用公网地址；未填内网地址时使用公网地址。连接失败不会切换地址。")
                }
                Section {
                    RouterField(title: "公网访问地址") {
                        TextField("https://router.example.com", text: $draft.address).keyboardType(.URL)
                            .accessibilityLabel("路由器公网访问地址")
                    }
                    RouterField(title: "内网访问地址（可选）") {
                        TextField("http://192.168.0.1", text: Binding(get: { draft.localAddress ?? "" }, set: { draft.localAddress = $0 })).keyboardType(.URL)
                            .accessibilityLabel("路由器内网访问地址")
                    }
                    RouterField(title: "管理员密码") {
                        SecureField("路由器管理页面的登录密码", text: $draft.password)
                            .accessibilityLabel("路由器管理员密码")
                    }
                } header: { Text("TP-LINK · TL-XDR5480 易展 Turbo 版") }
                footer: {
                    Text("两个地址应指向同一台路由器，填写完整 HTTP/HTTPS 地址。共用管理员密码，密码保存在本机 Keychain；两个地址分别登录并自动获取 stok。测试只验证当前网络选中的地址，点击右上角勾号才保存。可信 Wi-Fi 在主应用“设置 → 网络配置 → 可信 WIFI 登记”中配置。HTTPS 沿用系统证书验证。")
                }
                .disabled(store.configurationError != nil)
                headerSection("公网自定义请求头", enabled: $headersEnabled,
                              headers: Binding(get: { draft.headers ?? [] }, set: { draft.headers = $0 }),
                              footer: "仅访问公网地址时发送，包括登录和后续请求。")
                headerSection("内网自定义请求头", enabled: $localHeadersEnabled,
                              headers: Binding(get: { draft.localHeaders ?? [] }, set: { draft.localHeaders = $0 }),
                              footer: "仅访问内网地址时发送，与公网请求头分别设置。未填内网地址时使用公网地址及其请求头。")
                VStack(spacing: 0) {
                    Button { Task { await test() } } label: {
                        HStack(spacing: 8) {
                            if testing { ProgressView().controlSize(.small).tint(HakoStyle.background) }
                            Text(testing ? "正在测试…" : "测试连接")
                        }.frame(maxWidth: .infinity)
                    }
                        .buttonStyle(HakoActionButtonStyle())
                        .disabled(testing || store.busy || store.pending || (try? connectionDraft.normalized()) == nil || store.configurationError != nil)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let testResult {
                    Text(testResult).font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if let error = error ?? store.configurationError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if store.pending { Section { Text("请返回路由器页面刷新，核对上次操作结果后再修改连接。") } }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
                .disabled(testing || store.busy)
        }
        .onAppear {
            store.load()
            if store.configurationError == nil { populateConfiguration() }
        }
        .onChange(of: store.configurationError) { previous, current in
            if previous != nil && current == nil { populateConfiguration() }
        }
        .onChange(of: connectionDraft) { _, _ in testResult = nil; error = nil }
    }
    private func populateConfiguration() {
        draft = store.connection ?? RouterConnection()
        original = draft
        headersEnabled = draft.headers != nil
        localHeadersEnabled = draft.localHeaders != nil
        error = nil
        testResult = nil
    }
    private var connectionDraft: RouterConnection {
        var value = draft
        if !headersEnabled { value.headers = nil }
        if !localHeadersEnabled { value.localHeaders = nil }
        return value
    }
    private func headerSection(_ title: String, enabled: Binding<Bool>, headers: Binding<[RouterHeader]>, footer: String) -> some View {
        Section {
            Toggle("添加自定义请求头", isOn: enabled)
                .accessibilityLabel(title)
                .onChange(of: enabled.wrappedValue) { _, value in
                    if value && headers.wrappedValue.isEmpty { headers.wrappedValue.append(RouterHeader()) }
                }
            if enabled.wrappedValue {
                ForEach(headers) { $header in
                    RouterHeaderEditor(header: $header, scope: title) {
                        headers.wrappedValue.removeAll { $0.id == header.id }
                    }
                }
                Button("添加另一条请求头", systemImage: "plus") {
                    headers.wrappedValue.append(RouterHeader())
                }
            }
        } header: { Text(title) } footer: { Text(footer) }
        .disabled(store.configurationError != nil || store.busy)
    }
    private func save() {
        error = nil
        do { try store.configure(connectionDraft); original = connectionDraft; dismiss() }
        catch { self.error = error.localizedDescription }
    }
    private func test() async {
        testing = true; error = nil; testResult = nil
        defer { testing = false }
        do {
            let route = try await RouterStore.testConnection(connectionDraft)
            testResult = "\(route?.title ?? "当前地址")连接成功，已完成登录和状态读取。本次测试未保存配置，另一地址未验证。"
        } catch { self.error = error.localizedDescription }
    }
}

private struct RouterHeaderEditor: View {
    @Binding var header: RouterHeader
    let scope: String
    let remove: () -> Void
    @State private var showsValue = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RouterField(title: "Header 名称") {
                TextField("X-App-Token", text: $header.name).accessibilityLabel("\(scope) Header 名称")
            }
            RouterField(title: "Header 值") {
                HStack(spacing: 8) {
                    Group {
                        if showsValue { TextField("", text: $header.value) }
                        else { SecureField("", text: $header.value) }
                    }.accessibilityLabel("\(scope) Header 值")
                    Button { showsValue.toggle() } label: {
                        Image(systemName: showsValue ? "eye.slash" : "eye").frame(width: 44, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel(showsValue ? "隐藏 Header 值" : "显示 Header 值")
                }
            }
            Button("移除此请求头", role: .destructive, action: remove).font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onChange(of: phase) { _, value in if value != .active { showsValue = false } }
        .onDisappear { showsValue = false }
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
                Section {
                    RouterField(title: "设备名称（可选）") {
                        TextField("例如：客厅电视", text: $draft.name).accessibilityLabel("设备名称")
                    }
                    RouterField(title: "IP 地址") {
                        TextField("192.168.0.100", text: $draft.ip).keyboardType(.decimalPad).accessibilityLabel("绑定 IP 地址")
                    }
                    RouterField(title: "MAC 地址") {
                        TextField("02:11:22:33:44:55", text: $draft.mac).accessibilityLabel("绑定 MAC 地址")
                    }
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
