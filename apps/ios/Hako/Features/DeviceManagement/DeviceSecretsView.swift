import SwiftUI

private struct DeviceSecret: Decodable, Identifiable {
    let key: String
    let description: String
    var id: String { key }
}

private struct DeviceSecretValue: Decodable {
    let key: String
    let value: String
}

private enum DeviceSecretEditor: Identifiable {
    case add
    case edit(DeviceSecret)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let secret): "edit:\(secret.key)"
        }
    }

    var title: String {
        switch self {
        case .add: "添加密钥"
        case .edit: "编辑密钥"
        }
    }
}

struct DeviceSecretsView: View {
    let agent: ConsoleAgent
    @ObservedObject private var client = DeviceManagementClient.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = LoadState.loading
    @State private var editing: DeviceSecretEditor?
    @State private var reload = 0

    private enum LoadState {
        case loading, ready([DeviceSecret]), failed(String)
    }

    private struct LoadContext: Equatable {
        let active: Bool
        let online: Bool
        let revision: Int
    }

    private var canAdd: Bool {
        if case .ready = state { return agent.online }
        return false
    }

    var body: some View {
        let context = LoadContext(active: scenePhase == .active, online: agent.online, revision: reload)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(minLength: 8); addButton }
                VStack(alignment: .leading, spacing: 8) { heading; addButton }
            }
            content
        }
        .task(id: context) { await load(context) }
        .sheet(item: $editing) { item in
            DeviceSecretEditorView(agent: agent, editor: item) { reload += 1 }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Kage 密钥").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text("密钥由当前设备加密保存。").font(.subheadline).foregroundStyle(HakoStyle.muted)
        }
    }

    private var addButton: some View {
        Button { editing = .add } label: {
            Text("添加密钥")
                .font(.subheadline)
                .foregroundStyle(canAdd ? HakoStyle.link : HakoStyle.muted)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canAdd)
    }

    @ViewBuilder private var content: some View {
        if !agent.online {
            Text("设备重新上线后可以查看和管理密钥。")
                .font(.subheadline).foregroundStyle(HakoStyle.muted)
        } else {
            switch state {
            case .loading:
                ProgressView("正在读取密钥…")
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message).font(.subheadline)
                    Button("重新读取") { reload += 1 }.buttonStyle(.bordered)
                }
                .devicePagePanel()
            case .ready(let entries):
                if entries.isEmpty {
                    Text("暂无密钥，点击「添加密钥」登记第一条。")
                        .font(.subheadline).foregroundStyle(HakoStyle.muted)
                        .devicePagePanel()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { entry in
                            if entry.id != entries.first?.id { Divider() }
                            Button {
                                editing = .edit(entry)
                            } label: {
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.key).font(.subheadline.monospaced())
                                        if !entry.description.isEmpty {
                                            Text(entry.description).font(.footnote).foregroundStyle(HakoStyle.muted)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text("编辑").font(.subheadline).foregroundStyle(HakoStyle.link)
                                }
                                .frame(minHeight: 44)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("编辑 \(entry.key)")
                            .accessibilityHint(entry.description)
                        }
                    }
                    .devicePagePanel()
                }
            }
        }
    }

    private func load(_ context: LoadContext) async {
        guard context.active, context.online else { return }
        state = .loading
        do {
            let entries = try await client.invokeAgent(agent, method: DeviceSecretCommand.list, version: 1, as: [DeviceSecret].self)
            try Task.checkCancellation()
            state = .ready(entries)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }
}

private struct DeviceSecretEditorView: View {
    let agent: ConsoleAgent
    let editor: DeviceSecretEditor
    let onChanged: () -> Void
    @ObservedObject private var client = DeviceManagementClient.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var key = ""
    @State private var description = ""
    @State private var value = ""
    @State private var busy = false
    @State private var deleting = false
    @State private var error: String?
    @State private var revealRequest: UUID?
    @State private var savedValue: String?
    @State private var revealingDraft = false
    @State private var revealError: String?
    @State private var copyingSavedValue = false
    @State private var copied = false

    init(agent: ConsoleAgent, editor: DeviceSecretEditor, onChanged: @escaping () -> Void) {
        self.agent = agent
        self.editor = editor
        self.onChanged = onChanged
        if case .edit(let secret) = editor {
            _key = State(initialValue: secret.key)
            _description = State(initialValue: secret.description)
        }
    }

    private var online: Bool { client.agents.first(where: { $0.id == agent.id })?.online ?? agent.online }
    private var inputsEnabled: Bool { online && !busy }
    private var hasChanges: Bool {
        switch editor {
        case .add: return !key.isEmpty || !description.isEmpty || !value.isEmpty
        case .edit(let secret): return key != secret.key || description != secret.description || !value.isEmpty
        }
    }

    private var validKey: Bool {
        key.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$"#, options: .regularExpression) == key.startIndex..<key.endIndex
    }

    private var canSave: Bool {
        guard inputsEnabled, hasChanges, validKey else { return false }
        guard description.utf16.count <= 240, value.utf8.count <= 4096 else { return false }
        if case .add = editor { return !value.isEmpty }
        return true
    }

    var body: some View {
        SettingsSheet(title: editor.title, hasChanges: hasChanges, isBusy: busy,
                      saveEnabled: canSave, onSave: save, saveInProgress: busy,
                      saveAccessibilityLabel: "保存密钥") {
            Form {
                switch editor {
                case .add:
                    Section {
                        keyField
                        descriptionField
                        secretInput(text: $value)
                        copyButton
                    } footer: {
                        keyHint
                    }
                    .disabled(!inputsEnabled)
                case .edit(let secret):
                    Section {
                        keyField
                        descriptionField
                        secretInput(text: editableSecret, visibility: secretVisibility, maskedPlaceholder: "••••••••")
                        copyButton
                        if let revealError {
                            Text(revealError).font(.footnote).foregroundStyle(.red).hakoFormRow()
                        }
                    } footer: {
                        if !validKey {
                            keyHint
                        } else if key != secret.key {
                            Text("保存后旧 Key 将失效，请同步更新调用方。密钥值留空时保留原值。")
                        } else {
                            Text("输入新值可替换已保存的密钥。")
                        }
                    }
                    .disabled(!inputsEnabled)
                    Section {
                        Button("删除密钥", role: .destructive) { deleting = true }
                            .buttonStyle(HakoActionButtonStyle(destructive: true))
                            .disabled(!inputsEnabled)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
                if !online {
                    Text("设备已离线，请在重新上线后操作。").foregroundStyle(.secondary)
                }
                if let error {
                    Text(error).foregroundStyle(.red).hakoFormRow()
                }
            }
            .background(HakoFormKeyboardDismissal())
            .confirmationDialog("删除密钥？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive, action: delete)
                Button("取消", role: .cancel) { }
            } message: {
                if case .edit(let secret) = editor { Text("删除后，调用方将无法按 \(secret.key) 读取密钥。") }
            }
        }
        .task(id: revealRequest) {
            if let request = revealRequest, case .edit(let secret) = editor {
                await revealSavedValue(for: secret.key, request: request)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { hideSavedValue() }
        }
        .onChange(of: online) { _, online in
            if !online { hideSavedValue() }
        }
        .onChange(of: client.requestContext) { _, _ in hideSavedValue() }
        .onChange(of: key) { _, _ in error = nil }
        .onChange(of: value) { _, _ in copied = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
        .onDisappear(perform: hideSavedValue)
    }

    private var editableSecret: Binding<String> {
        Binding {
            savedValue ?? value
        } set: { edited in
            revealingDraft = !edited.isEmpty && (revealingDraft || savedValue != nil)
            value = edited
            savedValue = nil
            revealRequest = nil
            copyingSavedValue = false
            revealError = nil
        }
    }

    private var secretVisibility: Binding<Bool> {
        Binding {
            savedValue != nil || revealingDraft
        } set: { visible in
            guard visible else {
                hideSavedValue()
                return
            }
            guard inputsEnabled, scenePhase == .active, revealRequest == nil else { return }
            revealError = nil
            if value.isEmpty {
                revealRequest = UUID()
            } else {
                revealingDraft = true
            }
        }
    }

    private func revealSavedValue(for key: String, request: UUID) async {
        defer {
            if revealRequest == request {
                revealRequest = nil
                copyingSavedValue = false
            }
        }
        guard !Task.isCancelled, revealRequest == request, inputsEnabled, scenePhase == .active else { return }
        do {
            let reply = try await client.invokeAgent(agent, method: DeviceSecretCommand.get, version: 1,
                                                    params: ["key": key], as: DeviceSecretValue.self)
            try Task.checkCancellation()
            guard revealRequest == request, scenePhase == .active, online else { return }
            guard reply.key == key else {
                revealError = "设备返回了其他密钥，请重试。"
                return
            }
            if copyingSavedValue {
                copyValue(reply.value)
                copyingSavedValue = false
            } else {
                savedValue = reply.value
            }
        } catch is CancellationError {
        } catch {
            if revealRequest == request, !Task.isCancelled { revealError = error.localizedDescription }
        }
    }

    private func hideSavedValue() {
        revealRequest = nil
        savedValue = nil
        revealingDraft = false
        revealError = nil
        copyingSavedValue = false
        copied = false
    }

    private var copyButton: some View {
        Button(action: copySecret) {
            HStack {
                Label(copied ? "已复制" : "复制密钥", systemImage: copied ? "checkmark" : "doc.on.doc")
                Spacer()
                if copyingSavedValue, revealRequest != nil { ProgressView() }
            }
        }
        .disabled(!canCopy)
        .hakoFormRow()
    }

    private var canCopy: Bool {
        guard inputsEnabled, revealRequest == nil else { return false }
        if case .add = editor { return !value.isEmpty }
        return true
    }

    private func copySecret() {
        guard inputsEnabled, scenePhase == .active, revealRequest == nil else { return }
        revealError = nil
        if let text = savedValue ?? (value.isEmpty ? nil : value) {
            copyValue(text)
        } else if case .edit = editor {
            copyingSavedValue = true
            revealRequest = UUID()
        }
    }

    private func copyValue(_ text: String) {
        HakoClipboard.copy(text, localOnly: true, expirationDate: Date.now.addingTimeInterval(120))
        copied = true
    }

    private var keyField: some View {
        HakoFormTextInput(title: "Key", placeholder: "例如 backup.api.token", text: $key, keyboard: .asciiCapable, lineLimit: 1...1)
    }

    private var keyHint: some View {
        Text("Key 须以英文字母或数字开头，可包含 . _ -，最多 120 个字符。")
    }

    private var descriptionField: some View {
        HakoFormTextInput(title: "描述", placeholder: "例如用于备份服务", text: $description)
    }

    private func secretInput(text: Binding<String>, visibility: Binding<Bool>? = nil,
                             maskedPlaceholder: String? = nil) -> some View {
        HakoConnectionSecretInput(text: text, label: "密钥值", wholeRowFocus: true,
                                  visibility: visibility, isRevealing: visibility != nil && revealRequest != nil,
                                  maskedPlaceholder: maskedPlaceholder)
            .hakoFormInputFocusRegion(enabled: inputsEnabled)
            .listRowInsets(EdgeInsets())
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }

    private func save() {
        guard canSave else { return }
        switch editor {
        case .add:
            perform(DeviceSecretCommand.add, params: ["key": key, "description": description, "value": value])
        case .edit(let secret):
            var params = ["key": secret.key, "description": description]
            if key != secret.key { params["newKey"] = key }
            if !value.isEmpty { params["value"] = value }
            perform(DeviceSecretCommand.update, params: params)
        }
    }

    private func delete() {
        guard inputsEnabled, case .edit(let secret) = editor else { return }
        perform(DeviceSecretCommand.delete, params: ["key": secret.key])
    }

    private func perform(_ method: String, params: [String: Any]) {
        hideSavedValue()
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                _ = try await client.invokeAgent(agent, method: method, version: 1, params: params, as: ConsoleJSON.self)
                value = ""
                onChanged()
                dismiss()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
