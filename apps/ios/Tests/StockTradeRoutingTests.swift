import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor StockTradeRequestSignal {
    private var started = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func signal() {
        started = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
    func wait() async {
        if started { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

private final class StockTradeRequestProtocol: URLProtocol {
    static let pending = StockTradeRequestSignal()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        switch request.url!.lastPathComponent {
        case "pending": Task { await Self.pending.signal() }; return
        case "transport-cancel": client?.urlProtocol(self, didFailWithError: URLError(.cancelled)); return
        case "offline": client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        case "timeout": client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
        default: break
        }
        let failed = request.url!.lastPathComponent == "unavailable"
        let response = HTTPURLResponse(url: request.url!, statusCode: failed ? 503 : 200, httpVersion: nil, headerFields: nil)!
        let body = failed ? #"{"code":"monitor_unavailable","message":"private upstream detail","requestId":"test","retryable":true}"# : #"{"items":[]}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@main struct StockTradeRoutingTests {
    static func main() async throws {
        try RouteTokenFixture.install()
        defer { HakoRouteTokens.configure() }
        let bases = [
            ("https://example.com", "/cerno"),
            ("https://example.com/", "/cerno"),
            ("https://example.com/cerno", "/cerno"),
            ("https://example.com/cerno/", "/cerno"),
            ("https://example.com/apps/cerno/", "/apps/cerno"),
            ("https://example.com/apps", "/apps/cerno"),
            ("https://example.com/cerno-proxy", "/cerno-proxy/cerno")
        ]
        let endpoints = [["meta"], ["auth", "native", "start"], ["auth", "native", "complete"], ["auth", "session"], ["selection", "latest"], ["stocks", "600519.SH", "bars"], ["alerts"]]
        for (base, prefix) in bases {
            try RouteTokenFixture.usePublicAddress(base)
            let connection = try StockTradeConnection(publicEnabled: true, routeAuthenticationEnabled: true).normalized()
            let client = try StockTradeClient(connection: connection)
            for endpoint in endpoints {
                let request = try client.request(endpoint, query: [.init(name: "cursor", value: "a/b?x=y")], token: "application-token")
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                precondition(components.path == prefix + "/api/v1/" + endpoint.joined(separator: "/"), "Every endpoint must use the Cerno namespace exactly once")
                precondition(components.host == "example.com" && components.queryItems == [.init(name: "cursor", value: "a/b?x=y")])
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer application-token")
                precondition(request.value(forHTTPHeaderField: "X-App-Id") == "cerno")
                precondition(request.value(forHTTPHeaderField: "X-App-Token") == "host-cerno")
                for header in ["Origin", "Sec-Fetch-Site", "X-Proxy", "Cookie"] { precondition(request.value(forHTTPHeaderField: header) == nil) }
            }
        }
        precondition(StockTradeConnection.httpsBaseURL("HTTPS://EXAMPLE.COM:443/%63erno/") == "https://example.com/cerno")
        let unicode = StockTradeConnection.httpsBaseURL("https://example.com/选股/")!
        precondition(StockTradeConnection.httpsBaseURL(unicode) == unicode)
        try RouteTokenFixture.usePublicAddress("https://example.com/apps/cerno/")
        let client = try StockTradeClient(connection: .init(publicEnabled: true))
        for endpoint in [["..", "auth"], ["."], ["//other.example"], ["a/b"], ["a\\b"]] {
            do { _ = try client.request(endpoint); preconditionFailure("Unsafe endpoint accepted") }
            catch StockTradeFailure.configuration { }
        }
        for bad in ["http://example.com/cerno", "https://user:secret@example.com/cerno", "https://example.com/cerno?token=secret", "https://example.com/cerno#fragment",
                    "https://example.com/../other", "https://example.com/cerno/./other", "https://example.com/%2e%2e/other", "https://example.com/cerno%2fother", "https://example.com/cerno%5cother",
                    "https://example.com/cerno/%252e%252e", "https://example.com/cerno//other", "https://example.com/cerno/%00", "https://example.com/cerno/%7f", "https://example.com/cerno/%3Ftoken", "https://example.com/cerno\\other"] {
            precondition(StockTradeConnection.httpsBaseURL(bad) == nil, "Ambiguous or unsafe base address accepted: \(bad)")
        }
        try routingCredentialsAndSelection()
        try await cancelledRequestsDoNotBecomeViewErrors()
        try await localTransportUsesOnlyLocalAddress()
        print("Cerno routing, caller cancellation, visible transport interruptions and unchanged network/API failures passed")
    }

    static func routingCredentialsAndSelection() throws {
        try RouteTokenFixture.usePublicAddress("https://gateway.test", name: "家里入口")
        let config = StockTradeConnection(publicEnabled: true, routeAuthenticationEnabled: true)
        let first = try StockTradeClient(connection: config)
        precondition(first.route.title == "家里入口")
        try RouteTokenFixture.usePublicAddress("https://backup.test", name: "备用入口")
        try RouteTokenFixture.rotate(["cerno": "rotated-cerno"])
        let second = try StockTradeClient(connection: config)
        let old = try first.request(["meta"]), new = try second.request(["meta"])
        precondition(old.url?.host == "gateway.test" && old.value(forHTTPHeaderField: "X-App-Token") == "host-cerno")
        precondition(new.url?.host == "backup.test" && new.value(forHTTPHeaderField: "X-App-Token") == "rotated-cerno")
        precondition(first.route.title == "家里入口" && second.route.title == "备用入口")
        try RouteTokenFixture.usePublicAddress("https://backup.test", name: "新名称")
        let renamed = try StockTradeClient(connection: config)
        precondition(renamed.route.title == "新名称" && renamed.route == second.route)
        let plain = try StockTradeClient(connection: .init(publicEnabled: true))
        precondition(tryRequestWithoutRouteToken(plain))
        // Saving a child declaration does not require a Caddy token.
        try HakoRouteTokens.shared.registerChild(owner: "cerno", applications: config.routeDefinitions())
        let emptyStorage = RouteTokenMemoryStorage()
        HakoRouteTokens.configure(storage: emptyStorage)
        try HakoRouteTokens.publicConnections.save(.init(name: "Empty", address: "https://empty.test"))
        try HakoRouteTokens.shared.registerChild(owner: "cerno", applications: config.routeDefinitions())
        do { _ = try StockTradeClient(connection: config); preconditionFailure("Missing route token must fail before sending") }
        catch HakoRouteTokenError.missing { }
        let local = StockTradeConnection(routeAuthenticationEnabled: true, localAddress: "http://192.168.0.10", allowHTTP: true)
        let localClient = try StockTradeClient(connection: local, route: local.route(isLocal: true))
        precondition(tryRequestWithoutRouteToken(localClient))
        _ = try RouteTokenFixture.install()
    }
    static func tryRequestWithoutRouteToken(_ client: StockTradeClient) -> Bool {
        guard let request = try? client.request(["meta"]) else { return false }
        return request.value(forHTTPHeaderField: "X-App-Token") == nil && request.value(forHTTPHeaderField: "X-App-Id") == nil
    }

    static func localTransportUsesOnlyLocalAddress() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StockTradeRequestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = StockTradeConnection(publicEnabled: true, routeAuthenticationEnabled: true, localAddress: "http://192.168.0.10:8004", allowHTTP: true)
        let route = try connection.route(isLocal: true)
        let client = try StockTradeClient(connection: connection, route: route, session: session)
        for endpoint in [["meta"], ["auth", "native", "start"], ["auth", "native", "refresh"], ["runs", "latest"]] {
            let request = try client.request(endpoint, token: "local-session")
            precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil && request.value(forHTTPHeaderField: "X-App-Id") == nil)
            precondition(request.url?.host == "192.168.0.10" && request.url?.port == 8004)
            precondition(request.url?.path == "/cerno/api/v1/" + endpoint.joined(separator: "/"))
        }
        do { _ = try await client.data(["offline"]); preconditionFailure("LAN failure must remain visible") }
        catch let error as URLError { precondition(error.code == .notConnectedToInternet) }
        do {
            _ = try StockTradeClient(connection: connection, route: .init(address: "https://unconfigured.test", local: true))
            preconditionFailure("Unconfigured transport address accepted")
        } catch StockTradeFailure.configuration { }
    }

    static func cancelledRequestsDoNotBecomeViewErrors() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StockTradeRequestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try StockTradeClient(connection: .init(publicEnabled: true), session: session)
        let pending = Task { try await client.data(["pending"]) }
        await StockTradeRequestProtocol.pending.wait()
        pending.cancel()
        do { _ = try await pending.value; preconditionFailure("Cancelled request returned data") }
        catch is CancellationError { }

        do { _ = try await client.data(["transport-cancel"]); preconditionFailure("Unexplained interruption was hidden") }
        catch StockTradeFailure.requestInterrupted {
            precondition(StockTradeFailure.requestInterrupted.localizedDescription.contains("请求意外中断"))
        }
        for (path, code) in [("offline", URLError.Code.notConnectedToInternet), ("timeout", .timedOut)] {
            do { _ = try await client.data([path]); preconditionFailure("Network failure was hidden") }
            catch let error as URLError { precondition(error.code == code) }
        }
        do { _ = try await client.data(["unavailable"]); preconditionFailure("API failure was hidden") }
        catch StockTradeFailure.api(let status, let code, _, _) {
            precondition(status == 503 && code == "monitor_unavailable")
        }
        let data = try await client.data(["ok"])
        precondition(String(decoding: data, as: UTF8.self) == #"{"items":[]}"#, "Cancellation prevented a later refresh")
    }
}
