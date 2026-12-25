import SwiftUI

struct WorkshopConnectionsSettings: View {
    @ObservedObject var store: WorkshopStore
    @Binding var editing: WorkshopConnectionProfile?
    @State private var removing: WorkshopConnectionProfile?
    @State private var error: String?

    var body: some View {
        Section("执行电脑连接") {
            ForEach(store.connectionProfiles) { profile in
                HStack(spacing: 0) {
                    Button { Task { await store.selectAgent(profile.id) } } label: {
                        Label(profile.name, systemImage: store.selectedAgentID == profile.id ? "checkmark.circle.fill" : "server.rack")
                            .foregroundStyle(.primary)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("切换到" + profile.name)
                    Button { editing = profile } label: {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.borderless).accessibilityLabel("编辑" + profile.name + "连接")
                }
                .frame(maxWidth: .infinity)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("移除连接", role: .destructive) { removing = profile }
                }
            }
            Button("添加执行电脑", systemImage: "plus") { editing = WorkshopConnectionProfile() }
            if let issue = store.connectionConfigurationError { Text(issue).foregroundStyle(.red) }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .confirmationDialog("移除此电脑连接？电脑上的会话和手机缓存仍保留。", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("移除连接", role: .destructive) {
                guard let target = removing else { return }; removing = nil
                Task { do { try await store.removeConnection(target.id) } catch { self.error = error.localizedDescription } }
            }
        }
        if !store.migrationSources.isEmpty {
            Section("导入旧工坊数据") {
                ForEach(store.migrationSources) { source in
                    Button(source.title) {
                        Task { do { try await store.importLegacyData(source) } catch { self.error = error.localizedDescription } }
                    }
                }
            }
        }
    }
}

struct WorkshopConnectionEditor: View {
    @ObservedObject var store: WorkshopStore
    let initial: WorkshopConnectionProfile
    let onSaved: () -> Void
    @State private var draft: WorkshopConnectionProfile
    @State private var local = false
    @State private var busy = false
    @State private var feedback: [Bool: HakoConnectionTestFeedback] = [:]
    @State private var error: String?
    @State private var tokenConfigured = false
    @State private var pairCode = ""
    @State private var paired = false

    init(store: WorkshopStore, initial: WorkshopConnectionProfile, onSaved: @escaping () -> Void) {
        self.store = store; self.initial = initial; self.onSaved = onSaved; _draft = State(initialValue: initial)
        _local = State(initialValue: !initial.publicEnabled)
    }
    var body: some View {
        SettingsSheet(title: "工坊连接设置", hasChanges: draft != initial || !pairCode.isEmpty, isBusy: busy,
                      saveEnabled: (try? draft.normalized()) != nil && (try? draft.routeDefinitions()) != nil && paired && pairCode.isEmpty, onSave: save) {
            Form {
                Section {
                    HakoFormTextInput(title: "连接名称", placeholder: "例如 Windows（可选）", text: $draft.name)
                    HakoRouteInstanceIDField(value: $draft.routeInstanceID)
                    HakoRouteAppIDField(identity: draft.routeIdentity)
                } footer: { Text("可留空，保存时自动使用连接地址的主机名或 IP。") }
                Section {
                    LabeledContent("配对状态", value: paired ? "已配对" : "未配对").hakoFormRow()
                    if !paired {
                        HakoFormTextInput(title: "工坊手机配对码", placeholder: "例如 ABCD-1234",
                                          text: pairingCodeInput, keyboard: .asciiCapable, lineLimit: 1...1)
                    }
                    if !draft.computerID.isEmpty {
                        LabeledContent("电脑身份", value: draft.computerID).font(.caption).textSelection(.enabled)
                            .hakoFormRow()
                    }
                } header: {
                    Text("电脑配对 · 内外网共用")
                } footer: {
                    Text("在 Kage「代码工坊」页生成手机配对码，任选一个可用地址测试连接即可完成配对。外网和内网共用授权，切换网络无需重新填写。配对码 3 分钟内有效，成功后作废。")
                }
                Section {
                    HakoUnderlineTabs(title: "网络地址配置", options: [false, true], selection: $local) { $0 ? "内网" : "外网" }
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                if local {
                    Section {
                        HakoFormTextInput(title: "内网访问地址", placeholder: "填写内网访问地址", text: $draft.localAddress, keyboard: .URL)
                    } footer: { Text("连接已登记的可信 Wi-Fi 时使用此地址，配对授权与外网共用。") }
                } else {
                    Section {
                        Toggle("使用外网连接", isOn: $draft.publicEnabled)
                        if draft.publicEnabled {
                            HakoPublicConnectionFields()
                            LabeledContent("App Token", value: tokenConfigured ? "已配置" : "未配置")
                        }
                    } footer: { Text("外网地址由主应用「公网连接管理」统一提供，配对授权与内网共用。") }
                }
                Section {
                    Button(action: test) { HakoConnectionTestLabel(local: local, testing: busy, feedback: feedback[local]) }
                        .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                        .disabled(busy || (!local && !draft.publicEnabled) || (try? draft.baseURL(local: local)) == nil)
                        .hakoFormRow(alignment: .center)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).hakoFormRow() }
                } footer: { Text("新连接先测试一个可用地址，确认电脑身份。两个地址必须指向同一台电脑，连接失败不会自动换线重发。") }
            }.disabled(busy)
        }
        .onAppear { refreshToken(); paired = WorkshopLocalSocket.paired(draft.computerID) }
        .onChange(of: draft.routeIdentity.appID) { _, _ in refreshToken(); feedback = [:]; error = nil }
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refreshToken() }
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in feedback[false] = nil }
    }
    private var pairingCodeInput: Binding<String> {
        Binding(get: { pairCode }, set: { value in
            let code = value.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8)
            if pairCode.count == 5, pairCode.hasSuffix("-"), value == String(pairCode.prefix(4)) {
                pairCode = String(code.prefix(3))
            } else {
                pairCode = code.count >= 4 ? String(code.prefix(4)) + "-" + String(code.dropFirst(4)) : String(code)
            }
        })
    }
    private func refreshToken() { tokenConfigured = (try? HakoRouteTokens.shared.read(draft.routeIdentity.appID)) != nil }
    private func test() {
        let selectedLocal = local
        busy = true; error = nil; feedback[selectedLocal] = nil
        Task {
            defer { busy = false }
            do {
                var candidate = draft
                if !pairCode.isEmpty {
                    candidate.computerID = try await WorkshopLocalSocket.pair(candidate, local: selectedLocal, code: pairCode)
                    draft.computerID = candidate.computerID
                    pairCode = ""
                    paired = true
                }
                let id = UUID().uuidString
                let body = try JSONSerialization.data(withJSONObject: ["id": id, "method": "connection.open", "params": [:]] as [String: Any])
                let response = try await WorkshopLocalSocket.Calls().post(body, profile: candidate, local: selectedLocal)
                let data = try await WorkshopSocketDecoder.shared.httpResult(response, id: id)
                try WorkshopNetworkConfiguration.requireComputer(data, agentID: candidate.computerID)
                struct Identity: Decodable { let computerId: String; let legacyComputerId: String? }
                let identity = try JSONDecoder().decode(Identity.self, from: data)
                guard !identity.computerId.isEmpty else { throw CocoaError(.coderReadCorrupt) }
                draft.computerID = identity.computerId; draft.legacyComputerID = identity.legacyComputerId
                feedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: true)
            } catch {
                feedback[selectedLocal] = HakoConnectionTestFeedback(succeeded: false)
                self.error = WorkshopNetworkConfiguration.connectionFailureMessage(error)
            }
        }
    }
    private func save() {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await store.saveConnection(draft); onSaved() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct WorkshopBrowserGrants: View {
    typealias Browser = WorkshopBrowserResponse.Browser
    let store: WorkshopStore
    let agent: WorkshopAgent
    @Environment(\.dismiss) private var dismiss
    @State private var browsers: [Browser]?
    @State private var code: String?
    @State private var revoking: Browser?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let code {
                        Text(code).font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                            .task(id: code) {
                                do { try await Task.sleep(for: .seconds(180)) } catch { return }
                                if self.code == code { self.code = nil }
                            }
                    }
                    Button(code == nil ? "生成网页配对码" : "重新生成配对码") {
                        Task { await manage("begin") }
                    }
                } header: {
                    Text(agent.name)
                } footer: {
                    Text("在网页工坊的连接设置中输入配对码。3 分钟内有效，只能使用一次。重新生成会使前一个码失效。仅向可信浏览器授权，授权后可查看项目和会话并执行任务。")
                }
                Section {
                    if let browsers {
                        if browsers.isEmpty { Text("暂无网页授权").foregroundStyle(.secondary) }
                        ForEach(browsers) { item in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if let usage = item.usage {
                                        Text("\(usage.browser) · \(usage.operatingSystem)").font(.headline)
                                        Text("最近使用  \(formattedTime(usage.lastUsed))").font(.subheadline)
                                    } else {
                                        Text("暂无使用记录").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Text(item.origin).font(.subheadline).foregroundStyle(.secondary)
                                    Text("编号  " + item.id.prefix(8)).font(.caption.monospaced())
                                    Text("授权时间  \(formattedTime(item.created))").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Button("撤销", role: .destructive) { revoking = item }
                                    .buttonStyle(.borderless).fixedSize()
                            }
                            .hakoFormRow()
                        }
                    }
                    Button("刷新列表") { Task { await manage("list") } }
                        .hakoFormRow()
                } header: {
                    Text("已授权的浏览器")
                } footer: {
                    Text("按最近使用时间排序。只记录网页上的主动操作，自动刷新和重连不计入。")
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle("网页授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await manage("list") }
            .confirmationDialog("撤销此网页授权？", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                                titleVisibility: .visible, presenting: revoking) { item in
                Button("撤销授权", role: .destructive) { Task { await manage("revoke", id: item.id) } }
            } message: { item in
                Text("\(item.origin) · \(item.id.prefix(8)) 将断开连接，已运行的任务会继续执行。")
            }
        }
    }

    private func formattedTime(_ milliseconds: Int64) -> String {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(date: .numeric, time: .shortened)
    }

    private func manage(_ action: String, id: String? = nil) async {
        guard !busy else { return }
        guard let profile = store.profile(for: agent.id), WorkshopLocalSocket.paired(profile.computerID) else {
            error = "请先在工坊连接设置中完成手机与这台电脑的配对。"
            return
        }
        busy = true; error = nil
        defer { busy = false }
        do {
            let params: [String: Any] = id.map { ["id": $0] } ?? [:]
            let result: WorkshopBrowserResponse = try await store.call(agent, "pairing.browser." + action, params)
            if let updated = result.browsers { browsers = updated }
            code = result.code
        } catch { self.error = WorkshopNetworkConfiguration.connectionFailureMessage(error) }
    }
}

struct WorkshopComputerSettingsRow: View {
    @ObservedObject var store: WorkshopStore
    let agent: WorkshopAgent

    var body: some View {
        Button { Task { await store.selectAgent(agent.id) } } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(agent.name).foregroundStyle(.primary)
                    Text(agent.online ? "在线" : "离线").font(.caption).foregroundStyle(.secondary)
                    if let endpoint = store.localEndpoint(for: agent.id) {
                        Text("局域网直连 · " + endpoint.address).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if agent.id == store.selectedAgentID { Image(systemName: "checkmark") }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(store.loading)
        .accessibilityLabel("选择执行电脑" + agent.name)
        .accessibilityAddTraits(agent.id == store.selectedAgentID ? .isSelected : [])
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
