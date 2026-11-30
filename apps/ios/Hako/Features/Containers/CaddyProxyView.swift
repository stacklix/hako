import SwiftUI

struct CaddyProxySection: View {
    @ObservedObject var store: ArcaneStore
    @ObservedObject var data: CaddyProxyData
    let agent: String
    let details: ArcaneContainerDetails
    @State private var selectedSite = ""
    @State private var sorting = false
    @State private var ruleDraft: RuleDraft?
    @State private var siteDraft: CaddyProxySite?
    @State private var previewing = false
    @State private var showingPrivacy = false
    @State private var testingMatch = false
    @State private var confirmingApply = false
    @State private var confirmingReload = false
    @State private var applyAfterPreview = false

    private struct RuleDraft: Identifiable {
        let site: String
        let rule: CaddyProxyRule
        var id: String { rule.id }
    }
    private var index: Int? { data.configuration.sites.firstIndex { $0.id == selectedSite } ?? data.configuration.sites.indices.first }
    private var site: CaddyProxySite? { index.map { data.configuration.sites[$0] } }

    var body: some View {
        Group {
            if data.loading { Section { ProgressView("正在读取反向代理配置…") } }
            if let error = data.error { Section { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() } }
            if data.document != nil {
                Section {
                    if let site {
                        Picker(selection: Binding(get: { site.id }, set: { selectedSite = $0; sorting = false })) {
                            ForEach(data.configuration.sites) { entry in Text(entry.name).tag(entry.id) }
                        } label: { Text("当前入口") }
                        .arcaneRowSeparators()
                        Button { siteDraft = site } label: {
                            HStack { VStack(alignment: .leading, spacing: 4) {
                                Text(site.listen).font(.body.monospaced()).foregroundStyle(.primary)
                                Text("修改名称与监听地址").font(.caption).foregroundStyle(.secondary)
                            }; Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                        }.arcaneRowSeparators()
                    } else { Text("添加域名或端口，创建第一个监听入口。").foregroundStyle(.secondary).arcaneRowSeparators() }
                } header: {
                    HStack { Text("监听入口"); Spacer(); Button { siteDraft = .init() } label: { Image(systemName: "plus") }.accessibilityLabel("添加监听入口") }
                }
                .disabled(!data.editable)

                if let site, let index {
                    Section {
                        Label("Service 优先 → 无 Service 时匹配路径", systemImage: "arrow.triangle.branch").font(.subheadline).arcaneRowSeparators()
                        Text("Service 未知、规则停用或认证失败，直接返回 401，不回退到其他规则。").font(.caption).foregroundStyle(.secondary).arcaneRowSeparators()
                    }
                    rulesSection(.service, site: site, index: index)
                    rulesSection(.path, site: site, index: index)
                    Section("默认行为") {
                        LabeledContent("未匹配 / 认证失败", value: "401 Unauthorized").arcaneRowSeparators()
                    }
                }
                Section {
                    Button { showingPrivacy = true } label: {
                        HStack { VStack(alignment: .leading, spacing: 4) { Text("访问日志与 Header 保护"); Text("记录 X-Service · Token 始终过滤").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                    }.arcaneRowSeparators()
                    if data.dirty { Text("有未应用更改").font(.caption).foregroundStyle(.orange).arcaneRowSeparators() }
                    if let message = data.message { Text(message).font(.footnote).textSelection(.enabled).arcaneRowSeparators() }
                    HStack(spacing: 12) {
                        Button("测试匹配") { testingMatch = true }.buttonStyle(HakoActionButtonStyle(primary: false))
                        Button { previewing = true } label: {
                            if data.applying { ProgressView().frame(maxWidth: .infinity) }
                            else { Text("预览并应用").frame(maxWidth: .infinity) }
                        }.buttonStyle(HakoActionButtonStyle())
                            .disabled(!data.editable)
                    }.arcaneRowSeparators()
                } footer: { Text("Caddyfile 是唯一配置来源。只更新 Hako 管理区域，保留其他手写内容。Token 值不会进入 Hako 日志。X-Service 允许记录。") }
            }
            Section {
                Button("重新读取配置") { confirmingReload = true }.disabled(data.applying || data.loading).arcaneRowSeparators()
            }
        }
        .sheet(item: $siteDraft) { draft in
            CaddyProxySiteSheet(initial: draft, existing: data.configuration.sites) { value in
                if let i = data.configuration.sites.firstIndex(where: { $0.id == value.id }) { data.configuration.sites[i] = value }
                else { data.configuration.sites.append(value) }
                selectedSite = value.id; siteDraft = nil
            } remove: {
                data.configuration.sites.removeAll { $0.id == draft.id }; siteDraft = nil
            }
        }
        .sheet(item: $ruleDraft) { draft in
            CaddyProxyRuleSheet(initial: draft.rule, existing: data.configuration.sites.first { $0.id == draft.site }?.rules ?? []) { value in
                guard let i = data.configuration.sites.firstIndex(where: { $0.id == draft.site }) else { return }
                if let r = data.configuration.sites[i].rules.firstIndex(where: { $0.id == value.id }) { data.configuration.sites[i].rules[r] = value }
                else { data.configuration.sites[i].rules.append(value) }
                ruleDraft = nil
            } remove: {
                if let i = data.configuration.sites.firstIndex(where: { $0.id == draft.site }) { data.configuration.sites[i].rules.removeAll { $0.id == draft.rule.id } }
                ruleDraft = nil
            }
        }
        .sheet(isPresented: $previewing, onDismiss: { if applyAfterPreview { applyAfterPreview = false; confirmingApply = true } }) {
            CaddyProxyPreview(data: data) { applyAfterPreview = true; previewing = false }
        }
        .sheet(isPresented: $testingMatch) { if let site { CaddyProxyMatchTest(site: site) } }
        .sheet(isPresented: $showingPrivacy) {
            SettingsSheet(title: "日志与 Header 保护") {
                Form {
                    Section { Text("所有入口、规则及默认 401 的访问日志均强制过滤以下 Header，无法关闭。").font(.footnote) }
                    Section("请求 Header") { ForEach(data.configuration.protectedRequestHeaders, id: \.self) { Text($0).font(.body.monospaced()).arcaneRowSeparators() } }
                    Section { LabeledContent("X-Service", value: "允许记录").arcaneRowSeparators() }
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
        .alert("检查并应用配置？", isPresented: $confirmingApply) {
            Button("应用") { Task { await data.apply(store: store, agent: agent, details: details) } }
            Button("取消", role: .cancel) { }
        } message: { Text("Agent：\(agent)\n项目：\(details.project ?? "未知")\n文件：Caddyfile\n将检查外部修改，校验完整配置，然后备份、写入并重载。不会重启或停止容器。") }
        .alert("重新读取服务器配置？", isPresented: $confirmingReload) {
            Button("重新读取", role: data.dirty ? .destructive : nil) {
                Task { do { await data.load(client: try store.client(), agent: agent, details: details, discard: true) } catch { } }
            }
            Button("取消", role: .cancel) { }
        } message: { Text(data.dirty ? "这会丢弃当前未应用草稿。" : "若此前应用结果未确认，还需核对 Caddy 的实际运行状态。") }
    }

    private func rulesSection(_ kind: CaddyProxyRule.Kind, site: CaddyProxySite, index: Int) -> some View {
        let rules = site.rules.filter { $0.kind == kind }
        return Section {
            if rules.isEmpty { Text(kind == .service ? "尚无 Service 规则。" : "尚无路径规则。").font(.subheadline).foregroundStyle(.secondary).arcaneRowSeparators() }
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
                Text(kind == .service ? "Service 规则 · X-Service" : "路径规则 · 无 X-Service 时")
                Spacer()
                if kind == .path && rules.count > 1 { Button(sorting ? "完成" : "排序") { sorting.toggle() } }
                Button { ruleDraft = .init(site: site.id, rule: .new(kind)) } label: { Image(systemName: "plus") }.accessibilityLabel("添加" + kind.title)
            }
        } footer: {
            if kind == .path { Text(sorting ? "拖动把手调整路径规则优先级。" : "按顺序选择第一条命中的路径，再检查 Token；认证失败不继续匹配。") }
        }
        .disabled(!data.editable).environment(\.editMode, .constant(sorting && kind == .path ? .active : .inactive))
    }

    private func ruleRow(_ rule: CaddyProxyRule, number: Int, site: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if sorting && rule.kind == .path { Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Button { ruleDraft = .init(site: site, rule: rule) } label: {
                    HStack { Text(rule.name).font(.subheadline.weight(.semibold)).foregroundStyle(rule.enabled ? .primary : .secondary); Spacer(); if !rule.enabled { Text("已停用").font(.caption).foregroundStyle(.secondary) }; Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                }.buttonStyle(.borderless)
                if !sorting || rule.kind == .service {
                    Toggle("启用 \(rule.name)", isOn: Binding(get: { rule.enabled }, set: { enabled in
                        guard let s = data.configuration.sites.firstIndex(where: { $0.id == site }), let r = data.configuration.sites[s].rules.firstIndex(where: { $0.id == rule.id }) else { return }
                        data.configuration.sites[s].rules[r].enabled = enabled
                    })).labelsHidden().fixedSize()
                }
            }
            Button { ruleDraft = .init(site: site, rule: rule) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    detail(rule.kind == .service ? "Service" : "路径") {
                        HStack(spacing: 8) {
                            Text(rule.kind == .service ? rule.service : rule.match.pathMode == .any ? "所有路径" : rule.match.path).font(.subheadline.monospaced())
                            if rule.kind == .path { Text(rule.match.pathMode.title).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    detail("转发到") { Text(rule.upstream.address).font(.subheadline.monospaced()) }
                    detail("认证") { Text(rule.requiresToken ? "需要 Token · 已设置" : "无需 Token · 公开访问").font(.caption).foregroundStyle(.secondary) }
                    if rule.kind == .path { detail("传路径") { Text(rule.stripPrefix ? "移除匹配前缀" : "保留完整路径").font(.caption).foregroundStyle(.secondary) } }
                }.foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.borderless)
        }
    }
    private func detail<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) { Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 42, alignment: .leading); content(); Spacer(minLength: 0) }
    }
}

private struct CaddyProxySiteSheet: View {
    let initial: CaddyProxySite
    let existing: [CaddyProxySite]
    let save: (CaddyProxySite) -> Void
    let remove: () -> Void
    @State private var draft: CaddyProxySite
    @State private var error: String?
    @State private var deleting = false
    init(initial: CaddyProxySite, existing: [CaddyProxySite], save: @escaping (CaddyProxySite) -> Void, remove: @escaping () -> Void) {
        self.initial = initial; self.existing = existing; self.save = save; self.remove = remove; _draft = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: "监听入口", hasChanges: draft != initial, onSave: {
            do {
                _ = try CaddyProxyConfiguration(sites: existing.filter { $0.id != draft.id } + [draft]).validated(); save(draft)
            } catch { self.error = error.localizedDescription }
        }) {
            Form {
                Section {
                    CaddyProxyField("入口名称") { TextField("例如 我的 API", text: $draft.name) }
                    CaddyProxyField("监听地址") { TextField("例如 api.example.com 或 :8080", text: $draft.listen).textInputAutocapitalization(.never).autocorrectionDisabled() }
                } footer: { Text("支持域名或端口。域名需先解析到服务器，并开放对应端口。") }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
                if existing.contains(where: { $0.id == draft.id }) {
                    Section { Button("删除监听入口", role: .destructive) { deleting = true } }
                }
            }
            .alert("删除此入口及其规则？", isPresented: $deleting) { Button("删除", role: .destructive, action: remove); Button("取消", role: .cancel) { } } message: { Text("仅修改草稿，应用后才会从 Caddyfile 移除。") }
        }
    }
}

private struct CaddyProxyRuleSheet: View {
    let initial: CaddyProxyRule
    let existing: [CaddyProxyRule]
    let save: (CaddyProxyRule) -> Void
    let remove: () -> Void
    @State private var rule: CaddyProxyRule
    @State private var showSecrets = false
    @State private var error: String?
    @State private var deleting = false
    init(initial: CaddyProxyRule, existing: [CaddyProxyRule], save: @escaping (CaddyProxyRule) -> Void, remove: @escaping () -> Void) {
        self.initial = initial; self.existing = existing; self.save = save; self.remove = remove; _rule = State(initialValue: initial)
    }
    var body: some View {
        SettingsSheet(title: "编辑规则", hasChanges: rule != initial, onSave: {
            do {
                _ = try CaddyProxyConfiguration(sites: [.init(name: "规则校验", listen: ":6000", rules: existing.filter { $0.id != rule.id } + [rule])]).validated()
                save(rule)
            } catch { self.error = error.localizedDescription }
        }) {
            Form {
                Section {
                    CaddyProxyField("规则名称") { TextField("规则名称", text: $rule.name) }
                    Toggle("启用规则", isOn: $rule.enabled).arcaneRowSeparators()
                }
                Section {
                    if rule.kind == .service {
                        CaddyProxyField("Service 值") { TextField("例如 qinglong", text: $rule.service).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    } else {
                        Picker("路径匹配方式", selection: $rule.match.pathMode) { ForEach(CaddyProxyMatch.PathMode.allCases, id: \.self) { Text($0.title).tag($0) } }.arcaneRowSeparators()
                        if rule.match.pathMode != .any {
                            CaddyProxyField("匹配路径") { TextField("例如 /chore", text: $rule.match.path).textInputAutocapitalization(.never).autocorrectionDisabled() }
                        }
                    }
                } header: { Text("匹配条件") } footer: {
                    Text(rule.kind == .service ? "X-Service 精确匹配，优先于路径规则，不限制请求路径。" : "仅未提供 X-Service 时参与匹配。目录前缀 /foo 匹配 /foo、/foo/*，不匹配 /foobar。")
                }
                Section {
                    Toggle("需要 Token 认证", isOn: $rule.requiresToken).arcaneRowSeparators()
                    if rule.requiresToken {
                        CaddyProxyField("Token 值") {
                            if showSecrets { TextField("直接填写 Token", text: $rule.token).textInputAutocapitalization(.never).autocorrectionDisabled() }
                            else { SecureField("直接填写 Token", text: $rule.token).textInputAutocapitalization(.never).autocorrectionDisabled() }
                        }
                        Toggle("显示 Token", isOn: $showSecrets).arcaneRowSeparators()
                    }
                } header: { Text("认证") } footer: {
                    Text(rule.requiresToken ? "直接写入 Caddyfile，不使用环境变量。请求需携带 X-App-Token，Token 为空时不能保存。" : "此规则公开访问，无需 Token。")
                }
                Section("上游") {
                    Picker("协议", selection: $rule.upstream.scheme) { Text("HTTP").tag("http"); Text("HTTPS").tag("https") }.arcaneRowSeparators()
                    CaddyProxyField("IP 或主机名") { TextField("例如 127.0.0.1", text: $rule.upstream.host).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    CaddyProxyField("端口") { TextField("端口", value: $rule.upstream.port, format: .number.grouping(.never)).keyboardType(.numberPad) }
                }
                Section("转发处理") {
                    if rule.kind == .path && rule.match.pathMode != .any && rule.match.path != "/" {
                        Picker("转发路径", selection: $rule.stripPrefix) { Text("保留完整路径").tag(false); Text("移除匹配前缀").tag(true) }.arcaneRowSeparators()
                        Text(pathExample).font(.caption.monospaced()).foregroundStyle(.secondary).arcaneRowSeparators()
                    }
                    Toggle("转发前移除 X-Service / X-App-Token", isOn: $rule.removeMatchHeaders).arcaneRowSeparators()
                }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
                Section { Button("删除规则", role: .destructive) { deleting = true }.arcaneRowSeparators() }
            }
            .onChange(of: rule.match.pathMode) { _, mode in if mode == .any { rule.stripPrefix = false } }
            .onChange(of: rule.match.path) { _, path in if path == "/" { rule.stripPrefix = false } }
            .alert("删除这条规则？", isPresented: $deleting) { Button("删除", role: .destructive, action: remove); Button("取消", role: .cancel) { } } message: { Text("仅修改草稿，应用后生效。") }
        }
    }
    private var pathExample: String {
        let path = rule.match.pathMode == .exact ? rule.match.path : rule.match.path + "/a"
        return path + " → " + rule.forwardedPath(path)
    }
}


private struct CaddyProxyField<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { Text(title).font(.subheadline).foregroundStyle(.secondary); content.accessibilityLabel(title) }
            .frame(maxWidth: .infinity, alignment: .leading).arcaneRowSeparators()
    }
}

private struct CaddyProxyPreview: View {
    @ObservedObject var data: CaddyProxyData
    var apply: () -> Void
    @State private var mode = "Caddyfile"
    @State private var scope = CaddyProxyDocument.PreviewScope.managed
    private var content: String {
        guard let document = data.document else { return "配置尚未读取。" }
        do {
            let next = try document.preview(data.configuration, scope: scope)
            if mode == "变更差异" {
                let previous = try document.preview(document.configuration, scope: scope)
                if previous == next && data.dirty { return "生成配置未变，结构化元数据有修改。请展开下方元数据差异核对。" }
                return CaddyProxyDiff.text(old: previous, new: next)
            }
            return next
        } catch { return (error as? CaddyProxyError)?.message ?? "无法生成配置预览。" }
    }
    var body: some View {
        SettingsSheet(title: "配置预览") {
            VStack(spacing: 12) {
                Picker("配置范围", selection: $scope) { ForEach(CaddyProxyDocument.PreviewScope.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Picker("预览方式", selection: $mode) { ForEach(["Caddyfile", "变更差异"], id: \.self) { Text($0) } }.pickerStyle(.segmented)
                Text("此处显示 Token 真实值，仅用于核对；访问日志过滤 Token，允许记录 X-Service。").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text(content).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        DisclosureGroup(mode == "变更差异" ? "结构化元数据差异" : "结构化元数据") {
                            Text(metadata).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                        }.font(.subheadline)
                    }
                }
                Button("校验并应用", action: apply).buttonStyle(HakoActionButtonStyle()).disabled(!data.editable || !data.dirty)
            }.padding()
        }
    }
    private var metadata: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let next = try? encoder.encode(data.configuration) else { return "无法生成结构化元数据。" }
        let value = String(decoding: next, as: UTF8.self)
        if mode == "变更差异", let document = data.document, let previous = try? encoder.encode(document.configuration) {
            return CaddyProxyDiff.text(old: String(decoding: previous, as: UTF8.self), new: value)
        }
        return value
    }
}
