import SwiftUI

struct WorkshopConversationSettings: View {
    @ObservedObject var conversation: WorkshopConversation
    @ObservedObject var promptLibrary: WorkshopPromptLibrary
    @ObservedObject private var store: WorkshopStore
    @Environment(\.dismiss) private var dismiss
    @State private var selection: WorkshopChoice
    @State private var error: String?
    @State private var name: String
    @State private var saving = false
    @State private var showingPrompts = false

    init(conversation: WorkshopConversation, promptLibrary: WorkshopPromptLibrary) {
        self.conversation = conversation
        self.promptLibrary = promptLibrary
        self.store = conversation.store
        _selection = State(initialValue: conversation.choice)
        _name = State(initialValue: conversation.title)
    }

    private var selectedModelID: String? { selection.model ?? conversation.generation.model }
    private var modelSelection: Binding<String?> {
        Binding(get: { selectedModelID }, set: { selection.model = $0 })
    }
    private var selectedEffort: String? {
        selection.reasoningEffort ?? (selectedModelID == conversation.generation.model
            ? conversation.generation.reasoningEffort : model?.defaultReasoningEffort)
    }
    private var effortSelection: Binding<String?> {
        Binding(get: { selectedEffort }, set: { selection.reasoningEffort = $0 })
    }
    private var model: WorkshopModel? {
        if let id = selectedModelID { return conversation.models.first { $0.id == id } }
        return conversation.models.first { $0.isDefault }
    }

    private var speeds: [WorkshopSpeed] {
        [WorkshopSpeed.standard] + (model?.serviceTiers.filter { $0.id != "default" } ?? [])
    }

    private var speedSelection: Binding<String> {
        Binding(get: { selection.serviceTier ?? "default" }, set: { selection.serviceTier = $0 == "default" ? nil : $0 })
    }

    private var hasChanges: Bool { selection != conversation.choice || name.trimmingCharacters(in: .whitespacesAndNewlines) != conversation.title }

    var body: some View {
        SettingsSheet(title: "会话设置", hasChanges: hasChanges, isBusy: saving,
            saveEnabled: conversation.canConfigure && !conversation.busy && hasChanges && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf16.count <= 120, onSave: save,
            saveAccessibilityLabel: "保存会话设置") {
            Form {
                Section("会话信息") {
                    LabeledContent("应用", value: conversation.application.name).workshopSettingsRow()
                    HakoFormTextInput(title: "会话名称", placeholder: "输入会话名称", text: $name, lineLimit: 1...3)
                        .disabled(!conversation.canConfigure || saving)
                    LabeledContent("执行电脑", value: conversation.agent.name).workshopSettingsRow()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("会话工作目录").font(.subheadline).foregroundStyle(.secondary)
                        Text(conversation.cwd).font(.caption.monospaced()).textSelection(.enabled)
                    }.workshopSettingsRow()
                }
                Section("快捷操作") {
                    Button { showingPrompts = true } label: {
                        HStack { Label("编辑快捷提示词", systemImage: "text.bubble"); Spacer(); Text("\(promptLibrary.prompts.count) 条").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                    }.workshopSettingsRow()
                }
                Section {
                    if conversation.parentThreadId != nil {
                        LabeledContent("任务中发送新消息", value: "跟随主会话（\(conversation.messageDelivery.title)）")
                            .workshopSettingsRow()
                    } else {
                        Picker("任务中发送新消息", selection: $selection.messageDelivery) {
                            Text("跟随全局（\(store.messageDelivery.title)）").tag(Optional<WorkshopMessageDelivery>.none)
                            ForEach(WorkshopMessageDelivery.allCases) { mode in Text(mode.title).tag(Optional(mode)) }
                        }.pickerStyle(.menu).workshopSettingsRow()
                    }
                } header: { Text("消息发送") } footer: {
                    if conversation.parentThreadId != nil {
                        Text(conversation.messageDelivery.detail + "侧聊与主会话共用当前发送规则，可在主会话设置中修改。已发送的消息保持原有方式。")
                    } else {
                        Text(store.messageDelivery(for: selection).detail + "从下一条新消息开始生效，已发送的消息保持原有方式。")
                    }
                }.disabled(!conversation.canConfigure || saving)
                Section {
                    Picker("模型", selection: modelSelection) {
                        Text("跟随会话设置").tag(Optional<String>.none)
                        ForEach(conversation.models) { model in Text(model.name).tag(Optional(model.id)) }
                        if let id = selectedModelID, !conversation.models.contains(where: { $0.id == id }) {
                            Text(id).tag(Optional(id))
                        }
                    }
                    .pickerStyle(.menu).workshopSettingsRow()
                    Picker("速度", selection: speedSelection) {
                        ForEach(speeds) { speed in Text(speed.name).tag(speed.id) }
                    }
                    .pickerStyle(.menu).workshopSettingsRow()
                    .disabled(model == nil && selection.serviceTier == nil)
                    Picker("推理强度", selection: effortSelection) {
                        Text("跟随会话设置").tag(Optional<String>.none)
                        ForEach(model?.reasoningEfforts ?? []) { effort in
                            Text(effort.title).tag(Optional(effort.id))
                        }
                        if let effort = selectedEffort, model?.reasoningEfforts.contains(where: { $0.id == effort }) != true {
                            Text(WorkshopReasoningEffort(id: effort, description: "").title).tag(Optional(effort))
                        }
                    }
                    .pickerStyle(.menu).workshopSettingsRow()
                    .disabled(model?.reasoningEfforts.isEmpty != false && selection.reasoningEffort == nil)
                } header: { Text("生成设置") } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(speeds.first { $0.id == (selection.serviceTier ?? "default") }?.description ?? "此模型当前未提供所选速度。")
                        Text(model?.reasoningEfforts.first { $0.id == selection.reasoningEffort }?.detail
                            ?? "跟随会话已有设置，新会话使用执行电脑的默认设置。")
                    }
                }.disabled(!conversation.canConfigure)
                Section {
                    if conversation.loadingModels { ProgressView("正在读取模型…") }
                    if let message = conversation.modelError {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    } else if conversation.models.isEmpty && !conversation.loadingModels {
                        Text("尚未读取到可用模型，请确认执行电脑已连接后重试。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(conversation.modelError == nil ? "刷新模型列表" : "重新读取模型") {
                        Task { await conversation.loadModels() }
                    }.disabled(conversation.loadingModels || !conversation.canConfigure)
                } footer: {
                    if let reason = conversation.configurationUnavailableReason {
                        Text(reason)
                    } else if model == nil {
                        Text("读取到所选模型后可选择速度和推理强度。")
                    } else if model?.reasoningEfforts.isEmpty == true {
                        Text("当前模型未提供推理强度选项。")
                    }
                }
                Section {
                    Picker("权限", selection: $selection.permission) {
                        ForEach(WorkshopPermission.allCases) { permission in Text(permission.title).tag(permission) }
                    }
                    .pickerStyle(.menu).workshopSettingsRow()
                } header: { Text("执行权限") } footer: {
                    Text(selection.permission.detail).foregroundStyle(selection.permission == .full ? Color.orange : .secondary)
                }.disabled(!conversation.canConfigure)
                Section { Text("生成设置和执行权限在下一轮任务开始时生效，当前正在执行的任务不受影响。").font(.footnote).foregroundStyle(.secondary) }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
            }
            .task(id: store.scope) {
                if conversation.models.isEmpty && conversation.canConfigure { await conversation.loadModels() }
            }
            .onChange(of: selection.model) { _, _ in
                if let tier = selection.serviceTier, !speeds.contains(where: { $0.id == tier }) { selection.serviceTier = nil }
                if let effort = selection.reasoningEffort, model?.reasoningEfforts.contains(where: { $0.id == effort }) != true { selection.reasoningEffort = nil }
            }
        }
        .sheet(isPresented: $showingPrompts) { WorkshopPromptLibraryView(client: promptLibrary) }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                if name.trimmingCharacters(in: .whitespacesAndNewlines) != conversation.title { try await conversation.rename(name) }
                try conversation.configure(selection)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private extension View {
    func workshopSettingsRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
