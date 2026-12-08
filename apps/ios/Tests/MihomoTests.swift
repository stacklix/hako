import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class MihomoMock: URLProtocol, @unchecked Sendable {
    static let lock = NSRecursiveLock()
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, String))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            Self.lock.lock(); let result: Result<(Int, String), Error>
            do { result = .success(try Self.handler(request)) } catch { result = .failure(error) }
            Self.lock.unlock()
            let (status, text) = try result.get()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8)); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}
private final class MihomoRecorder: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var values: [URLRequest] = []
    private var trusted = false
    func record(_ request: URLRequest) { lock.lock(); defer { lock.unlock() }; values.append(request) }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return values }
    func setLocal(_ value: Bool) { lock.lock(); defer { lock.unlock() }; trusted = value }
    var local: Bool { lock.lock(); defer { lock.unlock() }; return trusted }
}
private actor MihomoStreamingProxy: FRPHTTPLineAccess {
    let id = UUID()
    private(set) var streamed: URLRequest?
    func prepareConnection() -> UUID { id }
    func connectionID() -> UUID { id }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) throws -> (Data, URLResponse) { throw URLError(.unsupportedURL) }
    func lines(for request: URLRequest, connectionID: UUID, receive: @escaping @Sendable (String) async throws -> Void) async throws {
        precondition(connectionID == id)
        streamed = request
        try await receive("{\"type\":\"info\",\"payload\":\"live event\"}")
    }
}
private final class MihomoTestStorage: SecretStorage {
    var values: [String: Data] = [:]
    var value: Data? { get { values["configuration"] } set { values["configuration"] = newValue } }
    var fail = false
    var locked = false
    func read(account: String) throws -> Data? { if fail { throw URLError(.cannotOpenFile) }; return values[account] }
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws {
        if fail { throw URLError(.cannotWriteToFile) }
        locked = accessibility == .whenUnlocked; values[account] = data
    }
    func delete(account: String) throws {
        if fail { throw URLError(.cannotWriteToFile) }
        values[account] = nil
    }
    func accounts() throws -> [String] { Array(values.keys) }
}

@main struct MihomoTests {
    static func main() async throws {
        try RouteTokenFixture.install(publicAddress: "https://core.example")
        readErrors()
        refreshOwnership()
        kernelUptime()
        try MihomoTrafficChecks.run()
        MihomoNodePresentationChecks.run()
        subscriptionUsage()
        try resetPreferences()
        try configuration()
        try groupDraftPersistence()
        try await apiHeaderIsolation()
        try await legacyHeaderReset()
        try await routing()
        try await directLANPolicy()
        try await operations()
        try await nodeSelection()
        try await proxyIdentity()
        try await streaming()
        try await diagnosticLogs()
        print("Mihomo: configuration, keychain failure protection, route matrix, pinned two-API operations, refresh/apply separation, verification and uncertain write checks passed")
    }
    static func groupDraftPersistence() throws {
        let storage = MihomoTestStorage()
        let empty = try MihomoCredentials.loadGroupDraft(connectionID: "one", profileID: "profile", storage: storage)
        precondition(empty == nil)
        let draft = MihomoGroupDraft(profileID: "profile", profileName: "fixture", revision: "abc", source: "{}", document: .init(data: .object([:])), changes: ["fixture"])
        try MihomoCredentials.saveGroupDraft(draft, connectionID: "one", storage: storage)
        let saved = try MihomoCredentials.loadGroupDraft(connectionID: "one", profileID: "profile", storage: storage)
        let other = try MihomoCredentials.loadGroupDraft(connectionID: "two", profileID: "profile", storage: storage)
        precondition(saved == draft && other == nil && storage.locked)
        storage.fail = true
        do { _ = try MihomoCredentials.loadGroupDraft(connectionID: "one", profileID: "profile", storage: storage); preconditionFailure() } catch { }
        do { try MihomoCredentials.saveGroupDraft(draft, connectionID: "one", storage: storage); preconditionFailure() } catch { }
        storage.fail = false
        let retained = try MihomoCredentials.loadGroupDraft(connectionID: "one", profileID: "profile", storage: storage)
        precondition(retained == draft)
        try MihomoCredentials.saveGroupDraft(draft, connectionID: "two", storage: storage)
        try MihomoCredentials.saveListenerFileDraft(draft, connectionID: "one", storage: storage)
        storage.fail = true
        do { try MihomoCredentials.clearGroupDraft(connectionID: "one", profileID: "profile", storage: storage); preconditionFailure() } catch { }
        do { try MihomoCredentials.clearListenerFileDraft(connectionID: "one", profileID: "profile", storage: storage); preconditionFailure() } catch { }
        storage.fail = false
        let beforeClear = try MihomoCredentials.loadGroupDraft(connectionID: "one", profileID: "profile", storage: storage)
        precondition(beforeClear == draft)
        try MihomoCredentials.clearGroupDraft(connectionID: "one", profileID: "profile", storage: storage)
        let cleared = try MihomoCredentials.loadGroupDraft(connectionID: "one", profileID: "profile", storage: storage)
        precondition(cleared == nil)
        let otherRetained = try MihomoCredentials.loadGroupDraft(connectionID: "two", profileID: "profile", storage: storage)
        precondition(otherRetained == draft)
        let listenerRetained = try MihomoCredentials.loadListenerFileDraft(connectionID: "one", profileID: "profile", storage: storage)
        precondition(listenerRetained == draft)
        try MihomoCredentials.clearListenerFileDraft(connectionID: "one", profileID: "profile", storage: storage)
        let listenerCleared = try MihomoCredentials.loadListenerFileDraft(connectionID: "one", profileID: "profile", storage: storage)
        precondition(listenerCleared == nil)
    }
    static func refreshOwnership() {
        var state = MihomoRefreshState()
        let overview = state.begin()
        let subscriptions = state.begin() // The prior screen's cancellation has not completed yet.
        precondition(!state.owns(overview) && state.owns(subscriptions))
        precondition(!state.finish(overview) && state.owns(subscriptions))
        precondition(state.finish(subscriptions) && !state.owns(subscriptions))
        let routing = state.begin()
        state.invalidate() // Starting an edit/apply invalidates in-flight reads.
        precondition(!state.owns(routing) && !state.finish(routing))
        let afterEditing = state.begin()
        precondition(state.owns(afterEditing) && state.finish(afterEditing))
    }
    static func kernelUptime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func state(_ seconds: Double) -> MihomoJSON {
            .object(["status": .string("running"), "startedAt": .number((now.timeIntervalSince1970 - seconds) * 1000)])
        }
        precondition(MihomoFormat.uptime(state(0), now: now) == "0 秒")
        precondition(MihomoFormat.uptime(state(61), now: now) == "1 分 1 秒")
        precondition(MihomoFormat.uptime(state(3661), now: now) == "1 小时 1 分 1 秒")
        precondition(MihomoFormat.uptime(state(90061), now: now) == "1 天 1 小时 1 分 1 秒")
        precondition(MihomoFormat.uptime(state(-1), now: now) == nil)
        precondition(MihomoFormat.uptime(.fields(["status": "stopped"]), now: now) == nil)
        precondition(MihomoFormat.uptime(.fields(["status": "running"]), now: now) == nil)
    }
    static func readErrors() {
        let message = "服务端请求失败（HTTP 503）；请检查参数及服务端状态。"
        let errors = Dictionary(uniqueKeysWithValues: MihomoTab.overview.resourceKeys.map { ($0, message) })
        let overview = MihomoReadIssue.visible(errors, tab: .overview)
        precondition(overview.count == 1 && overview[0].resources.count == 7)
        precondition(overview[0].message == MihomoReadIssue.summary("流式接口拒绝连接（HTTP 503），请检查对应凭据与地址。"))
        precondition(MihomoReadIssue.visible(errors, tab: .nodes).first?.resources == ["proxies", "rules"])
        precondition(MihomoReadIssue.visible(["kernel": message], tab: .nodes).isEmpty)
        var mixed = errors; mixed["profiles"] = "鉴权失败（HTTP 401）"
        precondition(MihomoReadIssue.visible(mixed, tab: .overview).count == 2)
        mixed["route"] = "请连接可信 Wi-Fi"
        let route = MihomoReadIssue.visible(mixed, tab: .overview)
        precondition(route.count == 1 && route[0].resources == ["route"])
        precondition(MihomoReadIssue.visible([:], tab: .overview).isEmpty)
    }
    static func subscriptionUsage() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let now = date(2026, 12, 2)
        let profile = MihomoProfile(raw: .object(["updatedAt": .number(now.timeIntervalSince1970 * 1000), "subscriptionInfo": .object([
            "upload": .number(10), "download": .number(77.5), "total": .number(100),
            "expire": .number(date(2027, 1, 17).timeIntervalSince1970)])]))
        let schedule = MihomoResetSchedule(day: 17)
        let usage = MihomoSubscriptionUsage(profile: profile, now: now, schedule: schedule, calendar: calendar)
        precondition(usage.remainingBytes == 12.5 && usage.remainingFraction == 0.125)
        precondition(usage.countdown == "15天" && usage.remainingTimeFraction == 0.5,
                     "Use the confirmed 17th-to-17th cycle, not the refresh date or a fixed 30 days")
        precondition(usage.cycle?.start == date(2026, 11, 17) && usage.resetDate == date(2026, 12, 17))
        let expired = MihomoSubscriptionUsage(profile: profile, now: date(2027, 1, 18), schedule: schedule, calendar: calendar)
        precondition(expired.countdown == "已到期" && expired.remainingTimeFraction == 0)
        let missing = MihomoSubscriptionUsage(profile: MihomoProfile(raw: .object([:])), now: now, schedule: schedule, calendar: calendar)
        precondition(missing.remainingBytes == nil && missing.remainingFraction == nil && missing.expiration == nil)
        precondition(missing.remainingTimeFraction == 0.5)
        let leap = MihomoSubscriptionUsage(profile: MihomoProfile(raw: .object([:])), now: date(2024, 3, 2, 12), schedule: schedule, calendar: calendar)
        precondition(leap.remainingTimeFraction == 0.5 && leap.countdown == "14天 12小时")
        precondition(leap.cycle?.start == date(2024, 2, 17) && leap.resetDate == date(2024, 3, 17))
        var early = profile.raw.object
        early["subscriptionInfo"] = .object(["expire": .number(date(2026, 12, 5, 12).timeIntervalSince1970)])
        let capped = MihomoSubscriptionUsage(profile: MihomoProfile(raw: .object(early)), now: now, schedule: schedule, calendar: calendar)
        precondition(capped.countdown == "3天 12小时")
        let reset = MihomoSubscriptionUsage(profile: profile, now: date(2026, 12, 17), schedule: schedule, calendar: calendar)
        precondition(reset.remainingTimeFraction == 1 && reset.countdown == "31天")
        precondition(reset.cycle?.start == date(2026, 12, 17) && reset.resetDate == date(2027, 1, 17))
        let before = MihomoSubscriptionUsage(profile: profile, now: date(2026, 12, 17).addingTimeInterval(-1), schedule: schedule, calendar: calendar)
        precondition(before.remainingTime == 1 && before.countdown == "不足1分钟")
        var local = calendar; local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let localReset = local.date(from: DateComponents(year: 2026, month: 12, day: 17))!
        let localUsage = MihomoSubscriptionUsage(profile: MihomoProfile(raw: .object([:])), now: localReset, schedule: schedule, calendar: local)
        precondition(localUsage.cycle?.start == localReset && localUsage.remainingTimeFraction == 1)
        precondition(local.component(.day, from: localUsage.resetDate!) == 17 && local.component(.hour, from: localUsage.resetDate!) == 0)
        var dst = calendar; dst.timeZone = TimeZone(identifier: "America/New_York")!
        let dstStart = dst.date(from: DateComponents(year: 2024, month: 2, day: 17))!
        let dstUsage = MihomoSubscriptionUsage(profile: MihomoProfile(raw: .object([:])), now: dstStart, schedule: schedule, calendar: dst)
        precondition(dstUsage.cycle?.duration == 29 * 86400 - 3600)
        precondition(dst.component(.hour, from: dstUsage.resetDate!) == 0)
        var excessive = profile.raw.object
        excessive["subscriptionInfo"] = .object(["upload": .number(110), "download": .number(10), "total": .number(100)])
        precondition(MihomoSubscriptionUsage(profile: MihomoProfile(raw: .object(excessive)), now: now).remainingFraction == 0)
        let unknown = MihomoSubscriptionUsage(profile: profile, now: now, calendar: calendar)
        precondition(unknown.cycle == nil && unknown.resetDate == nil && unknown.remainingTimeFraction == nil && unknown.countdown == "未提供",
                     "Expiry and refresh time must never fabricate a reset schedule")
        let monthEnd = MihomoResetSchedule(day: 31, hour: 9, minute: 30)
        let shortMonth = monthEnd.cycle(at: date(2025, 2, 15), calendar: calendar)!
        precondition(shortMonth.start == date(2025, 1, 31, 9).addingTimeInterval(1800))
        precondition(shortMonth.end == date(2025, 2, 28, 9).addingTimeInterval(1800))
        let afterShortMonth = monthEnd.cycle(at: date(2025, 3, 1), calendar: calendar)!
        precondition(afterShortMonth.end == date(2025, 3, 31, 9).addingTimeInterval(1800), "A short month must not permanently change day 31 to day 28")
        let leapEnd = monthEnd.cycle(at: date(2024, 2, 15), calendar: calendar)!
        precondition(leapEnd.end == date(2024, 2, 29, 9).addingTimeInterval(1800))
        let timed = MihomoResetSchedule(day: 17, hour: 12, minute: 30)
        precondition(timed.cycle(at: date(2026, 12, 17, 12), calendar: calendar)?.end == date(2026, 12, 17, 12).addingTimeInterval(1800))
        precondition(timed.cycle(at: date(2026, 12, 17, 12).addingTimeInterval(1800), calendar: calendar)?.start == date(2026, 12, 17, 12).addingTimeInterval(1800))
        precondition(MihomoResetSchedule(day: 0).cycle(at: now, calendar: calendar) == nil)
    }
    static func resetPreferences() throws {
        let storage = MihomoTestStorage()
        let configuration = MihomoConfiguration(connections: [connection()])
        try MihomoCredentials.save(configuration, storage: storage)
        let empty = try MihomoCredentials.loadResetPreferences(storage: storage)
        precondition(empty == MihomoResetPreferences())
        var preferences = MihomoResetPreferences()
        try preferences.set(.init(day: 17), connectionID: "instance-A", profileID: "profile-1")
        try preferences.set(.init(day: 3, hour: 8, minute: 15), connectionID: "instance-A", profileID: "profile-2")
        try preferences.set(.init(day: 31), connectionID: "instance-B", profileID: "profile-1")
        try MihomoCredentials.saveResetPreferences(preferences, storage: storage)
        let restored = try MihomoCredentials.loadResetPreferences(storage: storage)
        precondition(restored == preferences && storage.locked)
        precondition(restored.schedule(connectionID: "instance-A", profileID: "profile-1")?.day == 17)
        precondition(restored.schedule(connectionID: "instance-B", profileID: "profile-1")?.day == 31)
        let untouched = try MihomoCredentials.load(storage: storage)
        precondition(untouched == configuration, "Reset preferences use a separate Keychain account, preserving all existing connection settings")
        let before = storage.values; storage.fail = true
        do { try MihomoCredentials.saveResetPreferences(.init(), storage: storage); fatalError("Failed preference write accepted") } catch { }
        precondition(storage.values == before)
        storage.fail = false
        try preferences.set(nil, connectionID: "instance-A", profileID: "profile-1")
        precondition(preferences.schedule(connectionID: "instance-A", profileID: "profile-1") == nil)
        precondition(preferences.schedule(connectionID: "instance-A", profileID: "profile-2")?.day == 3)
        for bad in [MihomoResetSchedule(day: 32), .init(day: 17, hour: 24), .init(day: 17, minute: 60)] {
            do { _ = try bad.validated(); fatalError("Invalid reset schedule accepted") } catch is MihomoFailure { }
        }
        storage.values["subscription-reset-schedules"] = Data("broken".utf8)
        do { _ = try MihomoCredentials.loadResetPreferences(storage: storage); fatalError("Corrupt reset preferences silently replaced") } catch { }
        for input in ["", "  ", "0", "32", "-1", "+17", "1.5", "17日", "abc", "99999999999999999999999999"] {
            do { _ = try MihomoResetSchedule.parse(day: input, hour: 0, minute: 0); fatalError("Blank or invalid reset day accepted") } catch is MihomoFailure { }
        }
        let typed = try MihomoResetSchedule.parse(day: " 17 ", hour: 9, minute: 30)
        precondition(typed == MihomoResetSchedule(day: 17, hour: 9, minute: 30))
    }
    static func connection(publicEnabled: Bool = true, proxy: Bool = true) -> MihomoConnection {
        MihomoConnection(name: "Test", secret: "core-credential", controlToken: "control-credential", publicEnabled: publicEnabled,
            internet: .init(core: "https://core.example", control: "https://control.example", coreHTTP: apiHeaders(local: false, api: .core), controlHTTP: apiHeaders(local: false, api: .control)),
            local: .init(core: "http://192.0.2.1:7801", control: "http://192.0.2.1:7800", coreHTTP: apiHeaders(local: true, api: .core), controlHTTP: apiHeaders(local: true, api: .control)),
            localUsesProxy: proxy, allowHTTP: true)
    }
    static func apiHeaders(local: Bool, api: MihomoOperation.API) -> MihomoAPIHeaders {
        let prefix = (local ? "local-" : "public-") + api.rawValue
        return .init(values: [.init(name: local ? "X-Local" : "X-Public", value: local ? "local-only" : "public-only"),
                              .init(name: "X-App-Id", value: prefix + "-app"), .init(name: "X-App-Token", value: prefix + "-token"),
                              .init(name: api == .core ? "X-Core-Only" : "X-Control-Only", value: prefix + "-custom")])
    }
    static func session(_ respond: @escaping (URLRequest) throws -> (Int, String)) -> URLSession {
        MihomoMock.handler = respond
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MihomoMock.self]
        config.httpShouldSetCookies = false; config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }
    static func configuration() throws {
        var c = connection()
        _ = try c.normalized()
        for header in [MihomoHeader(name: "Authorization", value: "x"), .init(name: "X-Test", value: "a\nb"), .init(name: "X-Proxy", value: "removed")] {
            c.internet.coreHTTP.values = [header]
            do { _ = try c.normalized(); fatalError("Invalid header accepted") } catch is MihomoFailure { }
        }
        c = connection(); c.internet.coreHTTP.values.append(.init(name: "x-public", value: "duplicate"))
        do { _ = try c.normalized(); fatalError("Duplicate header accepted") } catch is MihomoFailure { }
        c = connection(); c.internet.core = "http://user:password@invalid/path"
        do { _ = try c.normalized(); fatalError("Credentialed URL accepted") } catch is MihomoFailure { }
        c = connection(); c.allowHTTP = false
        do { _ = try c.normalized(); fatalError("Unapproved HTTP accepted") } catch is MihomoFailure { }
        c = connection(); c.publicEnabled = false; c.internet.core = "unfinished://draft"
        let dormant = try c.normalized(); precondition(dormant.internet.core == c.internet.core)
        c = connection(); c.local.core = "unfinished"; _ = try c.forTest(local: false)
        c = connection(); c.internet.core = "unfinished"; _ = try c.forTest(local: true)
        let profile = MihomoProfile(raw: .object(["id": .string("layer"), "type": .string("merge"), "active": .bool(false)]))
        precondition(profile.participates(in: "base"))
        precondition(profile.interval == nil && profile.quota.contains("未提供") && profile.expires.contains("未提供"))
        let scoped = MihomoProfile(raw: .object(["id": .string("layer"), "type": .string("merge"), "baseProfileId": .string("other")]))
        precondition(!scoped.participates(in: "base"))
        let store = MihomoTestStorage()
        let config = MihomoConfiguration(connections: [connection()], selectedID: connection().id, favorites: ["x": ["node"]], appearance: "dark")
        try MihomoCredentials.save(config, storage: store)
        let restored = try MihomoCredentials.load(storage: store); precondition(restored == config && store.locked)
        let before = store.value; store.fail = true
        do { try MihomoCredentials.save(MihomoConfiguration(), storage: store); fatalError("Failed keychain save accepted") } catch { }
        precondition(store.value == before)
        store.fail = false; store.value = Data("broken".utf8)
        do { _ = try MihomoCredentials.load(storage: store); fatalError("Corrupt config silently replaced") } catch { }
        let redacted = MihomoPrivacy.text("url https://host/sub?token=private Bearer core-credential", secrets: ["core-credential"])
        precondition(!redacted.contains("host") && !redacted.contains("private") && !redacted.contains("core-credential"))
        let frame = try MihomoPrivacy.frame("data: {\"up\":1,\"down\":2}"); precondition(frame?["up"].int == 1)
    }
    static func apiHeaderIsolation() async throws {
        for local in [false, true] { for coreEnabled in [false, true] { for controlEnabled in [false, true] {
            var connection = Self.connection()
            if local { connection.local.coreHTTP.enabled = coreEnabled; connection.local.controlHTTP.enabled = controlEnabled }
            else { connection.internet.coreHTTP.enabled = coreEnabled; connection.internet.controlHTTP.enabled = controlEnabled }
            let storage = MihomoTestStorage()
            let configuration = MihomoConfiguration(connections: [connection], selectedID: connection.id)
            try MihomoCredentials.save(configuration, storage: storage)
            let restored = try MihomoCredentials.load(storage: storage)
            precondition(restored == configuration, "Four independent header scopes and switches must survive Keychain roundtrip")
            let operation = try await MihomoClient(connection: restored.connections[0], isLocal: { local }).operation()
            for api in MihomoOperation.API.allCases {
                let request = try operation.request(api, api == .core ? ["version"] : ["profiles"])
                let enabled = api == .core ? coreEnabled : controlEnabled
                let prefix = (local ? "local-" : "public-") + api.rawValue
                precondition(request.value(forHTTPHeaderField: "X-App-Id") == nil)
                precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil)
                precondition(request.value(forHTTPHeaderField: api == .core ? "X-Core-Only" : "X-Control-Only") == (enabled ? prefix + "-custom" : nil))
                precondition(request.value(forHTTPHeaderField: api == .core ? "X-Control-Only" : "X-Core-Only") == nil)
                precondition(request.value(forHTTPHeaderField: "Authorization") == (api == .core ? "Bearer core-credential" : "Bearer control-credential"))
            }
        } } }
        var c = connection(); c.internet.controlHTTP.values = [.init(name: "X-Test", value: "bad\nvalue")]
        do { _ = try c.normalized(); fatalError("Control API Header validation skipped") } catch is MihomoFailure { }
        c.internet.controlHTTP.enabled = false
        _ = try c.normalized() // Disabled drafts are retained, never sent.
        let operation = try await MihomoClient(connection: c).operation()
        let disabledRequest = try operation.request(.control, ["profiles"])
        precondition(disabledRequest.value(forHTTPHeaderField: "X-Test") == nil)
    }
    static func legacyHeaderReset() async throws {
        let connection = Self.connection()
        let original = MihomoConfiguration(connections: [connection], selectedID: connection.id, favorites: [connection.id: ["saved node"]], appearance: "dark")
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as! [String: Any]
        var row = (old["connections"] as! [[String: Any]])[0]
        for scope in ["internet", "local"] {
            var endpoint = row[scope] as! [String: Any]
            endpoint.removeValue(forKey: "coreHTTP"); endpoint.removeValue(forKey: "controlHTTP")
            endpoint["headers"] = [["id": "old-id", "name": "X-App-Token", "value": "old-shared-secret"]]
            endpoint["headersEnabled"] = false
            row[scope] = endpoint
        }
        old["connections"] = [row]
        let storage = MihomoTestStorage(); storage.value = try JSONSerialization.data(withJSONObject: old)
        let loaded = try MihomoCredentials.load(storage: storage)
        let restored = loaded.connections[0]
        precondition(restored.id == connection.id && restored.name == connection.name)
        precondition(restored.secret == connection.secret && restored.controlToken == connection.controlToken)
        precondition(restored.internet.core == connection.internet.core && restored.internet.control == connection.internet.control)
        precondition(restored.local.core == connection.local.core && restored.local.control == connection.local.control)
        precondition(restored.publicEnabled == connection.publicEnabled && restored.localUsesProxy == connection.localUsesProxy && restored.allowHTTP == connection.allowHTTP)
        precondition(loaded.selectedID == original.selectedID && loaded.favorites == original.favorites && loaded.appearance == original.appearance)
        for local in [false, true] {
            let operation = try await MihomoClient(connection: restored, isLocal: { local }).operation()
            for api in MihomoOperation.API.allCases {
                let request = try operation.request(api, ["version"])
                precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil,
                             "User explicitly chose to discard old shared Headers, never clone them into either API")
            }
        }
        try MihomoCredentials.save(loaded, storage: storage)
        precondition(!String(decoding: storage.value!, as: UTF8.self).contains("old-shared-secret"))
    }
    static func routing() async throws {
        for trusted in [false, true] { for internet in [false, true] { for proxyEnabled in [false, true] {
            let record = MihomoRecorder(); record.setLocal(trusted)
            let session = session { request in record.record(request); return (200, request.url!.path == "/version" ? "{\"version\":\"test\"}" : "[]") }
            defer { session.invalidateAndCancel() }
            let proxy = ConnectionFRPStub { request in
                record.record(request)
                return (Data((request.url!.path == "/version" ? "{\"version\":\"test\"}" : "[]").utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let client = try MihomoClient(connection: connection(publicEnabled: internet, proxy: proxyEnabled), session: session, frp: proxy, isLocal: { record.local })
            if !trusted && !internet && !proxyEnabled {
                do { _ = try await client.operation(); fatalError("Unavailable route selected") } catch is MihomoFailure { }
                precondition(record.requests.isEmpty); continue
            }
            let operation = try await client.operation()
            record.setLocal(!trusted) // Complete operation remains on its original route.
            _ = try await operation.test()
            let requests = record.requests
            precondition(requests.count == 2)
            let isLAN = trusted || !internet
            precondition(requests[0].url!.host == (isLAN ? "192.0.2.1" : "core.example"))
            precondition(requests[1].url!.host == (isLAN ? "192.0.2.1" : "core.example"))
            precondition(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer core-credential")
            precondition(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer control-credential")
            for request in requests {
                precondition(request.value(forHTTPHeaderField: "X-Public") == (isLAN ? nil : "public-only"))
                precondition(request.value(forHTTPHeaderField: "X-Local") == (isLAN ? "local-only" : nil))
                let api = request.url!.path == "/version" ? "core" : "control"
                precondition(request.value(forHTTPHeaderField: "X-App-Id") == nil)
                precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil)
                precondition(request.value(forHTTPHeaderField: api == "core" ? "X-Control-Only" : "X-Core-Only") == nil)
            }
            let count = await proxy.requests.count
            precondition(count == (!trusted && !internet ? 2 : 0))
            let name = "Hong Kong / node?#%"
            let escaped = try operation.request(.core, ["proxies", name]).url!.absoluteString
            precondition(escaped.contains("%2F") && escaped.contains("%3F") && escaped.contains("%23") && escaped.contains("%25"))
        } } }
        for trusted in [false, true] { for internet in [false, true] {
            let c = connection(publicEnabled: internet)
            let candidate = try c.forTest(local: true)
            precondition(!candidate.publicEnabled && candidate.localUsesProxy == !internet)
            let record = MihomoRecorder()
            let s = session { request in record.record(request); throw URLError(.cannotConnectToHost) }; defer { s.invalidateAndCancel() }
            let api = try MihomoClient(connection: c, session: s, isLocal: { trusted })
            if trusted || internet {
                let operation = try await api.operation()
                do { _ = try await operation.call(.core, ["version"]); fatalError("Failure accepted") } catch is MihomoFailure { }
                precondition(record.requests.count == 1, "Failed direct call must not fall back")
            }
        } }
    }
    static func operations() async throws {
        var requests: [URLRequest] = []
        var updated = 1
        var restarted = false
        var mode = "rule"
        let profile = MihomoProfile(raw: .object(["id": .string("base"), "type": .string("remote")]))
        let s = session { request in
            requests.append(request)
            let path = request.url!.path, method = request.httpMethod!
            if path == "/api/control/profiles" { return (200, "[{\"id\":\"base\",\"type\":\"remote\",\"active\":true,\"updatedAt\":\(updated)}]") }
            if path == "/api/control/profiles/base/refresh" { updated += 1; return (200, "{\"id\":\"base\",\"updatedAt\":\(updated)}") }
            if path.hasSuffix("refresh-and-activate") || path.hasSuffix("/activate") { restarted = true; return (200, "{}") }
            if path == "/api/control/kernel/status" { return (200, "{\"status\":\"running\",\"pid\":\(restarted ? 2 : 1),\"startedAt\":\(restarted ? 20 : 10)}") }
            if path == "/version" { return (200, "{\"version\":\"test\"}") }
            if path == "/configs", method == "PATCH" { mode = "global"; return (204, "") }
            if path == "/configs" { return (200, "{\"mode\":\"\(mode)\"}") }
            return (404, "{}")
        }; defer { s.invalidateAndCancel() }
        let op = try await MihomoClient(connection: connection(), session: s).operation()
        _ = try await op.execute(.refresh(profile))
        precondition(!restarted && requests.filter { $0.httpMethod == "POST" }.map { $0.url!.path } == ["/api/control/profiles/base/refresh"])
        requests = []
        _ = try await op.execute(.apply(profile, refresh: true))
        precondition(restarted && requests.filter { $0.httpMethod == "POST" }.map { $0.url!.path } == ["/api/control/profiles/base/refresh-and-activate"])
        _ = try await op.execute(.mode("global"))
        requests = []
        MihomoMock.handler = { request in requests.append(request); throw URLError(.networkConnectionLost) }
        do { _ = try await op.execute(.mode("direct")); fatalError("Unknown mutation accepted") }
        catch let error as MihomoFailure { precondition(error.outcomeUnknown) }
        precondition(requests.count == 1)
        MihomoMock.handler = { _ in (200, "{\"mode\":\"wrong\"}") }
        do { _ = try await op.execute(.mode("direct")); fatalError("Mismatched verification accepted") }
        catch let error as MihomoFailure { precondition(error.outcomeUnknown) }
        for status in [302, 401, 403, 404, 409, 500] {
            MihomoMock.handler = { _ in (status, "{\"message\":\"secret-should-never-be-displayed\"}") }
            do { _ = try await op.call(.core, ["version"]); fatalError("HTTP error accepted") }
            catch let error as MihomoFailure { precondition(error.status == status && !error.localizedDescription.contains("secret-should")) }
        }
        MihomoMock.handler = { _ in (200, "<html>login</html>") }
        do { _ = try await op.call(.core, ["version"]); fatalError("HTML accepted") } catch is MihomoFailure { }
    }
    static func nodeSelection() async throws {
        var requests: [URLRequest] = []
        var reads = 0
        var groupType = "Selector"
        var result = "chosen"
        var loseWrite = false
        let s = session { request in
            requests.append(request)
            precondition(request.url!.host == "core.example" && request.url!.path == "/proxies/Proxy")
            if request.httpMethod == "PUT" {
                if loseWrite { throw URLError(.networkConnectionLost) }
                return (204, "")
            }
            reads += 1
            return (200, "{\"type\":\"\(groupType)\",\"all\":[\"old\",\"chosen\"],\"now\":\"\(reads == 1 ? "old" : result)\"}")
        }
        defer { s.invalidateAndCancel() }
        let op = try await MihomoClient(connection: connection(), session: s).operation()
        _ = try await op.execute(.select(group: "Proxy", node: "chosen"))
        precondition(requests.map(\.httpMethod) == ["GET", "PUT", "GET"], "Selection must validate membership and read back the result")

        for invalidType in [false, true] {
            requests = []; reads = 0; groupType = invalidType ? "URLTest" : "Selector"
            do { _ = try await op.execute(.select(group: "Proxy", node: invalidType ? "chosen" : "missing")); fatalError("Invalid selection accepted") }
            catch let error as MihomoFailure { precondition(!error.outcomeUnknown) }
            precondition(requests.map(\.httpMethod) == ["GET"], "Invalid selections must not be written")
        }

        groupType = "Selector"; result = "old"; requests = []; reads = 0
        do { _ = try await op.execute(.select(group: "Proxy", node: "chosen")); fatalError("Unverified node accepted") }
        catch let error as MihomoFailure { precondition(error.outcomeUnknown) }
        precondition(requests.map(\.httpMethod) == ["GET", "PUT", "GET"])

        loseWrite = true; requests = []; reads = 0
        do { _ = try await op.execute(.select(group: "Proxy", node: "chosen")); fatalError("Lost write accepted") }
        catch let error as MihomoFailure { precondition(error.outcomeUnknown) }
        precondition(requests.map(\.httpMethod) == ["GET", "PUT"], "A selection with uncertain outcome must never be replayed")
        print("Mihomo: direct node selection membership, verified result and uncertain-write protection passed")
    }
    static func proxyIdentity() async throws {
        let proxy = ConnectionFRPStub { request in
            (Data("{\"mode\":\"rule\"}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let operation = try await MihomoClient(connection: connection(publicEnabled: false), frp: proxy).operation()
        await proxy.rotate()
        do { _ = try await operation.call(.core, ["configs"]); fatalError("Changed proxy accepted") } catch is FRPHTTPUnavailable { }
        let before = await proxy.requests; precondition(before.isEmpty)
        let next = try await MihomoClient(connection: connection(publicEnabled: false), frp: proxy).operation()
        await proxy.rotateAfterNextResponse()
        do { _ = try await next.execute(.mode("direct")); fatalError("Lost post-send route accepted") }
        catch let error as MihomoFailure { precondition(error.outcomeUnknown) }
        let after = await proxy.requests; precondition(after.count == 1)
    }
    static func streaming() async throws {
        let proxy = MihomoStreamingProxy()
        let operation = try await MihomoClient(connection: connection(publicEnabled: false), frp: proxy).operation()
        let frames = MihomoRecorder()
        try await operation.stream(.core, ["logs"], query: [.init(name: "level", value: "info")]) { line in
            let frame = try MihomoPrivacy.frame(line)
            precondition(frame?["payload"].text == "live event")
            frames.record(URLRequest(url: URL(string: "https://frame.test")!))
        }
        let streamed = await proxy.streamed
        precondition(streamed?.url?.host == "192.0.2.1" && streamed?.url?.path == "/logs")
        precondition(streamed?.value(forHTTPHeaderField: "Authorization") == "Bearer core-credential")
        precondition(streamed?.value(forHTTPHeaderField: "X-App-Id") == nil && streamed?.value(forHTTPHeaderField: "X-App-Token") == nil)
        precondition(streamed?.value(forHTTPHeaderField: "X-Core-Only") == "local-core-custom")
        precondition(streamed?.value(forHTTPHeaderField: "X-Control-Only") == nil)
        precondition(streamed?.value(forHTTPHeaderField: "X-Public") == nil && frames.requests.count == 1)
        let plainProxy = ConnectionFRPStub { _ in fatalError("Finite data must not buffer an infinite stream") }
        let unavailable = try await MihomoClient(connection: connection(publicEnabled: false), frp: plainProxy).operation()
        do { try await unavailable.stream(.core, ["logs"]) { _ in }; fatalError("Missing stream capability accepted") }
        catch let error as MihomoFailure { precondition(error.message.contains("未提供")) }
        #if !os(Linux) && !os(Windows)
        let direct = session { _ in (200, "{\"up\":1,\"down\":2}\n") }
        defer { direct.invalidateAndCancel() }
        let record = MihomoRecorder()
        do {
            try await HakoHTTPLineStream.read(URLRequest(url: URL(string: "https://stream.test/traffic")!), session: direct) { line in
                let frame = try MihomoPrivacy.frame(line); precondition(frame?["down"].int == 2)
                record.record(URLRequest(url: URL(string: "https://frame.test")!))
            }
            fatalError("Closed stream must report disconnection")
        } catch is FRPHTTPUnavailable { }
        precondition(record.requests.count == 1)
        #endif
    }
    static func diagnosticLogs() async throws {
        let session = session { _ in (503, "{\"message\":\"upstream unavailable\"}") }
        defer { session.invalidateAndCancel() }
        let operation = try await MihomoClient(connection: connection(), session: session).operation()
        do { _ = try await operation.call(.core, ["version"], query: [.init(name: "token", value: "private-query")]); fatalError("503 accepted") }
        catch is MihomoFailure { }
        guard let version = HakoLogStore.shared.snapshot().entries.first(where: { $0.source == .mihomo && $0.detail.contains("https://core.example/version") }) else { fatalError("Mihomo failure log omitted URL") }
        precondition(version.detail.contains("方法：GET") && version.detail.contains("访问链路：Test gateway") && version.detail.contains("503"))
        do { _ = try await operation.call(.control, ["profiles", "import"], method: "POST", body: .fields(["url": "https://subscription.private/token-value"])); fatalError("503 accepted") }
        catch is MihomoFailure { }
        let logs = HakoLogStore.shared.snapshot().entries.filter { $0.source == .mihomo }
        guard let imported = logs.first(where: { $0.detail.contains("https://core.example/api/control/profiles/import") }) else { fatalError("Control URL missing") }
        precondition(imported.detail.contains("方法：POST") && imported.detail.contains("Control API"))
        for entry in [version, imported] {
            for value in ["core-credential", "control-credential", "public-only", "public-core-app", "public-core-token", "public-control-app", "public-control-token", "private-query", "subscription.private", "token-value"] {
                precondition(!entry.detail.contains(value), "Diagnostic context leaked a credential or subscription URL")
            }
        }
        let proxy = ConnectionFRPStub { request in
            precondition(HTTPTransport.logSource.get() == .mihomo)
            let context = HTTPTransport.logContext.get() ?? ""
            precondition(context.contains("FRP / SOCKS5") && context.contains("http://192.0.2.1:7801/version"))
            return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
        }
        let proxied = try await MihomoClient(connection: connection(publicEnabled: false), frp: proxy).operation()
        do { _ = try await proxied.call(.core, ["version"]); fatalError("503 accepted") } catch is MihomoFailure { }
        let finiteOnly = ConnectionFRPStub { _ in fatalError("Unexpected finite request") }
        let noStream = try await MihomoClient(connection: connection(publicEnabled: false), frp: finiteOnly).operation()
        do { try await noStream.stream(.core, ["traffic"]) { _ in }; fatalError("Missing stream accepted") } catch is MihomoFailure { }
        precondition(HakoLogStore.shared.snapshot().entries.contains { $0.source == .mihomo && $0.message == "实时 API 请求失败" && $0.detail.contains("http://192.0.2.1:7801/traffic") })
    }
    static func directLANPolicy() async throws {
        let local = try await MihomoClient(connection: connection(), isLocal: { true }).operation()
        precondition(local.route == nil && local.routeTitle == "可信内网直连")
        precondition(local.session.configuration.connectionProxyDictionary == nil,
                     "Trusted LAN must follow system HTTP/PAC settings for both APIs and cloned stream sessions")
        precondition(local.session !== HTTPTransport.shared,
                     "Keep the dedicated LAN session while removing only the explicit proxy bypass")
        let internet = try await MihomoClient(connection: connection(), isLocal: { false }).operation()
        precondition(internet.route == nil && internet.session.configuration.connectionProxyDictionary == nil,
                     "Public requests retain the system proxy policy")
        let proxy = ConnectionFRPStub { _ in fatalError("Inspect policy without dispatch") }
        let remote = try await MihomoClient(connection: connection(publicEnabled: false), frp: proxy).operation()
        precondition(remote.route != nil && remote.routeTitle == "FRP / SOCKS5 内网代理")
    }
}
