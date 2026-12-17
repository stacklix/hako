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
                            Picker("当前模型", selection: Binding(get: { active.id }, set: select)) {
                                ForEach(profiles.entries) { profile in Text(profile.name + " · " + profile.configuration.selectionSummary).tag(profile.id) }
                            }
                            .pickerStyle(.menu)
                        } else {
                            LabeledContent("当前模型", value: active.name)
                        }
                    } footer: {
                        Text("各子应用共用这里选中的模型。切换后，新请求将发送给所选模型。")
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
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let original: LanguageModelProfile
    let existing: Bool
    @State private var draft: LanguageModelProfile
    @State private var testing = false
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
    @State private var confirmImage = false
    @State private var testingImage = false
    @State private var testImage: UIImage?
    @State private var imageError: String?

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
    private var providerSelection: Binding<String> {
        Binding(get: { preset?.provider.rawValue ?? "custom" }, set: { id in
            if let next = LanguageModelPreset.all.first(where: { $0.provider.rawValue == id }) { choose(next) }
            else {
                draft.configuration.presetID = nil
                draft.configuration.speed = nil
                draft.configuration.reasoningEffort = nil
            }
        })
    }

    var body: some View {
        SettingsSheet(title: existing ? "编辑模型" : "添加模型", hasChanges: draft != original, isBusy: testing || testingImage,
                      saveEnabled: validConfiguration && !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      onSave: save) {
            Form {
                Section {
                    Picker("服务商", selection: providerSelection) {
                        ForEach(LanguageModelProvider.allCases) { provider in Text(provider.title).tag(provider.rawValue) }
                        Text("自定义接口").tag("custom")
                    }.pickerStyle(.menu)
                    if let preset {
                        Picker("内置预设", selection: Binding(get: { preset.id }, set: { id in
                            if let next = LanguageModelPreset.all.first(where: { $0.id == id }) { choose(next) }
                        })) {
                            ForEach(LanguageModelPreset.all.filter { $0.provider == preset.provider }) { model in
                                Text(model.title).tag(model.id)
                            }
                        }.pickerStyle(.menu)
                        if preset.provider.endpoints.count > 1 {
                            Picker("服务区域", selection: Binding(get: { draft.configuration.baseURL }, set: { url in
                                if draft.configuration.baseURL != url { draft.configuration.token = "" }
                                draft.configuration.baseURL = url
                            })) {
                                ForEach(preset.provider.endpoints, id: \.url) { endpoint in Text(endpoint.title).tag(endpoint.url) }
                            }.pickerStyle(.menu)
                        }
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
                        HakoFormTextInput(title: "配置名称", placeholder: "例如工作模型", text: $draft.name)
                        Picker("API 格式", selection: $draft.configuration.format) {
                            ForEach(LanguageModelFormat.allCases) { format in Text(format.title).tag(format) }
                        }
                        HakoFormTextInput(title: "API Base URL", placeholder: "服务商提供的 HTTPS 地址",
                                          text: $draft.configuration.baseURL, keyboard: .URL)
                    }
                } header: {
                    Text("选择模型")
                } footer: {
                    if let preset {
                        Text("官方接口已配置，只需填写对应服务商的 Token。快速档可能额外收费；推理越高，等待和用量通常越大。" +
                             (preset.images ? "" : "此模型不支持图片，可选择 DeepSeek Flash 处理图片。"))
                    } else { Text("自定义接口使用服务商默认速度和推理参数。") }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("API Token").font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle()).onTapGesture { if !testing && !testingImage { tokenFocused = true } }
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
                            .simultaneousGesture(TapGesture().onEnded { if !testing && !testingImage { tokenFocused = true } })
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
                } header: {
                    Text("访问凭据")
                } footer: {
                    Text("Token 保存在系统钥匙串，并可通过 iCloud 钥匙串同步。使用记账助手时，消息、图片和必要的账本数据会发送给所选服务商。")
                }
                modelSettings
                if preset != nil {
                    Section {
                        DisclosureGroup("配置名称") {
                            HakoFormTextInput(title: "名称", placeholder: "模型配置名称", text: $draft.name)
                        }
                    }
                }
                Section {
                    connectionTest
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .disabled(testing || testingImage)
            .task(id: discovery) { await loadModels() }
            .sheet(item: $selection) { role in
                ModelSelectionSheet(role: role, models: $models, loading: $loadingModels, listError: $listError,
                    current: role == .chat ? draft.configuration.model : draft.configuration.imageModel ?? "") { id in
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
            .onChange(of: draft.configuration) {
                checks = []
                testImage = nil
                imageError = nil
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
        let previousTitle = self.preset?.title
        preset.configure(&draft.configuration)
        if !existing || draft.name.isEmpty || draft.name == previousTitle { draft.name = preset.title }
    }

    private var connectionTest: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if existing {
                    Button("删除模型配置", role: .destructive) { confirmsClear = true }
                        .buttonStyle(HakoActionButtonStyle(destructive: true))
                }
                Button(testing ? "正在测试…" : "测试连接") { Task { await testConnection() } }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled(testing || !validConfiguration)
            }
            if !checks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(checks) { check in
                        checkRow(check)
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

    @ViewBuilder private var modelSettings: some View {
        Section {
            modelRow(.chat, value: draft.configuration.model)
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
            Text("模型 ID")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if let listError { Text(listError) }
                Text("填写地址和 Token 后自动查询。可搜索或手动输入模型 ID。列表仅供选择，实际权限以测试结果为准。")
                if draft.configuration.supportsImageAPI {
                    Text("生图可留空。启用后，AI 笔记本使用同一地址和 Token 调用 OpenAI 格式的图片生成接口。")
                }
            }
        }
        if let id = draft.configuration.generationModel {
            Section {
                Button(testingImage ? "正在生成测试图…" : "测试生图") { confirmImage = true }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled((try? draft.configuration.serviceRoot()) == nil)
                    .alert("生成一张测试图？", isPresented: $confirmImage) {
                        Button("取消", role: .cancel) {}
                        Button("生成测试图") { Task { await testGeneration() } }
                    } message: {
                        Text("将使用 \(id) 生成一张低质量的 1024 × 1024 图片，可能产生费用。测试不会保存配置。")
                    }
                    .hakoFormRow()
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }.listSectionMargins(.horizontal, 0)
            if let testImage {
                Section {
                    Label("生图成功", systemImage: "checkmark.circle.fill").foregroundStyle(.green).hakoFormRow()
                    Image(uiImage: testImage).resizable().scaledToFit().frame(maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12)).hakoFormRow(alignment: .center)
                }
            } else if let imageError {
                Section { Text(imageError).font(.footnote).foregroundStyle(.red).hakoFormRow() }
            }
        }
    }

    private func modelRow(_ role: ModelSelection, value: String) -> some View {
        Button {
            tokenFocused = false
            selection = role
        } label: {
            HStack {
                Text(role.rawValue)
                Spacer()
                Text(value.isEmpty ? (role == .chat ? "请选择" : "未启用") : value)
                    .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).hakoFormRow()
    }

    private func chooseChat(_ id: String) {
        guard id != draft.configuration.model else { return }
        if let preset, let match = LanguageModelPreset.all.first(where: { $0.provider == preset.provider && $0.model == id }) {
            choose(match)
            return
        }
        if draft.name == preset?.title { draft.name = id }
        draft.configuration.presetID = nil
        draft.configuration.speed = nil
        draft.configuration.reasoningEffort = nil
        draft.configuration.model = id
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
            models = result
            if result.isEmpty { listError = "服务商未列出模型，可手动填写。" }
        } catch {
            guard !Task.isCancelled, key == discovery else { return }
            listError = "无法获取模型列表。\(error.localizedDescription)"
        }
    }

    private func testGeneration() async {
        guard !testingImage, !testing else { return }
        testingImage = true
        testImage = nil
        imageError = nil
        defer { testingImage = false }
        do {
            let data = try await LanguageModelMedia(configuration: draft.configuration)
                .generate(prompt: "A small blue paper boat on white, minimal flat illustration.", test: true)
            guard let image = UIImage(data: data) else { throw LanguageModelError.unreadable }
            testImage = image
        } catch {
            imageError = "生图测试失败。\(error.localizedDescription)"
        }
    }

    private func save() {
        do { try LanguageModelProfiles.update { try $0.upsert(draft) }; dismiss() }
        catch { self.error = error.localizedDescription }
    }

    private func clear() {
        do { try LanguageModelProfiles.update { $0.remove(draft.id) }; dismiss() }
        catch { self.error = error.localizedDescription }
    }

    @MainActor
    private func testConnection() async {
        guard !testing else { return }
        testing = true
        checks = []
        defer { testing = false }
        let client = LanguageModelClient(configuration: draft.configuration)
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
        if preset?.images == false {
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
                else { rows(others, title: "服务商模型"); rows(images, title: "名称含 Image") }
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
