import SwiftUI

struct CaddyProxySection: View {
    @ObservedObject var store: ArcaneStore
    @ObservedObject var data: CaddyProxyData
    let agent: String
    let details: ArcaneContainerDetails
    @Binding var selectedSite: String
    @State private var sorting = false
    @State private var confirmingRecovery = false
    let openRule: (CaddyProxyRuleDraft) -> Void
    let openPreview: () -> Void
    let openMatchTest: (CaddyProxyMatchTestSession) -> Void
    let openSite: (CaddyProxySite) -> Void
    let openGlobal: () -> Void
    @ScaledMetric(relativeTo: .caption) private var detailLabelWidth: CGFloat = 60

    private var index: Int? { data.configuration.sites.firstIndex { $0.id == selectedSite } ?? data.configuration.sites.indices.first }
    private var site: CaddyProxySite? { index.map { data.configuration.sites[$0] } }

    var body: some View {
        Group {
            if data.loading { Section { ProgressView("正在读取反向代理配置…") } }
            if let error = data.error { Section { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() } }
            if let error = data.routeStorageError { Section { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() } }
            if let pending = data.pendingRouteUpdate {
                Section("路由 Token 更新待完成") {
                    Text("请核查并恢复同一批候选 Token。更新完成前暂停其他凭据修改。")
                        .font(.footnote).foregroundStyle(.orange).arcaneRowSeparators()
                    Text(pending.tokens.keys.sorted().joined(separator: " · ")).font(.caption.monospaced()).arcaneRowSeparators()
                    if data.canRecoverRouteUpdate {
                        Button("核查并恢复路由 Token 更新") { confirmingRecovery = true }
                            .buttonStyle(HakoActionButtonStyle()).arcaneRowSeparators()
                    } else { Text("请打开执行本次更新的 Caddy 连接与项目。") .font(.footnote).arcaneRowSeparators() }
                }
            }
            if data.dirty || data.draftMessage != nil || data.draftError != nil {
                Section {
                    Label(data.savingDraft ? "正在保存本地草稿…" : "本地草稿 · 未应用", systemImage: "pencil.line")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.orange).arcaneRowSeparators()
                    if let message = data.draftError ?? data.draftMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary).arcaneRowSeparators()
                    }
                    if data.draftError != nil && data.editable {
                        Button("重试保存草稿") { Task { try? await data.flushDraft() } }.arcaneRowSeparators()
                    }
                }
            }
            if data.document != nil {
                Section {
                    Button(action: openGlobal) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("全局配置").foregroundStyle(.primary)
                                Text("自定义 Caddyfile 首个配置块").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(!data.editable).arcaneRowSeparators()
                } header: { Text("当前 Caddy 实例") }
                footer: { Text("所有监听入口共用此配置，监听范围由 servers 指定。") }
                Section {
                    Button {
                        Task { if await data.rotateRouteTokenDraft() { openPreview() } }
                    } label: { Label("轮换路由 Token", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity) }
                        .buttonStyle(HakoActionButtonStyle(primary: false)).disabled(!data.editable).arcaneRowSeparators()
                    if let message = data.message { Text(message).font(.footnote).textSelection(.enabled).arcaneRowSeparators() }
                    HStack(spacing: 12) {
                        Button("测试匹配") { if let site { openMatchTest(.init(site: site)) } }
                            .buttonStyle(HakoActionButtonStyle(primary: false)).disabled(!data.editable || site == nil)
                        Button(action: openPreview) {
                            if data.applying { ProgressView().frame(maxWidth: .infinity) }
                            else { Text("预览并应用").frame(maxWidth: .infinity) }
                        }.buttonStyle(HakoActionButtonStyle()).disabled(!data.editable)
                    }.arcaneRowSeparators()
                } footer: { Text("保存只保留本地草稿，预览并应用后才写入 Caddyfile 并重载。") }
                Section {
                    HStack(alignment: .bottom, spacing: 12) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .bottom, spacing: 22) {
                                ForEach(data.configuration.sites) { entry in
                                    Button { selectedSite = entry.id; sorting = false } label: {
                                        VStack(spacing: 10) {
                                            HStack(spacing: 5) {
                                                Text(entry.listen).font(.subheadline.monospaced())
                                                Text("\(entry.rules.count) 条").font(.caption2)
                                            }
                                            .foregroundStyle(site?.id == entry.id ? Color.primary : Color.secondary)
                                            .padding(.top, 10).frame(minHeight: 34)
                                            Capsule().fill(site?.id == entry.id ? Color.primary : Color.clear).frame(height: 2)
                                        }.fixedSize(horizontal: true, vertical: false).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                        .accessibilityLabel("\(entry.name)，\(entry.listen)，\(entry.rules.count) 条规则")
                                        .accessibilityAddTraits(site?.id == entry.id ? .isSelected : [])
                                }
                            }
                        }
                        Button { openSite(.init()) } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                            .buttonStyle(.plain).accessibilityLabel("添加监听入口").disabled(data.configuration.sites.count >= 20)
                    }.arcaneRowSeparators().listRowSeparator(.hidden).listRowBackground(Color.clear)
                    if let site {
                        Button { openSite(site) } label: {
                            HStack {
                                Text(site.name).foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                                Spacer()
                                Text(site.listen).font(.subheadline.monospaced()).foregroundStyle(.secondary).fixedSize()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    } else { Text("添加域名或端口，创建第一个监听入口。").foregroundStyle(.secondary).arcaneRowSeparators() }
                } header: { Text("监听入口") }
                .disabled(!data.editable)
                if let site, let index {
                    rulesSection(.service, site: site, index: index)
                    rulesSection(.path, site: site, index: index)
                    Section("默认行为") {
                        LabeledContent("未匹配 / 认证失败", value: "401 Unauthorized").arcaneRowSeparators()
                    }
                }
            }
        }
        .alert("核查并恢复路由 Token 更新？", isPresented: $confirmingRecovery) {
            Button("核查并恢复") { Task { await data.apply(store: store, agent: agent, details: details, recoverRouteUpdate: true) } }
            Button("取消", role: .cancel) { }
        } message: {
            Text("将先核对当前文件与已保存的更新记录，再使用同一批候选 Token 完成校验、重载和主应用同步，不会重新生成。其他网关配置不会更新。")
        }
    }

    private func rulesSection(_ kind: CaddyProxyRule.Kind, site: CaddyProxySite, index: Int) -> some View {
        let rules = site.rules.filter { $0.kind == kind }
        return Section {
            if rules.isEmpty { Text(kind == .service ? "尚无 应用规则。" : "尚无路径规则。").font(.subheadline).foregroundStyle(.secondary).arcaneRowSeparators() }
            ForEach(Array(rules.enumerated()), id: \.element.id) { number, rule in
                if sorting && kind == .path {
                    ruleRow(rule, number: number + 1, site: site.id).padding(.vertical, 8)
                        .hakoReorderRow(showsSeparator: number < rules.count - 1)
                } else {
                    ruleRow(rule, number: number + 1, site: site.id).padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                        .listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
            }
            .onMove { offsets, destination in
                var reordered = rules; reordered.move(fromOffsets: offsets, toOffset: destination)
                var cursor = 0
                for i in data.configuration.sites[index].rules.indices where data.configuration.sites[index].rules[i].kind == kind {
                    data.configuration.sites[index].rules[i] = reordered[cursor]; cursor += 1
                }
            }
            .moveDisabled(kind != .path || !sorting || !data.editable)
        } header: {
            HStack {
                Text(kind == .service ? "应用规则 · X-App-Id" : "路径规则 · 无 X-App-Id 时")
                Spacer()
                if kind == .path && rules.count > 1 { Button(sorting ? "完成" : "排序") { sorting.toggle() } }
                Button { openRule(.init(site: site.id, rule: .new(kind))) } label: { Image(systemName: "plus") }.accessibilityLabel("添加" + kind.title)
            }
        } footer: {
            if kind == .path { Text(sorting ? "拖动把手调整路径规则优先级。" : "按顺序选择第一条命中的路径，直接转发，无需 Token。") }
        }
        .disabled(!data.editable).environment(\.editMode, .constant(sorting && kind == .path ? .active : .inactive))
    }

    private func ruleRow(_ rule: CaddyProxyRule, number: Int, site: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if sorting && rule.kind == .path { Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Button { openRule(.init(site: site, rule: rule)) } label: {
                    HStack(spacing: 10) {
                        Text(rule.name).font(.subheadline.weight(.semibold)).foregroundStyle(rule.enabled ? .primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(data.ruleHasDraft(rule, siteID: site) ? "草稿 · 未应用" : rule.enabled ? "已启用" : "已停用").font(.caption)
                            .foregroundStyle(data.ruleHasDraft(rule, siteID: site) ? Color.orange : rule.enabled ? Color.green : Color.secondary)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.borderless)
            }
            Button { openRule(.init(site: site, rule: rule)) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    detail(rule.kind == .service ? "Service" : "路径") {
                        HStack(spacing: 8) {
                            Text(rule.kind == .service ? rule.service : rule.match.pathMode == .any ? "所有路径" : rule.match.path).font(.subheadline.monospaced())
                            if rule.kind == .path { Text(rule.match.pathMode.title).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    detail("转发到") {
                        Text(rule.upstream.address).font(.subheadline.monospaced())
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                    if rule.kind == .service {
                        detail("认证") { Text(rule.requiresToken ? "需要 Token · 已设置" : "无需 Token · 公开访问").font(.caption).foregroundStyle(.secondary) }
                    }
                    if rule.kind == .path { detail("传路径") { Text(rule.stripPrefix ? "移除匹配前缀" : "保留完整路径").font(.caption).foregroundStyle(.secondary) } }
                }.foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.borderless)
        }
    }
    private func detail<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .frame(width: detailLabelWidth, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}

struct CaddyProxyPrivacySheet: View {
    let protectedRequestHeaders: [String]
    var body: some View {
        SettingsSheet(title: "日志与 Header 保护") {
            Form {
                Section { Text("所有入口、规则及默认 401 的访问日志均强制过滤以下 Header，无法关闭。").font(.footnote) }
                Section("请求 Header") { ForEach(protectedRequestHeaders, id: \.self) { Text($0).font(.body.monospaced()).arcaneRowSeparators() } }
                Section { LabeledContent("X-App-Id", value: "允许记录").arcaneRowSeparators() }
                Section("响应 Header") { Text("Set-Cookie").font(.body.monospaced()).arcaneRowSeparators() }
                Section("日志设置") {
                    LabeledContent("访问日志", value: "每个入口一份，包含全部服务与 401").arcaneRowSeparators()
                    LabeledContent("级别", value: "INFO").arcaneRowSeparators()
                    LabeledContent("目录", value: "/data/logs").arcaneRowSeparators()
                    LabeledContent("文件权限", value: "0644").arcaneRowSeparators()
                    LabeledContent("轮转", value: "20 MB · 5 份 · 168 小时").arcaneRowSeparators()
                }
            }
        }
    }
}

struct CaddyProxyGlobalSheet: View {
    let initial: CaddyProxyGlobalDraft
    let save: (String) async throws -> Void
    @State private var text: String
    @State private var saving = false
    @State private var error: String?
    @State private var showingPrivacy = false
    @FocusState private var focused: Bool

    init(initial: CaddyProxyGlobalDraft, save: @escaping (String) async throws -> Void) {
        self.initial = initial; self.save = save
        _text = State(initialValue: initial.options)
    }
    private var changed: Bool { text != initial.options }
    var body: some View {
        SettingsSheet(title: "全局配置", hasChanges: changed, isBusy: saving, saveEnabled: changed, onSave: {
            Task {
                saving = true; defer { saving = false }
                do { try await save(CaddyProxyDocument.validateGlobalOptions(text)) }
                catch { self.error = error.localizedDescription }
            }
        }, saveInProgress: saving, saveAccessibilityLabel: "保存全局配置本地草稿") {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("原始配置").font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .contentShape(Rectangle()).onTapGesture { if !saving { focused = true } }
                        TextEditor(text: $text).focused($focused).font(.system(.subheadline, design: .monospaced))
                            .frame(minHeight: 320).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .scrollContentBackground(.hidden).accessibilityLabel("原始全局配置")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { if !saving { focused = true } })
                    .arcaneRowSeparators()
                } header: { Text("当前 Caddy 实例 · 入口共用") }
                footer: { Text("仅编辑首个全局块，包含外层 { }。servers 可指定监听范围。保存草稿后，返回反向代理页面预览并应用。") }
                Section("访问日志与 Header 保护") {
                    Button { showingPrivacy = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("日志与 Header 保护").foregroundStyle(.primary)
                                Text("所有入口共用 · Token 始终过滤").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }.arcaneRowSeparators()
                }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() } }
            }
            .disabled(saving)
            .sheet(isPresented: $showingPrivacy) { CaddyProxyPrivacySheet(protectedRequestHeaders: initial.protectedRequestHeaders) }
        }
    }
}

struct CaddyProxySiteSheet: View {
    let initial: CaddyProxySite
    let existing: [CaddyProxySite]
    let save: (CaddyProxySite) async throws -> Void
    let remove: () async throws -> Void
    @State private var draft: CaddyProxySite
    @State private var originsText: String
    @State private var error: String?
    @State private var deleting = false
    @State private var saving = false
    init(initial: CaddyProxySite, existing: [CaddyProxySite], save: @escaping (CaddyProxySite) async throws -> Void, remove: @escaping () async throws -> Void) {
        self.initial = initial; self.existing = existing; self.save = save; self.remove = remove; _draft = State(initialValue: initial)
        _originsText = State(initialValue: (initial.allowedBrowserOrigins ?? []).joined(separator: "\n"))
    }
    var body: some View {
        SettingsSheet(title: "监听入口", hasChanges: draft != initial, isBusy: saving, onSave: {
            Task {
                saving = true; defer { saving = false }
                do {
                    _ = try CaddyProxyConfiguration(sites: existing.filter { $0.id != draft.id } + [draft]).validated()
                    try await save(draft)
                } catch { self.error = error.localizedDescription }
            }
        }, saveInProgress: saving, saveAccessibilityLabel: "保存本地草稿") {
            Form {
                Section {
                    HakoFormTextInput(title: "入口名称", placeholder: "例如 我的 API", text: $draft.name)
                    HakoFormTextInput(title: "监听地址", placeholder: "例如 api.example.com 或 :8080", text: $draft.listen)
                } footer: { Text("支持域名或端口。域名需先解析到服务器，并开放对应端口。保存只保留本机草稿，预览并应用后生效。") }
                Section {
                    HakoFormTextInput(title: "允许的网页来源", placeholder: "https://app.example.com\nhttps://admin.example.com", text: $originsText, lineLimit: 2...6)
                        .onChange(of: originsText) { _, value in
                            let origins = value.split(whereSeparator: \.isWhitespace).map(String.init)
                            draft.allowedBrowserOrigins = origins.isEmpty ? nil : origins
                        }
                } footer: { Text("可选，每行一个完整 HTTPS 来源。统一允许这些来源的浏览器预检，适用于入口下所有应用。实际请求仍按 App ID、Token 和路径规则验证并分流，无需逐应用设置跨域。") }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
                if existing.contains(where: { $0.id == draft.id }) {
                    Section { Button("删除监听入口", role: .destructive) { deleting = true } }
                }
            }
            .disabled(saving)
            .alert("删除此入口及其规则？", isPresented: $deleting) { Button("删除", role: .destructive) {
                Task {
                    saving = true; defer { saving = false }
                    do { try await remove() } catch { self.error = error.localizedDescription }
                }
            }; Button("取消", role: .cancel) { } } message: { Text("仅修改草稿，应用后才会从 Caddyfile 移除。") }
        }
    }
}

struct CaddyProxyRuleSheet: View {
    let initial: CaddyProxyRule
    let existing: [CaddyProxyRule]
    let save: (CaddyProxyRule) async throws -> Void
    let remove: () async throws -> Void
    @State private var rule: CaddyProxyRule
    @State private var port: String
    @State private var error: String?
    @State private var deleting = false
    @State private var saving = false
    @State private var applications: [HakoRouteApplication] = []
    init(initial: CaddyProxyRule, existing: [CaddyProxyRule], save: @escaping (CaddyProxyRule) async throws -> Void, remove: @escaping () async throws -> Void) {
        var editable = initial
        // Path rules express a catch-all as the root directory prefix. App-ID
        // rules retain their independent, path-agnostic matching semantics.
        if editable.kind == .path && editable.match.pathMode == .any {
            editable.match.pathMode = .prefix; editable.match.path = "/"
        }
        self.initial = editable; self.existing = existing; self.save = save; self.remove = remove; _rule = State(initialValue: editable)
        _port = State(initialValue: editable.upstream.port == 0 ? "" : String(editable.upstream.port))
    }
    var body: some View {
        SettingsSheet(title: "编辑规则", hasChanges: rule != initial || port != (initial.upstream.port == 0 ? "" : String(initial.upstream.port)), isBusy: saving, onSave: {
            Task {
            saving = true; defer { saving = false }
            do {
                guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(port), (1...65535).contains(number) else {
                    throw CaddyProxyError("请输入 1～65535 的有效端口。")
                }
                var proposed = rule
                proposed.upstream.port = number
                if proposed.kind == .service {
                    try HakoRouteTokenVault.validateAppID(proposed.service)
                } else {
                    proposed.requiresToken = false
                }
                _ = try CaddyProxyConfiguration(sites: [.init(name: "规则校验", listen: ":6000", rules: existing.filter { $0.id != proposed.id } + [proposed])]).validated()
                try await save(proposed)
            } catch { self.error = error.localizedDescription }
            }
        }, saveInProgress: saving, saveAccessibilityLabel: "保存本地草稿") {
            Form {
                Section {
                    HakoFormTextInput(title: "规则名称", placeholder: "规则名称", text: $rule.name)
                    Toggle("启用规则", isOn: $rule.enabled).arcaneRowSeparators()
                }
                Section {
                    if rule.kind == .service {
                        CaddyProxyAppIDInput(text: Binding(get: { rule.service }, set: selectApplication), applications: applications)
                    } else {
                        Picker("路径匹配方式", selection: $rule.match.pathMode) { ForEach([CaddyProxyMatch.PathMode.prefix, .exact], id: \.self) { Text($0.title).tag($0) } }.arcaneRowSeparators()
                        if rule.match.pathMode != .any {
                            HakoFormTextInput(title: "匹配路径", placeholder: "填写要匹配的请求路径", text: $rule.match.path)
                        }
                    }
                } header: { Text("匹配条件") } footer: {
                    Text(rule.kind == .service ? "可选择已有 App ID 或手动填写 1～128 位字母、数字、下划线及短横线。X-App-Id 精确匹配，优先于路径规则，不限制请求路径。" : "仅未提供 X-App-Id 时参与匹配。目录前缀 /foo 匹配 /foo、/foo/*，不匹配 /foobar。")
                }
                if rule.kind == .service {
                    Section {
                        Toggle("需要 Token 认证", isOn: $rule.requiresToken).arcaneRowSeparators()
                        if rule.requiresToken {
                            HakoConnectionSecretInput(text: tokenBinding, label: "App Token",
                                                      wholeRowFocus: true, copySource: tokenCopySource)
                                .listRowInsets(EdgeInsets()).arcaneRowSeparators()
                            Button(rule.token.isEmpty ? "生成随机 Token" : "重新生成 Token") {
                                tokenBinding.wrappedValue = CaddyProxyToken.generate()
                            }.buttonStyle(.borderless).tint(.blue).arcaneRowSeparators()
                        }
                    } header: { Text("认证") } footer: {
                        Text(rule.requiresToken ? "可手动填写或随机生成 Token。同一 App ID 的认证规则会统一更新；仅保存草稿不会同步，配置应用并重载成功后才更新主应用。批量轮换请使用反向代理页的轮换按钮。" : "此规则公开访问，无需 Token。")
                    }
                }
                Section("上游") {
                    Picker("协议", selection: $rule.upstream.scheme) { Text("HTTP").tag("http"); Text("HTTPS").tag("https") }.arcaneRowSeparators()
                    HakoFormTextInput(title: "IP 或主机名", placeholder: "例如 127.0.0.1", text: $rule.upstream.host)
                    HakoFormTextInput(title: "端口", placeholder: "例如 8080", text: $port, keyboard: .numberPad)
                }
                Section("转发处理") {
                    if rule.kind == .path && rule.match.pathMode != .any && rule.match.path != "/" {
                        Picker("转发路径", selection: $rule.stripPrefix) { Text("保留完整路径").tag(false); Text("移除匹配前缀").tag(true) }.arcaneRowSeparators()
                        Text(pathExample).font(.caption.monospaced()).foregroundStyle(.secondary).arcaneRowSeparators()
                    }
                    Toggle("转发前移除 X-App-Id / X-App-Token", isOn: $rule.removeMatchHeaders).arcaneRowSeparators()
                }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
                Section { Button("删除规则", role: .destructive) { deleting = true }.arcaneRowSeparators() }
            }
            .onChange(of: rule.match.pathMode) { _, mode in if mode == .any { rule.stripPrefix = false } }
            .onChange(of: rule.match.path) { _, path in if path == "/" { rule.stripPrefix = false } }
            .onAppear {
                do { applications = try HakoRouteTokens.shared.definitions() }
                catch { self.error = error.localizedDescription }
            }
            .disabled(saving)
            .alert("删除这条规则？", isPresented: $deleting) { Button("删除", role: .destructive) {
                Task {
                    saving = true; defer { saving = false }
                    do { try await remove() } catch { self.error = error.localizedDescription }
                }
            }; Button("取消", role: .cancel) { } } message: { Text("仅修改草稿，应用后生效。") }
        }
    }
    private func selectApplication(_ appID: String) {
        guard rule.service != appID else { return }
        rule.service = appID
        rule.routeTokenConfirmed = false
        if rule.requiresToken { rule.token = "" }
        error = nil
    }
    private var tokenBinding: Binding<String> {
        Binding(get: { rule.token }, set: {
            rule.token = $0
            if rule.kind == .service { rule.routeTokenConfirmed = true }
        })
    }
    private var pathExample: String {
        let path = rule.match.pathMode == .exact ? rule.match.path : rule.match.path + "/a"
        return path + " → " + rule.forwardedPath(path)
    }
    private var tokenCopySource: String {
        let appID = rule.service.trimmingCharacters(in: .whitespacesAndNewlines)
        return "反向代理 Token · " + (appID.isEmpty ? "未填写 App ID" : appID)
    }
}

private struct CaddyProxyAppIDInput: View {
    private enum Suggestions { case filtered, all }
    @Binding var text: String
    let applications: [HakoRouteApplication]
    @State private var suggestions: Suggestions?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    private var matches: [HakoRouteApplication] {
        suggestions == .all || text.isEmpty ? applications : applications.filter {
            $0.id.localizedCaseInsensitiveContains(text)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("App ID").font(.subheadline).foregroundStyle(.secondary)
                    TextField("选择已有项或手动填写", text: $text, axis: .vertical)
                        .lineLimit(1...5).focused($focused).keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("App ID").submitLabel(.done)
                        .onSubmit { focused = false; suggestions = nil }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 20).padding(.trailing, 8).padding(.vertical, 12)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
                Button {
                    focused = false
                    suggestions = suggestions == .all ? nil : .all
                } label: {
                    Image(systemName: suggestions == nil ? "chevron.down" : "chevron.up")
                        .font(.subheadline).foregroundStyle(suggestions == nil ? Color.secondary : .blue)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless).padding(.trailing, 12)
                .accessibilityLabel("选择已有 App ID")
                .accessibilityValue(suggestions == nil ? "已收起" : "已展开")
            }
            if suggestions != nil {
                Divider().padding(.horizontal, 20)
                if matches.isEmpty {
                    Text("未找到已有项，可直接保存此 App ID。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 12)
                } else {
                    ForEach(matches) { application in
                        Button {
                            text = application.id
                            focused = false; suggestions = nil
                        } label: {
                            HStack {
                                Text(application.id).multilineTextAlignment(.leading)
                                Spacer(minLength: 12)
                                if text == application.id { Image(systemName: "checkmark").foregroundStyle(.blue) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 20).padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.borderless).tint(.primary)
                        if application.id != matches.last?.id { Divider().padding(.horizontal, 20) }
                    }
                }
            }
        }
        .listRowInsets(EdgeInsets()).arcaneRowSeparators()
        .onChange(of: text) { _, _ in if focused { suggestions = .filtered } }
        .onChange(of: focused) { _, value in
            if value { suggestions = .filtered }
            else if suggestions == .filtered { suggestions = nil }
        }
        .onChange(of: enabled) { _, value in if !value { focused = false; suggestions = nil } }
    }
}


struct CaddyProxyPreview: View {
    private enum Mode: String, CaseIterable { case preview = "配置预览", difference = "变更对比" }
    @ObservedObject var data: CaddyProxyData
    var prepare: () async -> Void
    var apply: () -> Void
    @State private var mode = Mode.preview
    @State private var scope = CaddyProxyDocument.PreviewScope.managed
    @ScaledMetric(relativeTo: .caption2) private var lineNumberWidth: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var lineSignWidth: CGFloat = 12

    private var content: String {
        if data.formatting { return "正在使用目标 Caddy 格式化…" }
        if let error = data.previewError { return error }
        guard data.previewReady, let preview = data.preparedPreview else { return "请生成目标 Caddy 的格式化预览。" }
        return preview.content(scope: scope, difference: mode == .difference)
    }
    private var lines: [CaddyProxyDiff.Line] { CaddyProxyDiff.displayLines(content, diff: mode == .difference) }
    private var caption: String {
        if data.formatting { return "正在格式化" }
        if !data.previewReady { return "尚未生成预览" }
        guard mode == .difference else { return scope == .managed ? "Hako 管理区域" : "完整 Caddyfile" }
        let added = lines.filter { $0.kind == .added }.count
        let removed = lines.filter { $0.kind == .removed }.count
        return added == 0 && removed == 0 ? "无配置变更" : "新增 \(added) 行 · 删除 \(removed) 行"
    }

    var body: some View {
        SettingsSheet(title: "Caddyfile") {
            VStack(spacing: 14) {
                if data.formatting { ProgressView("正在使用目标 Caddy 格式化…") }
                if !data.formatting && !data.previewReady {
                    Button("重新生成预览") { Task { await prepare() } }.buttonStyle(HakoActionButtonStyle(primary: false))
                }
                Picker("查看方式", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Text("预览显示 Token 明文；访问日志仍会过滤 Token，允许记录 X-App-Id。")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                if !data.routeUpdateApplications.isEmpty {
                    Text("将同步主应用：" + data.routeUpdateApplications.joined(separator: "、") + "。同一 App ID 在其他网关中的 Token 也会受影响；本次仅写入当前 Caddyfile。")
                        .font(.footnote).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("Caddyfile").font(.caption.weight(.medium))
                                Spacer(minLength: 8)
                                Text(caption).font(.caption2).foregroundStyle(.secondary)
                            }.padding(12)
                            Divider()
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(lines) { line in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(line.number.map(String.init) ?? "")
                                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                            .frame(width: lineNumberWidth, alignment: .trailing).lineLimit(1).accessibilityHidden(true)
                                        if mode == .difference {
                                            Text(line.sign).font(.caption.monospaced()).frame(width: lineSignWidth).accessibilityHidden(true)
                                        }
                                        Text(line.text.isEmpty ? " " : line.text)
                                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 2)
                                    .background(line.kind == .added ? Color.green.opacity(0.12) : line.kind == .removed ? Color.red.opacity(0.12) : Color.clear)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel((line.kind == .added ? "新增：" : line.kind == .removed ? "删除：" : "") + line.text)
                                }
                            }.padding(.vertical, 8)
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }
                Button("校验并应用", action: apply).buttonStyle(HakoActionButtonStyle()).disabled(!data.canApply)
                if data.previewReady && data.preparedPreview?.hasChanges == false {
                    Text("无配置变更，无需应用。预览已由目标 Caddy 格式化。")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding().background(Color(uiColor: .systemGroupedBackground))
            .task { await prepare() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("查看范围", selection: $scope) {
                            ForEach(CaddyProxyDocument.PreviewScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 4) { Text(scope.rawValue); Image(systemName: "chevron.down").font(.caption) }
                            .font(.subheadline).lineLimit(1)
                    }.accessibilityLabel("配置范围：" + scope.rawValue)
                }
            }
        }
    }
}
