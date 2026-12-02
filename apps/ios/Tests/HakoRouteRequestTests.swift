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
        if request.url!.host!.contains("router") {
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
        let qlClient = try QinglongClient(connection: ql, session: session)
        _ = try await qlClient.call(["envs"])
        for request in RouteRequestMock.recorder.values.suffix(2) {
            check(request, id: "qinglong", token: "host-qinglong")
            precondition(request.value(forHTTPHeaderField: "X-Custom") == "custom")
        }
        try RouteTokenFixture.rotate(["qinglong": "rotated-ql"])
        _ = try await qlClient.call(["envs"])
        check(RouteRequestMock.recorder.values.last!, id: "qinglong", token: "rotated-ql")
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
        mihomo.internet.coreHTTP = .init(values: [.init(name: "X-App-Token", value: "old-token")], enabled: false, routeAuthenticationEnabled: true)
        mihomo.internet.controlHTTP = .init(values: [], enabled: false, routeAuthenticationEnabled: true)
        let operation = try await MihomoClient(connection: mihomo, session: session).operation()
        for api in MihomoOperation.API.allCases {
            let request = try operation.request(api, ["logs"])
            check(request, id: "mihomo-" + api.rawValue, token: "host-mihomo-" + api.rawValue)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + (api == .core ? "core-secret" : "control-secret"))
        }
        try RouteTokenFixture.rotate(["mihomo-core": "rotated-core", "mihomo-control": "rotated-control"])
        check(try operation.request(.core, ["traffic"]), id: "mihomo-core", token: "rotated-core")
        check(try operation.request(.control, ["profiles"]), id: "mihomo-control", token: "rotated-control")
        let localMihomo = try await MihomoClient(connection: mihomo, session: session, isLocal: { true }).operation()
        for api in MihomoOperation.API.allCases { check(try localMihomo.request(api, ["version"]), id: nil, token: nil) }
        mihomo.internet.coreHTTP.routeAuthenticationEnabled = false
        let disabledMihomo = try await MihomoClient(connection: mihomo, session: session).operation()
        check(try disabledMihomo.request(.core, ["version"]), id: nil, token: nil)
        check(try disabledMihomo.request(.control, ["profiles"]), id: "mihomo-control", token: "rotated-control")

        var logs = VLogsConnection(publicEnabled: true,
            internet: .init(address: "https://logs.example", headers: [.init(name: "X-App-Token", value: "old-token")], headersEnabled: false, routeAuthenticationEnabled: true),
            local: .init(address: "https://logs.lan", headers: [.init(name: "X-App-Token", value: "old-lan-token")], routeAuthenticationEnabled: true), authentication: "bearer", token: "platform-log-token")
        let logOperation = try await VLogsClient(connection: logs, session: session).operation()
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

        // Required routing credentials never fall back to child headers or dispatch.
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
