import Foundation
import Combine

@MainActor final class VLogsStore: ObservableObject {
    @Published private(set) var configuration = VLogsConfiguration()
    @Published private(set) var revision = UUID()
    @Published var query = VLogsQuery() { didSet { if query != oldValue { prepareHistorical() } } }
    @Published private(set) var summary: VLogsSummary?
    @Published private(set) var overviewMetrics: VLogsOverviewMetrics?
    @Published private(set) var timeline: VLogsTimeline?
    @Published private(set) var timelineLoading = false
    @Published private(set) var timelineError: String?
    @Published private(set) var overviewFields: [VLogsFacet]?
    @Published private(set) var overviewStreams: [VLogsStream]?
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
    @Published var live = false { didSet { if !live { tailID = UUID() } } }
    @Published private(set) var showingLiveResults = false
    @Published private(set) var liveDiscarded = 0
    private var loaded = false
    private var requestID = UUID()
    private var tailID = UUID()
    private var window: VLogsWindow?
    private var appliedQuery: VLogsQuery?
    private var liveBytes = 0
    private var summaryScope: VLogsQuery?
    private var timelineID = UUID()
    private var inventoryID = UUID()
    var summaryIsCurrent: Bool { summaryScope?.sources == query.sources && summaryScope?.range == query.range }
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
        var next = configuration; next.connection = try connection.normalized()
        let changed = configuration.connection != next.connection
        try persist(next)
        if changed {
            revision = UUID(); requestID = UUID(); tailID = UUID(); live = false; showingLiveResults = false
            query = VLogsQuery(range: configuration.defaultRange)
            summary = nil; summaryScope = nil; sources = []; levels = []; statuses = []; groups = []; records = []; updated = nil; resultsUpdated = nil
            overviewMetrics = nil; timeline = nil; overviewFields = nil; overviewStreams = nil
            timelineID = UUID(); inventoryID = UUID(); timelineError = nil; inventoryError = nil; timelineLoading = false; inventoryLoading = false
            loading = false; loadingMore = false; hasMore = false; appliedQuery = nil; window = nil; error = nil; routeTitle = "尚未连接"
        }
    }
    func preferences(range: VLogsRange, pageSize: Int) throws {
        guard [100, 200, 500].contains(pageSize) else { return }
        var next = configuration; next.defaultRange = range; next.pageSize = pageSize
        try persist(next)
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
    func setSources(_ values: [String]?) { live = false; query.logsQL = nil; query.sources = values?.sorted(); query.service = nil; query.domain = nil; query.streamID = nil }
    func setRange(_ range: VLogsRange) { var next = query; next.range = range; next.fixedWindow = nil; query = next }
    func overviewDrill(window: VLogsWindow? = nil, group: VLogsGroup? = nil, status: String? = nil, stream: VLogsStream? = nil, field: String? = nil, value: String? = nil) {
        var next = VLogsQuery(sources: query.sources, range: query.range)
        next.fixedWindow = window ?? overviewMetrics?.window
        next.status = status; next.streamID = stream?.id
        if let group { next.service = group.kind == .service ? group.value : nil; next.domain = group.kind == .domain ? group.value : nil }
        if let field, let value { next.logsQL = next.sourceExpression + " " + VLogsQuery.quote(field) + ":=" + VLogsQuery.quote(value) }
        query = next
    }
    func selectGroup(_ group: VLogsGroup?) {
        live = false
        query.logsQL = nil
        query.service = group?.kind == .service ? group?.value : nil
        query.domain = group?.kind == .domain ? group?.value : nil
    }
    func filter(field: String, value: String) {
        live = false
        query.logsQL = nil
        switch field {
        case "server": setSources([value])
        case "service": selectGroup(.init(kind: .service, value: value, count: 0))
        case "request.host": selectGroup(.init(kind: .domain, value: value, count: 0))
        case "level": query.level = value
        case "status": query.status = value
        default: break
        }
    }
    func resetFilters() { let sources = query.sources; query = VLogsQuery(sources: sources, range: configuration.defaultRange); live = false }
    func prepareHistorical() { live = false; showingLiveResults = false }
    func refresh(search: Bool) async {
        guard let connection else { return }
        let token = UUID(), generation = revision, selected = query
        requestID = token; loading = true; error = nil; hasMore = false; loadingMore = false
        let requestedWindow = search ? selected.fixedWindow ?? VLogsWindow(range: selected.range) : VLogsWindow(range: selected.range)
        if search && appliedQuery != selected { records = []; resultsUpdated = nil }
        if !search {
            summary = nil; updated = nil; overviewMetrics = nil; timeline = nil; overviewFields = nil; overviewStreams = nil
            timelineID = UUID(); inventoryID = UUID(); timelineError = nil; inventoryError = nil; timelineLoading = false; inventoryLoading = false
        }
        defer { if requestID == token { loading = false } }
        do {
            let expression = try (search ? selected.validatedExpression() : selected.sourceExpression)
            let operation = try await Self.client(connection).operation()
            if search && selected.usesLogsQL {
                let rows = try await operation.rows(query: expression, window: requestedWindow, limit: configuration.pageSize)
                try Task.checkCancellation()
                guard revision == generation, requestID == token, query == selected else { return }
                records = rows.map(VLogsRecord.init(fields:)); appliedQuery = selected; window = requestedWindow
                resultsUpdated = .now; liveDiscarded = 0; hasMore = rows.count == configuration.pageSize
                routeTitle = operation.routeTitle
                return
            }
            async let allSources = operation.facets(field: "server", query: "*", window: requestedWindow)
            async let serviceValues = operation.groups(query: selected.sourceExpression, window: requestedWindow)
            if search {
                async let logRows = operation.rows(query: expression, window: requestedWindow, limit: configuration.pageSize)
                async let logLevels = operation.facets(field: "level", query: selected.sourceExpression, window: requestedWindow)
                async let statusValues = operation.facets(field: "status", query: selected.sourceExpression, window: requestedWindow)
                let (sourceResult, serviceResult, rows, levelResult, statusResult) = try await (allSources, serviceValues, logRows, logLevels, statusValues)
                try Task.checkCancellation()
                guard revision == generation, requestID == token, query == selected else { return }
                sources = sourceResult; levels = levelResult; statuses = statusResult
                groups = serviceResult
                records = rows.map(VLogsRecord.init(fields:)); appliedQuery = selected; window = requestedWindow
                resultsUpdated = .now; liveDiscarded = 0; hasMore = rows.count == configuration.pageSize
            } else {
                async let statuses = operation.facets(field: "status", query: selected.sourceExpression, window: requestedWindow)
                async let metrics = operation.overviewMetrics(query: selected.sourceExpression, window: requestedWindow)
                let (sourceResult, services, statusResult, metricResult) = try await (allSources, serviceValues, statuses, metrics)
                try Task.checkCancellation()
                guard revision == generation, requestID == token, query == selected else { return }
                sources = sourceResult; groups = services
                summary = VLogsSummary(statuses: statusResult, groups: services); summaryScope = selected; updated = .now
                overviewMetrics = metricResult
            }
            routeTitle = operation.routeTitle
        } catch {
            if !HTTPTransport.isTaskCancellation(error), revision == generation, requestID == token, query == selected { self.error = error.localizedDescription }
        }
    }
    func loadTimeline(step: Int, window: VLogsWindow) async {
        guard let connection, summaryIsCurrent, overviewMetrics?.window == window else { return }
        let token = UUID(), generation = revision, selected = query
        timelineID = token; timelineLoading = true; timelineError = nil; timeline = nil
        defer { if timelineID == token { timelineLoading = false } }
        do {
            let operation = try await Self.client(connection).operation()
            let result = try await operation.timeline(query: selected.sourceExpression, window: window, step: step)
            try Task.checkCancellation()
            guard token == timelineID, generation == revision, selected.sources == query.sources, selected.range == query.range, overviewMetrics?.window == window else { return }
            timeline = result
        } catch { if !HTTPTransport.isTaskCancellation(error), token == timelineID, generation == revision, selected.sources == query.sources, selected.range == query.range, overviewMetrics?.window == window { timelineError = error.localizedDescription } }
    }
    func loadInventory(_ inventory: VLogsOverviewInventory, window: VLogsWindow) async {
        guard inventory != .groups, let connection, summaryIsCurrent, overviewMetrics?.window == window else { return }
        let token = UUID(), generation = revision, selected = query
        inventoryID = token; inventoryLoading = true; inventoryError = nil
        defer { if inventoryID == token { inventoryLoading = false } }
        do {
            let operation = try await Self.client(connection).operation()
            if inventory == .fields {
                let result = try await operation.overviewFields(query: selected.sourceExpression, window: window)
                try Task.checkCancellation()
                guard token == inventoryID, generation == revision, selected.sources == query.sources, selected.range == query.range, overviewMetrics?.window == window else { return }
                overviewFields = result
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
    func follow() async {
        guard let connection else { live = false; return }
        let token = UUID(), generation = revision, selected = query
        tailID = token; requestID = UUID(); loading = false; loadingMore = false; hasMore = false; error = nil
        records = []; liveDiscarded = 0; liveBytes = 0; resultsUpdated = nil; showingLiveResults = true
        defer { if tailID == token { live = false } }
        do {
            let operation = try await Self.client(connection).operation()
            routeTitle = operation.routeTitle
            try await operation.tail(query: selected) { [weak self] record in
                try Task.checkCancellation()
                await self?.receive(record, token: token, generation: generation, query: selected)
            }
        } catch { if !HTTPTransport.isTaskCancellation(error), revision == generation, tailID == token { self.error = error.localizedDescription } }
    }
    private func receive(_ record: VLogsRecord, token: UUID, generation: UUID, query selected: VLogsQuery) {
        guard token == tailID, generation == revision, query == selected, live else { return }
        let index = records.firstIndex { ($0.time ?? .distantPast) < (record.time ?? .distantPast) } ?? records.endIndex
        records.insert(record, at: index); liveBytes += record.byteCount
        // Preserve identical events; UUID identity never collapses repeated log messages.
        while records.count > 1000 || liveBytes > 4 * 1024 * 1024 {
            liveBytes -= records.removeLast().byteCount; liveDiscarded += 1
        }
        resultsUpdated = .now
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
