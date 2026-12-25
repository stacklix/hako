import SwiftUI

enum ExpenseLabelChange {
    case created(ExpenseLabel)
    case removed(ExpenseLabel, String)
}

struct ExpenseManager: View {
    @ObservedObject var store: InvestmentExpenseStore
    @State private var tags: Bool
    private struct Edit: Identifiable {
        let original: ExpenseLabel?
        var id: String { original?.id ?? "" }
    }
    @State private var selected: Edit?
    let changed: (ExpenseLabelChange) -> Void

    init(store: InvestmentExpenseStore, tags: Bool = false, changed: @escaping (ExpenseLabelChange) -> Void = { _ in }) {
        self.store = store; self.changed = changed
        _tags = State(initialValue: tags)
    }

    var body: some View {
        SettingsSheet(title: "分类与标签", isBusy: store.busy) {
            InvestmentScroll {
                Picker("管理内容", selection: $tags) {
                    Text("分类").tag(false)
                    Text("标签").tag(true)
                }.pickerStyle(.segmented)
                if let data = store.data {
                    let labels = tags ? data.tags : data.categories
                    HStack {
                        Text("共 \(labels.count) 个" + (tags ? "标签" : "分类")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button { selected = Edit(original: nil) } label: {
                            Label(tags ? "新建标签" : "新建分类", systemImage: "plus").font(.subheadline).frame(minHeight: 44)
                        }.foregroundStyle(.teal)
                    }
                    if labels.isEmpty {
                        ContentUnavailableView(tags ? "还没有标签" : "还没有分类", systemImage: tags ? "tag" : "square.grid.2x2")
                    } else {
                        InvestmentCard {
                            ForEach(labels) { item in
                                if item.id != labels.first?.id { Divider() }
                                Button { selected = Edit(original: item) } label: {
                                    HStack(spacing: 12) {
                                        ExpenseBadge(label: item)
                                        Text(item.name).font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text("\(item.count) 笔").font(.caption).foregroundStyle(.secondary)
                                        InvestmentChevron()
                                    }.frame(minHeight: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .sheet(item: $selected) { edit in
                ExpenseLabelEditor(store: store, tag: tags, original: edit.original, changed: changed)
            }
        }
    }
}

struct ExpenseLabelEditor: View {
    @ObservedObject var store: InvestmentExpenseStore
    let tag: Bool
    let original: ExpenseLabel?
    let changed: (ExpenseLabelChange) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ExpenseLabel
    @State private var error: String?
    @State private var deleting = false
    @State private var confirmedTarget: String?

    init(store: InvestmentExpenseStore, tag: Bool, original: ExpenseLabel?, changed: @escaping (ExpenseLabelChange) -> Void) {
        self.store = store; self.tag = tag; self.original = original; self.changed = changed
        _draft = State(initialValue: original ?? ExpenseLabel(name: "", color: tag ? .teal : .blue, icon: tag ? "tag" : "study"))
    }

    private var kind: String { tag ? "标签" : "分类" }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var issue: String? {
        guard !name.isEmpty else { return nil }
        if name.unicodeScalars.count > 16 || name.contains(where: \.isNewline) {
            return "名称请使用 1 至 16 个字符，不能换行。"
        }
        if !tag && name == "未分类" { return "请换一个分类名称。" }
        if let data = store.data, (tag ? data.tags : data.categories).contains(where: {
            $0.id != draft.id && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) { return "已有同名" + kind + "。" }
        return nil
    }

    var body: some View {
        SettingsSheet(title: (original == nil ? "新建" : "编辑") + kind,
                      hasChanges: original.map { $0 != draft } ?? !draft.name.isEmpty,
                      isBusy: store.busy, saveEnabled: !name.isEmpty && issue == nil,
                      onSave: save, saveInProgress: store.busy,
                      saveAccessibilityLabel: "保存" + kind) {
            InvestmentScroll {
                HakoFormTextInput(title: kind + "名称", placeholder: tag ? "例如，差旅" : "例如，学习",
                                  text: $draft.name, lineLimit: 1...1)
                    .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
                if let issue { Text(issue).font(.caption).foregroundStyle(.red) }
                if !tag { icons }
                palette
                if let original { deleteButton(for: original) }
            }
            .disabled(store.busy)
            .alert("未能保存" + kind, isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    @ViewBuilder
    private func deleteButton(for item: ExpenseLabel) -> some View {
        let button = Button("删除" + kind, role: .destructive) { deleting = true }
            .buttonStyle(HakoActionButtonStyle(destructive: true))
        if !tag && item.count > 0 {
            button.sheet(isPresented: $deleting, onDismiss: {
                // Wait until the confirmation is gone before the save can dismiss the editor.
                guard let target = confirmedTarget else { return }
                confirmedTarget = nil
                remove(item, target: target)
            }) {
                ExpenseCategoryDeletion(store: store, category: item) { target in
                    confirmedTarget = target
                    deleting = false
                }
            }
        } else {
            let message = item.count == 0 ? "暂无支出使用此" + kind + "。" : "将从 \(item.count) 笔支出中移除该标签，支出记录会保留。"
            button.hakoDeleteConfirmation(Text("删除\(kind)「\(item.name)」？"), isPresented: $deleting,
                                          message: Text(message + (tag ? "" : "该分类在各月的预算也会移除。")), disabled: store.busy) {
                remove(item, target: "")
            }
        }
    }

    private func remove(_ item: ExpenseLabel, target: String) {
        commit(.removeLabel(item, target: target), event: .removed(item, target))
    }

    private var icons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("图标").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                ForEach(ExpenseLabel.icons, id: \.id) { icon in
                    let selected = draft.icon == icon.id
                    Button { draft.icon = icon.id } label: {
                        Image(systemName: icon.symbol)
                            .foregroundStyle(selected ? draft.badgeInk : HakoStyle.muted)
                            .frame(width: 40, height: 40).background(selected ? draft.badgeFill : .clear, in: Circle())
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel(icon.title).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(9).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("颜色").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5)) {
                ForEach(ExpenseLabel.colors) { swatch in
                    let selected = draft.color == swatch.value
                    Button { draft.color = swatch.value } label: {
                        Circle().fill(swatch.tint).frame(width: 30, height: 30)
                            .overlay {
                                if selected {
                                    Circle().stroke(HakoStyle.text, lineWidth: 2).padding(-4)
                                    Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(HakoStyle.card)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityLabel(swatch.name).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(9).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))

            ColorPicker(selection: customColor, supportsOpacity: false) {
                HStack {
                    Text("自定义颜色")
                    Spacer()
                    Text(draft.color.hex).font(.subheadline.monospaced()).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityLabel("自定义颜色")
            .accessibilityValue(draft.color.hex)
        }
    }

    private var customColor: Binding<CGColor> {
        Binding(get: { draft.color.pickerColor }, set: { selected in
            if let color = ExpenseColor(pickerColor: selected) { draft.color = color }
        })
    }

    private func save() {
        var item = draft
        item.name = name
        commit(.saveLabel(item), event: original == nil ? .created(item) : nil)
    }

    private func commit(_ change: ExpenseChange, event: ExpenseLabelChange?) {
        Task {
            do {
                try await store.save(change)
                if let event { changed(event) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ExpenseCategoryDeletion: View {
    @ObservedObject var store: InvestmentExpenseStore
    let category: ExpenseLabel
    let confirm: (String) -> Void
    @State private var target = ExpenseLabel.unassigned.id

    var body: some View {
        SettingsSheet(title: "删除分类", isBusy: store.busy, detents: [.medium, .large],
                      closeAccessibilityLabel: "取消删除") {
            InvestmentScroll {
                Text("删除「\(category.name)」后，\(category.count) 笔支出会转入所选分类，金额不变。该分类在各月的预算会移除，不转移到其他分类。")
                    .font(.subheadline).foregroundStyle(.secondary)
                InvestmentCard {
                    LabeledContent("支出转至") {
                        Picker("支出转至", selection: $target) {
                            Text(ExpenseLabel.unassigned.name).tag(ExpenseLabel.unassigned.id)
                            ForEach(store.data?.categories.filter { $0.id != category.id } ?? []) { item in
                                Text(item.name).tag(item.id)
                            }
                        }.pickerStyle(.menu).labelsHidden()
                    }
                }
                Button("确认删除", role: .destructive) { confirm(target) }
                    .buttonStyle(HakoActionButtonStyle(destructive: true))
            }
            .disabled(store.busy || store.data == nil)
        }
    }
}
