import Combine
import Foundation

@MainActor
final class InvestmentStore: ObservableObject {
    static let shared = InvestmentStore()

    private(set) var bookVersion = UUID()
    private(set) var presentation = InvestmentPresentation(book: InvestmentBook())
    @Published private(set) var book = InvestmentBook() {
        didSet { bookVersion = UUID() }
    }
    @Published private(set) var loadError: String?
    @Published private(set) var configuredSources: Set<InvestmentQuoteSource> = []
    @Published private(set) var refreshing = false
    @Published private(set) var quoteStatus = ""
    @Published private(set) var snapshotSaveError: String?
    @Published var showsArchived = UserDefaults.standard.bool(forKey: "investment.showArchived") {
        didSet { UserDefaults.standard.set(showsArchived, forKey: "investment.showArchived") }
    }
    var visibleAccounts: [InvestmentAccount] { book.visibleAccounts(showArchived: showsArchived) }
    @Published var showsZeroPositions = UserDefaults.standard.bool(forKey: "investment.showZeroPositions") {
        didSet { UserDefaults.standard.set(showsZeroPositions, forKey: "investment.showZeroPositions") }
    }
    @Published var insuranceGainBasis = InvestmentInsuranceGainBasis(rawValue:
        UserDefaults.standard.string(forKey: "investment.insuranceGainBasis") ?? "") ?? .cashValue {
        didSet { UserDefaults.standard.set(insuranceGainBasis.rawValue, forKey: "investment.insuranceGainBasis") }
    }

    private let authentication: any AuthenticatedServerAccess
    private let records = InvestmentServerRecords()
    private var quoteCalendars: [InvestmentTradingCalendar] = []
    private var serverState: InvestmentServerState?
    private var serverContext: String?
    private var loadedScope: String?
    @Published private(set) var cacheError: String?
    private var cacheWasCleared = false
    private var lastServerReadSucceeded = false
    private let diskCache = InvestmentDiskCache.shared
    var dataCacheScope: String { (authentication.serverURL + "\n" + authentication.username).consoleDigest }
    private var authenticationChanges: AnyCancellable?
    @Published private(set) var loading = false
    @Published private(set) var saving = false

    init(authentication: (any AuthenticatedServerAccess)? = nil) {
        let access = authentication ?? AuthenticatedServerService.shared
        self.authentication = access
        authenticationChanges = access.changes.sink { [weak self] in
            Task { @MainActor in self?.discardExpiredSession() }
        }
    }
    private var loaded = false
    @Published private(set) var ledgerRevision = UUID()
    private let updatePipeline = InvestmentUpdatePipeline()
    private let automaticRefreshHistory = InvestmentAutomaticRefreshHistory()
    private var forceLatestRequested = false
    @Published private var updateStatusOwner: UUID?
    private lazy var updateProgress = InvestmentRefreshProgress { [weak self] in self?.snapshotUpdateStatus = $0 }
    @Published private(set) var snapshotUpdateStatus: InvestmentRefreshStatus?
    @Published private(set) var snapshotWriteRunning = false
    @Published private(set) var snapshotCalculationRunning = false
    var updateRunning: Bool { updateStatusOwner != nil || loading || refreshing || saving || snapshotWriteRunning }
    private var cryptoCatalog: (loadedAt: Date, entries: [InvestmentAsset])?
    private var cryptoCatalogRequest: Task<[InvestmentAsset], Error>?
    private var selectedInstruments: [String: InvestmentAsset] = [:]
    var hasLoaded: Bool { loaded }
    var configured: Bool { !configuredSources.isEmpty }
    var marketQuoteIDs: Set<UUID> { Set(book.assets.values.filter { $0.usesTushareEquityData || $0.usesEastmoneyMarketData || $0.usesUSEquityClose }.map(\.id)) }
    var canRefresh: Bool { configured || !marketQuoteIDs.isEmpty || !rateCurrencies.isEmpty || !publicQuoteIDs.isEmpty }
    func entryEditorStore(book: InvestmentBook) -> InvestmentStore {
        let preview = InvestmentStore(authentication: authentication)
        preview.book = book
        preview.configuredSources = configuredSources
        preview.selectedInstruments = selectedInstruments
        preview.cryptoCatalog = cryptoCatalog
        preview.quoteCalendars = quoteCalendars
        // No server state/session is installed: an editor cannot write through this store.
        return preview
    }
    var rateCurrencies: Set<InvestmentCurrency> {
        guard !book.accounts.isEmpty else { return [] }
        var currencies = Set(book.accounts.map(\.currency)).subtracting([.cny]).union([.usd])
        if book.accounts.contains(where: { account in
            account.events.contains { book.asset($0.assetID)?.isStockConnect == true }
        }) {
            currencies.insert(.hkd)
        }
        return currencies
    }

    private static let bookPath = "/api/v1/investment/book"

    private func discardExpiredSession() {
        let scopeChanged = loadedScope.map { $0 != dataCacheScope } ?? false
        let sessionChanged = serverContext.map { $0 != authentication.requestContext } ?? false
        let signedOut = loadedScope != nil && (authentication.logoutPending || (!authentication.authenticated && !authentication.hasSavedSession))
        guard scopeChanged || sessionChanged || signedOut else { return }
        updatePipeline.cancel()
        forceLatestRequested = false
        updateProgress.setStage(nil)
        updateStatusOwner = nil
        ledgerRevision = UUID()
        self.serverContext = nil
        loadedScope = nil
        serverState = nil
        quoteCalendars = []
        lastServerReadSucceeded = false
        loaded = false
        presentation = InvestmentPresentation(book: InvestmentBook())
        book = InvestmentBook()
    }

    func load(force: Bool = false, scheduleSnapshots: Bool = false) async {
        await InvestmentDiagnostics.run("读取投资账本") {
            await readBook(force: force, scheduleSnapshots: scheduleSnapshots)
        }
    }

    private func readBook(force: Bool, scheduleSnapshots: Bool) async {
        discardExpiredSession()
        guard !loading, !saving, force || !loaded || cacheWasCleared else { return }
        loading = true
        defer { loading = false }
        do {
            let scope = dataCacheScope
            let restoration = Task { await authentication.restore() }
            if !loaded, !cacheWasCleared, let cached = try? await diskCache.restoredBook(scope: scope) {
                // A local saved session is required before exposing account data.
                if !authentication.authenticated && !authentication.hasSavedSession { await restoration.value }
                if scope == dataCacheScope, !authentication.logoutPending,
                   authentication.authenticated || authentication.hasSavedSession {
                    try await publish(cached.book, scope: scope)
                    serverState = cached.state; quoteCalendars = cached.state.calendars ?? []; loadedScope = scope
                    loaded = true; loadError = nil
                }
            }
            await restoration.value
            guard authentication.authenticated else {
                throw InvestmentError.invalid("请先在 Hako 设置中登录服务端。")
            }
            let context = authentication.requestContext
            guard scope == dataCacheScope else { throw CancellationError() }
            if loaded { serverContext = context }
            configuredSources = Set(keys().keys)
            if loaded, !force {
                if scheduleSnapshots { scheduleDailySnapshots() }
                return
            }
            lastServerReadSucceeded = false
            let data = try await authentication.send(Self.bookPath, method: "GET", body: nil, logSource: .hako)
            try Task.checkCancellation()
            guard context == authentication.requestContext else { throw CancellationError() }
            let state = try await Task.detached { try InvestmentServerPayload.decode(InvestmentServerState.self, from: data) }.value
            HakoExecutionDiagnostics.record("服务端账本状态", detail: "版本 \(state.revision)，代次 \(state.generation)；快照截止 \(state.through ?? "无")；待重算起点 \(state.dirtyFrom ?? "无")。总快照 \(state.tables["investment_daily_snapshots"]?.count ?? 0) 条，账户快照 \(state.tables["investment_account_daily_snapshots"]?.count ?? 0) 条。")
            if let dirty = state.dirtyFrom.flatMap(records.day.date(from:)), dirty < InvestmentBook.day(),
               serverState?.revision != state.revision || serverState?.dirtyFrom != state.dirtyFrom {
                HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照失效"), detail:
                    "发现服务端已有的历史待重算标记；读取不会导致失效。\n读取前：" + (serverState?.snapshotLogSummary ?? "尚未读取账本。")
                    + "\n读取后：" + state.snapshotLogSummary + "\n具体写入来源需结合快照提交／确认记录或服务端 investment_snapshot_invalidated 日志。")
            }
            if !loaded || (serverState?.generation != state.generation || serverState?.revision != state.revision)
                || quoteCalendars != (state.calendars ?? []) {
                let decoded = try await Task.detached { try InvestmentServerRecords().decode(state) }.value
                try await publish(try await restoringMarketQuotes(in: decoded, scope: scope), context: context)
            } else if presentation.day != InvestmentBook.day() {
                try await publish(book, context: context)
            }
            serverContext = context
            loadedScope = scope
            serverState = state
            quoteCalendars = state.calendars ?? []
            loaded = true
            lastServerReadSucceeded = true
            cacheWasCleared = false
            loadError = nil
            await persistCache(state, scope: scope)
            configuredSources = Set(keys().keys)
            if scheduleSnapshots { scheduleDailySnapshots() }
        } catch is CancellationError {
            HakoExecutionDiagnostics.record("读取投资账本取消", state: .cancelled)
            return
        } catch let error as ServerHTTPError where error.status == 404 {
            loadError = "当前 Hako 服务端版本还未提供投资账本接口。"
        } catch {
            let decodingDetail = (error as? InvestmentServerResponseError).map { "\n解析详情：" + $0.diagnosticDescription } ?? ""
            HakoExecutionDiagnostics.record("读取投资账本失败", state: .failed, detail: HakoExecutionDiagnostics.failure(error) + decodingDetail)
            if loaded { quoteStatus = error.localizedDescription }
            else { loadError = error.localizedDescription }
        }
    }

    private func publish(_ source: InvestmentBook, context: String? = nil, scope: String? = nil) async throws {
        let prepared = await HakoExecutionDiagnostics.measure("计算账户与持仓汇总", success: { _ in "已准备账户、持仓与组合汇总。" }) {
            await Task.detached(priority: .userInitiated) { InvestmentPresentation(book: source) }.value
        }
        if let context, context != authentication.requestContext { throw CancellationError() }
        if let scope {
            guard scope == dataCacheScope, !authentication.logoutPending,
                  authentication.authenticated || authentication.hasSavedSession else { throw CancellationError() }
        }
        presentation = prepared
        book = source
    }

    func loadForSynchronization() async throws {
        updatePipeline.cancel()
        forceLatestRequested = false
        updateProgress.setStage(nil)
        lastServerReadSucceeded = false
        await load(force: true, scheduleSnapshots: false)
        try Task.checkCancellation()
        guard lastServerReadSucceeded else {
            throw InvestmentError.invalid(loadError ?? (quoteStatus.isEmpty ? "本次未能读取服务端投资账本，请检查网络后重试。" : quoteStatus))
        }
    }

    func exportLedger() async throws -> Data {
        await authentication.restore()
        guard authentication.authenticated else {
            throw InvestmentError.invalid("请先在 Hako 设置中登录服务端。")
        }
        let context = authentication.requestContext
        do {
            let data = try await authentication.send("/api/v1/investment/export", method: "GET", body: nil, logSource: .hako)
            try Task.checkCancellation()
            guard context == authentication.requestContext else { throw CancellationError() }
            guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
                throw InvestmentError.invalid("服务端返回的账本压缩包无效。")
            }
            return data
        } catch let error as ServerHTTPError where error.status == 404 {
            throw InvestmentError.invalid("请先升级 Hako 服务端，再导出账本。")
        } catch let error as ServerHTTPError where error.code == "storage_unavailable" {
            throw InvestmentError.invalid("暂时无法读取服务端账本，请稍后重试。")
        }
    }

    func update(scheduleSnapshots: Bool = true, note: String? = nil, _ change: (inout InvestmentBook) throws -> Void) async throws {
        try await InvestmentDiagnostics.run("保存投资账本变更") {
            try await updateBook(scheduleSnapshots: scheduleSnapshots) { draft in
                let previous = draft
                try change(&draft)
                if let note { try draft.annotateNewEvents(comparedTo: previous, note: note) }
            }
        }
    }

    private func updateBook(scheduleSnapshots: Bool, _ change: (inout InvestmentBook) throws -> Void) async throws {
        if cacheWasCleared {
            await load(force: true, scheduleSnapshots: scheduleSnapshots)
            guard lastServerReadSucceeded else { throw InvestmentError.invalid("请恢复服务端连接后再保存。") }
        }
        while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        try checkWritable()
        var draft = book
        try change(&draft)
        if let state = serverState {
            for asset in draft.assets.values where book.assets[asset.id] == nil && !asset.kind.isManual && (draft.quotes[asset.id]?.isEmpty ?? true) {
                draft.addQuotes(try records.sharedQuotes(for: asset, in: state), assetID: asset.id)
            }
        }
        let validatedVersion = bookVersion
        try await HakoExecutionDiagnostics.measure("校验标的变更") {
            try await validateCatalogChanges(draft, previous: book)
        }
        while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        guard validatedVersion == bookVersion else { throw InvestmentError.invalid("账本版本已变更，请核对后再保存。") }
        var dirty = serverState?.dirtyFrom
        let snapshotSource = draft, priorState = serverState, priorBook = book
        let firstChanged: Date? = try await HakoExecutionDiagnostics.measure("检查历史快照影响范围", success: {
            $0.map { "需要从 " + InvestmentText.date($0) + " 重新计算快照。" } ?? "无须重算历史快照。"
        }) {
            try await Task.detached {
                snapshotSource.snapshotInputChange(comparedTo: try priorState.map { try InvestmentServerRecords().decode($0) } ?? priorBook)
            }.value
        }
        guard validatedVersion == bookVersion else { throw InvestmentError.invalid("账本版本已变更，请核对后再保存。") }
        if let first = firstChanged {
            draft.invalidateDailySnapshots(from: first)
            let day = records.day.string(from: first)
            dirty = min(day, dirty ?? day)
        }
        if let previous = book.dailySnapshots?.through, let next = draft.dailySnapshots?.through, next < previous {
            let day = records.day.string(from: InvestmentBook.addDays(1, to: next))
            dirty = min(day, dirty ?? day)
        }
        // The API writes source records and derived snapshots separately. Prune only
        // snapshot references first; all account/holding/event deletions remain one input write.
        // Mark them dirty so a failed deletion can rebuild the retained account's history.
        let deletedAccounts = Set(book.accounts.map(\.id)).subtracting(draft.accounts.map(\.id))
        var cleanup = book
        var pruning = false
        if let histories = book.dailySnapshots?.accountValues,
           histories.keys.contains(where: { deletedAccounts.contains($0) }) {
            cleanup.dailySnapshots?.accountValues = histories.filter { !deletedAccounts.contains($0.key) }
            pruning = true
        }
        if pruning {
            let remaining = Set(draft.accounts.flatMap(\.events).map(\.id))
            let first = book.accounts.flatMap(\.events).filter { !remaining.contains($0.id) }.map(\.day).min()
                ?? book.earliest
            if let first {
                let day = records.day.string(from: first)
                dirty = min(day, dirty ?? day)
            }
            try await write(cleanup, dirtyFrom: dirty, includeInputs: false, includeSnapshots: true)
        }
        draft.dailySnapshots = book.dailySnapshots
        do { try await write(draft, dirtyFrom: dirty, includeInputs: true, includeSnapshots: false) }
        catch {
            if scheduleSnapshots { scheduleDailySnapshots() }
            throw error
        }
        if scheduleSnapshots { scheduleDailySnapshots() }
    }

    func agentSnapshot() throws -> InvestmentAgentSnapshot {
        discardExpiredSession()
        guard loaded, let state = serverState, let context = serverContext, context == authentication.requestContext else {
            throw InvestmentError.invalid(loadError ?? "请先读取服务端投资账本。")
        }
        return InvestmentAgentSnapshot(book: book, session: ledgerRevision, generation: state.generation, revision: state.revision,
                                       dirtyFrom: state.dirtyFrom.flatMap(records.day.date(from:)), tables: state.tables)
    }

    var agentConversationKey: String {
        (authentication.serverURL + "\n" + authentication.username).consoleDigest
    }

    @Published private(set) var expenseUpdate: Int64?

    func agentExpenses(month: String, session: UUID) async throws -> ExpenseMonth {
        guard ExpenseAgentPlan.validMonth(month) else { throw InvestmentError.invalid("请使用 YYYY-MM 格式的支出月份。") }
        guard try agentSnapshot().session == session else { throw CancellationError() }
        let bytes = try await authentication.send("/api/v1/investment/expenses/" + month, method: "GET", body: nil, logSource: .hako)
        guard try agentSnapshot().session == session else { throw CancellationError() }
        let data = try ExpenseMonth.decodeResponse(bytes)
        guard data.month == month else { throw InvestmentError.invalid("支出月份不一致，请重新读取。") }
        return data
    }

    private func commitExpenses(_ plan: ExpenseAgentPlan, session: UUID) async throws {
        guard try agentSnapshot().session == session else { throw CancellationError() }
        let payload = try plan.payload()
        do {
            let bytes = try await authentication.send("/api/v1/investment/expenses/" + plan.responseMonth,
                                                       method: "POST", body: payload, logSource: .hako)
            let data = try ExpenseMonth.decodeResponse(bytes)
            guard data.month == plan.responseMonth, data.revision == plan.revision + 1 else {
                throw InvestmentAgentCommitError.unverified
            }
            expenseUpdate = data.revision
        } catch let error as ServerHTTPError where error.status == 409 {
            throw InvestmentAgentCommitError.stale
        } catch let error as ServerHTTPError where error.status == 400 || error.status == 404 {
            throw InvestmentError.invalid("支出未提交。请核对支出内容，并确认服务端已更新至 Sora 0.20.0 或更高版本。")
        } catch let error as ServerHTTPError where (400..<500).contains(error.status) {
            throw error
        } catch {
            throw InvestmentAgentCommitError.unverified
        }
    }

    func commitAgent(_ proposal: InvestmentAgentProposal, progress: (String) -> Void) async throws {
        if let expenses = proposal.expenses {
            progress("正在提交支出")
            try await commitExpenses(expenses, session: proposal.session)
            return
        }
        if saving || loading { progress("等待账本同步") }
        while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        // A normal trade is a generation-checked input delta. The server rejects
        // concurrent edits with 409; write() reloads before the retry below.
        let trade = proposal.actions.contains { $0.kind == .addEvent } &&
            proposal.actions.allSatisfy { $0.kind == .addEvent || $0.kind == .addAsset }
        if !trade || !lastServerReadSucceeded || cacheWasCleared {
            progress("正在同步账本")
            await load(force: true, scheduleSnapshots: false)
        }
        guard lastServerReadSucceeded else { throw InvestmentError.invalid("暂时无法核对最新账本，请稍后重试。") }
        for attempt in 0..<3 {
            progress(attempt == 0 ? "正在核对" : "重新核对账本")
            let current = try agentSnapshot()
            guard current.session == proposal.session else { throw CancellationError() }
            let version = bookVersion
            // merging checks the source rows itself. Encode and merge once, off
            // the main actor, then check the snapshot again at the update boundary.
            let merged = try await Task.detached(priority: .userInitiated) {
                try proposal.merging(into: current)
            }.value
            try Task.checkCancellation()
            guard ledgerRevision == proposal.session else { throw CancellationError() }
            var inputsSaved = false
            do {
                progress("正在写入")
                if proposal.snapshotsOnly {
                    try await InvestmentDiagnostics.run("确认助手快照重算") {
                        try await update(scheduleSnapshots: false) { draft in
                            guard version == bookVersion else { throw InvestmentError.invalid("账本版本已变更，请核对后再保存。") }
                            draft = merged
                        }
                        inputsSaved = true
                        try Task.checkCancellation()
                        guard try agentSnapshot().session == proposal.session else { throw CancellationError() }
                        do { _ = try await saveDailySnapshots(rebuild: true) }
                        catch {
                            snapshotSaveError = error.localizedDescription
                            throw error
                        }
                    }
                } else {
                    try await update { draft in
                        guard version == bookVersion else { throw InvestmentError.invalid("账本版本已变更，请核对后再保存。") }
                        draft = merged
                    }
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as InvestmentAgentCommitError {
                throw error
            } catch let error as InvestmentError {
                if case .invalid(let message) = error, !inputsSaved,
                   message.contains("账本已重新读取") || message.contains("账本版本已变更") {
                    // These conflicts are confirmed rejections, never ambiguous writes.
                    // Recheck the affected rows before rebasing onto the latest state.
                    guard lastServerReadSucceeded else { throw InvestmentError.invalid("暂时无法核对最新账本，请稍后重试。") }
                    if attempt < 2 { continue }
                    throw InvestmentError.invalid("账本正在同步，本次交易尚未写入，请稍后重试。")
                }
                throw InvestmentAgentCommitError.unverified
            } catch {
                throw InvestmentAgentCommitError.unverified
            }
        }
    }

    func prepareAgentMarket(_ base: InvestmentAgentSnapshot) async throws -> InvestmentBook {
        while refreshing { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
        var prepared: InvestmentBook?
        try await refreshQuotes(preview: { prepared = $0 })
        try Task.checkCancellation()
        let current = try agentSnapshot()
        guard current.session == base.session else { throw CancellationError() }
        guard let prepared else { throw InvestmentError.invalid(quoteStatus.isEmpty ? "未找到可更新的行情。" : quoteStatus) }
        return prepared
    }

    func prepareAgentEntries(_ actions: [InvestmentAgentAction], from base: InvestmentAgentSnapshot) async throws -> InvestmentBook {
        var candidate = base.book
        for action in actions { try action.apply(to: &candidate) }
        try await validateCatalogChanges(candidate, previous: base.book)
        try Task.checkCancellation()
        let current = try agentSnapshot()
        guard current.session == base.session else { throw CancellationError() }
        return candidate
    }

    private func validateCatalogChanges(_ candidate: InvestmentBook, previous: InvestmentBook) async throws {
        let changed = candidate.catalogAssetsRequiringValidation(comparedTo: previous)
        for asset in changed {
            try Task.checkCancellation()
            do {
                let listed: InvestmentAsset
                if let selected = selectedInstruments[asset.catalogKey] { listed = selected }
                else {
                    let query = InvestmentInstrumentSearch(query: asset.code, kind: asset.kind, currency: asset.currency,
                                                           stockConnect: asset.isStockConnect)
                    let entries = try await searchInstruments(query, consolidateUSListings: false)
                    let matches = entries.filter { $0.catalogKey == asset.catalogKey }
                    guard matches.count == 1, let selected = matches.first else {
                        throw InvestmentError.invalid("未找到唯一匹配的市场标的。请搜索并选择对应市场的真实代码，不能手工创建。")
                    }
                    listed = selected
                }
                try asset.validateCatalogIdentity(listed)
            }
        }
    }

    func prepareAgentSnapshots(_ base: InvestmentAgentSnapshot) async throws -> InvestmentBook {
        while refreshing { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
        var source = base.book
        // Keep fetched inputs and calculated snapshots in memory for the preview.
        // Confirmation saves approved inputs first, then recalculates monthly batches.
        try await refreshQuotes(fullSnapshotHistory: true, preview: { source = $0 })
        try Task.checkCancellation()
        let refreshed = try agentSnapshot()
        guard refreshed.session == base.session else { throw CancellationError() }
        if let dirty = base.dirtyFrom { source.invalidateDailySnapshots(from: dirty) }
        let end = InvestmentBook.addDays(-1, to: InvestmentBook.day())
        source = try await calculatedSnapshots(source, through: end, rebuild: true)
        let current = try agentSnapshot()
        guard current.session == base.session else { throw CancellationError() }
        return source
    }

    private func checkWritable() throws {
        discardExpiredSession()
        guard loaded, serverState != nil else {
            throw InvestmentError.invalid(loadError ?? "请先读取服务端投资账本。")
        }
        guard !saving, !loading else { throw InvestmentError.invalid("账本正在同步，请稍后重试。") }
    }

    private func write(_ draft: InvestmentBook, dirtyFrom: String?, includeInputs: Bool, includeSnapshots: Bool,
                       snapshotBatch: InvestmentSnapshotBatch? = nil) async throws {
        try checkWritable()
        guard var state = serverState else { return }
        let context = authentication.requestContext
        saving = true
        defer { saving = false }
        let current = book, originalState = state
        let prepared: InvestmentPreparedWrite = try await HakoExecutionDiagnostics.measure("编码账本并比对变化", success: {
            "已校验账本；\($0.delta.count) 类数据有变化。"
        }) {
            try await Task.detached(priority: .userInitiated) {
                try InvestmentPreparedWrite(draft: draft, current: current, state: originalState,
                    dirtyFrom: dirtyFrom, includeInputs: includeInputs, includeSnapshots: includeSnapshots, snapshotBatch: snapshotBatch)
            }.value
        }
        guard context == authentication.requestContext else { throw CancellationError() }
        let changes = prepared.changes, through = prepared.through
        guard !changes.isEmpty || dirtyFrom != state.dirtyFrom || through != state.through || snapshotBatch != nil else {
            HakoExecutionDiagnostics.record("保存投资账本", detail: "账本无变化，无须提交服务器。")
            return
        }
        let body: [String: Any] = try HakoExecutionDiagnostics.measure("准备账本同步请求") {
            let encodedDelta = try JSONEncoder().encode(prepared.delta)
            var body: [String: Any] = ["generation": state.generation, "revision": state.revision,
                                      "changes": try JSONSerialization.jsonObject(with: encodedDelta)]
            body["dirtyFrom"] = dirtyFrom.map { $0 as Any } ?? NSNull()
            body["through"] = through.map { $0 as Any } ?? NSNull()
            if let batch = snapshotBatch {
                body["snapshotBatch"] = ["accountID": batch.accountID.map { $0.uuidString as Any } ?? NSNull(),
                    "from": records.day.string(from: batch.window.lowerBound),
                    "through": records.day.string(from: batch.window.upperBound)]
            }
            return body
        }
        let submissionID = UUID().uuidString
        let inputSummary = prepared.snapshotLogSummary
        HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照提交"), detail:
            "提交 ID：" + submissionID + "\n提交前：" + state.snapshotLogSummary
            + "\n请求快照截止：\(through ?? "无")；请求待重算起点：\(dirtyFrom ?? "无")。\n" + inputSummary)
        do {
            let data = try await HakoExecutionDiagnostics.measure("提交账本变化") {
                let bytes = try JSONSerialization.data(withJSONObject: body).count
                let counts = prepared.delta.keys.sorted().map { name in
                    let change = prepared.delta[name]!
                    return "\(name)：写入 \(change.upserts.count)，删除 \(change.deletes.count)"
                }.joined(separator: "\n")
                HakoExecutionDiagnostics.record("账本提交请求", detail: "POST \(Self.bookPath)/changes\n请求正文 \(bytes) 字节；版本 \(state.revision)，代次 \(state.generation)；快照截止 \(through ?? "无")；待重算起点 \(dirtyFrom ?? "无")。\n" + counts)
                return try await authentication.send(Self.bookPath + "/changes", method: "POST", body: body, logSource: .hako)
            }
            guard context == authentication.requestContext else { throw CancellationError() }
            let previousState = state
            let response = try HakoExecutionDiagnostics.measure("解析服务器同步结果") {
                try InvestmentServerPayload.decode(InvestmentDeltaResponse.self, from: data)
            }
            let confirmation = "提交 ID：" + submissionID
                + "\n输入版本：\(previousState.revision) → \(response.revision)；代次：\(previousState.generation) → \(response.generation)。"
                + "\n服务端快照截止：\(response.through ?? "无")；待重算起点：\(response.dirtyFrom ?? "无")；需要重新同步：\(response.reloadRequired ? "是" : "否")。"
            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照确认"), detail: confirmation)
            if includeInputs, let dirty = response.dirtyFrom.flatMap(records.day.date(from:)), dirty < InvestmentBook.day(),
               response.revision != previousState.revision || response.dirtyFrom != previousState.dirtyFrom {
                HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照失效"), detail:
                    confirmation + "\n" + (response.reloadRequired
                        ? "检测到并发输入版本，不能仅归因于本次提交；需对照服务端失效日志。"
                        : response.dirtyFrom == previousState.dirtyFrom
                            ? "待重算标记在提交前已存在，本次确认后仍保留；不能仅凭版本增加判断本次新增了失效范围。"
                            : "本次输入提交确认后，待重算起点发生变化；请对照提交前后日期与输入字段。") + "\n" + inputSummary)
            }
            if response.reloadRequired {
                let marketOnly = !prepared.delta.isEmpty && prepared.delta.keys.allSatisfy {
                    ["market_daily_prices", "market_daily_fx"].contains($0)
                }
                if !marketOnly || response.generation == previousState.generation {
                    // Keep the confirmed ledger edit visible even if the following
                    // market reload fails. Its older revision forces a later reread.
                    var partial = try response.applying(to: previousState)
                    partial.revision = previousState.revision
                    let pending = partial
                    let decoded = try await HakoExecutionDiagnostics.measure("解码已确认账本") {
                        try await Task.detached { try InvestmentServerRecords().decode(pending) }.value
                    }
                    try await publish(decoded, context: context)
                    serverState = pending
                    await persistCache(pending, scope: dataCacheScope)
                }
                saving = false
                await load(force: true, scheduleSnapshots: false)
                return
            }
            let confirmed = try await HakoExecutionDiagnostics.measure("合并服务器确认记录") {
                try await Task.detached { try response.applying(to: previousState) }.value
            }
            state.generation = confirmed.generation
            state.revision = confirmed.revision
            state.dirtyFrom = confirmed.dirtyFrom
            state.through = confirmed.through
            state.accountDirtyFrom = confirmed.accountDirtyFrom
            state.tables.merge(confirmed.tables) { _, incoming in incoming }
            let confirmedState = state
            let decoded = try await HakoExecutionDiagnostics.measure("解码已确认账本") {
                try await Task.detached {
                    let records = InvestmentServerRecords()
                    if snapshotBatch != nil, confirmedState.revision == previousState.revision,
                       confirmedState.generation >= previousState.generation,
                       confirmedState.generation <= previousState.generation + 1 {
                        return try records.updatingSnapshots(confirmedState, in: current)
                    }
                    return try records.decode(confirmedState)
                }.value
            }
            try await publish(decoded, context: context)
            serverState = state
            await persistCache(state, scope: dataCacheScope)
        } catch let error as ServerHTTPError where error.status == 409 {
            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照提交冲突"), state: .failed,
                detail: "提交 ID：" + submissionID + "\n" + state.snapshotLogSummary + "\n" + HakoExecutionDiagnostics.failure(error))
            HakoExecutionDiagnostics.record("账本提交冲突", state: .failed,
                detail: "POST \(Self.bookPath)/changes；HTTP \(error.status)；错误码 \(error.code)。将重新读取服务端账本。")
            saving = false
            await load(force: true, scheduleSnapshots: false)
            let refreshed = serverState?.generation != state.generation
            throw InvestmentError.invalid(refreshed ? "账本已重新读取。请核对后再保存。" : "账本版本已变更，请重新读取后再保存。")
        } catch is CancellationError {
            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照提交取消"), state: .cancelled,
                detail: "提交 ID：" + submissionID + "\n" + state.snapshotLogSummary + "\n请求已取消，不能据此认定服务端已保存或未保存。")
            throw CancellationError()
        } catch {
            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照提交失败"), state: .failed,
                detail: "提交 ID：" + submissionID + "\n" + state.snapshotLogSummary + "\n" + HakoExecutionDiagnostics.failure(error))
            if let failure = error as? ServerHTTPError {
                HakoExecutionDiagnostics.record("账本提交失败", state: .failed,
                    detail: "POST \(Self.bookPath)/changes；HTTP \(failure.status)；错误码 \(failure.code)。")
            }
            saving = false
            await load(force: true, scheduleSnapshots: false)
            if let confirmed = serverState, context == authentication.requestContext, confirmed.generation > state.generation,
               confirmed.dirtyFrom == dirtyFrom, confirmed.through == through,
               changes.allSatisfy({ name, rows in
                   let saved = (confirmed.tables[name] ?? []).map { row in
                       row.filter { $0.key != "revision" || rows.first?["revision"] != nil }
                   }
                   return InvestmentServerRecords.ordered(saved) == rows
               }) {
                HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照确认"), detail:
                    "提交 ID：" + submissionID + "\n响应未完整收到；重新读取服务端后已核对提交结果。\n" + confirmed.snapshotLogSummary)
                return
            }
            throw error
        }
    }

    func inspectData() async throws -> InvestmentDataReport {
        try await InvestmentDiagnostics.run("检验投资数据") { try await inspectServerData() }
    }

    private func inspectServerData() async throws -> InvestmentDataReport {
        await authentication.restore()
        guard authentication.authenticated else { throw InvestmentError.invalid("请先在 Hako 设置中登录服务端。") }
        let context = authentication.requestContext
        let data = try await authentication.send(Self.bookPath, method: "GET", body: nil, logSource: .hako)
        guard context == authentication.requestContext else { throw CancellationError() }
        let state = try InvestmentServerPayload.decode(InvestmentServerState.self, from: data)
        let source = try records.decode(state)
        let worker = Task.detached(priority: .utility) { source.inspectData() }
        var report = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        guard context == authentication.requestContext else { throw CancellationError() }
        report.recordSnapshotDirtyFrom(state.dirtyFrom.flatMap(records.day.date(from:)))
        return report
    }

    func saveDailySnapshots(rebuild: Bool = false, includingClosedToday: Bool = false) async throws -> InvestmentDailySnapshotReport {
        try await InvestmentDiagnostics.run(InvestmentDiagnostics.snapshotTitle("快照补算")) {
            let report = try await saveSnapshots(rebuild: rebuild, includingClosedToday: includingClosedToday)
            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("补算结果"), detail:
                report.message + "\n截止日期：" + records.day.string(from: report.day)
                + "\n" + (serverState?.snapshotLogSummary ?? "无已确认服务端状态。")
                + (report.failureMessage.map { "\n仍有缺口：" + $0 } ?? "\n本次检查范围内估值完整。"))
            return report
        }
    }

    private func saveSnapshots(rebuild: Bool, includingClosedToday: Bool) async throws -> InvestmentDailySnapshotReport {
        while snapshotWriteRunning { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        snapshotWriteRunning = true
        defer { snapshotWriteRunning = false }
        await load(scheduleSnapshots: false)
        while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
        try checkWritable()
        let resetVersion = ledgerRevision
        let end = InvestmentBook.addDays(includingClosedToday ? 0 : -1, to: InvestmentBook.day())
        guard let initial = serverState else { throw InvestmentError.invalid("请先读取服务端投资账本。") }
        let input = book
        let startDate = await Task.detached(priority: .utility) {
            input.snapshotBatchStart(state: initial, through: end, rebuild: rebuild)
        }.value
        try Task.checkCancellation()
        guard ledgerRevision == resetVersion, serverState?.generation == initial.generation,
              serverState?.revision == initial.revision else {
            throw InvestmentError.invalid("检查快照期间账本或行情已更新，请重试。")
        }
        guard let start = startDate else {
            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照跳过"), detail:
                "没有需要计算的日期；检查至 " + records.day.string(from: end) + "。\n" + initial.snapshotLogSummary)
            var report = book.dailySnapshotReport(through: end)
            report.noUpdateNeeded = true
            return report
        }
        snapshotCalculationRunning = true
        defer { snapshotCalculationRunning = false }
        let oldLast = InvestmentServerRecords.snapshotTables.flatMap { initial.tables[$0] ?? [] }
            .compactMap { $0["snapshot_date"].flatMap(records.day.date(from:)) }.max()
        let processingEnd = rebuild || book.earliest == nil ? max(end, oldLast ?? end) : end
        let inputRevision = initial.revision
        var expectedGeneration = initial.generation
        var cursor = start
        HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("补算开始"), detail: "按账户和月份分别保存；计算至 \(records.day.string(from: end))；从 \(records.day.string(from: start)) 继续；现存截止 \(initial.through ?? "无")；待重算起点 \(initial.dirtyFrom ?? "无")；输入版本 \(inputRevision)；方式：\(rebuild ? "手动全历史重算" : "增量补算")。")
        while cursor <= processingEnd {
            while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
            try Task.checkCancellation()
            guard ledgerRevision == resetVersion else { throw CancellationError() }
            guard let state = serverState, state.revision == inputRevision, state.generation == expectedGeneration else {
                throw InvestmentError.invalid("快照分批计算期间账本或行情已更新，已保存的批次会保留，请重试剩余区间。")
            }
            let last = min(InvestmentBook.snapshotMonthEnd(containing: cursor), processingEnd)
            let window = cursor...last
            let firstDay = records.day.string(from: cursor)
            let lastDay = records.day.string(from: last)
            let progressItem = updateProgress.begin(firstDay == lastDay ? firstDay : firstDay + " 至 " + lastDay)
            defer { updateProgress.end(progressItem) }
            let calculationEnd = min(end, last)
            var source = book
            let version = bookVersion
            let scope = Dictionary(state.accountDirtyFrom.compactMap { id, day -> (UUID, Date)? in
                guard let id = UUID(uuidString: id), let date = records.day.date(from: day) else { return nil }
                return (id, date)
            }, uniquingKeysWith: min)
            let selected: InvestmentSelectiveSnapshots
            if cursor <= calculationEnd {
                let calculationWindow = cursor...calculationEnd
                selected = try await HakoExecutionDiagnostics.measure("重算受影响账户并汇总总账", success: {
                    "回放 \($0.calculatedAccounts.count) 个账户，其中 \($0.calibratedAccounts.count) 个账户首次校准旧快照精度；其他账户复用已保存的精确快照。"
                }) {
                    let input = source
                    return try await Task.detached(priority: .utility) {
                        try input.makeSelectiveSnapshots(in: calculationWindow, accountDirtyFrom: scope, rebuild: rebuild)
                    }.value
                }
            } else {
                selected = .init(snapshots: source.dailySnapshots ?? .init(through: calculationEnd,
                    values: [:], hasUSD: true, accountValues: [:]),
                    calculatedAccounts: Set(source.snapshotBatchAccountIDs(in: window, state: state)))
            }
            source.dailySnapshots = selected.snapshots
            guard ledgerRevision == resetVersion else { throw CancellationError() }
            guard version == bookVersion else {
                throw InvestmentError.invalid("快照计算期间账本已更新，已保存的月份会保留，请重试。")
            }
            let label = records.day.string(from: cursor) + " 至 " + records.day.string(from: last)
            let checkpoint = state.through.flatMap(records.day.date(from:)).map { min($0, InvestmentBook.addDays(-1, to: cursor)) }
            let pending = records.day.string(from: cursor)
            var accountIDs = source.snapshotBatchAccountIDs(in: window, state: state).filter {
                selected.calculatedAccounts.contains($0) || source.account($0)?.earliest == nil
            }
            for id in selected.calculatedAccounts.sorted(by: { $0.uuidString < $1.uuidString }) where !accountIDs.contains(id) { accountIDs.append(id) }
            for id in accountIDs {
                try Task.checkCancellation()
                guard ledgerRevision == resetVersion,
                      serverState?.revision == inputRevision, serverState?.generation == expectedGeneration else {
                    throw InvestmentError.invalid("账户快照提交前账本或行情已更新，剩余批次需重新计算。")
                }
                let name = source.account(id)?.name ?? "已删除账户"
                let accountWindow = min(cursor, source.snapshotCalculationStart(forMonthStarting: cursor))...last
                let batch = InvestmentSnapshotBatch(window: accountWindow, accountID: id, completedThrough: checkpoint)
                try await HakoExecutionDiagnostics.measure("保存账户月批 · " + name, success: { _ in label + "；本账户当月快照已确认。" }) {
                    try await write(source, dirtyFrom: pending, includeInputs: false, includeSnapshots: true, snapshotBatch: batch)
                }
                guard let confirmed = serverState, confirmed.revision == inputRevision else {
                    throw InvestmentError.invalid("账户快照提交期间行情已更新，请继续重算未完成月份。")
                }
                expectedGeneration = confirmed.generation
            }
            try Task.checkCancellation()
            guard ledgerRevision == resetVersion,
                  serverState?.revision == inputRevision, serverState?.generation == expectedGeneration else {
                throw InvestmentError.invalid("组合快照提交前账本或行情已更新，本月仍保持待重算。")
            }
            let next = InvestmentBook.addDays(1, to: last)
            let nextDirty = next <= processingEnd ? records.day.string(from: next) : nil
            let completed = source.earliest.map { $0 <= calculationEnd } == true ? calculationEnd : nil
            let total = InvestmentSnapshotBatch(window: window, accountID: nil, completedThrough: completed)
            try await HakoExecutionDiagnostics.measure("保存组合总快照月批", success: { _ in label + "；本月全部账户与组合总快照已确认。" }) {
                try await write(source, dirtyFrom: nextDirty, includeInputs: false, includeSnapshots: true, snapshotBatch: total)
            }
            guard let confirmed = serverState, confirmed.revision == inputRevision,
                  confirmed.dirtyFrom == nextDirty, confirmed.through == completed.map(records.day.string(from:)) else {
                throw InvestmentError.invalid("服务端快照进度已发生变化，请继续重算未完成月份。")
            }
            expectedGeneration = confirmed.generation
            cursor = next
        }
        snapshotSaveError = nil
        var report = book.dailySnapshotReport(through: end)
        report.noUpdateNeeded = start > processingEnd
        return report
    }

    private func calculatedSnapshots(_ source: InvestmentBook, through end: Date, rebuild: Bool) async throws -> InvestmentBook {
        try await HakoExecutionDiagnostics.measure("回放流水并计算总快照与账户快照", success: { result in
            let report = result.dailySnapshotReport(through: end)
            return report.message + "\n账户快照 \(result.dailySnapshots?.accountValues?.values.reduce(0, { $0 + $1.count }) ?? 0) 条；缺少美元折算 \(report.missingUSD) 天。"
        }) {
            try await computeSnapshots(source, through: end, rebuild: rebuild)
        }
    }

    private func computeSnapshots(_ source: InvestmentBook, through end: Date, rebuild: Bool) async throws -> InvestmentBook {
        let worker = Task.detached(priority: .utility) {
            var result = source
            if let snapshots = source.makeClosingSnapshots(through: end, rebuild: rebuild, now: .now) { result.dailySnapshots = snapshots }
            if source.earliest == nil { result.dailySnapshots = nil }
            return result
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return result
    }

    private func scheduleDailySnapshots() {
        let end = InvestmentBook.day()
        guard book.needsDailySnapshots(through: end) || serverState?.dirtyFrom != nil || book.needsClosingSnapshotUpdate(now: .now) else { return }
        Task { [weak self] in await self?.refreshIfNeeded() }
    }

    func refreshCredentialStatus() {
        configuredSources = Set(keys().keys)
    }

    func loadKey(for source: InvestmentQuoteSource) throws -> String {
        try HakoTokens.read(source.credentialKey)
    }

    // A refresh pins a single selection. A failed lookup never implies permission
    // to try the other service. nil explicitly selects the existing local adapter.
    private func marketProvider() -> InvestmentQuoteProvider {
        var provider = InvestmentQuoteProvider(calendars: quoteCalendars)
        let client = EquityClient(source: .investment)
        let settings = EquitySettings()
        provider.equityReader = { asset, start, end, now in
            guard let market = InvestmentTradingCalendar.market(for: asset) else { return nil }
            let code = InvestmentQuoteSymbol(asset)
            guard let symbol = market == "US" ? code.twelveSymbol : code.tushareSymbol else {
                throw InvestmentError.invalid("股票或 ETF 的代码与交易所不匹配。")
            }
            let exchange: String
            switch market {
            case "CN_A": exchange = String(symbol.split(separator: ".").last ?? "")
            case "HK": exchange = "HK"
            default: exchange = asset.market.isEmpty ? "US" : asset.market.uppercased()
            }
            let instrument = EquityInstrument(market: market, symbol: symbol, exchange: exchange,
                                              currency: asset.currency.rawValue, assetType: asset.kind == .etf ? "etf" : "stock")
            try Task.checkCancellation()
            guard settings.provider(instrument) == "longbridge" else { return nil }
            let format = InvestmentBook.snapshotDateFormatter()
            let latest = start == nil
            let bars = try await client.longbridge(instrument, kind: latest ? .latest : .dailyClose,
                from: start.map { format.string(from: $0) } ?? "", through: end.map { format.string(from: $0) } ?? "")
            return try bars.map { bar in
                guard let day = format.date(from: bar.date), format.string(from: day) == bar.date,
                      let price = Decimal(string: bar.price, locale: Locale(identifier: "en_US_POSIX")),
                      !price.isNaN, price > 0 else { throw InvestmentError.invalid("长桥报价日期或价格无效。") }
                if latest {
                    let local = InvestmentTradingCalendar.formatter(market: market)
                    guard let stamp = bar.observedAt, let time = ISO8601DateFormatter().date(from: stamp),
                          local.string(from: time) == bar.date, bar.date == local.string(from: now),
                          time <= now.addingTimeInterval(120) else {
                        throw InvestmentError.noMarketData("长桥尚无当前交易日的有效报价。")
                    }
                } else if let start, let end, !(start...end).contains(day) {
                    throw InvestmentError.invalid("长桥返回了区间外的日线。")
                }
                return InvestmentQuote(day: day, price: price, source: "长桥", isDailyClose: false)
            }
        }
        return provider
    }

    private func keys() -> [InvestmentQuoteSource: String] {
        var result: [InvestmentQuoteSource: String] = [:]
        for source in InvestmentQuoteSource.allCases {
            if let key = try? loadKey(for: source), !key.isEmpty {
                result[source] = key
            }
        }
        return result
    }

    func searchInstruments(_ search: InvestmentInstrumentSearch, consolidateUSListings: Bool = true) async throws -> [InvestmentAsset] {
        try await InvestmentDiagnostics.run("搜索投资标的") {
            try await findInstruments(search, consolidateUSListings: consolidateUSListings)
        }
    }

    private func findInstruments(_ search: InvestmentInstrumentSearch, consolidateUSListings: Bool) async throws -> [InvestmentAsset] {
        if search.kind.requiresCatalog {
            let entries: [InvestmentAsset]
            if search.kind == .crypto {
                guard search.currency == .usd else { return [] }
                entries = try await loadCryptoCatalog().filter(search.includes)
            } else {
                entries = try await InvestmentQuoteProvider(calendars: quoteCalendars).searchInstruments(search, keys: keys(),
                                                                              consolidateUSListings: consolidateUSListings)
            }
            for asset in entries { selectedInstruments[asset.catalogKey] = asset }
            return entries.sorted { lhs, rhs in
                let left = lhs.code == search.exactAsset.code || lhs.name == search.query
                let right = rhs.code == search.exactAsset.code || rhs.name == search.query
                return left == right ? (lhs.code, lhs.market) < (rhs.code, rhs.market) : left
            }
        }
        let local = book.assets.values.filter(search.includes)
        let online: [InvestmentAsset]
        do {
            online = try await InvestmentQuoteProvider(calendars: quoteCalendars).searchInstruments(search, keys: keys())
        } catch {
            try Task.checkCancellation()
            guard !local.isEmpty else { throw error }
            online = []
        }
        var results: [InvestmentAsset] = []
        for asset in local + online where !results.contains(where: { $0.matches(asset) && $0.name == asset.name }) {
            results.append(asset)
        }
        return results.sorted { lhs, rhs in
            let left = lhs.code == search.exactAsset.code || lhs.name == search.query
            let right = rhs.code == search.exactAsset.code || rhs.name == search.query
            return left == right ? lhs.code < rhs.code : left
        }
    }

    func prepareEntryValuation(for asset: InvestmentAsset, account: InvestmentAccount) async throws
        -> (quotes: [InvestmentQuote], rates: [InvestmentCurrency: [InvestmentQuote]]) {
        try await InvestmentDiagnostics.run("准备持仓估值 · " + asset.displayCode) {
            try await readEntryValuation(for: asset, account: account)
        }
    }

    private func readEntryValuation(for asset: InvestmentAsset, account: InvestmentAccount) async throws
        -> (quotes: [InvestmentQuote], rates: [InvestmentCurrency: [InvestmentQuote]]) {
        while loading { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        let scope = dataCacheScope, context = authentication.requestContext
        let target = book.assets.values.first { $0.matches(asset) } ?? asset
        let needsQuote = !target.kind.isManual && book.quote(target.id) == nil
        let currencies = Set([account.currency] + (asset.isStockConnect ? [.hkd] : [])).subtracting([.cny])
            .filter { book.rateToCNY($0, on: InvestmentBook.day()) == nil }
        guard needsQuote || !currencies.isEmpty else { return ([], [:]) }
        guard lastServerReadSucceeded else { throw InvestmentError.invalid("请先恢复服务端连接，再保存新持仓。") }
        var quotes: [InvestmentQuote] = []
        var rates: [InvestmentCurrency: [InvestmentQuote]] = [:]
        let today = InvestmentBook.day(), provider = marketProvider()
        if needsQuote {
            let key = InvestmentDiskCache.latestKey(target)
            if let saved = try await diskCache.marketQuotes(scope: scope, key: key).last(where: { $0.day <= today && $0.price > 0 }) {
                quotes = [saved]
            } else if let state = serverState,
                      let shared = try records.sharedQuotes(for: target, in: state).last(where: {
                          $0.day <= today && $0.day >= (target.usesPublishedFundNAV ? InvestmentBook.addDays(-30, to: today) : (target.kind == .crypto ? today : target.lastClosedMarketDay(at: .now)))
                      }) {
                quotes = [shared]
            } else {
                let quote = try await MarketAPIRequestContext.$reason.withValue("保存持仓补查最新报价") {
                    try await provider.latestQuote(for: target, keys: keys())
                }
                quotes = [quote]
                // A latest-price lookup is not evidence of historical coverage.
                try await diskCache.saveLatestQuote(scope: scope, asset: target, quote: quote, fetchedAt: .now)
            }
        }
        var missing = Set<InvestmentCurrency>()
        for currency in currencies {
            if let saved = try await diskCache.marketQuotes(scope: scope, key: InvestmentDiskCache.rateKey(currency))
                .last(where: { $0.day <= today && $0.price > 0 }) { rates[currency] = [saved] }
            else { missing.insert(currency) }
        }
        if !missing.isEmpty {
            let fetched = try await provider.referenceRates(for: missing, start: InvestmentBook.addDays(-14, to: today), end: today, keys: keys())
            for currency in missing {
                guard let quote = fetched[currency]?.last else { throw InvestmentError.invalid("暂未取得估值所需汇率，请稍后重试保存。") }
                rates[currency] = [quote]
                try await diskCache.saveMarketHistory(scope: scope, key: InvestmentDiskCache.rateKey(currency),
                    start: quote.day, end: quote.day, today: today, quotes: [quote])
                try await diskCache.saveMarketHistory(scope: scope, key: InvestmentDiskCache.latestRateKey(currency),
                    start: quote.day, end: quote.day, today: .now, quotes: [quote])
            }
        }
        try Task.checkCancellation()
        guard scope == dataCacheScope, context == authentication.requestContext else { throw CancellationError() }
        return (quotes, rates)
    }

    private func loadCryptoCatalog() async throws -> [InvestmentAsset] {
        if let cached = cryptoCatalog, Date.now.timeIntervalSince(cached.loadedAt) < 900 { return cached.entries }
        if let request = cryptoCatalogRequest { return try await request.value }
        let request = Task { try await InvestmentQuoteProvider(calendars: quoteCalendars).cryptoCatalog() }
        cryptoCatalogRequest = request
        defer { cryptoCatalogRequest = nil }
        let entries = try await request.value
        cryptoCatalog = (.now, entries)
        return entries
    }

    var publicQuoteIDs: Set<UUID> {
        let supported = Set(book.assets.values.filter { $0.kind == .crypto }.map(\.id))
        guard !supported.isEmpty else { return [] }
        let tracked = book.plans.filter(\.enabled).compactMap(\.assetID)
        let held = book.accounts.flatMap { account -> [UUID] in
            guard account.type == .crypto, let ledger = try? book.ledger(account) else { return [] }
            return ledger.positions.compactMap { $0.value.quantity > 0 ? $0.key : nil }
        }
        return Set(tracked + held).intersection(supported)
    }

    func prepareSettlementQuote(_ token: InvestmentAsset) async {
        let revision = ledgerRevision
        guard book.quote(token.id)?.day != InvestmentBook.day(),
              let quote = try? await InvestmentQuoteProvider(calendars: quoteCalendars).publicSpotUSDQuote(for: token),
              !Task.isCancelled, revision == ledgerRevision, book.asset(token.id) != nil,
              book.quote(token.id)?.day != quote.day else { return }
        try? await update { $0.addQuotes([quote], assetID: token.id) }
    }

    func settleDuePlans() async {
        do { try await processDuePlans() }
        catch is CancellationError { return }
        catch { quoteStatus = error.localizedDescription }
    }

    private func processDuePlans(scheduleSnapshots: Bool = true) async throws {
        while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        let end = InvestmentBook.addDays(-1, to: InvestmentBook.day())
        guard book.plans.contains(where: { $0.enabled && $0.nextDay <= end }) else { return }
        var preview = book
        guard preview.runPlans(through: end) else { return }
        let progressItem = updateProgress.begin("到期计划")
        defer { updateProgress.end(progressItem) }
        try await update(scheduleSnapshots: scheduleSnapshots) {
            $0.runPlans(through: end)
        }
    }

    func settleHistoricalPlans() async throws {
        while refreshing { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
        let priorRuns = book.planRuns
        try await HakoExecutionDiagnostics.measure("补记历史定投流水", success: { _ in book.planReport(since: priorRuns).message }) {
            try await processDuePlans(scheduleSnapshots: false)
        }
    }

    func refreshAndSettlePlans(reuseDailyCryptoQuotes: Bool = false) async throws {
        if refreshing {
            try await HakoExecutionDiagnostics.measure("等待行情刷新结束") {
                while refreshing { try await Task.sleep(for: .milliseconds(150)) }
            }
        }
        try Task.checkCancellation()
        try await refreshQuotes(reuseDailyCryptoQuotes: reuseDailyCryptoQuotes)
        let priorRuns = book.planRuns
        try await HakoExecutionDiagnostics.measure("检查并结算剩余定投", success: { _ in book.planReport(since: priorRuns).message }) {
            try await processDuePlans()
        }
    }

    func refreshIfNeeded(checkUnconfirmedRates: Bool = false) async {
        await requestInvestmentUpdate()
    }

    private func requestInvestmentUpdate(forceLatest: Bool = false) async {
        guard !Task.isCancelled else { return }
        discardExpiredSession()
        // Restoring the confirmed disk ledger does not start the update pipeline.
        // It lets a reopened app validate the persisted completion's revision.
        if !forceLatest, !loaded, !updatePipeline.isRunning,
           automaticRefreshHistory.isRecent(scope: dataCacheScope) { await load(scheduleSnapshots: false) }
        guard !Task.isCancelled else { return }
        if !forceLatest, !updatePipeline.isRunning, (try? await reuseRecentAutomaticUpdate()) == true { return }
        forceLatestRequested = forceLatestRequested || forceLatest
        let scope = dataCacheScope
        let attempts = InvestmentRefreshAttempts()
        await updatePipeline.run { [weak self] synchronize in
            guard let self, scope == self.dataCacheScope else { return }
            // Repeated entry/foreground events join the active pass. Once it has
            // completed, the pending automatic recheck can use that completion.
            if !self.forceLatestRequested, (try? await self.reuseRecentAutomaticUpdate()) == true { return }
            await InvestmentDiagnostics.run("顺序更新投资账本", independent: true) {
                await self.runInvestmentUpdate(synchronize: synchronize, scope: scope, attempts: attempts)
            }
        }
    }

    private func reuseRecentAutomaticUpdate() async throws -> Bool {
        guard loaded, !cacheWasCleared, let state = serverState,
              automaticRefreshHistory.isRecent(scope: dataCacheScope, revision: state.revision),
              !book.needsClosingSnapshotUpdate(now: .now) else { return false }
        // Midnight may change the local display date during the cooldown. This
        // only rebuilds the presentation, without history checks or API calls.
        if presentation.day != InvestmentBook.day() { try await publish(book, context: serverContext) }
        HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("快照跳过"), detail:
            "最近一次更新流程已在 5 分钟内完成，跳过自动历史检查和最新报价更新；下拉刷新可立即更新。\n" + state.snapshotLogSummary)
        return true
    }

    private func runInvestmentUpdate(synchronize: Bool, scope: String, attempts: InvestmentRefreshAttempts) async {
        let statusOwner = UUID()
        updateStatusOwner = statusOwner
        defer {
            if updateStatusOwner == statusOwner { updateProgress.setStage(nil); updateStatusOwner = nil }
        }
        var failures: [String] = []
        var snapshotAttemptRevision: Int64?
        do {
            try await InvestmentUpdatePipeline.runStages(synchronize: synchronize,
                isCurrent: { scope == self.dataCacheScope },
                progress: { self.updateProgress.setStage($0) },
                failure: { phase, error in
                    let title = phase.progress ?? "同步投资账本"
                    failures.append(title + "：" + error.localizedDescription)
                    HakoExecutionDiagnostics.record(title, state: .failed,
                        detail: HakoExecutionDiagnostics.failure(error) + "；保留缺口并继续后续阶段。")
                }, snapshotsChangedAfterLatest: {
                    guard let state = self.serverState else { return false }
                    return InvestmentUpdatePipeline.needsSnapshotFollowup(attemptedRevision: snapshotAttemptRevision,
                        currentRevision: state.revision, dirtyFrom: state.dirtyFrom.flatMap(self.records.day.date(from:)),
                        today: InvestmentBook.day())
                }) { phase in
                    switch phase {
                    case .synchronize:
                        lastServerReadSucceeded = false
                        await load(force: true, scheduleSnapshots: false)
                        guard loaded else { throw InvestmentError.invalid(loadError ?? "账本尚未加载。") }
                    case .history:
                        _ = try await refreshQuotes(fullSnapshotHistory: false, includeHistoricalPlans: true,
                            includeClosedMarkets: true, scheduleSnapshots: false, settlePlans: false,
                            reuseRecentMarketCache: !forceLatestRequested, attempts: attempts)
                        if quoteStatus.hasPrefix("部分行情不可用") { failures.append(quoteStatus) }
                    case .plans:
                        try await processDuePlans(scheduleSnapshots: false)
                    case .snapshots:
                        if let attempted = snapshotAttemptRevision, let state = self.serverState, attempted != state.revision {
                            HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("最新价后补算"), detail:
                                "输入版本 \(attempted) → \(state.revision)；待重算起点 \(state.dirtyFrom ?? "无")。仅保存失效区间，不重复请求行情。")
                        }
                        snapshotAttemptRevision = self.serverState?.revision
                        let end = InvestmentBook.day()
                        guard book.needsDailySnapshots(through: end) || serverState?.dirtyFrom != nil || book.needsClosingSnapshotUpdate(now: .now) else { return }
                        let key = "snapshots|\(serverState?.revision ?? -1)|\(end.timeIntervalSince1970)"
                        guard attempts.begin(key) else { return }
                        do { _ = try await saveDailySnapshots(includingClosedToday: true) }
                        catch { snapshotSaveError = error.localizedDescription; throw error }
                    case .latest:
                        let force = forceLatestRequested
                        forceLatestRequested = false
                        _ = try await refreshQuotes(latestOnly: true, scheduleSnapshots: false,
                            settlePlans: false, reuseRecentMarketCache: !force, attempts: attempts)
                        if quoteStatus.hasPrefix("部分行情不可用") { failures.append(quoteStatus) }
                    case .presentation:
                        // Every confirmed input/snapshot write already publishes
                        // its presentation. Only a date rollover needs another pass.
                        guard presentation.day != InvestmentBook.day() else { return }
                        let progressItem = updateProgress.begin("当日汇总")
                        defer { updateProgress.end(progressItem) }
                        try await publish(book, context: serverContext)
                    }
                }
            if !failures.isEmpty { quoteStatus = Array(Set(failures)).sorted().joined(separator: "；") }
            // Partial/unpublished history remains pending, but a drained pass
            // still counts as an attempt. Never mark queued/cancelled work fresh.
            if !Task.isCancelled, scope == dataCacheScope, lastServerReadSucceeded,
               let state = serverState,
               !InvestmentUpdatePipeline.needsSnapshotFollowup(attemptedRevision: snapshotAttemptRevision,
                    currentRevision: state.revision, dirtyFrom: state.dirtyFrom.flatMap(records.day.date(from:)),
                    today: InvestmentBook.day()) {
                automaticRefreshHistory.complete(scope: scope, revision: state.revision)
            }
        } catch is CancellationError { return }
        catch { quoteStatus = error.localizedDescription }
    }

    /// Only the explicit rebuild action invokes this repair. Revoke incorrect
    /// complete rows before a provider failure can interrupt price supplementation.
    func recalculateHistoricalSnapshots() async throws -> InvestmentDailySnapshotReport {
        automaticRefreshHistory.invalidate(scope: dataCacheScope)
        try await loadForSynchronization()
        let statusOwner = UUID()
        updateStatusOwner = statusOwner
        defer {
            if updateStatusOwner == statusOwner { updateProgress.setStage(nil); updateStatusOwner = nil }
        }
        var failure: String?
        var report: InvestmentDailySnapshotReport?
        updateProgress.setStage("计算历史快照")
        do { report = try await saveDailySnapshots(rebuild: true, includingClosedToday: true) }
        catch is CancellationError { throw CancellationError() }
        catch { failure = error.localizedDescription }
        updateProgress.setStage(InvestmentUpdatePipeline.Stage.history.progress)
        do { try await refreshSnapshotHistory(fullHistory: true) }
        catch is CancellationError { throw CancellationError() }
        catch { failure = error.localizedDescription }
        updateProgress.setStage("计算历史快照")
        do { report = try await saveDailySnapshots(rebuild: true, includingClosedToday: true) }
        catch is CancellationError { throw CancellationError() }
        catch { failure = error.localizedDescription }
        // Historical failures must not suppress today's provisional prices.
        updateProgress.setStage("更新最新报价")
        do { _ = try await refreshQuotes(latestOnly: true, scheduleSnapshots: false, settlePlans: false) }
        catch is CancellationError { throw CancellationError() }
        catch { failure = error.localizedDescription }
        snapshotSaveError = failure
        guard let report else { throw InvestmentError.invalid(failure ?? "历史快照尚未完成，请重试。") }
        return report
    }

    func refreshSnapshotHistory(fullHistory: Bool = true, includePlans: Bool = false, recentDays: Int? = nil,
                                includeClosedMarkets: Bool = false) async throws {
        if fullHistory { await load(force: true) }
        let revision = ledgerRevision
        while refreshing {
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        guard ledgerRevision == revision else { throw CancellationError() }
        let first = recentDays.map { InvestmentBook.addDays(-max(1, $0), to: InvestmentBook.day()) }
        try await refreshQuotes(fullSnapshotHistory: fullHistory, includeHistoricalPlans: includePlans,
                                historyNotBefore: first, includeClosedMarkets: includeClosedMarkets)
        try Task.checkCancellation()
        guard ledgerRevision == revision else { throw CancellationError() }
    }

    // Disk -> confirmed server observations -> API for uncovered ranges. Newly
    // fetched observations are saved on both tiers without creating transactions.
    func holdingPriceHistory(assetID: UUID, from start: Date, through end: Date) async throws -> InvestmentPriceHistoryResult {
        try await InvestmentDiagnostics.run("读取标的价格走势") {
            try await readHoldingPriceHistory(assetID: assetID, from: start, through: end)
        }
    }

    private func readHoldingPriceHistory(assetID: UUID, from start: Date, through end: Date) async throws -> InvestmentPriceHistoryResult {
        discardExpiredSession()
        if cacheWasCleared { await load(force: true) }
        guard loaded else { throw InvestmentError.invalid("请先加载投资账本。") }
        guard let asset = book.asset(assetID), asset.supportsPriceHistory else { return InvestmentPriceHistoryResult(quotes: [], warning: nil) }
        let revision = ledgerRevision
        let credentials = keys()
        let first = asset.usesUSEquityClose ? InvestmentBook.addDays(-1, to: start) : start
        guard first <= end else { return InvestmentPriceHistoryResult(quotes: [], warning: nil) }
        let scope = dataCacheScope, today = InvestmentBook.day()
        if let cached = try? await diskCache.history(scope: scope, asset: asset, start: first, end: end, today: today) {
            let quotes = InvestmentBook.merge(cached, book.quotes[assetID] ?? []).filter { $0.day >= first && $0.day <= end }
            return InvestmentPriceHistoryResult(quotes: quotes, warning: nil)
        }
        let key = InvestmentDiskCache.historyKey(asset)
        let saved = try await diskCache.marketQuotes(scope: scope, key: key)
        let localQuotes = InvestmentBook.merge(saved, book.quotes[assetID] ?? []).filter {
            $0.isDailyClose == true && $0.source != "手动录入"
        }
        if try await diskCache.missingWindows(scope: scope, key: key, start: first, end: end,
            today: today, observations: localQuotes, publishedNAV: asset.usesPublishedFundNAV).isEmpty {
            return InvestmentPriceHistoryResult(quotes: localQuotes, warning: nil)
        }
        // A disk miss must consult the server before making a provider request.
        await load(force: true)
        guard loaded, scope == dataCacheScope, ledgerRevision == revision else { throw CancellationError() }
        guard lastServerReadSucceeded else { throw InvestmentError.invalid("无法确认服务端历史数据，请恢复连接后重试。") }
        let provider = marketProvider()
        var result = InvestmentBook.merge(saved, book.quotes[assetID] ?? []).filter {
            $0.isDailyClose == true && $0.source != "手动录入"
        }
        var fetched = saved
        var firstFailure: String?
        let missing = try await diskCache.missingWindows(scope: scope, key: key, start: first, end: end,
            today: today, observations: result, publishedNAV: asset.usesPublishedFundNAV)
        for window in InvestmentHistoryRange.quoteWindows(for: missing).reversed() {
            try Task.checkCancellation()
            do {
                let values: [InvestmentQuote]
                do {
                    if asset.kind == .crypto {
                        values = try await provider.cryptoPriceHistory(code: asset.code, from: window.lowerBound, through: window.upperBound)
                    } else {
                        values = try await MarketAPIRequestContext.$reason.withValue("持仓价格走势图") {
                            try await provider.history(asset: asset, start: window.lowerBound, through: window.upperBound,
                                cached: nil, keys: credentials)
                        }
                    }
                } catch InvestmentError.noMarketData(_) { values = [] }
                try Task.checkCancellation()
                guard ledgerRevision == revision, scope == dataCacheScope else { throw CancellationError() }
                try await diskCache.saveHistory(scope: scope, asset: asset, start: window.lowerBound,
                    end: window.upperBound, today: today, quotes: values)
                result = InvestmentBook.merge(result, values)
                fetched = InvestmentBook.merge(fetched, values)
            } catch {
                try Task.checkCancellation()
                if firstFailure == nil { firstFailure = error.localizedDescription }
            }
            try Task.checkCancellation()
            guard ledgerRevision == revision, book.asset(assetID) == asset, keys() == credentials else { throw CancellationError() }
        }
        if !fetched.isEmpty {
            do { try await update { $0.addQuotes(fetched, assetID: assetID) } }
            catch {
                try Task.checkCancellation()
                var local = book
                local.addQuotes(fetched, assetID: assetID)
                try await publish(local, context: authentication.requestContext)
                firstFailure = firstFailure ?? "行情已保存到本机，服务端同步失败：" + error.localizedDescription
            }
        }
        return InvestmentPriceHistoryResult(quotes: result, warning: firstFailure.map { "部分历史行情查询失败：" + $0 })
    }

    private func restoringMarketQuotes(in source: InvestmentBook, scope: String) async throws -> InvestmentBook {
        let restored = try await diskCache.restoringMarketQuotes(in: source, scope: scope)
        guard scope == dataCacheScope else { throw CancellationError() }
        HakoExecutionDiagnostics.record("合并本地行情缓存", detail: "合并前可用总快照 \(source.dailySnapshots?.values.count ?? 0) 天，合并后 \(restored.dailySnapshots?.values.count ?? 0) 天。新增历史估值会使受影响的旧快照待重算，不会删除服务端快照。")
        return restored
    }

    private func persistCache(_ state: InvestmentServerState, scope: String) async {
        do {
            try await HakoExecutionDiagnostics.measure("保存本地账本缓存") { try await diskCache.save(state, scope: scope) }
            cacheError = nil
        }
        catch { cacheError = "本机缓存写入失败，请检查可用存储空间。" }
    }

    func managedData(fromServer: Bool) async throws -> InvestmentServerState? {
        await authentication.restore()
        guard authentication.authenticated else { throw InvestmentError.invalid("请先登录服务端。") }
        let context = authentication.requestContext, scope = dataCacheScope
        if !fromServer { return try await diskCache.snapshot(scope: scope) }
        let data = try await authentication.send(Self.bookPath, method: "GET", body: nil, logSource: .hako)
        guard context == authentication.requestContext else { throw CancellationError() }
        return try InvestmentServerPayload.decode(InvestmentServerState.self, from: data)
    }

    func localCacheBytes() async throws -> Int64 { try await diskCache.byteCount(scope: dataCacheScope) }

    func deleteLocalData(category: InvestmentDataCategory? = nil, rows: [InvestmentCachedRow]? = nil) async throws {
        try await diskCache.remove(scope: dataCacheScope, category: category, rows: rows)
        automaticRefreshHistory.invalidate(scope: dataCacheScope)
        cacheWasCleared = true
    }

    func refreshLedger() async {
        await InvestmentDiagnostics.run("刷新交易流水") {
            do {
                while saving || loading { try await Task.sleep(for: .milliseconds(50)) }
                try Task.checkCancellation()
                await load(force: true, scheduleSnapshots: false)
            } catch is CancellationError {} catch { loadError = error.localizedDescription }
        }
    }

    func refresh(publicQuotesOnly: Bool = false) async {
        await requestInvestmentUpdate(forceLatest: true)
    }

    @discardableResult
    private func refreshQuotes(publicQuotesOnly: Bool = false, fullSnapshotHistory: Bool? = nil,
                               reuseDailyCryptoQuotes: Bool = false, includeHistoricalPlans: Bool = false,
                               historyNotBefore: Date? = nil,
                               includeClosedMarkets: Bool = false, latestOnly: Bool = false,
                               scheduleSnapshots: Bool = true, settlePlans: Bool = true, reuseRecentMarketCache: Bool = false,
                               attempts: InvestmentRefreshAttempts? = nil,
                               preview: ((InvestmentBook) -> Void)? = nil) async throws -> Bool {
        return try await InvestmentDiagnostics.run("刷新并保存行情与汇率") {
            try await performQuoteRefresh(publicQuotesOnly: publicQuotesOnly, fullSnapshotHistory: fullSnapshotHistory,
                reuseDailyCryptoQuotes: reuseDailyCryptoQuotes, includeHistoricalPlans: includeHistoricalPlans,
                historyNotBefore: historyNotBefore, includeClosedMarkets: includeClosedMarkets, latestOnly: latestOnly,
                scheduleSnapshots: scheduleSnapshots, settlePlans: settlePlans, reuseRecentMarketCache: reuseRecentMarketCache,
                attempts: attempts, preview: preview)
        }
    }

    private func performQuoteRefresh(publicQuotesOnly: Bool, fullSnapshotHistory: Bool?,
                                     reuseDailyCryptoQuotes: Bool, includeHistoricalPlans: Bool,
                                     historyNotBefore: Date?, includeClosedMarkets: Bool, latestOnly: Bool,
                                     scheduleSnapshots: Bool, settlePlans: Bool, reuseRecentMarketCache: Bool, attempts: InvestmentRefreshAttempts?,
                                     preview: ((InvestmentBook) -> Void)?) async throws -> Bool {
        let waitingScope = dataCacheScope
        try await InvestmentRefreshCoordinator.waitUntilIdle(
            isBusy: { self.refreshing || self.loading || self.saving },
            isCurrent: { waitingScope == self.dataCacheScope },
            onReady: { self.refreshing = true })
        defer { refreshing = false }
        guard loaded else { throw InvestmentError.invalid("请先加载投资账本，再刷新行情。") }
        guard lastServerReadSucceeded else {
            throw InvestmentError.invalid("服务端暂不可用，继续使用本地行情与汇率；确认服务端缺失后才会查询行情接口。")
        }
        let scope = dataCacheScope
        let revision = ledgerRevision
        let checkRefresh: @MainActor @Sendable () throws -> Void = {
            try Task.checkCancellation()
            guard self.ledgerRevision == revision, scope == self.dataCacheScope else { throw CancellationError() }
        }
        do {
            let now = Date.now
            let today = InvestmentBook.day(now)
            let closedDay = InvestmentBook.addDays(-1, to: today)
            let snapshotRefresh = fullSnapshotHistory != nil
            var snapshotRequests: InvestmentSnapshotQuoteRequests?
            if let fullSnapshotHistory {
                var source = book
                if let dirty = serverState?.dirtyFrom.flatMap(records.day.date(from:)) {
                    source.invalidateDailySnapshots(from: dirty)
                }
                let valuationSource = source
                let worker = Task.detached(priority: .utility) {
                    valuationSource.historicalMarketDataRequests(through: closedDay,
                        fullHistory: fullSnapshotHistory, includePlans: includeHistoricalPlans, notBefore: historyNotBefore,
                        closedMarketsAt: includeClosedMarkets ? now : nil)
                }
                snapshotRequests = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: { worker.cancel() }
                try checkRefresh()
                if let snapshotRequests, snapshotRequests.assets.isEmpty, snapshotRequests.rates.isEmpty {
                    HakoExecutionDiagnostics.record("历史估值数据已齐备", detail: "无需补查行情和汇率，可直接计算日终快照。")
                    return false
                }
            }
            let keys = publicQuotesOnly ? [:] : self.keys()
            let currencies = publicQuotesOnly ? [] : rateCurrencies
            let publicIDs = snapshotRefresh ? [] : publicQuoteIDs
            guard !keys.isEmpty || !marketQuoteIDs.isEmpty || !currencies.isEmpty || !publicIDs.isEmpty else {
                if publicQuotesOnly { return false }
                quoteStatus = "请在投资记账设置中配置行情，或在标的详情录入报价。"
                return false
            }
            let refreshPublicHistory = !latestOnly
            let yearStart = InvestmentBook.addDays(-375, to: today)
            let start = min(yearStart, book.earliest ?? yearStart)
            let ids = snapshotRequests.map { Set($0.assets.keys) }
                ?? Set(book.accounts.flatMap(\.events).compactMap(\.assetID) + book.plans.compactMap(\.assetID))
            let provider = marketProvider()
            let sourceBook = book
            var successfulLatestRequests = 0
            let diskCache = self.diskCache
            let marketCache = try await HakoExecutionDiagnostics.measure("读取并索引本地行情缓存", success: {
                "读取 1 份缓存；\($0.historyCount) 个查询区间、\($0.quoteCount) 条报价。后续标的和汇率共用此次读取。"
            }) { try await diskCache.marketReadSnapshot(scope: scope) }
            try checkRefresh()
            var cachedCryptoQuotes: [UUID: InvestmentQuote] = [:]
            if reuseDailyCryptoQuotes || reuseRecentMarketCache {
                cachedCryptoQuotes = try HakoExecutionDiagnostics.measure("检查加密货币当日报价缓存", success: {
                    "已复用 \($0.count) 个币种的当日报价。"
                }) {
                    var found: [UUID: InvestmentQuote] = [:]
                    for asset in ids.union(publicIDs).compactMap({ sourceBook.asset($0) }) where asset.kind == .crypto {
                        let cached = reuseDailyCryptoQuotes
                            ? marketCache.cachedCryptoSpotQuote(asset: asset, on: today, observations: sourceBook.quotes[asset.id] ?? [])
                            : marketCache.recentQuote(key: InvestmentDiskCache.cryptoSpotKey(asset), now: now)
                        if let quote = cached {
                            try checkRefresh()
                            found[asset.id] = quote
                            HakoExecutionDiagnostics.record("复用加密货币报价 · " + asset.displayCode,
                                detail: "使用当天已获取的缓存报价。" + InvestmentQuoteProvider.quoteSummary([quote]))
                        }
                    }
                    return found
                }
            }
            let reusedCryptoQuotes = cachedCryptoQuotes
            let assets = ids.compactMap({ sourceBook.assets[$0] }).sorted(by: { $0.code < $1.code }).filter { asset in
                !publicQuotesOnly && (asset.usesTushareEquityData || asset.usesEastmoneyMarketData || asset.usesUSEquityClose || !keys.isEmpty) && !asset.kind.isManual && (!asset.isHongKongEquity || asset.isStockConnect) &&
                    (!snapshotRefresh || asset.kind != .crypto) && reusedCryptoQuotes[asset.id] == nil
            }
            let assetRequests = snapshotRequests?.assets
            @MainActor @Sendable func readAssets() async throws -> [(UUID, [InvestmentQuote], [String])] {
                return try await InvestmentQuoteBatch.map(assets, channel: {
                    $0.usesTushareEquityData ? "tushare" : ($0.usesEastmoneyMarketData ? "eastmoney" : "twelveData")
                }) { asset in
                    try checkRefresh()
                    var quotes: [InvestmentQuote] = []
                    var errors: [String] = []
                    let key = InvestmentDiskCache.historyKey(asset)
                    let saved = marketCache.assetQuotes(asset)
                    let existing = sourceBook.quotes[asset.id] ?? []
                    let exchangeClose = asset.kind == .stock || asset.kind == .etf
                    let known = Set(existing.filter {
                        $0.price > 0 && $0.isDailyClose == true && (!exchangeClose || $0.source != "手动录入")
                    }.map(\.day))
                    quotes = saved.filter { !known.contains($0.day) }
                    var observations = exchangeClose ? InvestmentBook.merge(existing, saved) : InvestmentBook.merge(saved, existing)
                    var checkedWindows: [ClosedRange<Date>] = []
                    var requestedWindows = 0
                    var requestedLatest = false
                    // Account history starts at this asset's first trade. Planned assets need a recent quote.
                    let recent = reuseRecentMarketCache && marketCache.recentQuote(key: InvestmentDiskCache.latestKey(asset), now: now) != nil
                    if recent {
                        HakoExecutionDiagnostics.record("复用五分钟内行情 · " + asset.displayCode, detail: "读取本地缓存，不请求外部行情渠道。")
                    }
                    let requested = (latestOnly || recent) ? [] : (assetRequests?[asset.id] ?? [sourceBook.automaticQuoteWindow(for: asset.id, through: today)])
                    for originalRange in requested {
                        let eligible = exchangeClose || asset.kind == .fund
                            ? asset.availableDailyQuoteDay(at: now, calendars: self.quoteCalendars) : nil
                        if exchangeClose && eligible == nil { continue }
                        let cutoff = eligible ?? originalRange.upperBound
                        let end = min(originalRange.upperBound, cutoff)
                        guard originalRange.lowerBound <= end else { continue }
                        let range = originalRange.lowerBound...end
                        let requests: [ClosedRange<Date>] = HakoExecutionDiagnostics.measure("行情缓存缺口 · " + asset.displayCode, success: { (windows: [ClosedRange<Date>]) in
                            "发现 \(windows.count) 个缺口；没有缺口时不调用行情接口。"
                        }) {
                            if snapshotRefresh, asset.kind == .stock || asset.kind == .etf {
                                return sourceBook.missingClosingSessions(for: asset, in: range, observations: observations)
                            }
                            return marketCache.missingWindows(key: key, start: range.lowerBound, end: range.upperBound,
                                today: today, observations: observations, additionalCoverage: checkedWindows,
                                requiredClose: includeClosedMarkets ? (exchangeClose ? eligible : asset.lastClosedMarketDay(at: now)) : nil, publishedNAV: asset.usesPublishedFundNAV)
                        }
                        for request in InvestmentHistoryRange.quoteWindows(for: requests) {
                            try checkRefresh()
                            let attempt = "history|\(key)|\(request.lowerBound.timeIntervalSince1970)|\(request.upperBound.timeIntervalSince1970)"
                            guard attempts?.begin(attempt) ?? true else { continue }
                            let progressItem = self.updateProgress.begin(asset.displayCode)
                            defer { self.updateProgress.end(progressItem) }
                            do {
                                let result: [InvestmentQuote]
                                do {
                                    requestedWindows += 1
                                    result = try await HakoExecutionDiagnostics.measure("读取行情 · " + asset.displayCode,
                                        success: InvestmentQuoteProvider.quoteSummary) {
                                        try await MarketAPIRequestContext.$reason.withValue(snapshotRefresh ? "历史资产快照补数" : "持仓与定投行情刷新") {
                                            try await provider.history(asset: asset, start: request.lowerBound, through: request.upperBound,
                                                cached: nil, keys: keys)
                                        }
                                    }
                                } catch InvestmentError.noMarketData(_) { result = [] }
                                try checkRefresh()
                                // Persist downloaded data before attempting any server write.
                                if let last = result.map(\.day).max(), last >= request.lowerBound {
                                    try await diskCache.saveHistory(scope: scope, asset: asset, start: request.lowerBound,
                                        end: min(last, request.upperBound), today: today, quotes: result)
                                }
                                if let market = InvestmentTradingCalendar.market(for: asset),
                                   !InvestmentTradingCalendar.isOpen(self.quoteCalendars, market: market, now: now),
                                   let closed = InvestmentTradingCalendar.lastClosed(self.quoteCalendars, market: market, now: now),
                                   let latest = result.last(where: { $0.day == closed && $0.isDailyClose == true }) {
                                    try await diskCache.saveLatestQuote(scope: scope, asset: asset, quote: latest, fetchedAt: .now)
                                }
                                quotes = InvestmentBook.merge(quotes, result)
                                observations = InvestmentBook.merge(observations, result)
                                checkedWindows.append(request)
                            } catch {
                                try checkRefresh()
                                if !publicIDs.contains(asset.id) { errors.append(asset.displayCode + "（" + error.localizedDescription + "）") }
                            }
                        }
                    }
                    if !snapshotRefresh, !recent,
                       provider.needsLatestQuote(for: asset, observations: observations, now: now)
                        || (latestOnly && asset.usesEastmoneyMarketData && !exchangeClose),
                       attempts?.begin("latest|" + asset.id.uuidString) ?? true {
                        let progressItem = self.updateProgress.begin(asset.displayCode)
                        defer { self.updateProgress.end(progressItem) }
                        do {
                            requestedLatest = true
                            let quote = try await MarketAPIRequestContext.$reason.withValue("持仓与定投最新价暂估") {
                                try await provider.latestQuote(for: asset, keys: keys, now: now)
                            }
                            try checkRefresh()
                            try await diskCache.saveLatestQuote(scope: scope, asset: asset, quote: quote, fetchedAt: .now)
                            quotes = InvestmentBook.merge(quotes, [quote])
                            successfulLatestRequests += 1
                        } catch {
                            try checkRefresh()
                            let pendingNAV = asset.kind == .fund && asset.availableDailyQuoteDay(at: now, calendars: self.quoteCalendars) == today
                            if !pendingNAV { errors.append(asset.displayCode + "（最新价：" + error.localizedDescription + "）") }
                        }
                    }
                    try checkRefresh()
                    HakoExecutionDiagnostics.record("行情缓存结果 · " + asset.displayCode,
                        detail: "本地报价 \(saved.count) 条；日线请求区间 \(requestedWindows) 个；最新价请求 \(requestedLatest ? 1 : 0) 次。")
                    return (asset.id, quotes, errors)
                }
            }
            let publicAssets = publicIDs.compactMap { sourceBook.asset($0) }
            let missingSpotAssets = publicAssets.filter {
                reusedCryptoQuotes[$0.id] == nil && (attempts?.begin("spot|" + $0.id.uuidString) ?? true)
            }
            @MainActor @Sendable func readSpots() async throws -> [(UUID, InvestmentQuote?, String?)] {
                try checkRefresh()
                guard !missingSpotAssets.isEmpty else { return [] }
                return try await InvestmentQuoteBatch.map(missingSpotAssets) { token in
                    try checkRefresh()
                    let progressItem = self.updateProgress.begin(token.displayCode)
                    defer { self.updateProgress.end(progressItem) }
                    do {
                        let quote = try await HakoExecutionDiagnostics.measure("读取现货美元报价 · " + token.code,
                            success: { InvestmentQuoteProvider.quoteSummary([$0]) }) {
                            try await provider.publicSpotUSDQuote(for: token)
                        }
                        try checkRefresh()
                        try await diskCache.saveCryptoSpotQuote(scope: scope, asset: token, quote: quote, on: .now)
                        successfulLatestRequests += 1
                        return (token.id, Optional(quote), Optional<String>.none)
                    } catch {
                        try checkRefresh()
                        return (token.id, Optional<InvestmentQuote>.none, Optional(token.code + "/USD（现货报价未更新）"))
                    }
                }
            }
            @MainActor @Sendable func readCrypto() async throws -> [UUID: [InvestmentQuote]] {
                guard refreshPublicHistory else { return [:] }
                try checkRefresh()
                let history = try await self.cryptoHistory(through: closedDay, provider: provider, missing: assetRequests, attempts: attempts,
                    reuseRecentMarketCache: reuseRecentMarketCache, marketCache: marketCache)
                try checkRefresh()
                return history
            }
            let rateCurrenciesToCheck = Set(snapshotRequests?.rates.keys.map { $0 } ?? Array(currencies))
            let rateRequests = snapshotRequests?.rates
            @MainActor @Sendable func readRates() async throws -> [(InvestmentCurrency, [InvestmentQuote], [String])] {
                return try await InvestmentQuoteBatch.map(rateCurrenciesToCheck.sorted(by: { $0.rawValue < $1.rawValue })) { currency in
                    try checkRefresh()
                    var quotes: [InvestmentQuote] = []
                    var errors: [String] = []
                    let key = InvestmentDiskCache.rateKey(currency)
                    let saved = marketCache.marketQuotes(key: key)
                    let existing = sourceBook.fx[currency] ?? []
                    let known = Set(existing.filter { $0.price > 0 && $0.isDailyClose == true }.map(\.day))
                    quotes = saved.filter { !known.contains($0.day) }
                    var observations = InvestmentBook.mergeExchangeRates(existing, saved)
                    var checkedWindows: [ClosedRange<Date>] = []
                    let recent = reuseRecentMarketCache && marketCache.recentQuote(key: InvestmentDiskCache.latestRateKey(currency), now: now) != nil
                    if recent { return (currency, quotes, errors) }
                    for range in rateRequests?[currency] ?? [latestOnly ? today...today : start...today] {
                        let first = InvestmentBook.weekdayMarketDate(on: range.lowerBound)
                        let last = InvestmentBook.weekdayMarketDate(on: range.upperBound)
                        let missing = HakoExecutionDiagnostics.measure("行情缓存缺口 · " + currency.rawValue + "/CNY", success: {
                            "发现 \($0.count) 个缺口；没有缺口时不调用汇率接口。"
                        }) {
                            marketCache.missingWindows(key: key, start: first, end: last, today: today,
                                observations: observations, additionalCoverage: checkedWindows)
                        }
                        for window in InvestmentHistoryRange.forexQuoteWindows(for: missing) {
                            try checkRefresh()
                            let attempt = "rate|\(key)|\(window.lowerBound.timeIntervalSince1970)|\(window.upperBound.timeIntervalSince1970)"
                            guard attempts?.begin(attempt) ?? true else { continue }
                            let progressItem = self.updateProgress.begin(currency.rawValue + "/CNY 汇率")
                            defer { self.updateProgress.end(progressItem) }
                            do {
                                let values = try await HakoExecutionDiagnostics.measure("读取汇率 · Tushare Pro · " + currency.rawValue + "/CNY",
                                    success: InvestmentQuoteProvider.quoteSummary) {
                                    try await MarketAPIRequestContext.$reason.withValue("历史汇率补数") {
                                        try await provider.referenceRates(for: [currency], start: window.lowerBound, end: window.upperBound, keys: keys)[currency] ?? []
                                    }
                                }
                                try checkRefresh()
                                if let last = values.filter({ $0.isDailyClose == true }).map(\.day).max(), last >= window.lowerBound {
                                    try await diskCache.saveMarketHistory(scope: scope, key: key, start: window.lowerBound,
                                        end: min(last, window.upperBound), today: today, quotes: values)
                                }
                                let finalDays = Set(observations.filter { $0.price > 0 && $0.isDailyClose == true }.map(\.day))
                                let added = values.filter { !finalDays.contains($0.day) }
                                quotes = InvestmentBook.mergeExchangeRates(quotes, added)
                                observations = InvestmentBook.mergeExchangeRates(observations, values)
                                checkedWindows.append(window)
                                if !values.isEmpty {
                                    try await diskCache.saveMarketHistory(scope: scope, key: InvestmentDiskCache.latestRateKey(currency),
                                        start: window.lowerBound, end: window.upperBound, today: .now, quotes: values)
                                    if latestOnly { successfulLatestRequests += 1 }
                                }
                            } catch {
                                try checkRefresh()
                                errors.append(currency.rawValue + "/CNY（" + error.localizedDescription + "）")
                            }
                        }
                    }
                    try checkRefresh()
                    return (currency, quotes, errors)
                }
            }
            let (assetResults, spotResults, cryptoResults, rateResults) = try await HakoExecutionDiagnostics.measureGroup(
                "并行准备行情与汇率", branches: 4, detail: "标的行情、现货报价、加密历史行情和汇率并行准备；各渠道独立限制并发，分支耗时不相加。") {
                async let assetQuery: [(UUID, [InvestmentQuote], [String])] = HakoExecutionDiagnostics.parallel.withValue("标的行情") {
                    try await HakoExecutionDiagnostics.measure("准备标的行情", success: {
                        "已准备 \($0.count) 个标的；\($0.reduce(0) { $0 + $1.1.count }) 条报价。"
                    }) { try await readAssets() }
                }
                async let spotQuery: [(UUID, InvestmentQuote?, String?)] = HakoExecutionDiagnostics.parallel.withValue("现货报价") {
                    try await HakoExecutionDiagnostics.measure("准备现货报价", success: {
                        "新增 \($0.compactMap { $0.1 }.count) 个币种报价；其余使用当日缓存或暂未更新。"
                    }) { try await readSpots() }
                }
                async let cryptoQuery: [UUID: [InvestmentQuote]] = HakoExecutionDiagnostics.parallel.withValue("加密历史行情") {
                    try await HakoExecutionDiagnostics.measure("补齐加密货币历史行情", success: {
                        "已准备 \($0.values.reduce(0) { $0 + $1.count }) 条历史报价。"
                    }) { try await readCrypto() }
                }
                async let rateQuery: [(InvestmentCurrency, [InvestmentQuote], [String])] = HakoExecutionDiagnostics.parallel.withValue("外币汇率") {
                    try await HakoExecutionDiagnostics.measure("准备外币汇率", success: {
                        "已准备 \($0.count) 个币种；\($0.reduce(0) { $0 + $1.1.count }) 条汇率。"
                    }) { try await readRates() }
                }
                return try await (assetQuery, spotQuery, cryptoQuery, rateQuery)
            }
            try checkRefresh()
            var prices: [UUID: [InvestmentQuote]] = [:]
            var rates: [InvestmentCurrency: [InvestmentQuote]] = [:]
            var failures: [String] = []
            for (id, quotes, errors) in assetResults {
                prices[id] = quotes
                failures.append(contentsOf: errors)
            }
            for (id, quote) in reusedCryptoQuotes { prices[id, default: []].append(quote) }
            for (id, quote, failure) in spotResults {
                if let quote { prices[id, default: []].append(quote) }
                if let failure, prices[id]?.last?.day != today, sourceBook.quote(id)?.day != today { failures.append(failure) }
            }
            for (id, quotes) in cryptoResults { prices[id, default: []].append(contentsOf: quotes) }
            for (currency, quotes, errors) in rateResults {
                rates[currency] = quotes
                failures.append(contentsOf: errors)
            }
            try checkRefresh()
            guard publicQuotesOnly || self.keys() == keys else { throw CancellationError() }
            let apply: (inout InvestmentBook) -> Void = { draft in
                HakoExecutionDiagnostics.measure("合并行情与汇率") {
                    for (id, values) in prices { draft.addQuotes(values, assetID: id) }
                    for (currency, values) in rates { draft.addExchangeRates(values, for: currency) }
                }
                if !snapshotRefresh && settlePlans {
                    let priorRuns = draft.planRuns
                    _ = HakoExecutionDiagnostics.measure("生成到期定投记录", success: { $0.message }) {
                        draft.runPlans(through: closedDay)
                        return draft.planReport(since: priorRuns)
                    }
                }
            }
            if let preview {
                var draft = book
                apply(&draft)
                preview(draft)
                return failures.isEmpty
            }
            if !prices.isEmpty || !rates.isEmpty {
                let targets = prices.keys.compactMap { sourceBook.asset($0)?.displayCode }.sorted()
                HakoExecutionDiagnostics.record(InvestmentDiagnostics.snapshotTitle("行情写入"), detail:
                    "触发来源：" + (latestOnly ? "最新报价刷新" : snapshotRefresh ? "历史行情与汇率补齐" : "行情刷新")
                    + "\n" + (serverState?.snapshotLogSummary ?? "无已确认服务端状态。")
                    + "\n标的：" + targets.prefix(12).joined(separator: "、") + (targets.count > 12 ? "等\(targets.count)项" : "")
                    + "；汇率：" + rates.keys.map(\.rawValue).sorted().joined(separator: "、")
                    + "。合并后如有变化，快照提交／确认记录会列出具体日期和字段。")
            }
            do { try await update(scheduleSnapshots: scheduleSnapshots && !snapshotRefresh, apply) }
            catch {
                try Task.checkCancellation()
                guard scope == dataCacheScope else { throw CancellationError() }
                try await publish(try await restoringMarketQuotes(in: book, scope: scope), context: authentication.requestContext)
                throw InvestmentError.invalid("行情与汇率已保存本机，服务端同步失败：" + error.localizedDescription)
            }
            if failures.isEmpty {
                let sources = Set((Array(prices.values) + Array(rates.values)).compactMap { $0.last?.source })
                let status = prices.isEmpty ? "汇率已更新" : "行情已更新"
                quoteStatus = sources.isEmpty ? "暂无需要同步的标的" : status + " · " + sources.sorted().joined(separator: " / ")
            } else {
                quoteStatus = "部分行情不可用 · " + Set(failures).sorted().joined(separator: "、")
            }
            return failures.isEmpty && (latestOnly ? successfulLatestRequests > 0 : (!prices.values.allSatisfy(\.isEmpty) || !rates.isEmpty))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            quoteStatus = error.localizedDescription
            throw error
        }
    }

    private func cryptoHistory(through end: Date, provider: InvestmentQuoteProvider,
                               missing: [UUID: [ClosedRange<Date>]]?, attempts: InvestmentRefreshAttempts? = nil,
                               reuseRecentMarketCache: Bool = false, marketCache: InvestmentDiskCache.MarketReadSnapshot? = nil) async throws -> [UUID: [InvestmentQuote]] {
        let book = self.book
        let limit = InvestmentBook.addDays(-374, to: end)
        var firstDates: [UUID: Date] = [:]
        if missing == nil {
            for account in book.accounts where account.type == .crypto {
                for event in account.events {
                    guard event.day <= end, let asset = book.asset(event.assetID),
                          asset.kind == .crypto else { continue }
                    let date = max(event.day, limit)
                    firstDates[asset.id] = min(firstDates[asset.id] ?? date, date)

                }
            }
        }
        let requestedRanges = missing ?? firstDates.mapValues { [$0...end] }
        let requests = requestedRanges.flatMap { id, ranges -> [(asset: InvestmentAsset, range: ClosedRange<Date>)] in
            guard let asset = book.asset(id),
                  asset.kind == .crypto else { return [] }
            if reuseRecentMarketCache,
               marketCache?.recentQuote(key: InvestmentDiskCache.cryptoSpotKey(asset), now: .now) != nil { return [] }
            let closes = Set((book.quotes[id] ?? []).filter { $0.isDailyClose == true }.map(\.day))
            return ranges.compactMap { range in
                var start = range.lowerBound
                while start <= range.upperBound, closes.contains(start) { start = InvestmentBook.addDays(1, to: start) }
                return start <= range.upperBound ? (asset, start...range.upperBound) : nil
            }
        }
        let histories = try await InvestmentQuoteBatch.map(requests) { request in
            let (asset, range) = request
            try Task.checkCancellation()
            let (start, end) = (range.lowerBound, range.upperBound)
            let key = "crypto|\(asset.id)|\(start.timeIntervalSince1970)|\(end.timeIntervalSince1970)"
            guard attempts?.begin(key) ?? true else { return (asset.id, [InvestmentQuote]()) }
            let progressItem = self.updateProgress.begin(asset.displayCode)
            defer { self.updateProgress.end(progressItem) }
            var quotes: [InvestmentQuote] = []
            if asset.kind == .crypto {
                let prices = try? await HakoExecutionDiagnostics.measure("读取历史行情 · Binance · " + asset.code,
                    success: InvestmentQuoteProvider.quoteSummary) {
                    try await provider.binanceSpotDailyQuotes(for: asset.code, from: start, through: end)
                }
                try Task.checkCancellation()
                if let prices, !prices.isEmpty {
                    quotes = prices
                }
            }
            try Task.checkCancellation()
            return (asset.id, quotes)
        }
        var result: [UUID: [InvestmentQuote]] = [:]
        for (id, quotes) in histories { result[id, default: []].append(contentsOf: quotes) }
        return result
    }
}
