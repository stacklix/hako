import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class RouteRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func record(_ request: URLRequest) { lock.lock(); defer { lock.unlock() }; requests.append(request) }
    var values: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
}
private final class RouteRequestMock: URLProtocol {
    static let recorder = RouteRequestRecorder()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    override func startLoading() {
        Self.recorder.record(request)
        let body: String
        // Router calls are POST; the Qinglong calls below are GET. URLSession
        // may deliver a streamed body to URLProtocol, so httpBody is not a discriminator.
        if request.httpMethod == "POST" {
            body = #"{"error_code":0,"stok":"session","network":{"lan":{"ipaddr":"192.168.0.1","netmask":"255.255.255.0"}},"system":{"sys_mode":{"mode":"0"}},"hosts_info":{"online_host":[],"offline_host":[],"blocked_host":[]},"ip_mac_bind":{"user_bind":[]}}"#
        } else if request.url!.path.hasSuffix("auth/token") {
            body = #"{"code":200,"data":{"token":"platform-token","expiration":9999999999}}"#
        } else { body = #"{"code":200,"data":[]}"# }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct HakoRouteRequestTests {
    static func withStoredOverride<T: Codable>(_ value: T) throws -> T {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        object["routeAppID"] = "custom-unrelated"
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }
    static func check(_ request: URLRequest, id: String?, token: String?) {
        precondition(request.value(forHTTPHeaderField: "X-App-Id") == id)
        precondition(request.value(forHTTPHeaderField: "X-App-Token") == token)
    }
    static func main() async throws {
        let storage = try RouteTokenFixture.install()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteRequestMock.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var ql = QinglongConnection(address: "https://qinglong.example", clientID: "client", clientSecret: "secret",
            headers: [.init(name: "X-App-Id", value: "old-id"), .init(name: "X-App-Token", value: "old-token"), .init(name: "X-Custom", value: "custom")],
            localAddress: "https://qinglong.lan", localHeaders: [.init(name: "X-App-Token", value: "old-lan-token")], routeAuthenticationEnabled: true)
        ql.routeInstanceID = "home"
        let qlClient = try QinglongClient(connection: ql, session: session)
        _ = try await qlClient.call(["envs"])
        for request in RouteRequestMock.recorder.values.suffix(2) {
            check(request, id: "qinglong-home", token: "host-qinglong-home")
            precondition(request.value(forHTTPHeaderField: "X-Custom") == "custom")
        }
        let publicQLTitle = try await qlClient.testConnection()
        precondition(publicQLTitle == "Test gateway")
        try RouteTokenFixture.rotate(["qinglong-home": "rotated-ql"])
        _ = try await qlClient.call(["envs"])
        check(RouteRequestMock.recorder.values.last!, id: "qinglong-home", token: "rotated-ql")
        precondition(RouteRequestMock.recorder.values.last!.value(forHTTPHeaderField: "Authorization") == "Bearer platform-token")
        let localQL = try QinglongClient(connection: ql, session: session, isLocal: { true })
        _ = try await localQL.call(["envs"])
        for request in RouteRequestMock.recorder.values.suffix(2) { check(request, id: nil, token: nil) }
        ql.routeAuthenticationEnabled = false
        check(try ql.request(["envs"]), id: nil, token: nil)

        var router = RouterConnection(address: "https://router.example", password: "admin", localAddress: "https://router.lan",
            headers: [.init(name: "X-App-Id", value: "old-id"), .init(name: "X-App-Token", value: "old-token")],
            localHeaders: [.init(name: "X-App-Token", value: "old-lan-token")], routeAuthenticationEnabled: true)
        let routerClient = try RouterClient(connection: router, session: session)
        _ = try await routerClient.read()
        let publicRouterTitle = await routerClient.currentRouteTitle()
        precondition(publicRouterTitle == "Test gateway")
        for request in RouteRequestMock.recorder.values.suffix(2) { check(request, id: "router", token: "host-router") }
        try RouteTokenFixture.rotate(["router": "rotated-router"])
        _ = try await routerClient.read()
        check(RouteRequestMock.recorder.values.last!, id: "router", token: "rotated-router")
        let localRouter = try RouterClient(connection: router, session: session, isLocal: { true })
        _ = try await localRouter.read()
        for request in RouteRequestMock.recorder.values.suffix(2) { check(request, id: nil, token: nil) }
        router.routeAuthenticationEnabled = false
        _ = try await RouterClient(connection: router, session: session).read()
        check(RouteRequestMock.recorder.values.last!, id: nil, token: nil)

        var mihomo = MihomoConnection(secret: "core-secret", controlToken: "control-secret", publicEnabled: true,
            internet: .init(core: "https://core.example", control: "https://control.example"),
            local: .init(core: "https://core.lan", control: "https://control.lan"))
        mihomo.routeInstanceID = "home"
        mihomo.internet.coreHTTP = .init(values: [.init(name: "X-App-Token", value: "old-token")], enabled: false, routeAuthenticationEnabled: true)
        mihomo.internet.controlHTTP = .init(values: [], enabled: false, routeAuthenticationEnabled: true)
        let operation = try await MihomoClient(connection: mihomo, session: session).operation()
        precondition(operation.routeTitle == "Test gateway")
        precondition(operation.displayRouteTitle == "Test gateway · gateway.example")
        for api in MihomoOperation.API.allCases {
            let request = try operation.request(api, ["logs"])
            check(request, id: "mihomo-" + api.rawValue + "-home", token: "host-mihomo-" + api.rawValue + "-home")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + (api == .core ? "core-secret" : "control-secret"))
        }
        try RouteTokenFixture.rotate(["mihomo-core-home": "rotated-core", "mihomo-control-home": "rotated-control"])
        check(try operation.request(.core, ["traffic"]), id: "mihomo-core-home", token: "rotated-core")
        check(try operation.request(.control, ["profiles"]), id: "mihomo-control-home", token: "rotated-control")
        let localMihomo = try await MihomoClient(connection: mihomo, session: session, isLocal: { true }).operation()
        for api in MihomoOperation.API.allCases { check(try localMihomo.request(api, ["version"]), id: nil, token: nil) }
        mihomo.internet.coreHTTP.routeAuthenticationEnabled = false
        let disabledMihomo = try await MihomoClient(connection: mihomo, session: session).operation()
        check(try disabledMihomo.request(.core, ["version"]), id: nil, token: nil)
        check(try disabledMihomo.request(.control, ["profiles"]), id: "mihomo-control-home", token: "rotated-control")

        var office = mihomo
        office.routeInstanceID = "office"
        office.internet.coreHTTP.routeAuthenticationEnabled = true
        try RouteTokenFixture.rotate(["mihomo-core-office": "office-core", "mihomo-control-office": "office-control"])
        let officeOperation = try await MihomoClient(connection: office, session: session).operation()
        check(try officeOperation.request(.core, ["version"]), id: "mihomo-core-office", token: "office-core")
        check(try officeOperation.request(.control, ["profiles"]), id: "mihomo-control-office", token: "office-control")
        check(try operation.request(.core, ["version"]), id: "mihomo-core-home", token: "rotated-core")
        office.routeInstanceID = nil
        let unconfiguredInstance = try await MihomoClient(connection: office, session: session).operation()
        do { _ = try unconfiguredInstance.request(.core, ["version"]); fatalError("Missing instance ID fell back to the old route") }
        catch HakoRouteTokenError.invalidIdentity { }
        let oldLAN = try await MihomoClient(connection: office, session: session, isLocal: { true }).operation()
        check(try oldLAN.request(.core, ["version"]), id: nil, token: nil)

        var logs = VLogsConnection(publicEnabled: true,
            internet: .init(address: "https://logs.example", headers: [.init(name: "X-App-Token", value: "old-token")], headersEnabled: false, routeAuthenticationEnabled: true),
            local: .init(address: "https://logs.lan", headers: [.init(name: "X-App-Token", value: "old-lan-token")], routeAuthenticationEnabled: true), authentication: "bearer", token: "platform-log-token")
        let logOperation = try await VLogsClient(connection: logs, session: session).operation()
        precondition(logOperation.routeTitle == "Test gateway")
        precondition(logOperation.displayRouteTitle == "Test gateway · gateway.example")
        let logRequest = try logOperation.request(parameters: [:])
        check(logRequest, id: "victoria-logs", token: "host-victoria-logs")
        precondition(logRequest.value(forHTTPHeaderField: "Authorization") == "Bearer platform-log-token")
        try RouteTokenFixture.rotate(["victoria-logs": "rotated-logs"])
        check(try logOperation.request("tail", parameters: [:]), id: "victoria-logs", token: "rotated-logs")
        let localLogs = try await VLogsClient(connection: logs, session: session, isLocal: { true }).operation()
        check(try localLogs.request(parameters: [:]), id: nil, token: nil)
        logs.internet.routeAuthenticationEnabled = false
        let disabledLogs = try await VLogsClient(connection: logs, session: session).operation()
        check(try disabledLogs.request(parameters: [:]), id: nil, token: nil)

        // Caddy custom IDs coexist in the host without becoming child overrides.
        // Even a stored override-like value must not change a child's fixed ID.
        try RouteTokenFixture.rotate(["custom-unrelated": "unused-token"])
        ql.routeAuthenticationEnabled = true; ql = try withStoredOverride(ql)
        router.routeAuthenticationEnabled = true; router = try withStoredOverride(router)
        mihomo.internet.coreHTTP.routeAuthenticationEnabled = true
        mihomo.routeInstanceID = "home"
        mihomo.internet.coreHTTP = try withStoredOverride(mihomo.internet.coreHTTP)
        mihomo.internet.controlHTTP = try withStoredOverride(mihomo.internet.controlHTTP)
        logs.internet.routeAuthenticationEnabled = true
        logs.internet = try withStoredOverride(logs.internet)
        _ = try await QinglongClient(connection: ql, session: session).call(["envs"])
        for request in RouteRequestMock.recorder.values.suffix(2) { check(request, id: "qinglong-home", token: "rotated-ql") }
        _ = try await RouterClient(connection: router, session: session).read()
        for request in RouteRequestMock.recorder.values.suffix(2) { check(request, id: "router", token: "rotated-router") }
        let fixedMihomo = try await MihomoClient(connection: mihomo, session: session).operation()
        check(try fixedMihomo.request(.core, ["version"]), id: "mihomo-core-home", token: "rotated-core")
        check(try fixedMihomo.request(.control, ["profiles"]), id: "mihomo-control-home", token: "rotated-control")
        let fixedLogs = try await VLogsClient(connection: logs, session: session).operation()
        check(try fixedLogs.request(parameters: [:]), id: "victoria-logs", token: "rotated-logs")

        // Required routing credentials never fall back to child headers or dispatch.
        // Existing clients must select the host's new gateway. Each new operation
        // remains pinned for its own login and dependent requests.
        try RouteTokenFixture.usePublicAddress("https://backup.example/edge", name: "备用入口")
        _ = try await qlClient.call(["envs"])
        for request in RouteRequestMock.recorder.values.suffix(2) { precondition(request.url?.host == "backup.example" && request.url!.path.hasPrefix("/edge")) }
        _ = try await routerClient.read()
        for request in RouteRequestMock.recorder.values.suffix(2) { precondition(request.url?.host == "backup.example" && request.url!.path.hasPrefix("/edge")) }
        let changedMihomo = try await MihomoClient(connection: mihomo, session: session).operation()
        precondition(changedMihomo.routeTitle == "备用入口" && operation.routeTitle == "Test gateway")
        precondition(changedMihomo.displayRouteTitle == "备用入口 · backup.example" && operation.displayRouteTitle == "Test gateway · gateway.example")
        precondition(try! changedMihomo.request(.core, ["version"]).url?.host == "backup.example")
        precondition(try! operation.request(.core, ["version"]).url?.host == "gateway.example")
        let changedLogs = try await VLogsClient(connection: logs, session: session).operation()
        precondition(changedLogs.routeTitle == "备用入口" && logOperation.routeTitle == "Test gateway")
        precondition(changedLogs.displayRouteTitle == "备用入口 · backup.example" && logOperation.displayRouteTitle == "Test gateway · gateway.example")
        precondition(try! changedLogs.request(parameters: [:]).url?.host == "backup.example")
        precondition(try! logOperation.request(parameters: [:]).url?.host == "gateway.example")
        var workshop = WorkshopConnectionProfile(name: "工作电脑", routeInstanceID: "home", localAddress: "https://desktop.lan", publicEnabled: true)
        let publicWorkshopLabel = try WorkshopNetworkConfiguration.transportLabel(profile: workshop, local: false, publicConnection: HakoRouteTokens.publicConnection())
        precondition(publicWorkshopLabel == "备用入口 · backup.example")
        let localWorkshopLabel = try WorkshopNetworkConfiguration.transportLabel(profile: workshop, local: true, publicConnection: nil)
        precondition(localWorkshopLabel == "内网直连 · desktop.lan")
        var renamedPublic = try HakoRouteTokens.publicConnection()
        renamedPublic.name = "重命名入口"
        try HakoRouteTokens.publicConnections.save(renamedPublic)
        let renamedMihomo = try await MihomoClient(connection: mihomo, session: session).operation()
        let renamedLogs = try await VLogsClient(connection: logs, session: session).operation()
        let renamedQLTitle = try await qlClient.testConnection()
        _ = try await routerClient.read()
        let renamedRouterTitle = await routerClient.currentRouteTitle()
        let renamedWorkshop = try WorkshopNetworkConfiguration.transportLabel(profile: workshop, local: false, publicConnection: HakoRouteTokens.publicConnection())
        precondition(renamedMihomo.routeTitle == "重命名入口" && renamedLogs.routeTitle == "重命名入口")
        precondition(renamedQLTitle == "重命名入口" && renamedRouterTitle == "重命名入口")
        precondition(renamedWorkshop == "重命名入口 · backup.example")
        precondition(changedMihomo.routeTitle == "备用入口" && changedLogs.routeTitle == "备用入口", "In-flight operations retain their selected name and address")
        precondition(try! workshop.routeDefinitions().map(\.id) == ["code-home"])
        precondition(workshop.routeIdentity.application.id == "code")
        var workshopRequest = URLRequest(url: try workshop.baseURL(local: false))
        try HakoRouteTokens.apply(to: &workshopRequest, identity: workshop.routeIdentity, enabled: true)
        check(workshopRequest, id: "code-home", token: "host-code-home")
        var reads: [String] = []
        let material = WorkshopNetworkConfiguration.routeTokenMaterial(profiles: [workshop]) { reads.append($0); return "first" }
        precondition(reads == ["code-home"])
        let rotatedMaterial = WorkshopNetworkConfiguration.routeTokenMaterial(profiles: [workshop]) { _ in "second" }
        precondition(material != rotatedMaterial)
        var localOnly = workshop; localOnly.publicEnabled = false
        reads = []
        let reordered = WorkshopNetworkConfiguration.routeTokenMaterial(profiles: [localOnly, workshop, workshop]) { reads.append($0); return "first" }
        precondition(material == reordered && reads == ["code-home"], "Only public profiles contribute, and IDs are deduplicated")
        workshop.routeInstanceID = nil
        let unchanged = try JSONDecoder().decode(WorkshopConnectionProfile.self, from: JSONEncoder().encode(workshop))
        precondition(unchanged.routeInstanceID == nil)
        reads = []
        _ = WorkshopNetworkConfiguration.routeTokenMaterial(profiles: [unchanged]) { reads.append($0); return "unused" }
        precondition(reads.isEmpty, "Incomplete profiles never read a fixed or legacy App ID")
        do { _ = try unchanged.routeDefinitions(); fatalError("Old workshop profiles must be configured manually") }
        catch HakoRouteTokenError.invalidIdentity { }
        try HakoRouteTokens.apply(to: &workshopRequest, identity: unchanged.routeIdentity, enabled: false)
        check(workshopRequest, id: nil, token: nil)

        storage.items["routes"] = try JSONEncoder().encode(HakoRouteTokenVault.State())
        let count = RouteRequestMock.recorder.values.count
        do { _ = try await routerClient.read(); fatalError("Missing route token accepted") } catch is HakoRouteTokenError { }
        do { _ = try operation.request(.core, ["version"]); fatalError("Missing route token accepted") } catch is HakoRouteTokenError { }
        do { _ = try logOperation.request(parameters: [:]); fatalError("Missing route token accepted") } catch is HakoRouteTokenError { }
        precondition(RouteRequestMock.recorder.values.count == count)
        storage.failRead = true
        do { _ = try operation.request(.control, ["profiles"]); fatalError("Unreadable host storage accepted") } catch { }
        print("PASS: all four clients, login/API rotation without recreation, API isolation, disabled headers, LAN and missing credentials")
    }
}
