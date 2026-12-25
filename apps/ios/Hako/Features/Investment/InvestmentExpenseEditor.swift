import SwiftUI

struct ExpenseEditor: View {
    private struct Draft: Equatable {
        var date: Date
        var category: String
        var tags: Set<String>
        var note: String
    }
    private enum Page: String, Identifiable {
        case categories, tags, newTag
        var id: Self { self }
    }

    @ObservedObject var store: InvestmentExpenseStore
    let original: ExpenseEntry?
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ExpenseMonth?
    @State private var previewFailed = false
    @State private var amountFocused = false
    @State private var calculator: ExpenseCalculator
    private let initialAmount: String
    @State private var initial: Draft
    @State private var draft: Draft
    @State private var page: Page?
    @State private var error: String?
    @State private var deleting = false
    @State private var newID = UUID().uuidString

    init(store: InvestmentExpenseStore, data: ExpenseMonth, original: ExpenseEntry?, onSaved: @escaping () -> Void) {
        self.store = store; self.original = original; self.onSaved = onSaved
        let day = original?.day ?? (data.month == ExpenseMonth.key() ? ExpenseMonth.dateKey(.now) : data.month + "-01")
        let amount = ExpenseCalculator(cents: original?.cents)
        initialAmount = amount.expression
        _calculator = State(initialValue: amount)
        let start = Draft(date: InvestmentBook.snapshotDateFormatter().date(from: day) ?? InvestmentBook.day(),
                          category: original?.categoryID ?? data.categories.first?.id ?? "",
                          tags: Set(original?.tagIDs ?? []), note: original?.note ?? "")
        _initial = State(initialValue: start)
        _draft = State(initialValue: start)
    }

    private var cents: Int? { calculator.payableCents }
    private var amountIssue: String? {
        guard !calculator.expression.isEmpty else { return nil }
        switch calculator.evaluation {
        case .failure(let issue): return amountFocused ? nil : issue.rawValue
        case .success(let value):
            return value <= 0 && (!amountFocused || calculator.settled) ? "支出金额须大于零。" : nil
        }
    }

    private var valid: Bool {
        cents != nil && draft.note.unicodeScalars.count <= 240 && draft.tags.count <= 128
    }

    var body: some View {
        SettingsSheet(title: original == nil ? "记一笔" : "编辑支出",
                      hasChanges: initial != draft || calculator.expression != initialAmount,
                      isBusy: store.busy, saveEnabled: valid, onSave: submit, saveInProgress: store.busy,
                      saveAccessibilityLabel: "保存支出") {
            InvestmentScroll {
                if let data = store.data {
                    categoryGrid(data)
                    tagGrid(data)
                    VStack(spacing: 0) {
                        InvestmentDatePicker("日期", selection: $draft.date,
                                             earliest: InvestmentBook.snapshotDateFormatter().date(from: "1900-01-01")!,
                                             latest: InvestmentBook.day())
                            .padding(.horizontal, 20).padding(.vertical, 10)
                        Divider().padding(.horizontal, 20)
                        HakoFormTextInput(title: "备注", placeholder: "选填，如午餐、打车", text: $draft.note)
                    }.background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
                    if draft.note.unicodeScalars.count > 240 {
                        Text("备注不能超过 240 个字符。").font(.caption).foregroundStyle(.red)
                    }
                    if original != nil {
                        Button("删除这笔支出") { deleting = true }.buttonStyle(HakoActionButtonStyle(destructive: true))
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if store.data != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        ExpenseAmountInput(title: "金额（人民币）", calculator: $calculator, amountFocused: $amountFocused)
                        budgetHints
                        if let amountIssue { Text(amountIssue).font(.caption).foregroundStyle(.red) }
                    }
                    .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                    .background(HakoStyle.background)
                }
            }
            .disabled(store.busy)
            .scrollDismissesKeyboard(.interactively)
            .hakoDeleteConfirmation(Text("删除这笔支出？"), isPresented: $deleting, disabled: store.busy) {
                if let original { commit(.delete(original.id)) }
            }
            .alert("支出未保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
            .sheet(item: $page) { item in
                switch item {
                case .categories, .tags:
                    ExpenseManager(store: store, tags: item == .tags, changed: applyLabel)
                case .newTag:
                    ExpenseLabelEditor(store: store, tag: true, original: nil, changed: applyLabel)
                }
            }
            .task { if original == nil { amountFocused = true } }
            .task(id: targetMonth) {
                preview = nil
                previewFailed = false
                let month = targetMonth
                guard month != store.data?.month else { return }
                do {
                    let value = try await store.previewMonth(month)
                    if !Task.isCancelled { preview = value }
                } catch {
                    if !Task.isCancelled { previewFailed = true }
                }
            }
        }
    }

    private var targetMonth: String { ExpenseMonth.key(draft.date) }

    @ViewBuilder private var budgetHints: some View {
        let current = targetMonth == store.data?.month ? store.data : preview
        if let current, current.month == targetMonth, current.budget?.configured == true {
            let replacing: Set<String> = cents == nil ? [] : (original.map { [$0.id] } ?? [])
            let suffix = cents == nil ? "" : " · 记账后"
            if let usage = current.projectedUsage(category: draft.category, replacing: replacing, adding: cents ?? 0) {
                ExpenseBudgetHint(title: current.category(draft.category).name + suffix, usage: usage)
            }
            if let usage = current.projectedUsage(category: nil, replacing: replacing, adding: cents ?? 0) {
                ExpenseBudgetHint(title: "月预算" + suffix, usage: usage)
            }
        } else if previewFailed && targetMonth != store.data?.month {
            Text("暂时无法读取所选月份的预算。").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func section(_ tags: Bool) -> some View {
        HStack {
            Text(tags ? "标签" : "分类").font(.subheadline.weight(.semibold))
            if tags { Text("可多选").font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button { page = tags ? .tags : .categories } label: {
                Text("管理").font(.subheadline).frame(minWidth: 44, minHeight: 44)
            }.foregroundStyle(.teal).accessibilityLabel(tags ? "管理标签" : "管理分类")
        }
    }

    private func categoryGrid(_ data: ExpenseMonth) -> some View {
        VStack(spacing: 0) {
            section(false)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 5) {
                ForEach(data.categories + (draft.category.isEmpty ? [.unassigned] : [])) { item in
                    let active = item.id == draft.category
                    Button { draft.category = item.id } label: {
                        VStack(spacing: 5) {
                            ExpenseBadge(label: item)
                            Text(item.name).font(.caption.weight(active ? .semibold : .regular))
                        }.padding(.vertical, 6).frame(maxWidth: .infinity)
                            .background(active ? HakoStyle.background : .clear, in: RoundedRectangle(cornerRadius: 11))
                            .overlay { if active { RoundedRectangle(cornerRadius: 11).stroke(HakoStyle.text, lineWidth: 1.5) } }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(10).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func tagGrid(_ data: ExpenseMonth) -> some View {
        VStack(spacing: 0) {
            section(true)
            ExpenseChips {
                ForEach(data.tags) { tag in
                    let active = draft.tags.contains(tag.id)
                    Button {
                        if active { draft.tags.remove(tag.id) }
                        else { draft.tags.insert(tag.id) }
                    } label: {
                        HStack(spacing: 5) {
                            if active { Image(systemName: "checkmark") }
                            else {
                                Circle().fill(tag.tint).frame(width: 8, height: 8)
                                    .overlay { Circle().strokeBorder(HakoStyle.text.opacity(0.2), lineWidth: 0.5) }
                            }
                            Text(tag.name)
                        }.padding(.horizontal, 10).padding(.vertical, 8)
                            .background(active ? tag.tint.opacity(0.12) : HakoStyle.background, in: RoundedRectangle(cornerRadius: 10))
                            .overlay { if active { RoundedRectangle(cornerRadius: 10).stroke(tag.tint) } }
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityAddTraits(active ? .isSelected : [])
                }
                Button { page = .newTag } label: {
                    Label("新建标签", systemImage: "plus").foregroundStyle(.teal)
                        .padding(.horizontal, 9).frame(minHeight: 44)
                }
            }.font(.subheadline).buttonStyle(.plain).padding(10)
                .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
            if draft.tags.count > 128 { Text("每笔最多选择 128 个标签。").font(.caption).foregroundStyle(.red) }
        }
    }

    private func applyLabel(_ change: ExpenseLabelChange) {
        switch change {
        case .created(let item):
            if item.isTag { draft.tags.insert(item.id) } else { draft.category = item.id }
        case .removed(let item, let target):
            if item.isTag {
                draft.tags.remove(item.id); initial.tags.remove(item.id)
            } else {
                if draft.category == item.id { draft.category = target }
                if initial.category == item.id { initial.category = target }
            }
        }
    }

    private func submit() {
        guard valid, let cents, calculator.settle() else { return }
        amountFocused = false
        let entry = ExpenseEntry(id: original?.id ?? newID, day: ExpenseMonth.dateKey(draft.date),
                                 clock: original?.clock ?? ExpenseMonth.clock(), cents: cents,
                                 categoryID: draft.category, tagIDs: draft.tags.sorted(),
                                 note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines))
        commit(.save(entry))
    }

    private func commit(_ change: ExpenseChange) {
        Task {
            do { try await store.save(change); onSaved(); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}
