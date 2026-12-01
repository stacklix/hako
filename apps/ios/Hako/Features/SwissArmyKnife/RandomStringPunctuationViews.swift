import SwiftUI

struct RandomStringPunctuationSetEditor: View {
    let initial: RandomStringPunctuationSet
    let save: (RandomStringPunctuationSet) throws -> Void
    @State private var draft: RandomStringPunctuationSet
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(initial: RandomStringPunctuationSet, save: @escaping (RandomStringPunctuationSet) throws -> Void) {
        self.initial = initial; self.save = save
        _draft = State(initialValue: initial)
    }

    private var validation: String? {
        do { _ = try draft.normalized(); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        SettingsSheet(title: "保存标点集合", hasChanges: draft != initial,
                      saveEnabled: validation == nil, onSave: {
            do { try save(draft); dismiss() }
            catch { self.error = error.localizedDescription }
        }, saveAccessibilityLabel: "保存标点集合") {
            Form {
                Section {
                    field("集合名称") {
                        TextField("例如：服务端 Key", text: $draft.name).accessibilityLabel("集合名称")
                    }
                    field("标点符号") {
                        TextField("例如：!@#_-", text: $draft.symbols, axis: .vertical)
                            .font(.body.monospaced()).lineLimit(2...6)
                            .keyboardType(.asciiCapable).accessibilityLabel("标点符号")
                    }
                } footer: { Text("仅保存标点范围，自动去重；不会保存生成出的 Key。") }
                if let message = error ?? validation {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: draft) { _, _ in error = nil }
        }
    }

    private func field<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}

struct RandomStringPunctuationLibraryView: View {
    @Binding var sets: [RandomStringPunctuationSet]
    let use: (RandomStringPunctuationSet) -> Void
    let save: (RandomStringPunctuationSet) throws -> Void
    let remove: (RandomStringPunctuationSet) throws -> Void
    @State private var editing: RandomStringPunctuationSet?
    @State private var deleting: RandomStringPunctuationSet?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsSheet(title: "已保存标点集合") {
            Form {
                if sets.isEmpty {
                    ContentUnavailableView("暂无集合", systemImage: "textformat.abc", description: Text("点击右上角加号，保存一套标点范围。"))
                }
                ForEach(sets) { entry in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.name).font(.headline)
                            Text(entry.symbols).font(.body.monospaced()).textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        HStack {
                            Button("使用") { use(entry); dismiss() }
                            Spacer()
                            Button("编辑") { editing = entry }
                            Button("删除", role: .destructive) { deleting = entry }
                        }.buttonStyle(.borderless)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = .init() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增标点集合")
                }
            }
        }
        .sheet(item: $editing) { entry in RandomStringPunctuationSetEditor(initial: entry, save: save) }
        .alert("删除此标点集合？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("删除", role: .destructive) {
                guard let deleting else { return }
                do { try remove(deleting); self.deleting = nil }
                catch { self.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: { Text("删除“\(deleting?.name ?? "")”后，当前输入的标点范围仍会保留。") }
    }
}
