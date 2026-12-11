import SwiftUI

struct InvestmentCostAdjustmentEditor: View {
    @ObservedObject var store: InvestmentStore
    let account: InvestmentAccount
    let asset: InvestmentAsset
    let event: InvestmentEvent?
    private let openedEvents: [InvestmentEvent]
    private let initialPrice: String
    @State private var price: String
    @State private var note: String
    @State private var saving = false
    @State private var error: String?
    @State private var confirmsDeletion = false
    @Environment(\.dismiss) private var dismiss

    init(store: InvestmentStore, account: InvestmentAccount, asset: InvestmentAsset, event: InvestmentEvent? = nil) {
        self.store = store; self.account = account; self.asset = asset; self.event = event
        let current = store.book.account(account.id) ?? account
        openedEvents = current.events
        let position = event.flatMap { store.book.positionBefore($0, accountID: account.id) }
            ?? (try? store.book.ledger(current))?.positions[asset.id] ?? InvestmentPosition()
        let cost = event?.price ?? (position.quantity == 0 ? 0 : position.netCost / (position.quantity * asset.multiplier))
        let text = InvestmentPrecision.string(cost, unitPrice: true)
        initialPrice = text; _price = State(initialValue: text)
        _note = State(initialValue: event?.note ?? "")
    }

    private var day: Date { event?.day ?? InvestmentBook.day() }
    private var hasChanges: Bool { price != initialPrice || note != (event?.note ?? "") }
    private var before: InvestmentPosition {
        if let event { return store.book.positionBefore(event, accountID: account.id) ?? InvestmentPosition() }
        return store.book.account(account.id).flatMap { try? store.book.ledger($0) }?.positions[asset.id] ?? InvestmentPosition()
    }

    var body: some View {
        SettingsSheet(title: "调整成本价", hasChanges: hasChanges, isBusy: saving || store.saving,
                      saveEnabled: hasChanges && !account.isArchived && before.quantity > 0,
                      onSave: { Task { await save() } }, saveInProgress: saving,
                      saveAccessibilityLabel: "保存成本价调整") {
            Form {
                Section {
                    LabeledContent("账户", value: account.name)
                    LabeledContent("标的", value: asset.displayName)
                    LabeledContent("生效日期", value: InvestmentText.date(day))
                    LabeledContent("持仓数量（不变）", value: InvestmentText.number(before.quantity))
                    LabeledContent("原成本总额", value: InvestmentText.money(before.netCost, account.currency))
                    if before.quantity > 0 {
                        LabeledContent("原成本价", value: InvestmentText.price(before.netCost / (before.quantity * asset.multiplier), account.currency))
                    }
                    HakoFormTextInput(title: "调整后成本价（\(account.currency.rawValue)）", placeholder: "允许零成本和负成本，最多四位小数",
                                      text: $price, keyboard: .numbersAndPunctuation)
                    if let target = try? InvestmentPrecision.parseCost(price) {
                        let cost = before.quantity * target * asset.multiplier
                        LabeledContent("调整后成本总额", value: InvestmentText.money(cost, account.currency))
                        LabeledContent("当日盈亏修正", value: InvestmentText.money(before.netCost - cost, account.currency, signed: true))
                    }
                } footer: {
                    Text("先通过买卖对齐实际持仓数量，再修改成本价。数量和现金保持不变；成本差额计入记录当天的盈亏，月累计和收益率沿用现有计算规则。仅能新增今天的记录，编辑保留原日期。")
                }
                Section { HakoFormTextInput(title: "备注", placeholder: "选填", text: $note, lineLimit: 2...6) }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
                if event != nil {
                    Section {
                        HakoDeleteButton(title: "删除成本调整记录") { confirmsDeletion = true }
                            .disabled(saving || store.saving || account.isArchived).investmentListRow()
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .hakoDeleteConfirmation(Text("删除这笔成本调整？"), isPresented: $confirmsDeletion,
                message: Text("删除后按原流水重新计算成本、盈亏和相关快照，数量与现金不变。"), disabled: saving || store.saving) {
                Task { await delete() }
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true; defer { saving = false }
        do {
            var record = event ?? InvestmentEvent(day: day, kind: .costAdjustment, assetID: asset.id)
            record.price = try InvestmentPrecision.parseCost(price)
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            record.note = trimmed.isEmpty ? nil : trimmed
            try await store.update { book in
                guard book.account(account.id)?.events == openedEvents else {
                    throw InvestmentError.invalid("账户流水已变化，请重新打开并核对当前持仓和成本。")
                }
                if let event { try book.replaceEvent(event, with: record, accountID: account.id) }
                else { try book.post(record, accountID: account.id) }
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func delete() async {
        guard let event, !saving else { return }
        saving = true; defer { saving = false }
        do {
            try await store.update { try $0.deleteEvent(event, accountID: account.id) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
