import SwiftUI

struct QinglongSettingsView: View {
    @ObservedObject var store: QinglongStore
    @State private var editing: QinglongConnection?
    @State private var error: String?
    @State private var permissions = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("面板实例").font(.system(size: 14, weight: .semibold))
                VStack(spacing: 0) {
                    ForEach(store.configuration.connections) { connection in
                        Button {
                            do { try store.select(connection.id); error = nil } catch { self.error = error.localizedDescription }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack").frame(width: 20)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(connection.name).font(.system(size: 13))
                                    Text(connection.id == store.connection?.id ? "当前使用" : "点击切换").font(.caption).foregroundStyle(QinglongStyle.muted)
                                }
                                Spacer()
                                if connection.id == store.connection?.id { Image(systemName: "checkmark").font(.caption).accessibilityHidden(true) }
                            }.padding(16).frame(minHeight: 60).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(store.busy)
                            .accessibilityAddTraits(connection.id == store.connection?.id ? .isSelected : [])
                            .overlay(alignment: .bottom) { Rectangle().fill(QinglongStyle.line).frame(height: 1).padding(.horizontal, 16) }
                    }
                    QinglongMenuRow(title: "添加面板", symbol: "plus", last: true) { editing = QinglongConnection() }
                }.qinglongCard(padding: 0)
                if let connection = store.connection {
                    Text("当前实例").font(.system(size: 14, weight: .semibold))
                    VStack(spacing: 0) {
                        QinglongMenuRow(title: "编辑连接", symbol: "network") { editing = connection }
                        QinglongMenuRow(title: "应用权限", symbol: "checkmark.shield", last: true) { permissions = true }
                    }.qinglongCard(padding: 0).disabled(store.busy)
                }
                if let error { QinglongNotice(text: error, error: true) }
                if let error = store.configurationError {
                    QinglongNotice(text: error, error: true)
                    Button("重新读取连接") { store.load() }.buttonStyle(QinglongSecondaryButtonStyle())
                }
            }.padding(20)
        }.background(QinglongStyle.background).foregroundStyle(QinglongStyle.text).tint(QinglongStyle.text)
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { QinglongConnectionEditor(store: store, initial: $0) }
            .sheet(isPresented: $permissions) { QinglongPermissionsView(store: store) }
    }
}

struct QinglongConnectionEditor: View {
    @ObservedObject var store: QinglongStore
    @Environment(\.dismiss) private var dismiss
    let initial: QinglongConnection
    @State private var draft: QinglongConnection
    @State private var testing = false
    @State private var local = false
    @State private var testResults: [Bool: String] = [:]
    @State private var testErrors: [Bool: String] = [:]
    @State private var testFeedback: [Bool: HakoConnectionTestFeedback] = [:]
    @State private var error: String?
    @State private var editingHeader: HakoConnectionHeaderSelection?

    init(store: QinglongStore, initial: QinglongConnection) {
        self.store = store; self.initial = initial; _draft = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: "连接设置", hasChanges: draft != initial, isBusy: testing || store.busy,
                      saveEnabled: (try? draft.normalized()) != nil && (try? draft.routeDefinitions()) != nil, onSave: save) {
            Form {
                Section {
                    QinglongTextField("连接名称", text: $draft.name)
                    HakoRouteInstanceIDField(value: $draft.routeInstanceID)
                    HakoRouteAppIDField(identity: draft.routeIdentity)
                } footer: { Text("英文实例 ID 在青龙面板内唯一。保存连接时注册 App ID，无需同时配置路由 Token。") }
                Section {
                    QinglongTextField("Client ID", text: $draft.clientID)
                    QinglongTextField("Client Secret", text: $draft.clientSecret, secure: true)
                } header: { Text("青龙应用凭据") } footer: {
                    Text("公网和内网共用此应用凭据，保存在本机钥匙串。两个地址应指向同一青龙面板。")
                }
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
                            HakoRouteAuthenticationFields(enabled: $draft.routeAuthenticationEnabled, appID: draft.routeIdentity.appID, showsAppID: false)
                            HakoConnectionHTTPFields(headers: headerBinding(local: false), scope: "公网") {
                                editingHeader = HakoConnectionHeaderSelection(header: $0, local: false)
                            }
                        } else {
                            Text("已停用 · 已保留地址、认证与请求头").font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(draft.usesPublicConnection ? "认证信息与请求头仅发送到公网地址。关闭公网连接会保留全部配置。" : "公网已停用，地址、认证和请求头均保留；再次开启即可使用。")
                    }
                } else {
                    Section {
                        QinglongTextField("访问地址（可选）", text: Binding(get: { draft.localAddress ?? "" },
                                                                         set: { draft.localAddress = $0 }), keyboard: .URL)
                        Toggle("可用代理", isOn: Binding(get: { draft.localUsesProxy ?? false }, set: { draft.localUsesProxy = $0 }))
                            .accessibilityLabel("内网连接使用主应用 FRP / SOCKS5 代理")
                        HakoConnectionHTTPFields(headers: headerBinding(local: true), scope: "内网") {
                            editingHeader = HakoConnectionHeaderSelection(header: $0, local: true)
                        }
                    } footer: {
                        Text("在可信内网时始终直连。离开内网后优先使用已开启的公网；仅在公网未配置或已关闭且开启代理时，通过主应用 FRP / SOCKS5 访问内网。失败不切换或重发，内网请求头不继承公网认证。")
                    }
                }
                if (local ? draft.localAddress ?? "" : (draft.usesPublicConnection ? draft.address : ""))
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") {
                    Section { Toggle("允许不加密的 HTTP 连接", isOn: $draft.allowHTTP).font(.subheadline) }
                }
                VStack(spacing: 0) {
                    Button(action: test) {
                        HakoConnectionTestLabel(local: local, testing: testing, feedback: testFeedback[local])
                    }
                        .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                        .disabled((try? draft.forConnectionTest(local: local)) == nil)
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                Text(local ? "只测试内网地址；按当前网络与代理条件连接，不发送公网认证。" : "直接测试公网地址，使用上方凭据和公网认证。测试不保存配置。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                if testResults[local] != nil || testErrors[local] != nil || error != nil {
                    Section {
                        if let testResult = testResults[local] { Text(testResult).font(.footnote).textSelection(.enabled) }
                        if let error = error ?? testErrors[local] { Text(error).font(.footnote).foregroundStyle(.orange).textSelection(.enabled) }
                    }
                }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .disabled(testing || store.busy)
            // One stable presenter for both sections, outside Form's dynamic rows.
            .sheet(item: $editingHeader) { selection in
                HakoConnectionHeaderEditor(initial: selection.header, scope: selection.local ? "内网" : "公网",
                    headers: headerBinding(local: selection.local),
                    reservedNames: QinglongConnection.reservedHeaderNames.union(HakoConnectionHeader.authenticationNames))
            }
        }
        .onChange(of: draft) { _, _ in testResults = [:]; testErrors = [:]; testFeedback = [:]; error = nil }

    }
    private func headerBinding(local: Bool) -> Binding<[HakoConnectionHeader]> {
        Binding(get: {
            (local ? draft.localHeaders ?? [] : draft.headers).map {
                HakoConnectionHeader(id: $0.id, name: $0.name, value: $0.value)
            }
        }, set: { values in
            let headers = values.map { QinglongHeader(id: $0.id, name: $0.name, value: $0.value) }
            if local { draft.localHeaders = headers } else { draft.headers = headers }
        })
    }
    private func save() {
        do { try store.save(draft); dismiss() }
        catch { self.error = error.localizedDescription }
    }
    private func test() {
        let selectedLocal = local
        testing = true; error = nil; testResults[selectedLocal] = nil; testErrors[selectedLocal] = nil; testFeedback[selectedLocal] = nil
        Task {
            defer { testing = false }
            do {
                let api = try QinglongStore.makeClient(draft.forConnectionTest(local: selectedLocal))
                let title = try await api.testConnection()
                testResults[selectedLocal] = "\(title) · 连接成功，应用凭据有效。本次测试未保存配置。"
                testFeedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: true)
            } catch {
                testErrors[selectedLocal] = error.localizedDescription
                testFeedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: false)
            }
        }
    }
}

struct QinglongTextField: View {
    let title: String
    @Binding var text: String
    var secure = false
    var keyboard: UIKeyboardType = .default
    var wholeRowFocus = false
    @FocusState private var inputFocused: Bool
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, text: Binding<String>, secure: Bool = false, keyboard: UIKeyboardType = .default, wholeRowFocus: Bool = false) {
        self.title = title; _text = text; self.secure = secure; self.keyboard = keyboard
        self.wholeRowFocus = wholeRowFocus
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if secure {
                HakoConnectionSecretInput(text: $text, label: title)
            } else {
                TextField("", text: $text).keyboardType(keyboard).accessibilityLabel(title)
                    .focused($inputFocused)
            }
        }.textInputAutocapitalization(.never).autocorrectionDisabled()
        .frame(maxWidth: wholeRowFocus ? .infinity : nil, minHeight: wholeRowFocus ? 44 : nil, alignment: .leading)
        .padding(.horizontal, wholeRowFocus ? 20 : 0).padding(.vertical, wholeRowFocus ? 12 : 4)
        .contentShape(Rectangle())
        // Keep the text field's native cursor placement and selection gestures.
        .simultaneousGesture(TapGesture().onEnded {
            if wholeRowFocus && !secure && enabled { inputFocused = true }
        })
    }
}

struct QinglongPermissionsView: View {
    @ObservedObject var store: QinglongStore
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var results: [QinglongResource: QinglongPermissionResult] = [:]
    @State private var checking = false
    @State private var visible = false
    @State private var expanded: QinglongResource?
    @State private var checkedAt: Date?
    @State private var nonce = UUID()
    @State private var activeCheck: UUID?
    private struct CheckKey: Equatable {
        let revision: UUID
        let active: Bool
        let connectionID: String?
        let nonce: UUID
    }
    private var completed: Int { results.values.filter(\.completed).count }
    private var readable: Int { results.values.filter { $0 == .readable }.count }
    private var total: Int { QinglongResource.allCases.count }
    var body: some View {
        let key = CheckKey(revision: store.revision, active: visible && phase == .active, connectionID: store.connection?.id, nonce: nonce)
        Group {
            if embedded { content }
            else { NavigationStack { content } }
        }
        .onAppear { visible = true }.onDisappear { visible = false }
        .task(id: key) {
            guard key.connectionID != nil else {
                activeCheck = nil; checking = false; results = [:]; checkedAt = nil; expanded = nil
                return
            }
            guard key.active else { return }
            await check(revision: key.revision)
        }
    }
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("应用权限").font(.system(size: 28, weight: .bold)).tracking(-0.7)
                        Text(store.connection.map { $0.name + " · " + (checking ? "已检测 \(completed) / \(total) 个模块" : "\(readable) / \(total) 个模块可读取") } ?? "尚未配置面板")
                            .font(.caption).foregroundStyle(QinglongStyle.muted)
                    }
                    Spacer(minLength: 0)
                    Button { nonce = UUID() } label: {
                        Group { if checking { ProgressView() } else { Image(systemName: "arrow.clockwise").font(.system(size: 18)) } }
                            .frame(width: 44, height: 44).background(QinglongStyle.surface, in: Circle())
                    }.buttonStyle(.plain).disabled(checking || store.connection == nil).accessibilityLabel("重新检测应用权限")
                }
                HStack {
                    Text("模块读取权限"); Spacer(); Text(checking ? "检测中" : "\(total) 项")
                }.font(.system(size: 13, weight: .semibold)).foregroundStyle(QinglongStyle.muted).padding(.horizontal, 3)
                VStack(spacing: 0) {
                    ForEach(Array(QinglongResource.allCases.enumerated()), id: \.element.id) { index, resource in
                        if index > 0 { Rectangle().fill(QinglongStyle.line).frame(height: 1).padding(.leading, 55) }
                        permission(resource)
                    }
                }.qinglongCard(padding: 0, cornerRadius: 18)
                Text("仅验证列表读取，不代表拥有新增、编辑或运行权限。").font(.caption).foregroundStyle(QinglongStyle.muted).padding(.horizontal, 3)
                if let error = store.configurationError { QinglongNotice(text: error, error: true) }
                Text(checking ? "正在检测：\(QinglongResource.allCases.first { results[$0] == .checking }?.title ?? "")" : checkedAt.map { $0.formatted(date: .omitted, time: .standard) + " 检测" } ?? "尚未完成检测")
                    .font(.caption).foregroundStyle(QinglongStyle.muted).frame(maxWidth: .infinity)
            }.padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 26)
        }
        .background(QinglongStyle.background).foregroundStyle(QinglongStyle.text).tint(QinglongStyle.text)
        .navigationTitle("更多").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(QinglongStyle.background, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        .toolbar { if !embedded { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } } }
    }
    private func permission(_ resource: QinglongResource) -> some View {
        let result = results[resource] ?? .pending
        return VStack(alignment: .leading, spacing: 0) {
            if let message = result.message {
                Button { expanded = expanded == resource ? nil : resource } label: { permissionRow(resource, result: result) }
                    .buttonStyle(.plain).accessibilityLabel("\(resource.title)，\(result.title)，查看原因")
                    .accessibilityValue(expanded == resource ? "已展开" : "已折叠")
                if expanded == resource {
                    Text(explanation(result, message: message))
                        .font(.caption).foregroundStyle(QinglongStyle.muted)
                        .padding(.leading, 52).padding(.trailing, 16).padding(.bottom, 16)
                }
            } else { permissionRow(resource, result: result).accessibilityElement(children: .combine) }
        }
    }
    private func explanation(_ result: QinglongPermissionResult, message: String) -> String {
        if case .failed = result { return "本次读取未成功，尚不能判断权限。\n" + message }
        return message
    }
    private func resultColor(_ result: QinglongPermissionResult) -> Color {
        switch result { case .readable: return QinglongStyle.success; case .denied: return QinglongStyle.failure; case .failed: return QinglongStyle.warning; default: return QinglongStyle.muted }
    }
    private func permissionRow(_ resource: QinglongResource, result: QinglongPermissionResult) -> some View {
        let color = resultColor(result)
        return HStack(spacing: 13) {
            Image(systemName: resource.symbol).font(.system(size: 19)).foregroundStyle(QinglongStyle.muted).frame(width: 23).accessibilityHidden(true)
            Text(resource.title).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                if result == .checking { ProgressView().controlSize(.mini) }
                else { Image(systemName: result == .readable ? "checkmark" : result.message != nil ? "exclamationmark.circle" : "minus").accessibilityHidden(true) }
                Text(result.title)
            }.font(.caption).foregroundStyle(color)
            if result.message != nil { Image(systemName: "chevron.down").font(.system(size: 11)).foregroundStyle(QinglongStyle.muted).accessibilityHidden(true) }
        }.padding(.horizontal, 16).padding(.vertical, 15).frame(minHeight: 58).contentShape(Rectangle())
    }
    private func check(revision: UUID) async {
        let ticket = UUID()
        activeCheck = ticket; checking = true; results = [:]; expanded = nil; checkedAt = nil
        defer {
            if activeCheck == ticket {
                checking = false
                if Task.isCancelled {
                    for resource in QinglongResource.allCases where results[resource] == .checking { results[resource] = .pending }
                }
            }
        }
        do {
            let client = try store.client()
            for resource in QinglongResource.allCases {
                guard !Task.isCancelled, visible, revision == store.revision, activeCheck == ticket else { return }
                results[resource] = .checking
                do {
                    _ = try await client.list(resource)
                    guard !Task.isCancelled, visible, revision == store.revision, activeCheck == ticket else { return }
                    results[resource] = .readable
                } catch {
                    guard !Task.isCancelled, visible, revision == store.revision, activeCheck == ticket else { return }
                    results[resource] = QinglongPermissionResult(error: error)
                }
            }
            checkedAt = .now
        } catch {
            guard !Task.isCancelled, visible, revision == store.revision, activeCheck == ticket else { return }
            for resource in QinglongResource.allCases { results[resource] = QinglongPermissionResult(error: error) }
            checkedAt = .now
        }
    }
}
