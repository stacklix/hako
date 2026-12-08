import Foundation
import Combine

@MainActor final class VLogsStore: ObservableObject {
    private var publicConnectionChanges: AnyCancellable?
    init() {
        publicConnectionChanges = NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.revision = UUID() }
        }
    }
    convenience init(configuration: VLogsConfiguration, query: VLogsQuery) {
        self.init()
        self.configuration = configuration
        loaded = true
        self.query = query
    }
    @Published private(set) var configuration = VLogsConfiguration()
    @Published private(set) var revision = UUID()
    @Published private(set) var searchRevision = UUID()
    @Published private(set) var searchPaused = false
    @Published private var queryState = VLogsQuery()
    var query: VLogsQuery {
        get { queryState }
        set {
            var next = newValue
            next.grouping = configuration.grouping
            guard next != queryState else { return }
            queryState = next
            requestSearch()
            if next.fixedWindow != nil { live = false }
        }
    }
    @Published private(set) var summary: VLogsSummary?
    @Published private(set) var overviewMetrics: VLogsOverviewMetrics?
    @Published private(set) var searchSnapshot: VLogsSearchSnapshot?
    @Published private(set) var timeline: VLogsTimeline?
    @Published private(set) var timelineLoading = false
    @Published private(set) var timelineError: String?
    @Published private(set) var overviewStreams: [VLogsStream]?
    @Published private(set) var overviewUserAgents: [VLogsFacet]?
    @Published private(set) var inventoryLoading = false
    @Published private(set) var inventoryError: String?
    @Published private(set) var sources: [VLogsFacet] = []
    @Published private(set) var levels: [VLogsFacet] = []
    @Published private(set) var statuses: [VLogsFacet] = []
    @Published private(set) var groups: [VLogsGroup] = []
    @Published private(set) var records: [VLogsRecord] = []
    @Published private(set) var updated: Date?
    @Published private(set) var resultsUpdated: Date?
    @Published private(set) var loading = false
    @Published private(set) var loadingMore = false
    @Published private(set) var hasMore = false
    @Published private(set) var routeTitle = "尚未连接"
    @Published private(set) var configurationError: String?
    @Published var error: String?
    @Published var live = false {
        didSet {
            if oldValue && !live { requestID = UUID(); loading = false; timelineLoading = false; searchPaused = true }
            else if live { searchPaused = false }
        }
    }
    @Published var timelineSelection = 0
    var timelineStep: Int { query.range.timelineSteps.contains(timelineSelection) ? timelineSelection : query.range.timelineDefaultStep }
    private var loaded = false
    private var requestID = UUID()
    private var window: VLogsWindow?
    private var appliedQuery: VLogsQuery?
    private var summaryScope: VLogsQuery?
    private var timelineID = UUID()
    private var inventoryID = UUID()
    var summaryIsCurrent: Bool { summaryScope?.sources == query.sources && summaryScope?.range == query.range && summaryScope?.grouping == query.grouping }
    var grouping: VLogsGrouping { configuration.grouping ?? VLogsGrouping() }
    var connection: VLogsConnection? { configuration.connection }
    static func client(_ connection: VLogsConnection) throws -> VLogsClient {
        try VLogsClient(connection: connection, frp: AppServices.frpHTTP(), isLocal: {
            let network = await LocalNetworkService.shared
            await network.refresh(); try Task.checkCancellation()
            return await network.isLocal
        })
    }
    func load() {
        guard !loaded else { return }
        do {
            configuration = try VLogsCredentials.load(); query.range = configuration.defaultRange
            loaded = true; configurationError = nil; revision = UUID()
        } catch { configurationError = "无法读取日志配置，请解锁钥匙串后重试。原配置未改动。" }
    }
    private func persist(_ value: VLogsConfiguration) throws {
        guard loaded, configurationError == nil else { throw VLogsFailure(message: "请先成功读取原配置，避免覆盖。") }
        try VLogsCredentials.save(value); configuration = value
    }
    func save(_ connection: VLogsConnection) throws {
        let value = try connection.normalized()
        var next = configuration; next.connection = value
        let changed = configuration.connection != next.connection
        try HakoRouteTokens.shared.registerChild(owner: "victoria-logs", applications: value.routeDefinitions()) {
            try persist(next)
        }
        if changed {
            revision = UUID(); requestID = UUID(); live = false
            query = VLogsQuery(range: configuration.defaultRange)
            summary = nil; summaryScope = nil; sources = []; levels = []; statuses = []; groups = []; records = []; updated = nil; resultsUpdated = nil
            overviewMetrics = nil; searchSnapshot = nil; timeline = nil; overviewStreams = nil; overviewUserAgents = nil
            timelineID = UUID(); inventoryID = UUID(); timelineError = nil; inventoryError = nil; timelineLoading = false; inventoryLoading = false
            loading = false; loadingMore = false; hasMore = false; appliedQuery = nil; window = nil; error = nil; routeTitle = "尚未连接"
        }
    }
    func preferences(range: VLogsRange, pageSize: Int, grouping: VLogsGrouping) throws {
        guard [100, 200, 500].contains(pageSize) else { return }
        var next = configuration; next.defaultRange = range; next.pageSize = pageSize; next.grouping = grouping
        let groupingChanged = self.grouping != grouping
        try persist(next)
        if groupingChanged {
            query.grouping = grouping; summary = nil; summaryScope = nil; groups = []; records = []
            overviewMetrics = nil; updated = nil; resultsUpdated = nil; revision = UUID()
        }
    }
    func favorite(name: String) throws {
        guard connection != nil else { throw VLogsFailure(message: "请先配置日志平台。") }
        _ = try query.validatedExpression()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else { throw VLogsFailure(message: "请填写 1–100 字的收藏名称。") }
        var next = configuration
        next.favorites.append(VLogsFavorite(name: name, query: query)); try persist(next)
    }
    func removeFavorite(_ id: String) throws {
        var next = configuration; next.favorites.removeAll { $0.id == id }; try persist(next)
    }
    func setSource(_ value: String?) {
        var next = query; next.logsQL = nil; next.sources = value.map { [$0] }
        var filters = next.editableFilters; filters[.groups] = VLogsFilterValue(); filters[.streams] = VLogsFilterValue()
        next.applyFilters(filters); query = next
    }
    func applyFilters(_ filters: VLogsFilters) { var next = query; next.applyFilters(filters); query = next }
    func removeFilter(_ key: VLogsFilterKey) { var filters = query.editableFilters; filters[key] = VLogsFilters()[key]; applyFilters(filters) }
    func setTimelineStep(_ step: Int) { guard query.range.timelineSteps.contains(step) else { return }; timelineSelection = step; requestSearch() }
    func setRange(_ range: VLogsRange) { var next = query; next.range = range; next.fixedWindow = nil; query = next }
    func overviewQuery(window: VLogsWindow? = nil, group: VLogsGroup? = nil, status: String? = nil, stream: VLogsStream? = nil, field: String? = nil, value: String? = nil) -> VLogsQuery {
        var next = VLogsQuery(sources: query.sources, range: query.range, grouping: configuration.grouping)
        next.fixedWindow = window ?? overviewMetrics?.window
        next.status = status; next.streamID = stream?.id
        if let group { next.service = group.kind == .service ? group.value : nil; next.domain = group.kind == .domain ? group.value : nil }
        if let field, let value { next.logsQL = next.sourceExpression + " " + VLogsQuery.quote(field) + ":=" + VLogsQuery.quote(value) }
        return next
    }
    func filter(field: String, value: String) {
        var next = query; next.logsQL = nil
        if field == "server" { setSource(value); return }
        var filters = next.editableFilters
        switch field {
        case "service": filters[.groups] = VLogsFilterValue(values: ["service:" + value])
        case "request.host": filters[.groups] = VLogsFilterValue(values: ["domain:" + VLogsDomain.host(value)])
        case "level": filters[.levels] = VLogsFilterValue(values: [value])
        case "status": filters[.statuses] = VLogsFilterValue(values: [value])
        default: return
        }
        next.applyFilters(filters); query = next
    }
    func resetFilters() { query = VLogsQuery(sources: query.sources, range: query.range); requestSearch() }
    private func invalidateTimeline() {
        timelineID = UUID(); searchSnapshot = nil; timeline = nil; timelineLoading = false; timelineError = nil
    }
    func requestSearch() {
        requestID = UUID(); searchRevision = UUID(); searchPaused = false
        loading = false; loadingMore = false; hasMore = false; invalidateTimeline()
    }
    func narrowSearch(to window: VLogsWindow, snapshot: VLogsSearchSnapshot) {
        guard searchSnapshot == snapshot, query == snapshot.query, let next = snapshot.narrowing(to: window) else { return }
        live = false; query = next
    }
    func searchLoop() async {
        while !Task.isCancelled {
            guard !searchPaused else { return }
            guard live || searchSnapshot == nil || searchSnapshot?.query != query else { return }
            await refresh(search: true)
            guard live, !Task.isCancelled else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }
    func refresh(search: Bool) async {
        guard let connection else { return }
        let token = UUID(), generation = revision, selected = query, step = timelineStep
        requestID = token; loading = true; error = nil; loadingMore = false
        let requestedWindow = search ? selected.fixedWindow ?? VLogsWindow(range: selected.range) : VLogsWindow(range: selected.range)
        if search && appliedQuery != selected { records = []; resultsUpdated = nil; hasMore = false }
        if !search {
            summary = nil; updated = nil; overviewMetrics = nil; overviewStreams = nil; overviewUserAgents = nil
            invalidateTimeline(); inventoryID = UUID(); inventoryError = nil; inventoryLoading = false
        }
        defer { if requestID == token { loading = false; timelineLoading = false } }
        do {
            let operation = try await Self.client(connection).operation()
            async let allSources = operation.facets(field: "server", query: "*", window: requestedWindow)
            if search {
                if timeline == nil { timelineLoading = true }
                async let result = operation.search(query: selected, window: requestedWindow, limit: configuration.pageSize, step: step)
                let (sourceResult, page) = try await (allSources, result)
                try Task.checkCancellation()
                guard revision == generation, requestID == token, query == selected, timelineStep == step else { return }
                // Publish one successful query/window snapshot for rows, count and chart.
                sources = sourceResult; records = page.rows.map(VLogsRecord.init(fields:))
                appliedQuery = selected; window = requestedWindow; searchSnapshot = page.snapshot
                timeline = page.timeline; timelineError = page.timelineError
                resultsUpdated = .now; hasMore = page.rows.count == configuration.pageSize
            } else {
                async let services = operation.groups(query: selected.sourceExpression, window: requestedWindow, grouping: selected.displayGrouping)
                async let statuses = operation.facets(field: "status", query: selected.sourceExpression, window: requestedWindow)
                async let metrics = operation.overviewMetrics(query: selected.sourceExpression, window: requestedWindow)
                let (sourceResult, groups, statusResult, metricResult) = try await (allSources, services, statuses, metrics)
                try Task.checkCancellation()
                guard revision == generation, requestID == token, query == selected else { return }
                sources = sourceResult; self.groups = groups
                summary = VLogsSummary(statuses: statusResult, groups: groups); summaryScope = selected; updated = .now; overviewMetrics = metricResult
            }
            routeTitle = operation.displayRouteTitle
        } catch {
            if !HTTPTransport.isTaskCancellation(error), revision == generation, requestID == token, query == selected {
                self.error = error.localizedDescription
                if search { live = false }
            }
        }
    }
    func loadInventory(_ inventory: VLogsOverviewInventory, window: VLogsWindow) async {
        guard inventory == .streams || inventory == .userAgents, let connection, summaryIsCurrent, overviewMetrics?.window == window else { return }
        let token = UUID(), generation = revision, selected = query
        inventoryID = token; inventoryLoading = true; inventoryError = nil
        defer { if inventoryID == token { inventoryLoading = false } }
        do {
            let operation = try await Self.client(connection).operation()
            if inventory == .userAgents {
                let result = try await operation.overviewValues(field: "user_agent", query: selected.sourceExpression, window: window)
                try Task.checkCancellation()
                guard token == inventoryID, generation == revision, selected.sources == query.sources, selected.range == query.range, overviewMetrics?.window == window else { return }
                overviewUserAgents = result
            } else {
                let result = try await operation.overviewStreams(query: selected.sourceExpression, window: window)
                try Task.checkCancellation()
                guard token == inventoryID, generation == revision, selected.sources == query.sources, selected.range == query.range, overviewMetrics?.window == window else { return }
                overviewStreams = result
            }
        } catch { if !HTTPTransport.isTaskCancellation(error), token == inventoryID, generation == revision, selected.sources == query.sources, selected.range == query.range, overviewMetrics?.window == window { inventoryError = error.localizedDescription } }
    }
    func more() async {
        guard !loading, !loadingMore, hasMore, !live, let connection, let window, appliedQuery == query else { return }
        let token = requestID, generation = revision, selected = query, offset = records.count
        let limit = min(configuration.pageSize, 10_000 - offset)
        guard limit > 0 else { hasMore = false; return }
        loadingMore = true
        defer { if requestID == token { loadingMore = false } }
        do {
            let operation = try await Self.client(connection).operation()
            let rows = try await operation.rows(query: selected.expression, window: window, limit: limit, offset: offset)
            try Task.checkCancellation()
            guard revision == generation, requestID == token, query == selected, !live else { return }
            records += rows.map(VLogsRecord.init(fields:))
            hasMore = rows.count == limit && records.count < 10_000
            if records.count >= 10_000 { error = "已加载 10000 条，请缩小查询范围后继续检索。" }
        } catch { if !HTTPTransport.isTaskCancellation(error), requestID == token, revision == generation { self.error = error.localizedDescription } }
    }
    func context(_ record: VLogsRecord) async throws -> [VLogsRecord] {
        guard let connection, let time = record.time, !record["_stream_id"].isEmpty else { throw VLogsFailure(message: "此日志缺少有效时间或日志流 ID，无法读取上下文。") }
        let generation = revision
        let operation = try await Self.client(connection).operation()
        let rows = try await operation.rows(query: VLogsQuery.streamExpression(record["_stream_id"]),
            window: VLogsWindow(start: time.addingTimeInterval(-30), end: time.addingTimeInterval(30)), limit: 200)
        try Task.checkCancellation()
        guard generation == revision else { throw CancellationError() }
        return rows.map(VLogsRecord.init(fields:))
    }
}
