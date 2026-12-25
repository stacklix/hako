import Combine
import Foundation

@MainActor final class InvestmentReferenceStore: ObservableObject {
    static let shared = InvestmentReferenceStore()
    @Published private(set) var snapshots: [String: ReferenceSnapshot] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var loading = Set<String>()
    @Published private(set) var watch: [ReferenceWatch] = []
    @Published private(set) var watchTags = ReferenceWatchTags()
    @Published private var longbridgeYields: [String: Double] = [:]
    private var yieldOperation: UUID?
    private let yieldKey = "watch-dividend-yields"
    @Published private(set) var syncingWatch = false
    @Published private(set) var watchError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var managingCache = false
    @Published private(set) var cacheVersion = 0
    @Published private(set) var indexReturns: [String: [ReferenceIndexReturn]] = [:]
    private var indexReturnVersions: [String: [Date?]] = [:]
    @Published private(set) var stockReturns: [String: [ReferenceIndexReturn]] = [:]
    @Published private(set) var cycles: [String: ReferenceCycleArchive] = [:]
    @Published private(set) var cycleErrors: [String: String] = [:]
    @Published private(set) var loadingCycles = Set<String>()
    private var stockReturnVersions: [String: [Date?]] = [:]
    private let disk = ReferenceDiskCache()
    private var diskRevision: UInt64 = 0
    private var scope = ""
    private var generation = UUID()
    private var loaded = false
    private var diskLoad: Task<ReferenceCacheContents, Error>?
    private var statusEntries: [String: ReferenceStatusEntry] = [:]
    private var busyScope = false
    private var lastBreadthDay: String?
    private var accountChanges: AnyCancellable?
    init() {
        accountChanges = AuthenticatedServerService.shared.changes.sink { [weak self] in
            Task { @MainActor in await self?.activate() }
        }
    }
    private var watchKey: String { "investment-reference.synced-watch." + scope }
    private var watchOperation: UUID?
    private var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("investment-reference", isDirectory: true).appendingPathComponent(scope + ".json")
    }
    private var statusCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("investment-reference", isDirectory: true).appendingPathComponent(scope + "-status.json")
    }
    var isLoading: Bool { !loading.isEmpty || syncingWatch }
    var scopeKey: String { (AuthenticatedServerService.shared.serverURL + "\n" + AuthenticatedServerService.shared.username).consoleDigest }

    func activate() async {
        if scope != scopeKey {
            guard !busyScope else { return }
            busyScope = true
            scope = scopeKey; generation = UUID(); loaded = false
            diskLoad?.cancel(); diskLoad = nil; cacheVersion += 1; storageError = nil
            snapshots = [:]; errors = [:]; loading = []; watch = []; lastBreadthDay = nil
            longbridgeYields = [:]; yieldOperation = nil
            statusEntries = [:]
            indexReturns = [:]; indexReturnVersions = [:]
            stockReturns = [:]; stockReturnVersions = [:]
            cycles = [:]; cycleErrors = [:]; loadingCycles = []
            syncingWatch = false; watchOperation = nil; watchError = nil
            loadWatchCache()
            busyScope = false
        }
        if !loaded {
            let current = generation, url = cacheURL, statusURL = statusCacheURL
            if diskLoad == nil {
                let disk = self.disk
                diskLoad = Task { try await disk.loadContents(historyURL: url, statusURL: statusURL) }
            }
            guard let task = diskLoad else { return }
            do {
                let cached = try await task.value
                guard current == generation else { return }
                if !loaded {
                    statusEntries = cached.statuses
                    snapshots.merge(cached.history.merging(cached.statuses.mapValues(\.snapshot)) { history, _ in history }) { current, _ in current }
                    // An unadjusted archive must never supply a forward-adjusted return.
                    for id in Array(snapshots.keys) where id.hasPrefix("history-watch-") {
                        if snapshots[id]?.source.hasSuffix(" · 前复权") != true { snapshots[id] = nil }
                    }
                    if cached.statusReadFailed { storageError = "短期状态缓存读取失败，将重新获取；历史缓存已保留。" }
                    cacheVersion += 1
                }
                loaded = true; diskLoad = nil
            } catch {
                guard current == generation else { return }
                loaded = true; diskLoad = nil; storageError = "行情缓存读取失败，可下拉重新获取。"
            }
        }
    }

    func credentialsChanged() {
        generation = UUID(); loading = []; errors = [:]
        longbridgeYields = [:]; yieldOperation = nil
        cycles = [:]; cycleErrors = [:]; loadingCycles = []; stockReturnVersions = [:]
    }

    func refresh(_ queries: [ReferenceRequest], force: Bool = false) async {
        await activate()
        guard !managingCache else { return }
        let current = generation
        let markets = Set(queries.compactMap(\.dailyMarket))
        let calendarQueries = markets.sorted { $0.rawValue < $1.rawValue }.map { $0.calendarRequest() }
            .filter { snapshots[$0.id]?.isFresh(for: $0) != true }
        if !calendarQueries.isEmpty {
            await refresh(calendarQueries)
            guard current == generation, !Task.isCancelled else { return }
        }
        let equities = queries.compactMap(\.equityWatch)
        if !equities.isEmpty {
            await refreshEquities(equities, generation: current, force: force)
            guard current == generation, !Task.isCancelled else { return }
        }
        // Finish history updates first so their latest daily observation can
        // supply the summary without a second call to the same daily endpoint.
        for historyFirst in [true, false] {
          await withTaskGroup(of: Void.self) { group in
            for query in queries where (query.incremental != nil) == historyFirst && query.equityWatch == nil {
                // Search tasks change while the shared stock directory is loading.
                // Wait for that load instead of returning a false empty result.
                while loading.contains(query.id), current == generation, !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
                }
                guard current == generation, !Task.isCancelled else { break }
                if !force && query.dailyMarket == nil && query.macroIndicator == nil && snapshots[query.id]?.isFresh(for: query) == true { continue }
                loading.insert(query.id)
                group.addTask { await self.fetch(query, generation: current, force: force) }
            }
          }
        }
        guard current == generation else { return }
        do { try await persistCaches() }
        catch { storageError = "行情已更新，但缓存写入失败。" }
        await prepareIndexReturns(ReferenceIndex.china + ReferenceIndex.usa)
        await prepareStockReturns()
    }

    private func fetch(_ query: ReferenceRequest, generation current: UUID, force: Bool = false) async {
        defer { if current == generation { loading.remove(query.id) } }
        do {
            // A daily summary can be reconstructed from the permanent archive
            // after its disposable status entry expires or the app restarts.
            let previous = query.dailyStatus(cached: snapshots[query.id], archive: snapshots["history-" + query.id])
            if let previous, snapshots[query.id]?.dataDate != previous.dataDate || snapshots[query.id]?.fetchedAt != previous.fetchedAt {
                snapshots[query.id] = previous
                cacheVersion += 1
            }
            let actual: ReferenceRequest
            if query.macroIndicator != nil, !ReferenceMacroIndicator.shouldFetch(query, cached: previous, entry: statusEntries[ReferenceMacroIndicator.checkID(query)]) {
                await rememberMacroCheck(query, cached: previous)
                return
            }
            if let market = query.dailyMarket {
                let calendar = snapshots[market.calendarID]
                let addition = try await Task.detached(priority: .utility) {
                    try market.request(query, cached: previous, calendar: calendar, force: force)
                }.value
                guard current == generation else { return }
                guard let addition else { errors[query.id] = nil; return }
                actual = addition
            } else if let incremental = query.incremental {
                let addition = await Task.detached(priority: .utility) { incremental.request(query, cached: previous) }.value
                guard current == generation else { return }
                guard let addition else { errors[query.id] = nil; return }
                actual = addition
            } else { actual = query }
            let backoffID = ReferenceRequestBackoff.id(query)
            if let backoff = statusEntries[backoffID], backoff.isValid(now: .now) {
                errors[query.id] = ReferenceFailure.rateLimited(query.endpoint, backoff.expiresAt.timeIntervalSinceNow).localizedDescription
                return
            }
            let keyName = query.vendor.credentialKey
            let key = try keyName.map { try HakoTokens.read($0) } ?? ""
            let config = try ReferenceConfiguration.load()
            let provider = ReferenceProvider(configuration: config) { request, secret in
                try await MarketAPIRequestContext.$reason.withValue("金融数据 · " + query.title) {
                    try await HTTPTransport.data(for: request, source: .investmentReference, secrets: secret.isEmpty ? [] : [secret], logBody: false)
                }
            }
            if query.vendor == .tushare, query.endpoint == "hk_daily" {
                // Persist the shared one-hour budget before sending, including
                // successful calls and transport failures. Never wait an hour
                // with a page's refresh spinner running.
                let entry = ReferenceRequestBackoff.entry(query, interval: ReferenceHongKongBatch.requestInterval)
                statusEntries[backoffID] = entry; snapshots[backoffID] = entry.snapshot
                try await persistCaches(writeHistory: false)
                guard current == generation, !Task.isCancelled else { return }
            }
            if query.macroIndicator != nil {
                await rememberMacroCheck(query)
                guard current == generation, !Task.isCancelled else { return }
            }
            var value = try await provider.fetch(actual, key: key)
            if query.id == ReferenceHongKongBatch.id {
                try ReferenceHongKongBatch.validate(value, day: query.params["trade_date"] ?? "")
            }
            if let incremental = query.incremental {
                let incoming = value
                value = try await Task.detached(priority: .utility) { try incremental.merge(incoming, cached: previous, query: actual) }.value
            } else {
                let incoming = value
                value = await Task.detached(priority: .utility) { incoming.currentStatus(for: query) }.value
                if query.kind != .search { value = value.keepingLatest(from: previous, for: query) }
            }
            guard current == generation, scope == scopeKey, keyName.map({ (try? HakoTokens.read($0)) == key }) ?? true else { return }
            // An empty response must not replace a previously useful quote.
            guard !value.rows.isEmpty else { throw ReferenceFailure.empty(query.title) }
            snapshots[query.id] = value; errors[query.id] = nil
            if query.incremental == nil, !ReferenceCacheIdentity.isHistory(query.id) { statusEntries[query.id] = .init(value, request: query) }
            cacheVersion += 1
            do { try await persistCaches(writeHistory: ReferenceCacheIdentity.isHistory(query.id)) }
            catch { if current == generation { storageError = "行情已更新，但缓存写入失败。" } }
        } catch {
            guard current == generation, !HTTPTransport.isTaskCancellation(error) else { return }
            errors[query.id] = error.localizedDescription
            if let failure = error as? ReferenceFailure, case .rateLimited(_, let interval) = failure {
                let id = ReferenceRequestBackoff.id(query), entry = ReferenceRequestBackoff.entry(query, interval: interval)
                statusEntries[id] = entry; snapshots[id] = entry.snapshot; cacheVersion += 1
                do { try await persistCaches(writeHistory: false) }
                catch { storageError = "接口限频记录写入失败。" }
            }
        }
    }

    private func refreshEquities(_ stocks: [ReferenceWatch], generation current: UUID, force: Bool) async {
        let client = EquityClient(source: .investmentReference)
        let settings = EquitySettings()
        var handled = Set<UUID>()
        for stock in stocks where handled.insert(stock.id).inserted {
            guard generation == current, scopeKey == scope, !Task.isCancelled else { return }
            let query = stock.history
            guard !loading.contains(query.id), let market = query.dailyMarket else { continue }
            loading.formUnion([query.id, stock.quoteID])
            defer { if generation == current { loading.subtract([query.id, stock.quoteID]) } }
            do {
                let provider = try ForwardDailyProviders.selected(for: stock, settings: settings, client: client)
                let target = try market.publishedDay(in: snapshots[market.calendarID])
                let from = (query.params["start_date"] ?? "").replacingOccurrences(of: "-", with: "")
                guard from.count == 8 else { throw ReferenceFailure.configuration }
                let value: ReferenceSnapshot
                if !force, let cached = snapshots[query.id], cached.source == provider.source,
                   cached.fetchedAt >= target.release,
                   cached.dataDate?.replacingOccurrences(of: "-", with: "") == target.period {
                    value = cached
                } else {
                    let prices = try await provider.prices(stock, from: from, through: target.period)
                    try Task.checkCancellation()
                    guard current == generation, scope == scopeKey else { return }
                    value = try ForwardDailySeries.build(prices, watch: stock, source: provider.source,
                                                         from: from, through: target.period)
                    if let previous = snapshots[query.id], (previous.dataDate ?? "") > (value.dataDate ?? "") {
                        throw ReferenceFailure.invalid("新行情早于已缓存交易日。")
                    }
                }
                let summary = value.currentStatus(for: stock.quote)
                snapshots[query.id] = value
                snapshots[stock.quoteID] = summary
                statusEntries[stock.quoteID] = .init(summary, request: stock.quote)
                errors[query.id] = nil
                errors[stock.quoteID] = nil
                cacheVersion += 1
            } catch {
                guard current == generation, !HTTPTransport.isTaskCancellation(error) else { return }
                errors[query.id] = error.localizedDescription
                errors[stock.quoteID] = error.localizedDescription
            }
        }
    }

    private func rememberMacroCheck(_ query: ReferenceRequest, cached: ReferenceSnapshot? = nil) async {
        let id = ReferenceMacroIndicator.checkID(query)
        guard !ReferenceMacroIndicator.checked(statusEntries[id]) else { return }
        let entry = ReferenceMacroIndicator.checkEntry()
        statusEntries[id] = entry; snapshots[id] = entry.snapshot; cacheVersion += 1
        if let cached, query.incremental == nil { statusEntries[query.id] = .init(cached, request: query) }
        do { try await persistCaches(writeHistory: false) }
        catch { storageError = "每日获取记录写入失败，重启后可能再次获取。" }
    }

    func refreshHome(force: Bool = false) async {
        let indices = ReferenceIndex.china + ReferenceIndex.usa
        await refresh(ReferenceCatalog.home + indices.map { ReferenceHistory.index($0).request() }, force: force)
    }

    func refreshMarket(_ market: String, force: Bool = false) async {
        let entries = market == "A" ? ReferenceIndex.china : ReferenceIndex.usa
        let indices = entries.map(\.request) + entries.map { ReferenceHistory.index($0).request() }
        await refresh(indices + (market == "A" ? ReferenceCatalog.market : [ReferenceCatalog.vix]), force: force)
        if market == "A" { await refreshBreadth(force: force) }
    }

    private func prepareIndexReturns(_ entries: [ReferenceIndex]) async {
        let current = generation
        let inputs = entries.compactMap { index -> (ReferenceIndex, ReferenceSnapshot?, ReferenceSnapshot?, [Date?])? in
            let quote = snapshots[index.id], history = snapshots["history-" + index.id]
            let version = ReferenceIndexReturn.cacheVersion(quote: quote, history: history, marketTimeZone: index.request.dailyMarket?.zone)
            guard indexReturnVersions[index.id] != version else { return nil }
            return (index, quote, history, version)
        }
        guard !inputs.isEmpty else { return }
        let calculated = await Task.detached(priority: .utility) {
            inputs.map { index, quote, history, version in
                (index.id, version, ReferenceIndexReturn.calculate(index: index, quote: quote, history: history))
            }
        }.value
        guard current == generation, scope == scopeKey, !Task.isCancelled else { return }
        var updated = indexReturns
        for (id, version, values) in calculated {
            let marketTimeZone = entries.first { $0.id == id }?.request.dailyMarket?.zone
            guard ReferenceIndexReturn.cacheVersion(quote: snapshots[id], history: snapshots["history-" + id], marketTimeZone: marketTimeZone) == version else { continue }
            indexReturnVersions[id] = version; updated[id] = values
        }
        indexReturns = updated
    }

    private func prepareStockReturns() async {
        let current = generation
        let inputs = watch.compactMap { stock -> (ReferenceWatch, ReferenceSnapshot?, ReferenceSnapshot?, [Date?])? in
            let quote = snapshots[stock.quoteID], history = snapshots[stock.history.id]
            let version = ReferenceIndexReturn.cacheVersion(quote: quote, history: history, marketTimeZone: stock.history.dailyMarket?.zone)
            guard stockReturnVersions[stock.quoteID] != version else { return nil }
            return (stock, quote, history, version)
        }
        guard !inputs.isEmpty else { return }
        let calculated = await Task.detached(priority: .utility) {
            inputs.map { stock, quote, history, version in
                let archive = history.map {
                    ReferenceCycleArchive(points: ReferenceHistory.stock(stock).points(in: $0, range: .all),
                                          fetchedAt: $0.fetchedAt, source: $0.source)
                }
                return (stock.quoteID, stock.history.id, version, ReferenceIndexReturn.calculate(stock: stock, quote: quote, history: history), archive)
            }
        }.value
        guard current == generation, scope == scopeKey, !Task.isCancelled else { return }
        var updated = stockReturns
        for (id, historyID, version, values, archive) in calculated {
            guard let stock = watch.first(where: { $0.quoteID == id }),
                  ReferenceIndexReturn.cacheVersion(quote: snapshots[id], history: snapshots[historyID], marketTimeZone: stock.history.dailyMarket?.zone) == version else { continue }
            stockReturnVersions[id] = version; updated[id] = values
            if cycles[id]?.fetchedAt != archive?.fetchedAt {
                cycles[id] = archive
                cycleErrors[id] = nil
            }
        }
        stockReturns = updated
    }

    func extendCycle(_ stock: ReferenceWatch, range: ReferenceHistoryRange) async {
        let id = stock.quoteID, current = generation
        // A notification can also open an instrument outside the watchlist.
        if let snapshot = snapshots[stock.history.id], cycles[id]?.fetchedAt != snapshot.fetchedAt {
            let base = await Task.detached(priority: .utility) {
                ReferenceCycleArchive(points: ReferenceHistory.stock(stock).points(in: snapshot, range: .all),
                                      fetchedAt: snapshot.fetchedAt, source: snapshot.source)
            }.value
            guard generation == current, scopeKey == scope, !Task.isCancelled,
                  snapshots[stock.history.id]?.fetchedAt == snapshot.fetchedAt else { return }
            if cycles[id]?.fetchedAt != snapshot.fetchedAt { cycles[id] = base; cycleErrors[id] = nil }
        }
        guard range == .tenYears || range == .all else { return }
        // List and detail may request the same archive. Serialize pages so a
        // shorter request cannot overwrite a longer one.
        while loadingCycles.contains(id), generation == current {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard current == generation, scopeKey == scope, !Task.isCancelled,
              var archive = cycles[id], archive.summaries[range] == nil, !archive.daily.isEmpty else { return }
        let stamp = archive.fetchedAt
        func valid() -> Bool {
            current == generation && scopeKey == scope && snapshots[stock.history.id]?.fetchedAt == stamp &&
                cycles[id]?.fetchedAt == stamp
        }
        guard valid() else { return }
        loadingCycles.insert(id); cycleErrors[id] = nil
        defer { if generation == current { loadingCycles.remove(id) } }
        do {
            let provider = try ForwardDailyProviders.selected(for: stock, settings: EquitySettings(),
                                                              client: EquityClient(source: .investmentReference))
            guard provider.source == archive.source else { throw ReferenceFailure.invalid("行情来源已变化，请刷新自选。") }
            while archive.summaries[range] == nil, let first = archive.daily.first {
                try Task.checkCancellation()
                let start = ReferenceCycleArchive.calendar.date(byAdding: .year, value: -5, to: first.date)!
                let from = ReferenceFormatting.day(start)
                let page = try await provider.prices(stock, from: from, through: first.period)
                try Task.checkCancellation()
                guard valid() else { return }
                let prior = archive
                archive = try await Task.detached(priority: .utility) {
                    try prior.extending(page, stock: stock, from: from)
                }.value
                guard valid(), !Task.isCancelled else { return }
                cycles[id] = archive
            }
        } catch {
            if valid(), !HTTPTransport.isTaskCancellation(error) { cycleErrors[id] = error.localizedDescription }
        }
    }

    private func refreshBreadth(force: Bool) async {
        guard let day = snapshots[ReferenceIndex.china[0].id]?.dataDate, day.count == 8,
              !loading.contains("breadth"), force || lastBreadthDay != day else { return }
        let id = "breadth", current = generation
        loading.insert(id)
        defer { if current == generation { loading.remove(id) } }
        do {
            let key = try HakoTokens.read("tushare.token")
            let provider = ReferenceProvider(configuration: try ReferenceConfiguration.load()) { request, secret in
                try await HTTPTransport.data(for: request, source: .investmentReference, secrets: [secret], logBody: false)
            }
            var rows: [String: ReferenceRow] = [:], offset = 0
            while true {
                let query = ReferenceCatalog.table(id, "A 股日线涨跌分布", "daily", fields: "ts_code,trade_date,pct_chg",
                    params: ["trade_date": day, "limit": "6000", "offset": String(offset)])
                let page = try await provider.fetch(query, key: key)
                for row in page.rows {
                    guard row["trade_date"]?.text == day, let code = row["ts_code"]?.text,
                          row["pct_chg"]?.number != nil, rows[code] == nil else { throw ReferenceFailure.malformed("daily") }
                    rows[code] = row
                }
                if page.rows.count < 6000 { break }
                offset += page.rows.count
                guard offset < 18000 else { throw ReferenceFailure.malformed("daily 分页未结束") }
            }
            guard current == generation, scope == scopeKey, (try? HakoTokens.read("tushare.token")) == key else { return }
            guard !rows.isEmpty else { throw ReferenceFailure.empty("A 股日线涨跌分布") }
            let changes = rows.values.compactMap { $0["pct_chg"]?.number }
            let up = Double(changes.filter { $0 > 0 }.count)
            let flat = Double(changes.filter { $0 == 0 }.count)
            let down = Double(changes.filter { $0 < 0 }.count)
            let summary: ReferenceRow = ["trade_date": .text(day), "up": .number(up), "flat": .number(flat), "down": .number(down), "count": .number(Double(changes.count))]
            snapshots[id] = ReferenceSnapshot(rows: [summary], fetchedAt: .now, source: "Tushare Pro", dateField: "trade_date")
            statusEntries[id] = .init(snapshots[id]!, request: ReferenceCatalog.table(id, "A 股涨跌分布", "daily", fields: "trade_date,up,flat,down,count"))
            cacheVersion += 1
            lastBreadthDay = day; errors[id] = nil
            try await persistCaches(writeHistory: false)
        } catch {
            if current == generation, !HTTPTransport.isTaskCancellation(error) { errors[id] = error.localizedDescription }
        }
    }

    func refreshWatch(force: Bool = false) async {
        await activate()
        let members = watchTags.highDividendMembers
        let tagged = watch.filter { members.contains($0.id) }
        let settings = EquitySettings()
        let valuations = tagged.compactMap { $0.dividendValuation(settings) }
        let symbols = Set(tagged.compactMap { item in
            item.dividendValuation(settings) == nil ? EquityInstrument(item).longbridgeSymbol : nil
        })
        async let yields: Void = refreshDividendYields(symbols)
        await refresh(watch.flatMap { [$0.quote, $0.history] } + valuations, force: force)
        await yields
    }

    private func refreshDividendYields(_ symbols: Set<String>) async {
        let operation = UUID()
        yieldOperation = operation
        defer {
            if yieldOperation == operation { yieldOperation = nil; loading.remove(yieldKey) }
        }
        guard !symbols.isEmpty else {
            longbridgeYields = [:]; errors[yieldKey] = nil
            return
        }
        loading.insert(yieldKey)
        do {
            let client = EquityClient(source: .investmentReference)
            let values = try await MarketAPIRequestContext.$reason.withValue("金融数据 · 近 12 个月股息率") {
                try await client.dividendYields(symbols: symbols)
            }
            guard yieldOperation == operation, scope == scopeKey, !Task.isCancelled else { return }
            longbridgeYields = values
            errors[yieldKey] = nil
        } catch {
            guard yieldOperation == operation, scope == scopeKey, !HTTPTransport.isTaskCancellation(error) else { return }
            errors[yieldKey] = error.localizedDescription
        }
    }

    func dividendStatus(for item: ReferenceWatch) -> (value: Double?, source: String, loading: Bool, failed: Bool) {
        if let request = item.dividendValuation(EquitySettings()) {
            let snapshot = snapshots[request.id]
            return (item.dividendYield(in: snapshot), snapshot?.dataDate.map { ReferenceFormatting.date($0) } ?? "Tushare",
                    loading.contains(request.id), errors[request.id] != nil)
        }
        let value = EquityInstrument(item).longbridgeSymbol.flatMap { longbridgeYields[$0] }
        return (value, "长桥", loading.contains(yieldKey), errors[yieldKey] != nil)
    }
    func refreshDetail(_ item: ReferenceWatch, force: Bool = false) async {
        await refresh(ReferenceHistory.stock(item).detailRequests + item.fundamentals, force: force)
    }

    func refreshCalendar(force: Bool = false) async {
        let start = ReferenceFormatting.day(.now)
        let end = ReferenceFormatting.day(.now.addingTimeInterval(21 * 86400))
        var requests = ["中国", "美国"].map { ReferenceCatalog.macro(country: $0, start: start, end: end) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let year = cal.component(.year, from: .now), month = cal.component(.month, from: .now)
        let ends = ["0331", "0630", "0930", "1231"]
        let quarter = (month - 1) / 3
        let periods = [String(year) + ends[quarter], quarter == 0 ? String(year - 1) + ends[3] : String(year) + ends[quarter - 1]]
        for item in watch where item.market == "A" {
            requests += item.fundamentals.filter { $0.id.hasSuffix("-dividend") }
            for period in periods {
                requests.append(ReferenceCatalog.table(item.quoteID + "-disclosure-" + period, item.name + "财报日期", "disclosure_date",
                    fields: "ts_code,ann_date,end_date,pre_date,actual_date", params: ["ts_code": item.symbol, "end_date": period], date: "end_date", statusPolicy: .collection))
            }
        }
        await refresh(requests, force: force)
    }

    func search(_ query: String, market: String) async throws -> [ReferenceCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let requests = ReferenceSearch.requests(trimmed, market: market)
        await refresh(requests)
        try Task.checkCancellation()
        let sources = snapshots
        let results = await Task.detached(priority: .userInitiated) { ReferenceSearch.candidates(trimmed, market: market, snapshots: sources) }.value
        try Task.checkCancellation()
        if results.isEmpty, let issue = requests.compactMap({ errors[$0.id] }).first { throw ReferenceFailure.invalid(issue) }
        return results
    }

    private func loadWatchCache() {
        watchTags = ReferenceWatchTags()
        guard let data = UserDefaults.standard.data(forKey: watchKey),
              let list = try? JSONDecoder().decode(ReferenceWatchlist.self, from: data) else { return }
        watch = list.items
        watchTags = .init(tags: list.tags)
    }

    func syncWatch() async {
        do { try await updateWatch() }
        catch is CancellationError { }
        catch { watchError = error.localizedDescription }
    }

    private func updateWatch(_ change: ((inout ReferenceWatchlist) throws -> Void)? = nil) async throws {
        let auth = AuthenticatedServerService.shared
        let context = auth.requestContext
        let account = scopeKey
        await activate()
        guard account == scope, context == auth.requestContext else { throw CancellationError() }
        guard auth.authenticated else { throw HakoError(message: "请登录 Hako 后同步自选。") }
        guard !syncingWatch else {
            if change == nil { return }
            throw HakoError(message: "自选正在同步，请稍后重试。")
        }
        let operation = UUID()
        watchOperation = operation
        syncingWatch = true
        defer { if watchOperation == operation { syncingWatch = false; watchOperation = nil } }
        func checkAccount() throws {
            guard account == scopeKey, context == auth.requestContext, watchOperation == operation else { throw CancellationError() }
        }
        func request(_ list: ReferenceWatchlist? = nil) async throws -> ReferenceWatchlist {
            try checkAccount()
            let body = try list.map { snapshot -> [String: Any] in
                guard let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
                else { throw ReferenceFailure.invalid("自选数据编码失败。") }
                return object
            }
            let data = try await auth.send("/api/v1/finance/watchlist", method: list == nil ? "GET" : "PUT",
                                           body: body, logSource: .investmentReference)
            try checkAccount()
            do { return try JSONDecoder().decode(ReferenceWatchlist.self, from: data) }
            catch DecodingError.keyNotFound(let key, _) where key.stringValue == "tags" {
                throw HakoError(message: "服务端尚未支持自选标签同步，请更新 Sora。")
            }
        }
        do {
            let current = try await request()
            try acceptWatch(current)
            if let change {
                var next = current
                try change(&next)
                if next != current { try acceptWatch(try await request(next)) }
            }
        } catch {
            try checkAccount()
            if let failure = error as? ServerHTTPError {
                if failure.status == 404 { throw HakoError(message: "服务端尚未支持自选同步，请更新 Sora。本机记录已保留。") }
                if failure.status == 409 {
                    try acceptWatch(try await request())
                    throw HakoError(message: "其他设备已更新自选，本次修改未保存。请下拉刷新后重试。")
                }
                if failure.code == "invalid_watchlist" { throw HakoError(message: "自选数据格式有误，未写入服务端。") }
            }
            throw error
        }
    }

    private func acceptWatch(_ list: ReferenceWatchlist) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(list), forKey: watchKey)
        watchError = nil
        if watchTags.tags != list.tags { watchTags = .init(tags: list.tags) }
        if watch != list.items { watch = list.items }
    }

    func reorderWatch(_ ids: [UUID], from original: ReferenceWatchOrder) async throws {
        try await updateWatch { list in try list.reorder(ids, from: original) }
    }

    func changeTags(_ change: @escaping (inout ReferenceWatchTags) throws -> Void) async throws {
        let expected = watchTags
        try await updateWatch { list in try list.editTags(expected: expected, change) }
    }

    func setTags(_ ids: Set<UUID>, for stockID: UUID) async throws {
        let expected = watchTags
        try await updateWatch { list in
            guard list.items.contains(where: { $0.id == stockID }) else {
                throw ReferenceFailure.invalid("该股票已移出自选。")
            }
            try list.editTags(expected: expected) { try $0.assign(ids, to: stockID) }
        }
    }

    func add(_ candidate: ReferenceCandidate, tags: Set<UUID>) async throws {
        let item = candidate.watch()
        let expected = watchTags
        try await updateWatch { try $0.add(item, tagIDs: tags, expected: expected) }
    }
    func remove(_ item: ReferenceWatch) async throws {
        try await updateWatch { list in
            guard let index = list.items.firstIndex(where: { $0.id == item.id }) else { return }
            guard list.items[index] == item else { throw ReferenceFailure.invalid("自选已更新，请重新打开后再移除。") }
            list.items.remove(at: index)
            var catalog = ReferenceWatchTags(tags: list.tags)
            catalog.retainMembers(in: list.items)
            list.tags = catalog.tags
        }
    }
    func observe(_ id: UUID, note: String, target: String) async throws {
        guard target.isEmpty || (Double(target).map { $0.isFinite && $0 > 0 } == true) else { throw ReferenceFailure.invalid("观察价须为大于零的数字。") }
        let original = watch.first { $0.id == id }
        try await updateWatch { list in
            guard let index = list.items.firstIndex(where: { $0.id == id }) else { throw ReferenceFailure.invalid("该股票已移出自选。") }
            guard list.items[index] == original else { throw ReferenceFailure.invalid("自选已更新，请重新打开后再编辑。") }
            list.items[index].note = note; list.items[index].target = target
        }
    }

    private func persistCaches(writeHistory: Bool = true) async throws {
        diskRevision += 1
        let revision = diskRevision, historyURL = cacheURL, statusURL = statusCacheURL
        let statuses = statusEntries
        if writeHistory {
            let history = snapshots.filter { ReferenceCacheIdentity.isHistory($0.key) }
            try await disk.save(history, to: historyURL, revision: revision)
        }
        try await disk.saveStatuses(statuses, to: statusURL, revision: revision)
    }

    func cacheExpiry(_ id: String) -> Date? { statusEntries[id]?.expiresAt }

    func deleteCache(_ ids: Set<String>) async {
        guard !managingCache else { return }
        managingCache = true
        generation = UUID(); loading = []
        let current = generation, url = cacheURL, statusURL = statusCacheURL
        let remaining = snapshots.filter { !ids.contains($0.key) }
        let remainingStatuses = statusEntries.filter { !ids.contains($0.key) }
        defer { managingCache = false }
        do {
            diskRevision += 1
            let revision = diskRevision
            try await disk.save(remaining.filter { ReferenceCacheIdentity.isHistory($0.key) }, to: url, revision: revision)
            try await disk.saveStatuses(remainingStatuses, to: statusURL, revision: revision)
            guard current == generation, scope == scopeKey else { return }
            snapshots = remaining; errors = errors.filter { !ids.contains($0.key) }
            statusEntries = remainingStatuses
            indexReturns = [:]; indexReturnVersions = [:]; lastBreadthDay = nil
            stockReturns = [:]; stockReturnVersions = [:]
            cycles = [:]; cycleErrors = [:]; loadingCycles = []
            cacheVersion += 1; storageError = nil
            await prepareIndexReturns(ReferenceIndex.china + ReferenceIndex.usa)
            await prepareStockReturns()
        } catch { storageError = "缓存清理未完成，请重试。" }
    }

    func cacheTitle(_ id: String) -> String {
        if id == ReferenceHongKongBatch.id { return "港股每日批量行情" }
        if id.hasPrefix("api-backoff-") { return "接口限频 · " + String(id.split(separator: "-").last ?? "") }
        let checkPrefix = "macro-daily-check-"
        if id.hasPrefix(checkPrefix) { return cacheTitle(String(id.dropFirst(checkPrefix.count))) + " · 每日获取记录" }
        if let market = ReferenceTradingMarket.allCases.first(where: { $0.calendarID == id }) { return market.title }
        let histories = (ReferenceIndex.china + ReferenceIndex.usa).map(ReferenceHistory.index) + watch.map(ReferenceHistory.stock) + ReferenceHistory.domestic
            + [.gold, .domesticGold, .exchangeRate, .vix, .marginBalance, .turnover("marketSH"), .turnover("marketSZ"), .treasury(10), .chinaTreasury(10)]
        if let request = histories.compactMap({ $0.peRequest() }).first(where: { $0.id == id }) { return request.title }
        if let request = histories.compactMap({ $0.percentileRequest() }).first(where: { $0.id == id }) { return request.title }
        if let request = histories.compactMap({ $0.dividendRequest() }).first(where: { $0.id == id }) { return request.title }
        if let request = histories.compactMap({ $0.dividendPaymentsRequest }).first(where: { $0.id == id }) { return request.title }
        if let item = histories.first(where: { $0.request().id == id }) {
            if item.base.id == "yields" { return "美国国债历史" }
            if item.base.id == "chinaYields" { return "中国国债历史" }
            return item.title + "历史"
        }
        let queries = ReferenceCatalog.home + ReferenceCatalog.market + watch.flatMap { [$0.quote, $0.history] + $0.fundamentals }
        return queries.first(where: { $0.id == id })?.title ?? (id == "breadth" ? "A 股涨跌分布" : id)
    }

    func row(_ id: String) -> ReferenceRow { snapshots[id]?.latest ?? [:] }
    func value(_ id: String, _ key: String) -> Double? { row(id)[key]?.number }
    func status(_ id: String, timeZone: String? = nil, showsSource: Bool = false) -> String {
        guard let data = snapshots[id] else { return errors[id] ?? (loading.contains(id) ? "正在获取…" : "暂无数据") }
        let raw = ReferenceFormatting.date(data.dataDate) + (timeZone.map { " · " + $0 } ?? "")
        return (showsSource ? data.source + " · " : "") + raw + (errors[id] != nil ? " · 更新失败，显示缓存" : "")
    }
}
