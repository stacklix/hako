import SwiftUI

private struct MihomoEditingListener: Identifiable { let id = UUID(); let form: MihomoListenerForm }
private struct MihomoDeletingListener: Identifiable { let id = UUID(); let value: MihomoJSON }

struct MihomoListenerManagementView: View {
    @ObservedObject var store: MihomoStore
    @ObservedObject private var sourceWorkspace: MihomoGroupWorkspace
    @StateObject private var workspace: MihomoListenerFileWorkspace
    @State private var editing: MihomoEditingListener?
    @State private var deleting: MihomoDeletingListener?
    @State private var review = false
    @State private var discard = false
    init(store: MihomoStore, workspace: MihomoGroupWorkspace) {
        self.store = store; sourceWorkspace = workspace
        _workspace = StateObject(wrappedValue: MihomoListenerFileWorkspace(sourceDraft: nil))
    }
    var body: some View {
        SettingsSheet(title: "监听器管理", isBusy: workspace.working) {
            List {
                Section {
                    LabeledContent("当前配置", value: workspace.draft?.profileName ?? "尚未读取").hakoFormRow()
                    LabeledContent("写入文件", value: "listeners").hakoFormRow()
                    LabeledContent("合并范围", value: "当前基础配置").hakoFormRow()
                    if !workspace.changes.isEmpty {
                        LabeledContent("本机草稿", value: "待应用 \(workspace.changes.count) 项").hakoFormRow()
                    }
                } footer: { Text("监听器写入独立的 listeners 合并文件。首次应用时创建并启用，保存本机草稿不会改变运行配置。") }
                if let error = workspace.error { Section { MihomoNotice(text: error, error: true).hakoFormRow() } }
                if let message = workspace.message { Section { MihomoNotice(text: message).hakoFormRow() } }
                Section("监听器 · \(workspace.document.listeners.count)") {
                    ForEach(Array(workspace.document.listeners.enumerated()), id: \.offset) { _, value in
                        Button { edit(value) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(value["name"].text).foregroundStyle(.primary)
                                    Text(bindDescription(value)).font(.subheadline).foregroundStyle(.secondary)
                                    Text(routingDescription(value)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text(MihomoListenerType(rawValue: value["type"].text)?.title ?? value["type"].text)
                                    .font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.hakoFormRow().disabled(!workspace.editable || workspace.working)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button { deleting = .init(value: value) } label: { Label("删除", systemImage: "trash") }
                                    .buttonStyle(.automatic).tint(.red)
                                    .disabled(!workspace.editable || workspace.working)
                            }
                    }
                    if workspace.draft != nil && workspace.document.listeners.isEmpty {
                        VStack(alignment: .center, spacing: 16) {
                            Image(systemName: "network").font(.largeTitle).foregroundStyle(.secondary)
                            Text("还没有监听器").font(.headline)
                            Text("为不同设备配置独立的入站协议与分流方式。")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("添加监听器") { editing = .init(form: .init()) }
                                .buttonStyle(HakoActionButtonStyle()).disabled(!workspace.editable || workspace.working)
                        }.padding(.vertical, 16).hakoFormRow(alignment: .center)
                    }
                }
                Section {
                    Button("重新读取远端配置") { Task { await workspace.load(store) } }.disabled(workspace.working).hakoFormRow()
                    if workspace.canDiscard {
                        Button("丢弃草稿", role: .destructive) { discard = true }.disabled(workspace.working).hakoFormRow()
                    }
                } footer: { Text("监听器草稿独立保存；应用和丢弃只处理监听器，不改动分组或规则草稿。") }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = .init(form: .init()) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加监听器").disabled(!workspace.editable || workspace.working)
                }
            }
            .overlay { if workspace.working { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .safeAreaInset(edge: .bottom) {
                if !workspace.changes.isEmpty {
                    Button("查看变更并应用") {
                        Task { await workspace.preview(store); if workspace.previewContent != nil { review = true } }
                    }.buttonStyle(HakoActionButtonStyle()).disabled(!workspace.canApply)
                        .padding(20).background(MihomoStyle.background)
                }
            }
        }
        .task { await workspace.load(store) }
        .sheet(item: $editing) { item in MihomoListenerEditor(workspace: workspace, initial: item.form) }
        .sheet(isPresented: $review) { MihomoListenerFileReview(store: store, workspace: workspace) }
        .onChange(of: workspace.applied) { _, applied in
            guard applied else { return }
            if let exported = workspace.exportedDraft, sourceWorkspace.draft == exported {
                do { try sourceWorkspace.discard() }
                catch { workspace.error = "listeners 已应用，但原配置草稿清理失败，请重新读取后核对。" }
            }
            Task { await sourceWorkspace.load(store) }
        }
        .alert(item: $deleting) { item in
            Alert(title: Text("删除监听器「\(item.value["name"].text)」？"), message: Text("保存删除草稿，确认应用后停止此入站。"),
                  primaryButton: .destructive(Text("删除")) {
                      do { try workspace.removeListener(item.value) } catch { workspace.error = error.localizedDescription }
                  }, secondaryButton: .cancel(Text("取消")))
        }
        .confirmationDialog("丢弃监听器草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("丢弃草稿", role: .destructive) {
                do { try workspace.discard() } catch { workspace.error = error.localizedDescription }
            }
        } message: { Text("恢复到本次读取的远端配置，不会修改服务端。") }
    }
    private func edit(_ value: MihomoJSON) {
        do { editing = .init(form: try .init(value)) } catch { workspace.error = error.localizedDescription }
    }
    private func bindDescription(_ value: MihomoJSON) -> String {
        let host = value["listen"].text.isEmpty ? "0.0.0.0" : value["listen"].text
        return (host.contains(":") ? "[\(host)]" : host) + ":" + value["port"].text
    }
    private func routingDescription(_ value: MihomoJSON) -> String {
        if !value["proxy"].text.isEmpty { return "指定代理 · " + value["proxy"].text }
        if !value["rule"].text.isEmpty { return "子规则 · " + value["rule"].text }
        return "跟随全局规则"
    }
}

private struct MihomoListenerEditor: View {
    @ObservedObject var workspace: MihomoListenerFileWorkspace
    let initial: MihomoListenerForm
    @State private var form: MihomoListenerForm
    @State private var error: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    init(workspace: MihomoListenerFileWorkspace, initial: MihomoListenerForm) {
        self.workspace = workspace; self.initial = initial; _form = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: form.originalName == nil ? "添加监听器" : "编辑监听器", hasChanges: form != initial,
                      isBusy: workspace.working, saveEnabled: workspace.editable && (form.originalName == nil || form != initial),
                      onSave: save, saveAccessibilityLabel: "保存监听器草稿") {
            Form {
                Section {
                    HakoFormTextInput(title: "监听器名称", placeholder: "填写唯一名称", text: $form.name)
                    Picker("入站协议", selection: $form.type) {
                        ForEach(MihomoListenerType.allCases) { Text($0.title).tag($0) }
                    }.hakoFormRow()
                } footer: {
                    if form.originalName != nil && form.type != initial.type { Text("更换协议会清除原协议专属设置，请核对认证和 TLS 配置。") }
                }
                Section("监听地址") {
                    HakoFormTextInput(title: "监听 IP", placeholder: "填写服务器监听 IP", text: $form.listen, keyboard: .URL)
                    HakoFormTextInput(title: "端口", placeholder: "1–65535", text: $form.port, keyboard: .numberPad)
                    if form.type.hasUDP { Toggle("UDP", isOn: $form.udp).hakoFormRow() }
                }
                routing
                authentication
                security
                if let error { Section { MihomoNotice(text: error, error: true).hakoFormRow() } }
                if form.originalName != nil {
                    Section {
                        Button("删除监听器", role: .destructive) { deleting = true }
                            .buttonStyle(HakoActionButtonStyle(destructive: true)).hakoFormRow()
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively).background { HakoFormKeyboardDismissal() }
            .disabled(!workspace.editable || workspace.working)
        }
        .onChange(of: form.type) { _, type in
            if type == .trojan && form.users.isEmpty { form.users = [.init()] }
        }
        .alert("删除此监听器？", isPresented: $deleting) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) {
                do { try workspace.removeListener(initial.original); dismiss() } catch { self.error = error.localizedDescription }
            }
        } message: { Text("保存删除草稿，确认应用后生效。") }
    }
    private var routing: some View {
        Section {
            Picker("分流方式", selection: $form.routing) {
                ForEach(MihomoListenerRouting.allCases) { Text($0.title).tag($0) }
            }.hakoFormRow()
            if form.routing == .proxy {
                Picker("目标代理 / 分组", selection: $form.proxy) {
                    Text("请选择").tag("")
                    ForEach(workspace.document.listenerPolicies, id: \.self) { Text($0).tag($0) }
                    if !form.proxy.isEmpty && !workspace.document.listenerPolicies.contains(form.proxy) { Text(form.proxy + "（已不存在）").tag(form.proxy) }
                }.hakoFormRow()
            }
            if form.routing == .rule {
                Picker("子规则", selection: $form.rule) {
                    Text("请选择").tag("")
                    ForEach(workspace.document.listenerSubRules, id: \.self) { Text($0).tag($0) }
                    if !form.rule.isEmpty && !workspace.document.listenerSubRules.contains(form.rule) { Text(form.rule + "（已不存在）").tag(form.rule) }
                }.hakoFormRow()
            }
        } header: { Text("流量分流") } footer: {
            Text(form.routing == .global ? "使用配置中的全局规则。" : form.routing == .proxy ? "此入站流量直接交给指定节点或策略组。" : "选择配置中已有的子规则，未命中时回到全局规则。")
        }
    }
    @ViewBuilder private var authentication: some View {
        if form.type == .shadowsocks {
            Section("加密与认证") {
                Picker("加密方式", selection: $form.cipher) {
                    ForEach(MihomoListenerForm.ciphers, id: \.self) { Text($0).tag($0) }
                }.hakoFormRow()
                MihomoListenerSecret(title: "密码", text: $form.password)
            }
        } else {
            Section {
                if form.type != .trojan {
                    Picker("认证方式", selection: $form.authentication) {
                        ForEach(MihomoListenerAuthentication.allCases) { Text($0.title).tag($0) }
                    }.hakoFormRow()
                }
                if form.type == .trojan || form.authentication == .custom {
                    ForEach($form.users) { $user in
                        HakoFormTextInput(title: form.type == .trojan ? "用户标识（可选）" : "用户名", placeholder: "填写用户名", text: $user.username)
                        MihomoListenerSecret(title: "密码", text: $user.password)
                        Button("移除此用户", role: .destructive) { form.users.removeAll { $0.id == user.id } }.hakoFormRow()
                    }
                    Button { form.users.append(.init()) } label: { Label("添加用户", systemImage: "plus") }.hakoFormRow()
                }
            } header: { Text("认证") } footer: {
                if form.type == .trojan { Text("用户标识用于服务端区分用户和分流；Trojan 客户端使用对应密码认证。") }
                else if form.authentication == .inherit { Text("使用配置中的全局 authentication 设置。") }
            }
        }
    }
    @ViewBuilder private var security: some View {
        if form.type == .trojan || form.type.hasOptionalTLS {
            Section {
                if form.type == .trojan {
                    Picker("TLS 处理方式", selection: $form.frontTLS) {
                        Text("由 Mihomo 处理").tag(false); Text("由前置代理处理").tag(true)
                    }.hakoFormRow()
                } else { Toggle("启用 TLS", isOn: $form.tls).hakoFormRow() }
                if form.type == .trojan ? !form.frontTLS : form.tls {
                    HakoFormTextInput(title: "证书路径", placeholder: "服务端 PEM 证书路径", text: $form.certificate)
                    HakoFormTextInput(title: "私钥路径", placeholder: "服务端 PEM 私钥路径", text: $form.privateKey)
                }
            } header: { Text("TLS") } footer: {
                Text(form.type == .trojan && form.frontTLS
                     ? "Mihomo 此端口接收明文 Trojan，须由 Nginx / Caddy 等前置代理完成 TLS。客户端仍连接前置代理的 TLS 端口。"
                     : "路径位于 Mihomo 服务器上；启用 TLS 时，证书和私钥必须成对配置。")
            }
        }
    }
    private func save() {
        do { try workspace.saveListener(form); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct MihomoListenerFileReview: View {
    @ObservedObject var store: MihomoStore
    @ObservedObject var workspace: MihomoListenerFileWorkspace
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SettingsSheet(title: "查看配置变更", isBusy: workspace.working) {
            List {
                Section {
                    LabeledContent("基础配置", value: workspace.draft?.profileName ?? "").hakoFormRow()
                    LabeledContent("写入文件", value: "listeners").hakoFormRow()
                    ForEach(Array(workspace.changes.enumerated()), id: \.offset) { _, change in Text(change).hakoFormRow() }
                }
                if let content = workspace.previewContent {
                    MihomoFileComparisonView(name: "listeners · 合并配置", before: workspace.snapshot?.content ?? "", after: content, isNewFile: workspace.snapshot?.file == nil)
                }
                Section {
                    Text("确认后保存并启用 listeners 文件，检查完整合并结果，再由服务端校验配置并重启内核。现有连接可能短暂中断。")
                        .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
                }
                if let error = workspace.error { Section { MihomoNotice(text: error, error: true).hakoFormRow() } }
            }.safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("继续编辑") { dismiss() }.buttonStyle(HakoActionButtonStyle(primary: false))
                    Button("确认应用") { Task { await workspace.apply(store); if workspace.changes.isEmpty { dismiss() } } }
                        .buttonStyle(HakoActionButtonStyle()).disabled(!workspace.canApply || workspace.previewContent == nil)
                }.disabled(workspace.working).padding(20).background(MihomoStyle.background)
            }
        }
    }
}

private struct MihomoListenerSecret: View {
    let title: String
    @Binding var text: String
    @State private var revealed = false
    @State private var confirmingGeneration = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Group {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.subheadline).foregroundStyle(.secondary)
                    Group {
                        if revealed { TextField("填写密码", text: $text, axis: .vertical).lineLimit(1...) }
                        else { SecureField("填写密码", text: $text) }
                    }.focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel(title).privacySensitive()
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12).padding(.leading, 20).padding(.trailing, 12)
                    .hakoFormInputFocusRegion(enabled: enabled)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.borderless).accessibilityLabel(revealed ? "隐藏密码" : "显示密码")
                HakoClipboardCopyButton(text: text, source: title, sensitive: true).padding(.trailing, 20)
            }.listRowInsets(EdgeInsets()).hakoFormRow()
                .onChange(of: enabled) { _, value in if !value { focused = false } }
                .onChange(of: phase) { _, value in if value != .active { revealed = false } }
            Button {
                if text.isEmpty { generatePassword() } else { confirmingGeneration = true }
            } label: { Text("随机生成密码").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }
                .buttonStyle(.borderless).hakoFormRow()
                .accessibilityHint("生成 32 位随机密码并填入当前密码框")
                .alert("替换当前密码？", isPresented: $confirmingGeneration) {
                    Button("取消", role: .cancel) { }
                    Button("生成并替换", role: .destructive) { generatePassword() }
                } message: { Text("会替换表单中的密码，保存草稿并应用后生效。") }
        }
    }
    private func generatePassword() { text = MihomoListenerForm.randomPassword() }
}
