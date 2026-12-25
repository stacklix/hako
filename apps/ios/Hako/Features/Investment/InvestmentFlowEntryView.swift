import SwiftUI

struct InvestmentFlowEntryRequest: Identifiable {
    enum Action: String, CaseIterable, Identifiable {
        case buy = "买入 / 投入", sell = "卖出 / 取出", distribution = "分红 / 送股", transfer = "账户间转账"
        case deposit = "入金", withdrawal = "出金", income = "收益 / 利息", cashBalance = "调整现金余额"
        case assetBalance = "调整标的余额", cost = "调整成本价", margin = "保证金划转", settlement = "期货实际结算"
        case insurance = "保单部分提取", newAsset = "录入新资产"
        var id: Self { self }
        var requiresAsset: Bool { ![.transfer, .deposit, .withdrawal, .cashBalance, .newAsset].contains(self) }

        func supports(_ kind: InvestmentKind) -> Bool {
            switch self {
            case .buy, .sell: true
            case .distribution: kind.supportsCashDividends
            case .income: kind == .wealth || kind.isTermDeposit
            case .assetBalance: kind.usesBalance || kind == .crypto
            case .cost: [.stock, .etf, .fund].contains(kind)
            case .margin: kind.usesMargin
            case .settlement: kind == .future
            case .insurance: kind == .insurance
            default: false
            }
        }
    }
    let id = UUID()
    let accountID: UUID
    let assetID: UUID?
    let action: Action
}

struct InvestmentFlowEntryButton: View {
    @ObservedObject var store: InvestmentStore
    let preferredAccountID: UUID?
    var onChoose: () -> Void = {}
    @State private var choosing = false
    @State private var pending: InvestmentFlowEntryRequest?
    @State private var editing: InvestmentFlowEntryRequest?

    var body: some View {
        Button { choosing = true } label: {
            Label("记一笔", systemImage: "plus").font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(HakoStyle.text, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(HakoStyle.card)
        }
        .buttonStyle(.plain)
        .disabled(!store.hasLoaded || store.saving || store.loadError != nil || !store.book.accounts.contains { !$0.isArchived })
        .sheet(isPresented: $choosing, onDismiss: {
            editing = pending
            pending = nil
        }) {
            InvestmentFlowEntryPicker(store: store, preferredAccountID: preferredAccountID) { request in
                onChoose()
                pending = request
                choosing = false
            }
        }
        .sheet(item: $editing) { request in
            InvestmentFlowEntryEditor(store: store, request: request)
        }
    }
}

struct InvestmentFlowEntryPicker: View {
    @ObservedObject var store: InvestmentStore
    let preferredAccountID: UUID?
    let choose: (InvestmentFlowEntryRequest) -> Void
    @State private var accountID: UUID?
    @State private var assetID: UUID?
    @State private var action = InvestmentFlowEntryRequest.Action.buy
    private var accounts: [InvestmentAccount] { store.book.accounts.filter { !$0.isArchived } }
    private var account: InvestmentAccount? { accountID.flatMap { store.book.account($0) } }
    private var assets: [InvestmentAsset] {
        guard let account else { return [] }
        let held = Set(account.events.compactMap(\.assetID))
        return store.book.assets.values.filter { asset in
            action.supports(asset.kind) && (try? asset.validateEntry(in: account)) != nil
                && (action == .buy || held.contains(asset.id))
        }.sorted {
            $0.displayName == $1.displayName ? $0.id.uuidString < $1.id.uuidString : $0.displayName < $1.displayName
        }
    }
    private var canContinue: Bool {
        guard let account, !account.isArchived, store.loadError == nil, !store.saving else { return false }
        if action == .transfer { return accounts.contains { $0.id != account.id } }
        return !action.requiresAsset || assets.contains { $0.id == assetID }
    }

    var body: some View {
        SettingsSheet(title: "记一笔") {
            Form {
                Section {
                    Picker("所属账户", selection: $accountID) {
                        Text("请选择").tag(nil as UUID?)
                        ForEach(accounts) { Text($0.name + " · " + $0.currency.rawValue).tag(Optional($0.id)) }
                    }.investmentListRow()
                    Picker("流水类型", selection: $action) {
                        ForEach(InvestmentFlowEntryRequest.Action.allCases) { Text($0.rawValue).tag($0) }
                    }.investmentListRow()
                    if action.requiresAsset {
                        Picker("标的", selection: $assetID) {
                            Text("请选择").tag(nil as UUID?)
                            ForEach(assets) { asset in
                                Text(asset.displayName + " · " + asset.displayCode).tag(Optional(asset.id))
                            }
                        }.investmentListRow()
                    }
                }
                if action.requiresAsset && assets.isEmpty {
                    Section {
                        Text("此账户暂无适用于该类型的标的。可切换类型，或先录入新资产。")
                            .font(.footnote).foregroundStyle(.secondary).investmentListRow()
                        Button("录入新资产") { action = .newAsset }.investmentListRow()
                    }
                }
                if action == .transfer && accounts.count < 2 {
                    Section { Text("账户间转账需要至少两个未归档账户。").font(.footnote).foregroundStyle(.secondary).investmentListRow() }
                }
                if action == .buy || action == .sell {
                    Section { Text("交易费用在下一步随买卖一同录入，计入实际现金变动。").font(.footnote).foregroundStyle(.secondary).investmentListRow() }
                }
                Section {
                    Button("继续填写") {
                        guard let accountID, canContinue else { return }
                        choose(.init(accountID: accountID, assetID: action.requiresAsset ? assetID : nil, action: action))
                    }.buttonStyle(HakoActionButtonStyle()).disabled(!canContinue)
                        .investmentListRow().listRowBackground(Color.clear)
                }
            }
        }
        .onAppear {
            if accountID == nil {
                accountID = accounts.first { $0.id == preferredAccountID }?.id ?? accounts.first?.id
            }
            selectAsset()
        }
        .onChange(of: accountID) { selectAsset() }
        .onChange(of: action) { selectAsset() }
        .onChange(of: store.bookVersion) {
            if !accounts.contains(where: { $0.id == accountID }) { accountID = accounts.first?.id }
            selectAsset()
        }
    }

    private func selectAsset() {
        if !assets.contains(where: { $0.id == assetID }) { assetID = assets.first?.id }
    }
}

struct InvestmentFlowEntryEditor: View {
    @ObservedObject var store: InvestmentStore
    let request: InvestmentFlowEntryRequest
    @StateObject private var note = InvestmentEventNoteDraft()

    var body: some View {
        editor.environment(\.investmentWholeRowFocus, true).environment(\.investmentEventNote, note)
    }

    @ViewBuilder private var editor: some View {
        if let account = store.book.account(request.accountID), !account.isArchived {
            switch request.action {
            case .deposit: InvestmentCashEditor(store: store, account: account, kind: .deposit)
            case .withdrawal: InvestmentCashEditor(store: store, account: account, kind: .withdrawal)
            case .cashBalance: InvestmentCashEditor(store: store, account: account, kind: .adjustment)
            case .transfer: InvestmentTransferEditor(store: store, account: account)
            case .newAsset: InvestmentAssetEditor(store: store, accountID: account.id)
            default:
                if let asset = store.book.asset(request.assetID) { assetEditor(account, asset: asset) }
                else { unavailable }
            }
        } else { unavailable }
    }

    @ViewBuilder private func assetEditor(_ account: InvestmentAccount, asset: InvestmentAsset) -> some View {
        switch request.action {
        case .buy: InvestmentTradeEditor(store: store, account: account, asset: asset, kind: .buy, inSheet: true)
        case .sell: InvestmentTradeEditor(store: store, account: account, asset: asset, kind: .sell, inSheet: true)
        case .distribution: InvestmentHoldingAdjustmentEditor(store: store, account: account, asset: asset)
        case .income: InvestmentTradeEditor(store: store, account: account, asset: asset, kind: .income, inSheet: true)
        case .assetBalance: InvestmentHoldingAdjustmentEditor(store: store, account: account, asset: asset)
        case .cost: InvestmentCostAdjustmentEditor(store: store, account: account, asset: asset)
        case .margin: InvestmentMarginTransferEditor(store: store, account: account, asset: asset)
        case .settlement: InvestmentFuturesSettlementEditor(store: store, account: account, asset: asset)
        case .insurance: InvestmentTradeEditor(store: store, account: account, asset: asset, kind: .insuranceWithdrawal, inSheet: true)
        default: unavailable
        }
    }

    private var unavailable: some View {
        SettingsSheet(title: "记一笔") {
            ContentUnavailableView("账户或标的已变更", systemImage: "exclamationmark.circle",
                                   description: Text("请关闭后重新选择未归档的账户和标的。"))
        }
    }
}
