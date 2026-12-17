import SwiftUI

private struct GitHubProfileRow: View {
    let profile: GitHubProfile
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: profile.isPrivate ? "lock" : "globe").foregroundStyle(.secondary)
                .accessibilityLabel(profile.isPrivate ? "私有" : "公开")
            VStack(alignment: .leading, spacing: 4) {
                Text(profile.settings.fullName)
                Text(profile.settings.branch + (profile.isPrivate ? " · 私有" : " · 公开"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct GitHubSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var catalog = GitHubCatalog()
    @State private var original: GitHubCatalog?
    @State private var token = ""
    @State private var savedToken = ""
    @State private var editing: GitHubProfile?
    @State private var message: String?
    private var changed: Bool { original != nil && (catalog != original || token != savedToken) }

    var body: some View {
        SettingsSheet(title: "GitHub 配置", hasChanges: changed, saveEnabled: changed, onSave: save) {
            Form {
                if original != nil {
                    Section {
                        HakoFormTextInput(title: "Personal Access Token", placeholder: "输入 GitHub Token", text: $token, secure: true)
                    } header: { Text("共享认证") } footer: { Text("所有仓库共用此凭据，请按需授予访问权限。") }

                    Section {
                        ForEach(catalog.profiles) { profile in
                            Button { editing = profile } label: {
                                HStack {
                                    GitHubProfileRow(profile: profile)
                                    Spacer()
                                    let count = consumers(profile).count
                                    Text(count == 0 ? "未使用" : "\(count) 个应用").font(.caption).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).hakoFormRow()
                        }
                        Button { editing = GitHubProfile() } label: { Label("添加仓库", systemImage: "plus") }.hakoFormRow()
                    } header: { Text("仓库") } footer: {
                        Text("在各应用的设置中选择仓库。多个应用可以共用同一仓库。")
                    }
                } else {
                    Button("重新读取配置", action: load).hakoFormRow()
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.red).hakoFormRow() }
            }
            .task { if original == nil { load() } }
            .sheet(item: $editing) { profile in
                GitHubProfileEditor(profile: profile, existing: catalog.profiles.contains { $0.id == profile.id },
                                    consumers: consumers(profile), token: token.trimmingCharacters(in: .whitespacesAndNewlines)) { value in
                    if let value { try catalog.update(value) }
                    else { try catalog.remove(profile.id) }
                }
            }
        }
    }

    private func consumers(_ profile: GitHubProfile) -> [GitHubTarget] {
        catalog.consumers(of: profile.id)
    }

    private func load() {
        do {
            let loaded = try GitHubCatalog.load()
            token = try TokenStore.read()
            savedToken = token
            catalog = loaded
            original = loaded
            message = nil
        } catch { message = "读取 GitHub 配置失败，已保留原始数据。\(error.localizedDescription)" }
    }

    private func save() {
        guard let original else { return }
        do {
            try catalog.save(over: original) {
                if token != savedToken { try TokenStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            dismiss()
        } catch { message = error.localizedDescription }
    }
}

private struct GitHubProfileEditor: View {
    let profile: GitHubProfile
    let existing: Bool
    let consumers: [GitHubTarget]
    let token: String
    let apply: (GitHubProfile?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var branch: String
    @State private var isPrivate: Bool
    @State private var checking = false
    @State private var connected = false
    @State private var message: String?
    @State private var confirming = false

    init(profile: GitHubProfile, existing: Bool, consumers: [GitHubTarget], token: String,
         apply: @escaping (GitHubProfile?) throws -> Void) {
        self.profile = profile
        self.existing = existing
        self.consumers = consumers
        self.token = token
        self.apply = apply
        _name = State(initialValue: profile.settings.fullName)
        _branch = State(initialValue: profile.settings.branch)
        _isPrivate = State(initialValue: profile.isPrivate)
    }

    private var draft: GitHubProfile {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = text.contains("://") ? GitHubSettings(repositoryURL: text, branch: ref) : .named(text, branch: ref)
        return GitHubProfile(id: profile.id, settings: settings, isPrivate: isPrivate)
    }
    private var changed: Bool { name != profile.settings.fullName || branch != profile.settings.branch || isPrivate != profile.isPrivate }
    private var valid: Bool { (try? draft.settings.validate()) != nil }
    var body: some View {
        SettingsSheet(title: existing ? "编辑仓库" : "添加仓库", hasChanges: changed, isBusy: checking,
                      saveEnabled: changed && valid && !checking, onSave: { finish(draft) }) {
            Form {
                Section {
                    HakoFormTextInput(title: "仓库", placeholder: "owner/repository 或仓库首页地址", text: $name, keyboard: .URL)
                    HakoFormTextInput(title: "分支", placeholder: "master", text: $branch)
                    Toggle("私有仓库", isOn: $isPrivate).hakoFormRow()
                } footer: {
                    Text("请与 GitHub 上的实际可见性保持一致。开关对同一仓库的所有分支生效，不修改远端仓库。")
                }.disabled(checking)
                if !consumers.isEmpty {
                    Section {
                        ForEach(consumers, id: \.key) { Text($0.title).hakoFormRow() }
                    } header: { Text("正在使用") } footer: {
                        Text("修改会影响以上应用。移除配置前，请先在各应用中切换或取消选择。")
                    }
                }
                Section {
                    HStack(spacing: 12) {
                        if existing {
                            HakoDeleteButton(title: "移除仓库") { confirming = true }
                                .disabled(!consumers.isEmpty || checking)
                        }
                        Button(checking ? "正在测试…" : "测试连接", action: check)
                            .buttonStyle(HakoActionButtonStyle(primary: false))
                            .disabled(!valid || checking)
                    }
                    .hakoFormRow()
                    // Keep the buttons inside the grouped Form's rounded clipping boundary.
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } footer: {
                    if !name.isEmpty && !valid {
                        Text("请填写有效仓库和分支名称。").foregroundStyle(.red)
                    }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(connected ? Color.secondary : Color.red)
                    }
                }
            }
            .onChange(of: draft) { message = nil; connected = false }
            .hakoDeleteConfirmation(Text("移除仓库？"), isPresented: $confirming,
                                    message: Text("仅移除 Hako 中的配置，保留 GitHub 上的仓库和文件。")) { finish(nil) }
        }
    }

    private func finish(_ value: GitHubProfile?) {
        do { try apply(value); dismiss() }
        catch { connected = false; message = error.localizedDescription }
    }

    private func check() {
        checking = true
        connected = false
        message = nil
        Task {
            defer { checking = false }
            do {
                try await GitHubService(settings: draft.settings, tokenProvider: { token }).checkConnection(isPrivate: isPrivate)
                connected = true
                message = "连接成功，分支和可见性已核实。"
            } catch { message = error.localizedDescription }
        }
    }
}
