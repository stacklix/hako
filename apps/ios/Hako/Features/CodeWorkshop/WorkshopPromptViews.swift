import SwiftUI

struct WorkshopPromptLibraryView: View {
    @ObservedObject var client: WorkshopPromptLibrary
    @State private var editor: WorkshopQuickPrompt?

    var body: some View {
        SettingsSheet(title: "快捷提示词") {
            List {
                Section {
                    LabeledContent("执行电脑", value: client.agent.name)
                    LabeledContent("项目", value: client.application.name)
                }
                Section {
                    ForEach(client.prompts) { prompt in
                        Button { editor = prompt } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(prompt.name)
                                    Text(prompt.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                    if client.prompts.isEmpty { Text("点击右上角 + 添加快捷提示词。").foregroundStyle(.secondary) }
                } header: { Text("快捷提示词") } footer: {
                    Text("保存在这台手机的当前项目中。在会话更多菜单中点击名称，直接发送到当前会话。")
                }
                if let error = client.loadError { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editor = WorkshopQuickPrompt() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增快捷提示词")
                }
            }
            .refreshable { client.reload() }
        }
        .sheet(item: $editor) { prompt in WorkshopQuickPromptEditor(client: client, initial: prompt) }
    }
}

private struct WorkshopQuickPromptEditor: View {
    @ObservedObject var client: WorkshopPromptLibrary
    let initial: WorkshopQuickPrompt
    @State private var draft: WorkshopQuickPrompt
    @State private var error: String?
    @State private var confirmsDelete = false
    @Environment(\.dismiss) private var dismiss

    init(client: WorkshopPromptLibrary, initial: WorkshopQuickPrompt) {
        self.client = client; self.initial = initial; _draft = State(initialValue: initial)
    }

    var body: some View {
        SettingsSheet(title: "快捷提示词", hasChanges: draft != initial, saveEnabled: draft.valid, onSave: {
            do { try client.save(draft); dismiss() } catch { self.error = error.localizedDescription }
        }) {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("名称").font(.subheadline).foregroundStyle(.secondary)
                        TextField("例如检查代码", text: $draft.name).accessibilityLabel("提示词名称")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("提示词内容").font(.subheadline).foregroundStyle(.secondary)
                        TextEditor(text: $draft.text).frame(minHeight: 160).accessibilityLabel("提示词内容")
                    }
                }
                if client.prompts.contains(where: { $0.id == initial.id }) {
                    Section { HakoDeleteButton(title: "删除提示词") { confirmsDelete = true }.listRowBackground(Color.clear) }
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
            }
        }
        .hakoDeleteConfirmation(Text("删除这条快捷提示词？"), isPresented: $confirmsDelete, confirm: {
            do { try client.delete(initial.id); dismiss() } catch { self.error = error.localizedDescription }
        })
    }
}
