import Combine
import Foundation

@MainActor final class InvestmentReferenceStore: ObservableObject {
    static let shared = InvestmentReferenceStore()
    @Published private(set) var snapshots: [String: ReferenceSnapshot] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var loading = Set<String>()
    @Published private(set) var watch: [ReferenceWatch] = []
    @Published private(set) var storageError: String?
    @Published private(set) var managingCache = false
    @Published private(set) var cacheVersion = 0
    @Published private(set) var indexReturns: [String: [ReferenceIndexReturn]] = [:]
    private var indexReturnVersions: [String: [Date?]] = [:]
    @Published private(set) var stockReturns: [String: [ReferenceIndexReturn]] = [:]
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
    private var watchKey: String { "investment-reference.watch." + scope }
    private var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("investment-reference", isDirectory: true).appendingPathComponent(scope + ".json")
    }
    private var statusCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("investment-reference", isDirectory: true).appendingPathComponent(scope + "-status.json")
    }
    var isLoading: Bool { !loading.isEmpty }
    var scopeKey: String { (AuthenticatedServerService.shared.serverURL + "\n" + AuthenticatedServerService.shared.username).consoleDigest }

    func activate() async {
        if scope != scopeKey {
            guard !busyScope else { return }
            busyScope = true
            scope = scopeKey; generation = UUID(); loaded = false
            diskLoad?.cancel(); diskLoad = nil; cacheVersion += 1; storageError = nil
            snapshots = [:]; errors = [:]; loading = []; watch = []; lastBreadthDay = nil
            statusEntries = [:]
            indexReturns = [:]; indexReturnVersions = [:]
            stockReturns = [:]; stockReturnVersions = [:]
            if let data = UserDefaults.standard.data(forKey: watchKey) {
                do { watch = try JSONDecoder().decode([ReferenceWatch].self, from: data) }
                catch { storageError = "自选记录读取失败，原文件已保留。" }
            }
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

    func credentialsChanged() { generation = UUID(); loading = []; errors = [:] }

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
        if queries.contains(where: { $0.vendor == .tushare && $0.endpoint == "hk_daily" }) {
            await refreshHongKong(queries, generation: current, force: force)
            guard current == generation, !Task.isCancelled else { return }
        }
        // Finish history updates first so their latest daily observation can
        // supply the summary without a second call to the same daily endpoint.
        for historyFirst in [true, false] {
          await withTaskGroup(of: Void.self) { group in
            for query in queries where (query.incremental != nil) == historyFirst && !(query.vendor == .tushare && query.endpoint == "hk_daily") {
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

    private func refreshHongKong(_ queries: [ReferenceRequest], generation current: UUID, force: Bool) async {
        let lock = "hk-daily-refresh"
        while loading.contains(lock), current == generation, !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard current == generation, !Task.isCancelled else { return }
        var stocks = watch.filter { $0.marketGroup == "HK" }
        // A notification can open a stock which has been removed from watch.
        for query in queries where query.endpoint == "hk_daily" {
            guard let symbol = query.params["ts_code"], !stocks.contains(where: { $0.symbol == symbol }) else { continue }
            let id = query.id.hasPrefix("history-") ? String(query.id.dropFirst("history-".count)) : query.id
            guard id.hasPrefix("watch-"), let uuid = UUID(uuidString: String(id.dropFirst("watch-".count))) else { continue }
            stocks.append(.init(id: uuid, name: query.title, symbol: symbol, market: "HK", exchange: "HKEX"))
        }
        guard !stocks.isEmpty else { return }
        let ids = Set(stocks.flatMap { [$0.quoteID, $0.history.id] } + [lock])
        loading.formUnion(ids)
        defer { if current == generation { loading.subtract(ids) } }
        do {
            let calendar = snapshots[ReferenceTradingMarket.hongKong.calendarID]
            let day = try ReferenceTradingMarket.hongKong.publishedDay(in: calendar).period
            for stock in stocks {
                if let quote = stock.quote.dailyStatus(cached: snapshots[stock.quoteID], archive: snapshots[stock.history.id]) {
                    snapshots[stock.quoteID] = quote
                }
            }
            let needsQuotes = try stocks.contains { stock in
                try ReferenceTradingMarket.hongKong.request(stock.quote, cached: snapshots[stock.quoteID], calendar: calendar, force: force) != nil
            }
            let needsDailyHistory = try stocks.contains { stock in
                try ReferenceHongKongBatch.appendRequest(stock: stock, cached: snapshots[stock.history.id], calendar: calendar) != nil
            }
            var batch = snapshots[ReferenceHongKongBatch.id]
            if batch?.dataDate != day { batch = nil }
            if needsQuotes || needsDailyHistory, batch == nil {
                let query = ReferenceHongKongBatch.request(day: day)
                loading.insert(query.id)
                await fetch(query, generation: current, force: force)
                guard current == generation, !Task.isCancelled else { return }
                batch = snapshots[query.id].flatMap { $0.dataDate == day ? $0 : nil }
                if batch == nil, let issue = errors[query.id] {
                    for stock in stocks { errors[stock.quoteID] = issue }
                    return
                }
            }
            if let batch {
                try ReferenceHongKongBatch.validate(batch, day: day)
                for stock in stocks {
                    let summary = ReferenceHongKongBatch.summary(batch, stock: stock, cached: snapshots[stock.quoteID])
                    if !summary.rows.isEmpty {
                        snapshots[stock.quoteID] = summary
                        statusEntries[stock.quoteID] = .init(summary, request: stock.quote)
                        errors[stock.quoteID] = nil
                    }
                    if let archive = try ReferenceHongKongBatch.append(batch, stock: stock, cached: snapshots[stock.history.id], calendar: calendar) {
                        snapshots[stock.history.id] = archive; errors[stock.history.id] = nil
                    }
                }
                cacheVersion += 1
            }
            // Initial multi-year histories and older gaps are serialized behind
            // the daily batch, sharing its persisted budget. At most one is
            // sent per refresh; later visits continue with the next stock.
            for stock in stocks {
                if try ReferenceTradingMarket.hongKong.request(stock.history, cached: snapshots[stock.history.id], calendar: calendar, force: force) == nil {
                    errors[stock.history.id] = nil
                    continue
                }
                let query = stock.history
                let backoff = statusEntries[ReferenceRequestBackoff.id(query)]
                if backoff?.isValid(now: .now) == true {
                    errors[query.id] = "历史数据等待港股接口额度，稍后查看时继续补齐。"
                    continue
                }
                await fetch(query, generation: current, force: force)
                guard current == generation, !Task.isCancelled else { return }
                if let summary = stock.quote.dailyStatus(cached: snapshots[stock.quoteID], archive: snapshots[query.id]) {
                    snapshots[stock.quoteID] = summary
                    statusEntries[stock.quoteID] = .init(summary, request: stock.quote)
                }
            }
        } catch {
            guard current == generation, !HTTPTransport.isTaskCancellation(error) else { return }
            for stock in stocks { errors[stock.quoteID] = error.localizedDescription }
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
                (stock.quoteID, stock.history.id, version, ReferenceIndexReturn.calculate(stock: stock, quote: quote, history: history))
            }
        }.value
        guard current == generation, scope == scopeKey, !Task.isCancelled else { return }
        var updated = stockReturns
        for (id, historyID, version, values) in calculated {
            guard let stock = watch.first(where: { $0.quoteID == id }),
                  ReferenceIndexReturn.cacheVersion(quote: snapshots[id], history: snapshots[historyID], marketTimeZone: stock.history.dailyMarket?.zone) == version else { continue }
            stockReturnVersions[id] = version; updated[id] = values
        }
        stockReturns = updated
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

    func refreshWatch(force: Bool = false) async { await refresh(watch.flatMap { [$0.quote, $0.history] }, force: force) }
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

    func add(_ candidate: ReferenceCandidate) throws {
        guard !watch.contains(where: { $0.market == candidate.market && $0.symbol == candidate.symbol }) else { return }
        let item = ReferenceWatch(id: UUID(), name: candidate.name, symbol: candidate.symbol, market: candidate.market, exchange: candidate.exchange)
        try saveWatch(watch + [item])
    }
    func remove(_ id: UUID) throws { try saveWatch(watch.filter { $0.id != id }) }
    func observe(_ id: UUID, note: String, target: String) throws {
        guard target.isEmpty || (Double(target).map { $0.isFinite && $0 > 0 } == true) else { throw ReferenceFailure.invalid("观察价须为大于零的数字。") }
        var items = watch
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ReferenceFailure.invalid("该股票已移出自选。") }
        items[index].note = note; items[index].target = target
        try saveWatch(items)
    }
    private func saveWatch(_ items: [ReferenceWatch]) throws {
        let data = try JSONEncoder().encode(items)
        UserDefaults.standard.set(data, forKey: watchKey)
        watch = items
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
            + [.gold, .domesticGold, .exchangeRate, .vix, .turnover("marketSH"), .turnover("marketSZ"), .treasury(10), .chinaTreasury(10)]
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
        let age = Date.now.timeIntervalSince(data.fetchedAt)
        let isHistory = ReferenceCacheIdentity.isHistory(id)
        return (showsSource ? data.source + " · " : "") + raw + (errors[id] != nil ? " · 更新失败，显示缓存" : !isHistory && age > 86400 ? " · 缓存超过1天" : "")
    }
}
