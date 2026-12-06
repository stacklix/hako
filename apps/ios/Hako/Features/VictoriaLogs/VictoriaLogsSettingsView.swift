import SwiftUI

struct VLogsSettingsView: View {
    @ObservedObject var store: VLogsStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var range: VLogsRange
    @State private var pageSize: Int
    @State private var grouping: VLogsGrouping
    @State private var error: String?
    init(store: VLogsStore) {
        self.store = store; _range = State(initialValue: store.configuration.defaultRange); _pageSize = State(initialValue: store.configuration.pageSize)
        _grouping = State(initialValue: store.grouping)
    }
    var body: some View {
        SettingsSheet(title: "日志设置", hasChanges: range != store.configuration.defaultRange || pageSize != store.configuration.pageSize || grouping != store.grouping,
                      onSave: { do { try store.preferences(range: range, pageSize: pageSize, grouping: grouping); dismiss() } catch { self.error = error.localizedDescription } }) {
            Form {
                Section("连接") {
                    Button { editing = true } label: {
                        HStack { Label(store.connection?.name ?? "添加连接", systemImage: store.connection == nil ? "plus" : "server.rack"); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }.vlogsSeparator()
                    }
                }
                Section("查询偏好") {
                    VLogsDropdown(title: "默认时间范围", valueText: range.title,
                                   options: VLogsRange.allCases.map { .init(value: $0, title: $0.title) },
                                   selection: $range, showsTitle: true).vlogsSeparator()
                    VLogsDropdown(title: "每次加载", valueText: "\(pageSize) 条",
                                   options: [100, 200, 500].map { .init(value: $0, title: "\($0) 条") },
                                   selection: $pageSize, showsTitle: true).vlogsSeparator()
                }
                Section {
                    VLogsDropdown(title: "默认展示", valueText: grouping.defaultKind.title,
                                   options: VLogsGroup.Kind.allCases.map { .init(value: $0, title: $0.title) },
                                   selection: $grouping.defaultKind, showsTitle: true).vlogsSeparator()
                    ForEach(sourceNames, id: \.self) { source in
                        VLogsDropdown<VLogsGroup.Kind?>(title: source.isEmpty ? "未标注来源" : source,
                            valueText: grouping.sources[source]?.title ?? "默认（\(grouping.defaultKind.title)）",
                            options: [.init(value: nil, title: "使用默认（\(grouping.defaultKind.title)）")] + VLogsGroup.Kind.allCases.map { .init(value: Optional($0), title: $0.title) },
                            selection: Binding(get: { grouping.sources[source] }, set: { grouping.sources[source] = $0 }),
                            showsTitle: true).vlogsSeparator()
                    }
                } header: { Text("来源展示") } footer: {
                    Text("服务使用 service 字段，请求域名使用 request.host 字段。未单独配置的来源使用默认展示；缺少对应字段时显示未标注。保存后同步用于概览、日志详情和筛选。")
                }
                Section("数据访问") {
                    LabeledContent("访问模式", value: "只读查询").vlogsSeparator()
                    Text("来源从平台 server 字段动态读取。全部来源会包含后续新接入的来源；缺少标签的日志仍可查看。")
                    Text("历史分页固定时间窗口。实时模式每轮查询完成后等待 5 秒，同步刷新日志列表与分布图，不在设备上缓存日志正文。")
                }.font(.footnote).foregroundStyle(.secondary)
                if let error = error ?? store.configurationError { Section { Text(error).foregroundStyle(.orange); Button("重新读取配置") { store.load() } } }
            }
        }.sheet(isPresented: $editing) { VLogsConnectionEditor(store: store, initial: store.connection ?? VLogsConnection()) }
    }
    private var sourceNames: [String] { Set(store.sources.map(\.value) + Array(grouping.sources.keys)).sorted() }
}

private struct VLogsConnectionEditor: View {
    @ObservedObject var store: VLogsStore
    let initial: VLogsConnection
    @Environment(\.dismiss) private var dismiss
    @State private var draft: VLogsConnection
    @State private var local = false
    @State private var testing = false
    @State private var error: String?
    @State private var results: [Bool: String] = [:]
    @State private var feedback: [Bool: HakoConnectionTestFeedback] = [:]
    @State private var header: HakoConnectionHeaderSelection?
    init(store: VLogsStore, initial: VLogsConnection) { self.store = store; self.initial = initial; _draft = State(initialValue: initial) }
    var body: some View {
        SettingsSheet(title: "连接设置", hasChanges: draft != initial, isBusy: testing,
                      saveEnabled: (try? draft.normalized()) != nil, onSave: save) {
            Form {
                Section {
                    VLogsField(title: "连接名称", text: $draft.name)
                    HakoRouteAppIDField(identity: draft.routeIdentity)
                }
                Section("认证") {
                    VLogsDropdown(title: "认证方式", valueText: draft.authentication == "basic" ? "Basic Auth" : draft.authentication == "bearer" ? "Bearer Token" : "无认证",
                                   options: [.init(value: "none", title: "无认证"), .init(value: "basic", title: "Basic Auth"), .init(value: "bearer", title: "Bearer Token")],
                                   selection: $draft.authentication, showsTitle: true).vlogsSeparator()
                    if draft.authentication == "basic" {
                        VLogsField(title: "用户名", text: $draft.username)
                        VLogsField(title: "密码", text: $draft.password, secret: true)
                    }
                    if draft.authentication == "bearer" { VLogsField(title: "Token", text: $draft.token, secret: true) }
                }
                Section { HakoUnderlineTabs(title: "网络地址配置", options: [false, true], selection: $local) { $0 ? "内网" : "公网" } }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                if local {
                    Section {
                        endpoint(local: true)
                        Toggle("使用代理", isOn: $draft.localUsesProxy).vlogsSeparator()
                    } footer: { Text("可信 Wi-Fi 直连；其他网络优先使用已开启的公网。公网停用且开启代理时，通过主应用 FRP / SOCKS5 访问内网。") }
                } else {
                    Section {
                        Toggle("使用公网连接", isOn: $draft.publicEnabled).vlogsSeparator()
                        if draft.publicEnabled { endpoint(local: false) }
                        else { Text("已停用 · 地址和请求头仍保留").font(.footnote).foregroundStyle(.secondary) }
                    } footer: { Text("公网与内网分别保存请求头，不继承或混用。填写 VictoriaLogs 平台根地址。") }
                }
                Section { Toggle("允许不加密的 HTTP 连接", isOn: $draft.allowHTTP).vlogsSeparator() }
                Section {
                    Button(action: test) { HakoConnectionTestLabel(local: local, testing: testing, feedback: feedback[local]) }
                        .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true)).disabled((try? draft.forTest(local: local)) == nil)
                    Text("仅测试当前地址页签，验证只读查询接口。测试不保存，右上角勾号保存配置。").font(.footnote).foregroundStyle(.secondary)
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                if let result = results[local] { Section { Text(result).font(.footnote) } }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange) } }
            }.disabled(testing).textInputAutocapitalization(.never).autocorrectionDisabled()
                .sheet(item: $header) { value in
                    HakoConnectionHeaderEditor(initial: value.header, scope: value.local ? "内网" : "公网", headers: headers(local: value.local), reservedNames: VLogsEndpoint.reservedHeaders.union(HakoConnectionHeader.authenticationNames))
                }
        }.onChange(of: draft) { _, _ in results = [:]; feedback = [:]; error = nil }
    }
    private func endpoint(local: Bool) -> some View {
        Group {
            if local { VLogsField(title: "VictoriaLogs 根地址", text: $draft.local.address) }
            else { HakoPublicConnectionFields() }
            if !local { HakoRouteAuthenticationFields(enabled: $draft.internet.routeAuthenticationEnabled, appID: "victoria-logs") }
            Toggle("启用此地址的 Header", isOn: Binding(get: { local ? draft.local.headersEnabled : draft.internet.headersEnabled }, set: { if local { draft.local.headersEnabled = $0 } else { draft.internet.headersEnabled = $0 } })).vlogsSeparator()
            HakoConnectionHTTPFields(headers: headers(local: local), scope: local ? "内网" : "公网") { header = .init(header: $0, local: local) }
        }
    }
    private func headers(local: Bool) -> Binding<[HakoConnectionHeader]> {
        Binding(get: { (local ? draft.local.headers : draft.internet.headers).map { .init(id: $0.id, name: $0.name, value: $0.value) } }, set: { values in
            let result = values.map { VLogsHeader(id: $0.id, name: $0.name, value: $0.value) }
            if local { draft.local.headers = result } else { draft.internet.headers = result }
        })
    }
    private func save() { do { try store.save(draft); dismiss() } catch { self.error = error.localizedDescription } }
    private func test() {
        let target = local; testing = true; error = nil; results[target] = nil; feedback[target] = nil
        Task {
            defer { testing = false }
            do {
                let operation = try await VLogsStore.client(draft.forTest(local: target)).operation()
                let rows = try await operation.rows(query: "* | stats count() as hits", window: VLogsWindow(range: .quarterHour), limit: 1)
                guard let count = rows.first?["hits"], Int64(count) != nil else { throw VLogsFailure(message: "地址未返回有效的 VictoriaLogs 统计结果。") }
                results[target] = "只读查询成功 · " + operation.routeTitle; feedback[target] = .init(succeeded: true)
            } catch { self.error = error.localizedDescription; feedback[target] = .init(succeeded: false) }
        }
    }
}

private struct VLogsField: View {
    let title: String
    @Binding var text: String
    var secret = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if secret { SecureField("输入" + title, text: $text).accessibilityLabel(title) }
            else { TextField("输入" + title, text: $text).accessibilityLabel(title) }
        }.vlogsSeparator()
    }
}
extension View {
    func vlogsSeparator() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
