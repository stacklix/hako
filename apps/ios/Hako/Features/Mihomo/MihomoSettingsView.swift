import SwiftUI

struct MihomoSettingsView: View {
    @ObservedObject var store: MihomoStore
    @State private var editing: MihomoConnection?
    @State private var deleting: MihomoConnection?
    @State private var error: String?
    var body: some View {
        SettingsSheet(title: "Mihomo 设置") {
            Form {
                Section("实例") {
                    ForEach(store.configuration.connections) { value in
                        HStack {
                            Button {
                                do { try store.select(value.id) } catch { self.error = error.localizedDescription }
                            } label: {
                                Label(value.name, systemImage: value.id == store.connection?.id ? "checkmark.circle.fill" : "server.rack")
                            }.buttonStyle(.plain)
                            Spacer()
                            Button { editing = value } label: {
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                            }.buttonStyle(.borderless).accessibilityLabel("编辑 " + value.name)
                        }.mihomoSeparator()
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) { deleting = value }
                                .accessibilityLabel("删除 " + value.name)
                        }
                    }
                    Button("添加实例", systemImage: "plus") { editing = MihomoConnection() }
                }.disabled(store.busy)
                Section("外观") {
                    Picker("显示模式", selection: Binding(get: { store.configuration.appearance }, set: store.appearance)) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                }
                Section("访问与权限") {
                    Text("Clash API 管理策略、节点、连接、DNS、规则与日志。Control API 管理完整配置、订阅和内核进程；需分别配置 Bearer 凭据。")
                    Text("可信 Wi-Fi 由主应用判断；离开内网优先使用已开启的公网，仅公网停用时可使用 FRP / SOCKS5 代理。一个操作固定链路，失败不自动换地址。")
                    Text("配额取自订阅上次更新返回的信息。服务端更新周期以分钟保存，由服务端执行；启用后当前订阅可能自动合成、校验并应用。")
                }.font(.footnote).foregroundStyle(.secondary)
                if let error = error ?? store.configurationError {
                    Section { MihomoNotice(text: error, error: true); Button("重新读取配置") { store.load() } }
                }
            }
        }
        .sheet(item: $editing) { MihomoConnectionEditor(store: store, initial: $0) }
        .alert("删除此实例？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                guard let value = deleting else { return }
                do { try store.remove(value.id) } catch { self.error = error.localizedDescription }
                deleting = nil
            }
        } message: { Text("仅移除此设备保存的连接与收藏，不修改远端服务。") }
    }
}

struct MihomoConnectionEditor: View {
    @ObservedObject var store: MihomoStore
    let initial: MihomoConnection
    @State private var draft: MihomoConnection
    @State private var local = false
    @State private var testing = false
    @State private var results: [Bool: String] = [:]
    @State private var failures: [Bool: String] = [:]
    @State private var feedback: [Bool: HakoConnectionTestFeedback] = [:]
    @State private var error: String?
    @State private var header: MihomoHeaderSelection?
    @Environment(\.dismiss) private var dismiss
    init(store: MihomoStore, initial: MihomoConnection) {
        self.store = store; self.initial = initial; _draft = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: "连接设置", hasChanges: draft != initial, isBusy: testing || store.busy,
                      saveEnabled: (try? draft.normalized()) != nil && (try? draft.routeDefinitions()) != nil, onSave: save) {
            Form {
                Section {
                    MihomoField(title: "实例名称", text: $draft.name)
                    HakoRouteInstanceIDField(value: $draft.routeInstanceID)
                    HakoRouteAppIDField(identity: draft.routeIdentity("core"), title: "内核 App ID")
                    HakoRouteAppIDField(identity: draft.routeIdentity("control"), title: "配置管理 App ID")
                } footer: { Text("英文实例 ID 在 Mihomo 内唯一。修改后会注册新的 App ID，需要同步调整 Caddy 规则。") }
                Section {
                    MihomoField(title: "Clash Secret", text: $draft.secret, sensitive: true)
                    MihomoField(title: "Control Token", text: $draft.controlToken, sensitive: true)
                } header: { Text("两组 API 凭据") } footer: {
                    Text("分别发送至对应 API；空值表示该 API 无 Bearer 认证。所有地址、凭据与 Header 仅保存到钥匙串，不写入日志。两个地址须指向同一套 Mihomo 服务。")
                }
                Section {
                    HakoUnderlineTabs(title: "网络地址配置", options: [false, true], selection: $local) { $0 ? "内网" : "公网" }
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                if !local {
                    Section {
                        Toggle("使用公网连接", isOn: $draft.publicEnabled)
                        if draft.publicEnabled { HakoPublicConnectionFields() }
                        if !draft.publicEnabled { Text("已停用 · 地址与 Header 已保留").font(.footnote).foregroundStyle(.secondary) }
                    } footer: { Text("公网与内网、内核与配置管理 API 分别保存 Header，不继承或混用。两个 API 应填写根地址。") }
                    if draft.publicEnabled {
                        endpointFields(local: false, api: .core)
                        endpointFields(local: false, api: .control)
                    }
                } else {
                    endpointFields(local: true, api: .core)
                    endpointFields(local: true, api: .control)
                    Section {
                        Toggle("使用代理", isOn: $draft.localUsesProxy)
                    } footer: { Text("可信 Wi-Fi 始终直连；非可信网络优先使用已开启的公网。仅公网停用且开启此项时，经主应用 FRP / SOCKS5 访问内网。") }
                }
                Section { Toggle("允许不加密的 HTTP 连接", isOn: $draft.allowHTTP) }
                VStack(spacing: 12) {
                    Button(action: test) { HakoConnectionTestLabel(local: local, testing: testing, feedback: feedback[local]) }
                        .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                        .disabled((try? draft.forTest(local: local)) == nil)
                    Text("只测试当前地址页签；分别验证内核 API 与需鉴权的配置列表。测试不会保存，右上角勾号单独保存。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 8).listRowBackground(Color.clear).listRowSeparator(.hidden)
                if let result = results[local] { Section { MihomoNotice(text: result) } }
                if let failure = error ?? failures[local] { Section { MihomoNotice(text: failure, error: true) } }
            }
            .disabled(testing || store.busy).textInputAutocapitalization(.never).autocorrectionDisabled()
            .sheet(item: $header) { value in
                HakoConnectionHeaderEditor(initial: value.header, scope: scope(local: value.local, api: value.api),
                    headers: headers(local: value.local, api: value.api),
                    reservedNames: MihomoEndpoint.reservedHeaders.union(MihomoHeader.appAuthenticationNames))
            }
        }
        .onChange(of: draft) { _, _ in results = [:]; failures = [:]; feedback = [:]; error = nil }
    }
    private func endpointFields(local: Bool, api: MihomoOperation.API) -> some View {
        Section {
            if local { MihomoField(title: api.title + " 根地址", text: address(local: true, api: api)) }
            if !local {
                HakoRouteAuthenticationFields(enabled: http(local: false, api: api).routeAuthenticationEnabled,
                                             appID: draft.routeIdentity(api.rawValue).appID, showsAppID: false)
            }
            Toggle("启用此 API 的 Header", isOn: http(local: local, api: api).enabled).mihomoSeparator()
            HakoConnectionHTTPFields(headers: headers(local: local, api: api), scope: scope(local: local, api: api)) {
                header = MihomoHeaderSelection(header: $0, local: local, api: api)
            }
        } header: { Text(scope(local: local, api: api)) } footer: {
            Text(local ? "内网不使用 App ID / Token，自定义 Header 仅发送到这一 API 地址。" : "路由认证从主应用读取，独立于自定义 Header 开关，仅发送到这一 API 地址。")
        }
    }
    private func scope(local: Bool, api: MihomoOperation.API) -> String {
        (local ? "内网 · " : "公网 · ") + api.title
    }
    private func endpoint(local: Bool) -> Binding<MihomoEndpoint> { local ? $draft.local : $draft.internet }
    private func address(local: Bool, api: MihomoOperation.API) -> Binding<String> {
        api == .core ? endpoint(local: local).core : endpoint(local: local).control
    }
    private func http(local: Bool, api: MihomoOperation.API) -> Binding<MihomoAPIHeaders> {
        api == .core ? endpoint(local: local).coreHTTP : endpoint(local: local).controlHTTP
    }
    private func headers(local: Bool, api: MihomoOperation.API) -> Binding<[HakoConnectionHeader]> {
        let binding = http(local: local, api: api)
        return Binding(get: { binding.wrappedValue.values.filter { !local || !$0.isAppAuthentication }.map { .init(id: $0.id, name: $0.name, value: $0.value) } },
                set: { values in
            let retained = local ? binding.wrappedValue.values.filter(\.isAppAuthentication) : []
            binding.wrappedValue.values = retained + values.map { MihomoHeader(id: $0.id, name: $0.name, value: $0.value) }.filter { !local || !$0.isAppAuthentication }
        })
    }
    private func save() {
        do { try store.save(draft); dismiss() } catch { self.error = error.localizedDescription }
    }
    private func test() {
        let target = local
        testing = true; results[target] = nil; failures[target] = nil; feedback[target] = nil
        Task {
            defer { testing = false }
            do {
                let operation = try await MihomoStore.client(draft.forTest(local: target)).operation()
                results[target] = try await operation.test(); feedback[target] = .init(succeeded: true)
            } catch { failures[target] = error.localizedDescription; feedback[target] = .init(succeeded: false) }
        }
    }
}

private struct MihomoHeaderSelection: Identifiable {
    let header: HakoConnectionHeader
    let local: Bool
    let api: MihomoOperation.API
    var id: String { (local ? "local:" : "public:") + api.rawValue + ":" + header.id }
}
