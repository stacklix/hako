import SwiftUI

struct GitHubRepositoryPicker: View {
    let emptyMessage: String
    let profiles: [GitHubRepositoryOption]
    @Binding var selection: String?

    var body: some View {
        Picker("GitHub 仓库", selection: $selection) {
            Text("不使用 GitHub").tag(String?.none)
            if let selection, !profiles.contains(where: { $0.id == selection }) {
                Text("原仓库不可用，请重新选择").tag(Optional(selection)).disabled(true)
            }
            ForEach(profiles) { profile in
                Text(profile.label + (profile.isPrivate ? " · 私有" : " · 公开"))
                    .tag(Optional(profile.id))
            }
        }
        .pickerStyle(.menu)
        .disabled(profiles.isEmpty && selection == nil)
        .hakoFormRow()
        if profiles.isEmpty {
            Text(emptyMessage)
                .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
        }
    }
}

struct GitHubSelectionSheet: View {
    let policy: GitHubSelection
    @Environment(\.dismiss) private var dismiss
    @State private var options: GitHubCatalog.Options?
    @State private var choices: [GitHubRepositoryOption] = []
    @State private var selection: String?
    @State private var message: String?
    private var changed: Bool { selection != options?.selectedID }

    var body: some View {
        SettingsSheet(title: policy.target.title, hasChanges: changed, saveEnabled: changed, onSave: save) {
            Form {
                if options != nil {
                    Section {
                        GitHubRepositoryPicker(emptyMessage: policy.emptyMessage, profiles: choices, selection: $selection)
                    } footer: {
                        if let notice = policy.notice {
                            Text(notice)
                        } else if let selected = choices.first(where: { $0.id == selection }), !selected.isPrivate {
                            Text("公开仓库中的内容对所有人可见。")
                        }
                        if changed {
                            Text("原记录和待同步内容保留在原仓库和分支对应的本地存储中。")
                        }
                    }
                }
                if let message { Text(message).foregroundStyle(.red).hakoFormRow() }
            }
            .task {
                guard options == nil else { return }
                do {
                    let value = try GitHubCatalog.options(for: policy.target)
                    options = value
                    choices = policy.selectableRepositories(value.repositories)
                    selection = value.selectedID
                } catch { message = "读取仓库配置失败，请检查主应用设置。" }
            }
        }
    }

    private func save() {
        guard let options else { return }
        do {
            try policy.save(selection, for: options)
            dismiss()
        } catch { message = error.localizedDescription }
    }
}

struct GitHubSelectionRow: View {
    let policy: GitHubSelection
    @AppStorage(GitHubCatalog.storageKey) private var data: Data?
    @State private var showing = false

    private var selectionLabel: String {
        guard let bound = GitHubCatalog.selected(policy.target)?.option else { return "未选择" }
        return policy.accepts(bound) ? bound.label : "请重新选择"
    }

    var body: some View {
        Button { showing = true } label: {
            HStack {
                Text("GitHub 仓库")
                Spacer()
                Text(selectionLabel).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).hakoFormRow()
        .sheet(isPresented: $showing) { GitHubSelectionSheet(policy: policy) }
    }
}

extension View {
    func gitHubSettings(_ policy: GitHubSelection, busy: Bool) -> some View {
        modifier(GitHubSettingsButton(policy: policy, busy: busy))
    }
}

private struct GitHubSettingsButton: ViewModifier {
    let policy: GitHubSelection
    let busy: Bool
    @State private var showing = false

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showing = true } label: { Image(systemName: "slider.horizontal.3") }
                    .disabled(busy).accessibilityLabel(policy.target.title + "仓库设置")
            }
        }.sheet(isPresented: $showing) { GitHubSelectionSheet(policy: policy) }
    }
}
