import SwiftUI
import UIKit

@MainActor
struct LanguageModelSettingsSheet: View {
    @State private var profiles = LanguageModelProfiles()
    @State private var editing: LanguageModelProfile?
    @State private var loadFailed = false
    @State private var error: String?

    var body: some View {
        SettingsSheet(title: "大模型") {
            Form {
                if let active = profiles.active {
                    Section {
                        if profiles.entries.count > 1 {
                            Picker("默认模型", selection: Binding(get: { active.id }, set: select)) {
                                ForEach(profiles.entries) { profile in Text(profile.name + " · " + profile.configuration.selectionSummary).tag(profile.id) }
                            }
                            .pickerStyle(.menu)
                        } else {
                            LabeledContent("默认模型", value: active.name)
                        }
                    } footer: {
                        Text("子应用默认使用这里的模型，也可单独选择同一接口下的其他模型。服务商、接口和 Token 统一在此管理。切换服务配置后，子应用沿用新的默认模型。")
                    }
                }
                Section("模型配置") {
                    ForEach(profiles.entries) { profile in
                        Button { editing = profile } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(profile.name).foregroundStyle(.primary)
                                    Text(profile.configuration.selectionSummary)
                                        .font(.footnote).foregroundStyle(.secondary)
                                    if let image = profile.configuration.generationModel {
                                        Label(image, systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                    Button { editing = LanguageModelProfile() } label: {
                        Label("添加模型", systemImage: "plus")
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
            }
            .disabled(loadFailed)
        }
        .onAppear(perform: load)
        .sheet(item: $editing, onDismiss: load) { profile in
            LanguageModelProfileEditor(profile: profile, existing: profiles.entries.contains { $0.id == profile.id })
        }
        .alert("大模型配置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func load() {
        do { profiles = try LanguageModelProfiles.load(); loadFailed = false }
        catch { loadFailed = true; self.error = error.localizedDescription }
    }

    private func select(_ id: UUID) {
        guard id != profiles.active?.id else { return }
        do { profiles = try LanguageModelProfiles.update { try $0.select(id) } }
        catch { self.error = error.localizedDescription }
    }
}

@MainActor
private struct LanguageModelProfileEditor: View {
    private struct ConnectionCheck: Identifiable {
        let id: String
        var failure: String? = nil
        var skipped = false
        var preview: UIImage? = nil
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let original: LanguageModelProfile
    let existing: Bool
    @State private var draft: LanguageModelProfile
    @State private var customName = ""
    @State private var testStatus: String?
    private var testing: Bool { testStatus != nil }
    @State private var checks: [ConnectionCheck] = []
    @State private var error: String?
    @State private var confirmsClear = false
    @State private var showsToken = false
    @State private var tokenFocused = false
    @State private var models = [String]()
    @State private var loadingModels = false
    @State private var listError: String?
    @State private var refresh = 0
    @State private var selection: ModelSelection?
    @State private var confirmTest = false

    private struct Discovery: Equatable {
        let format: LanguageModelFormat
        let url: String
        let token: String
        let refresh: Int
    }

    private var discovery: Discovery {
        let config = draft.configuration
        return Discovery(format: config.format, url: config.baseURL, token: config.token, refresh: refresh)
    }

    init(profile: LanguageModelProfile, existing: Bool) {
        self.existing = existing
        var initial = profile
        if !existing && initial.configuration.model.isEmpty, let preset = LanguageModelPreset.all.first {
            preset.configure(&initial.configuration)
            initial.name = preset.title
        }
        original = existing ? profile : initial
        _draft = State(initialValue: initial)
    }

    private var validConfiguration: Bool { (try? draft.configuration.endpoint()) != nil }
    private var preset: LanguageModelPreset? { LanguageModelPreset.matching(draft.configuration) }
    private var provider: LanguageModelProvider? { LanguageModelProvider.matching(draft.configuration) }
    private var providerSelection: Binding<String> {
        Binding(get: { provider?.rawValue ?? "custom" }, set: { id in
            if let next = LanguageModelPreset.all.first(where: { $0.provider.rawValue == id }) { choose(next) }
            else { useCustomInterface() }
        })
    }

    var body: some View {
        SettingsSheet(title: existing ? "编辑模型" : "添加模型", hasChanges: draft != original, isBusy: testing,
                      saveEnabled: validConfiguration && !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      onSave: save) {
            Form {
                connectionSettings
                    .disabled(testing)
                modelSettings
                    .disabled(testing)
                Section {
                    connectionTest
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .task(id: discovery) { await loadModels() }
            .sheet(item: $selection) { role in
                ModelSelectionSheet(role: role, models: $models, loading: $loadingModels, listError: $listError,
                    current: role == .chat ? draft.configuration.model : draft.configuration.imageModel ?? "",
                    suggested: role == .chat ? LanguageModelPreset.all.filter { $0.provider == provider }
                        .flatMap { [$0.model] + [$0.fastModel].compactMap { $0 } } : []) { id in
                    if role == .image { draft.configuration.imageModel = id.isEmpty ? nil : id }
                    else { chooseChat(id) }
                    selection = nil
                }
            }
            .onChange(of: draft.configuration.format) { old, new in
                if draft.configuration.baseURL == old.defaultURL { draft.configuration.baseURL = new.defaultURL }
            }
            .onChange(of: draft.configuration.baseURL) { old, new in
                if URL(string: old)?.host != URL(string: new)?.host { draft.configuration.token = "" }
                draft.configuration.imageModel = nil
            }
            .onChange(of: draft.configuration) { old, new in
                var previous = old, current = new
                previous.modelContextWindows = nil; current.modelContextWindows = nil
                if previous != current { checks = [] }
                if !draft.configuration.supportsImageAPI { draft.configuration.imageModel = nil }
            }
        }
        .hakoDeleteConfirmation(Text("删除这项模型配置？"), isPresented: $confirmsClear, disabled: testing, confirm: clear)
        .onChange(of: scenePhase) { _, phase in if phase != .active { showsToken = false } }
        .alert("大模型配置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func choose(_ preset: LanguageModelPreset) {
        if provider == nil { customName = draft.name }
        if self.preset?.id != preset.id { draft.configuration.contextWindow = nil }
        preset.configure(&draft.configuration)
        draft.name = original.configuration.presetID == preset.id ? original.name : preset.title
    }

    private func useCustomInterface() {
        guard provider != nil else { return }
        draft.name = customName
        draft.configuration.presetID = nil
        draft.configuration.speed = nil
        draft.configuration.reasoningEffort = nil
    }

    private var connectionTest: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if existing {
                    Button("删除模型配置", role: .destructive) { confirmsClear = true }
                        .buttonStyle(HakoActionButtonStyle(destructive: true))
                }
                Button(testStatus ?? "测试连接") {
                    if draft.configuration.generationModel != nil {
                        confirmTest = true
                    } else {
                        Task { await testConnection() }
                    }
                }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled(testing || !validConfiguration)
                    .alert("测试连接？", isPresented: $confirmTest) {
                        Button("取消", role: .cancel) {}
                        Button("开始测试") { Task { await testConnection() } }
                    } message: {
                        if let model = draft.configuration.generationModel {
                            Text("将测试对话模型，并使用 \(model) 生成一张低质量的 1024 × 1024 测试图，可能产生费用。测试不会保存配置。")
                        }
                    }
            }.disabled(testing)
            if !checks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(checks) { check in
                        checkRow(check)
                        if let preview = check.preview {
                            Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("生图测试预览")
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func checkRow(_ check: ConnectionCheck) -> some View {
        let passed = check.failure == nil
        let statusColor = check.skipped ? HakoStyle.muted : passed ? HakoStyle.adaptive(0x18743b, 0x5cdb83) : HakoStyle.adaptive(0xa52b38, 0xff9da8)
        return VStack(alignment: .leading, spacing: 3) {
            LabeledContent {
                Label(check.skipped ? "不支持" : passed ? "通过" : "失败", systemImage: check.skipped ? "minus.circle" : passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(statusColor)
            } label: {
                Text(check.id).font(.subheadline)
            }
            if let failure = check.failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var connectionSettings: some View {
        Section {
            Picker("服务商", selection: providerSelection) {
                ForEach(LanguageModelProvider.allCases) { provider in Text(provider.title).tag(provider.rawValue) }
                Text("自定义接口").tag("custom")
            }.pickerStyle(.menu)
            if let provider, provider.endpoints.count > 1 {
                Picker("服务区域", selection: Binding(get: { draft.configuration.baseURL }, set: { url in
                    if draft.configuration.baseURL != url { draft.configuration.token = "" }
                    draft.configuration.baseURL = url
                })) {
                    ForEach(provider.endpoints, id: \.url) { endpoint in Text(endpoint.title).tag(endpoint.url) }
                }.pickerStyle(.menu)
            }
            tokenInput
        } header: {
            Text("服务商配置")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if let provider { Text("官方接口已配置。" + provider.credentialHint) }
                Text("Token 保存在系统钥匙串，并可通过 iCloud 钥匙串同步。使用助手时，消息、图片和完成任务所需的数据会发送给所选服务商。")
            }
        }
    }

    private var tokenInput: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("API Token").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle()).onTapGesture { if !testing { tokenFocused = true } }
                Button { showsToken.toggle() } label: {
                    Image(systemName: showsToken ? "eye" : "eye.slash")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(showsToken ? "隐藏 API Token" : "显示 API Token")
                .accessibilityValue(showsToken ? "已显示" : "已隐藏")
            }
            HakoSecureTextEditor(text: $draft.configuration.token, isSecure: !showsToken,
                                 label: "API Token", isFocused: $tokenFocused)
                .frame(minHeight: 88, alignment: .topLeading)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { if !testing { tokenFocused = true } })
                .privacySensitive()
                .overlay(alignment: .topLeading) {
                    if draft.configuration.token.isEmpty {
                        Text("输入 API Token").font(.body.monospaced())
                            .foregroundStyle(.tertiary).padding(.top, 8)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }

    @ViewBuilder private var modelParameters: some View {
        if let preset {
            if preset.speeds.count > 1 {
                Picker("速度", selection: Binding(get: { draft.configuration.speed ?? .standard }, set: { draft.configuration.speed = $0 })) {
                    ForEach(preset.speeds) { speed in Text(speed.title).tag(speed) }
                }.pickerStyle(.menu)
            } else { LabeledContent("速度", value: "标准（无独立加速档）") }
            if !preset.efforts.isEmpty {
                Picker("推理强度", selection: Binding(get: { draft.configuration.reasoningEffort ?? "" }, set: {
                    draft.configuration.reasoningEffort = $0.isEmpty ? nil : $0
                })) {
                    Text("服务商默认").tag("")
                    ForEach(preset.efforts, id: \.self) { Text(LanguageModelPreset.effortTitle($0)).tag($0) }
                }.pickerStyle(.menu)
            } else { LabeledContent("推理强度", value: "由模型自动控制") }
        } else {
            LabeledContent("速度", value: "服务商默认")
            LabeledContent("推理强度", value: "服务商默认")
        }
    }

    @ViewBuilder private var modelSettings: some View {
        Section {
            if provider == nil {
                HakoFormTextInput(title: "配置名称", placeholder: "例如工作模型", text: $draft.name)
                Picker("API 格式", selection: $draft.configuration.format) {
                    ForEach(LanguageModelFormat.allCases) { format in Text(format.title).tag(format) }
                }.pickerStyle(.menu)
                HakoFormTextInput(title: "API Base URL", placeholder: "服务商提供的 HTTPS 地址",
                                  text: $draft.configuration.baseURL, keyboard: .URL)
                modelRow(.chat, value: draft.configuration.model)
            } else {
                modelRow(.chat, value: preset?.title ?? draft.configuration.model, title: "模型")
                modelParameters
            }
            Picker("上下文窗口", selection: $draft.configuration.contextWindow) {
                Text(draft.configuration.reportedContextWindow.map { "自动 · \($0.formatted()) tokens" } ?? "自动（接口未提供）").tag(Int?.none)
                if let capacity = draft.configuration.contextWindow,
                   ![16, 32, 64, 128, 200, 256, 512, 1000].map({ $0 * 1000 }).contains(capacity) {
                    Text("手动 · \(capacity.formatted()) tokens").tag(Optional(capacity))
                }
                ForEach([16, 32, 64, 128, 200, 256, 512, 1000], id: \.self) { size in
                    Text("\(size)K tokens").tag(Optional(size * 1000))
                }
            }.hakoFormRow()
            if draft.configuration.supportsImageAPI {
                modelRow(.image, value: draft.configuration.generationModel ?? "")
            }
            Button { refresh += 1 } label: {
                HStack {
                    if loadingModels { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(loadingModels ? "正在获取模型…" : "刷新模型列表")
                    Spacer()
                    if !models.isEmpty { Text("\(models.count) 个").foregroundStyle(.secondary) }
                }
            }.disabled(loadingModels || (try? draft.configuration.serviceRoot()) == nil)
            .hakoFormRow()
        } header: {
            Text("模型配置")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if let listError { Text(listError) }
                Text("默认读取接口返回的上下文容量，也可手动指定。接口未提供时使用功能自身的默认预算。此设置仅用于本地上下文管理，不会改变模型或账号的容量限制。")
                Text("填写地址和 Token 后自动查询。可搜索或手动输入模型 ID。列表仅供选择，实际权限以测试结果为准。")
                if let preset {
                    Text("快速档可能额外收费或消耗更多额度；推理越高，等待和用量通常越大。")
                    if !preset.images { Text("此模型不支持图片，可选择 DeepSeek Flash 处理图片。") }
                } else { Text("此模型使用服务商默认速度和推理参数。") }
                if draft.configuration.supportsImageAPI {
                    Text("生图模型可留空。选定后，「测试连接」会一并测试图片生成，可能产生费用。")
                }
            }
        }
    }

    private func modelRow(_ role: ModelSelection, value: String, title: String? = nil) -> some View {
        Button {
            tokenFocused = false
            selection = role
        } label: {
            HStack {
                Text(title ?? role.rawValue)
                Spacer()
                Text(value.isEmpty ? (role == .chat ? "请选择" : "未启用") : value)
                    .foregroundStyle(value.isEmpty ? Color.secondary : Color.primary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.primary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).hakoFormRow()
    }

    private func chooseChat(_ id: String) {
        guard id != draft.configuration.model else { return }
        draft.configuration.selectModel(id)
        if let provider {
            draft.name = original.configuration.presetID == draft.configuration.presetID ? original.name :
                preset?.title ?? provider.title + " " + draft.configuration.model
        }
    }

    private func loadModels() async {
        let key = discovery
        let config = draft.configuration
        models = []
        listError = nil
        loadingModels = (try? config.serviceRoot()) != nil
        guard loadingModels else { return }
        defer { if key == discovery && !Task.isCancelled { loadingModels = false } }
        do {
            try await Task.sleep(for: .milliseconds(700))
            guard key == discovery else { return }
            let result = try await LanguageModelMedia(configuration: config).models()
            guard !Task.isCancelled, key == discovery else { return }
            models = result.map(\.id)
            draft.configuration.recordModels(result)
            if result.isEmpty { listError = "服务商未列出模型，可手动填写。" }
        } catch {
            guard !Task.isCancelled, key == discovery else { return }
            listError = "无法获取模型列表。\(error.localizedDescription)"
        }
    }

    private func save() {
        do {
            try LanguageModelProfiles.update { profiles in
                var profile = draft
                if let provider {
                    // Provider model names are read-only, so resolve collisions here.
                    let title = preset?.title ?? provider.title + " " + profile.configuration.model
                    var suffix = 2
                    while profiles.entries.contains(where: {
                        $0.id != profile.id && $0.name.caseInsensitiveCompare(profile.name) == .orderedSame
                    }) {
                        profile.name = "\(title) (\(suffix))"
                        suffix += 1
                    }
                }
                try profiles.upsert(profile)
            }
            dismiss()
        }
        catch { self.error = error.localizedDescription }
    }

    private func clear() {
        do { try LanguageModelProfiles.update { $0.remove(draft.id) }; dismiss() }
        catch { self.error = error.localizedDescription }
    }

    @MainActor
    private func testConnection() async {
        guard !testing else { return }
        tokenFocused = false
        let configuration = draft.configuration
        testStatus = "正在测试…"
        checks = []
        defer { testStatus = nil }
        await testChat(configuration)
        guard configuration.generationModel != nil, !Task.isCancelled else { return }

        testStatus = "正在生成测试图…"
        do {
            let data = try await LanguageModelMedia(configuration: configuration)
                .generate(prompt: "A small blue paper boat on white, minimal flat illustration.", test: true)
            guard let image = UIImage(data: data) else { throw LanguageModelError.unreadable }
            checks.append(.init(id: "图片生成", preview: image))
        } catch {
            checks.append(.init(id: "图片生成", failure: error.localizedDescription))
        }
    }

    private func testChat(_ configuration: LanguageModelConfiguration) async {
        let client = LanguageModelClient(configuration: configuration)
        let probe = LanguageModelTool(name: "hako_probe", description: "Checks whether the app can receive a tool call.",
                                      properties: ["value": ["type": "string", "description": "The text to echo."]], required: ["value"])
        let image = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        }.jpegData(compressionQuality: 0.8)
        do {
            let reply = try await client.complete(system: "You are performing a connection test.", messages: [client.userMessage("Reply OK.")])
            guard !reply.text.isEmpty else { throw LanguageModelError.unreadable }
            checks.append(.init(id: "文本"))
        } catch {
            checks.append(.init(id: "文本", failure: error.localizedDescription))
            return
        }
        do {
            let message = client.userMessage("Call hako_probe with value set to 'ping'. Return the tool call to the app.")
            let reply = try await client.complete(system: "You are performing a tool call test.", messages: [message], tools: [probe])
            let supported = reply.calls.contains { $0.name == probe.name && $0.arguments?["value"] as? String == "ping" }
            checks.append(.init(id: "工具调用", failure: supported ? nil : "未收到有效调用"))
        } catch { checks.append(.init(id: "工具调用", failure: error.localizedDescription)) }
        if LanguageModelPreset.matching(configuration)?.images == false {
            checks.append(.init(id: "图片识别", skipped: true))
        } else if let image {
            do {
                let message = client.userMessage("Name the color in the image. Answer with one English word.", images: [image])
                let reply = try await client.complete(system: "You are performing a vision test.", messages: [message])
                let word = reply.text.lowercased().split(whereSeparator: { !$0.isLetter })
                checks.append(.init(id: "图片识别", failure: word.contains("red") ? nil : "未识别测试图颜色"))
            } catch { checks.append(.init(id: "图片识别", failure: error.localizedDescription)) }
        }
    }
}

@MainActor
struct LanguageModelSelectionSheet: View {
    let scope: LanguageModelScope
    var allowsImages = false
    @Environment(\.dismiss) private var dismiss
    @State private var profiles = LanguageModelProfiles()
    @State private var model: String?
    @State private var imageModel: String?
    @State private var originalModel: String?
    @State private var originalImageModel: String?
    @State private var loaded = false
    @State private var models: [String] = []
    @State private var discovered: [LanguageModelInfo]?
    @State private var loadingModels = false
    @State private var listError: String?
    @State private var error: String?
    @State private var selection: ModelSelection?
    private var changed: Bool {
        if model != originalModel || imageModel != originalImageModel { return true }
        guard let discovered, var configuration = profiles.active?.configuration else { return false }
        let previous = configuration.modelContextWindows
        configuration.recordModels(discovered)
        return previous != configuration.modelContextWindows
    }

    var body: some View {
        SettingsSheet(title: "模型", hasChanges: changed, saveEnabled: loaded && profiles.active != nil && changed, onSave: save) {
            Form {
                if let profile = profiles.active {
                    Section {
                        LabeledContent("服务商", value: LanguageModelProvider.matching(profile.configuration)?.title ?? "主应用自定义接口").hakoFormRow()
                        LabeledContent("主应用默认模型", value: profile.configuration.model).hakoFormRow()
                    } footer: {
                        Text("服务商、接口和 Token 由主应用管理，这里只选择当前子应用使用的模型。")
                    }
                    Section {
                        Toggle("沿用主应用默认模型", isOn: Binding(get: { model == nil }, set: {
                            model = $0 ? nil : profile.configuration.model
                        })).hakoFormRow()
                        if let model {
                            choice("模型", value: model, role: .chat)
                        }
                        LabeledContent("上下文窗口", value: selectedContextWindow.map { "\($0.formatted()) tokens" } ?? "接口未提供").hakoFormRow()
                    } footer: {
                        Text("仅影响当前子应用，其他子应用和主应用默认模型保持各自的选择。切换模型后的新请求使用所选模型。")
                    }
                    if allowsImages, profile.configuration.supportsImageAPI {
                        Section("生图模型") {
                            Toggle("沿用主应用生图模型", isOn: Binding(get: { imageModel == nil }, set: {
                                imageModel = $0 ? nil : profile.configuration.generationModel ?? ""
                            })).hakoFormRow()
                            if let imageModel {
                                choice("生图模型", value: imageModel.isEmpty ? "未启用" : imageModel, role: .image)
                            } else {
                                LabeledContent("当前生图模型", value: profile.configuration.generationModel ?? "未启用").hakoFormRow()
                            }
                        }
                    }
                    Section {
                        Button { Task { await loadModels() } } label: {
                            HStack {
                                if loadingModels { ProgressView().controlSize(.small) }
                                Label("刷新模型列表", systemImage: "arrow.clockwise")
                            }
                        }.disabled(loadingModels).hakoFormRow()
                        if let listError { Text(listError).font(.footnote).foregroundStyle(.secondary).hakoFormRow() }
                    } footer: {
                        Text("模型列表来自主应用配置的接口。实际可用模型和权限以服务商返回结果为准。")
                    }
                } else {
                    Section {
                        Text("请先在主应用「设置 → 大模型」中配置默认模型和服务商。").hakoFormRow()
                    }
                }
                if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
            }
            .task { load(); await loadModels() }
            .sheet(item: $selection) { role in
                ModelSelectionSheet(role: role, models: $models, loading: $loadingModels, listError: $listError,
                    current: role == .chat ? model ?? profiles.active?.configuration.model ?? "" : imageModel ?? profiles.active?.configuration.generationModel ?? "",
                    suggested: suggestions(for: role)) { id in
                        if role == .chat { model = id } else { imageModel = id }
                        selection = nil
                    }
            }
        }
    }

    private func choice(_ title: String, value: String, role: ModelSelection) -> some View {
        Button { selection = role } label: {
            HStack {
                Text(title)
                Spacer()
                Text(value).foregroundStyle(.primary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.primary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).hakoFormRow()
    }

    private var selectedContextWindow: Int? {
        guard var configuration = profiles.active?.configuration else { return nil }
        if let discovered { configuration.recordModels(discovered) }
        if let model { configuration.selectModel(model) }
        return configuration.effectiveContextWindow
    }

    private func suggestions(for role: ModelSelection) -> [String] {
        guard role == .chat, let configuration = profiles.active?.configuration,
              let provider = LanguageModelProvider.matching(configuration) else { return [] }
        return LanguageModelPreset.all.filter { $0.provider == provider }
            .flatMap { [$0.model] + [$0.fastModel].compactMap { $0 } }
    }

    private func load() {
        guard !loaded else { return }
        do {
            profiles = try LanguageModelProfiles.load()
            let selected = profiles.selection(for: scope)
            model = selected?.model; originalModel = model
            imageModel = selected?.imageModel; originalImageModel = imageModel
            loaded = true
        } catch { self.error = error.localizedDescription }
    }

    private func loadModels() async {
        guard let profile = profiles.active, !loadingModels else { return }
        loadingModels = true; listError = nil
        defer { loadingModels = false }
        do {
            let values = try await LanguageModelMedia(configuration: profile.configuration).models()
            try Task.checkCancellation()
            models = values.map(\.id)
            discovered = values
        } catch {
            guard !Task.isCancelled else { return }
            listError = "无法获取模型列表。" + error.localizedDescription
        }
    }

    private func save() {
        guard let expected = profiles.active else { return }
        do {
            try LanguageModelProfiles.update { profiles in
                try profiles.setModels(model, imageModel: imageModel, for: scope, expected: expected, discovered: discovered)
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private enum ModelSelection: String, Identifiable {
    case chat = "对话模型", image = "生图模型"
    var id: Self { self }
}

private struct ModelSelectionSheet: View {
    let role: ModelSelection
    @Binding var models: [String]
    @Binding var loading: Bool
    @Binding var listError: String?
    let current: String
    let suggested: [String]
    let select: (String) -> Void
    @State private var query = ""
    @State private var manual = ""
    private var typed: String { manual.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SettingsSheet(title: role.rawValue, hasChanges: !typed.isEmpty, saveEnabled: !typed.isEmpty,
                      onSave: { select(typed) }, saveAccessibilityLabel: "使用手填模型") {
            List {
                Section {
                    HakoFormTextInput(title: "手动填写模型 ID", placeholder: current.isEmpty ? "输入后点右上角确认" : current, text: $manual)
                    if role == .image { Button("不启用生图") { select("") }.hakoFormRow() }
                }
                let filtered = models.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
                let images = filtered.filter { $0.localizedCaseInsensitiveContains("image") }
                let others = filtered.filter { !$0.localizedCaseInsensitiveContains("image") }
                if role == .image { rows(images, title: "名称含 Image"); rows(others, title: "其他模型") }
                else {
                    rows(others, title: "接口返回的模型"); rows(images, title: "名称含 Image")
                    rows(suggested.filter { !models.contains($0) && (query.isEmpty || $0.localizedCaseInsensitiveContains(query)) }, title: "内置模型")
                }
                if loading {
                    ProgressView("正在获取模型…").hakoFormRow(alignment: .center)
                } else if filtered.isEmpty {
                    Text(listError ?? "未找到模型，可手动填写 ID。").foregroundStyle(.secondary).hakoFormRow()
                }
            }.searchable(text: $query, prompt: "搜索模型 ID")
        }
    }

    @ViewBuilder private func rows(_ ids: [String], title: String) -> some View {
        if !ids.isEmpty {
            Section(title) {
                ForEach(ids, id: \.self) { id in
                    Button { select(id) } label: {
                        HStack {
                            Text(verbatim: id)
                            Spacer()
                            if id == current { Image(systemName: "checkmark").foregroundStyle(HakoStyle.link) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).hakoFormRow()
                }
            }
        }
    }
}
