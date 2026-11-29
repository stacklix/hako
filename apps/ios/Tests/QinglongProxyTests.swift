import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor Routes {
    var local = false
    func setLocal(_ value: Bool) { local = value }
    func isLocal() -> Bool { local }
}

private actor ProxyPeer: FRPHTTPAccess {
    var identity = UUID()
    var requests: [URLRequest] = []
    var prepares = 0
    var prepareFails = false
    var failWrites = false
    var rejection: Int?
    func resetIdentity() { identity = UUID() }
    func reject(_ code: Int?) { rejection = code }
    func setPrepareFails() { prepareFails = true }
    func setFailWrites() { failWrites = true }
    func prepareConnection() throws -> UUID {
        prepares += 1
        if prepareFails { throw FRPHTTPUnavailable(message: "Not configured") }
        return identity
    }
    func connectionID() -> UUID { identity }
    func counts() -> (Int, Int, Int) {
        (prepares, requests.filter { $0.url!.path.hasSuffix("auth/token") }.count, requests.count)
    }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) async throws -> (Data, URLResponse) {
        guard connectionID == identity else { throw FRPHTTPUnavailable(message: "Changed identity") }
        precondition(request.value(forHTTPHeaderField: "X-Proxy") == nil)
        return try await send(request)
    }
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        precondition(HTTPTransport.metadataOnly.get(), "Nested proxy logs must suppress sensitive payloads")
        precondition(request.url?.host == "panel.example.com" && request.url?.scheme == "https")
        requests.append(request)
        if request.url!.path.hasSuffix("auth/token") {
            try await Task.sleep(nanoseconds: 20_000_000)
            return response(request, #"{"code":200,"data":{"token":"secret-access-token","expiration":9999999999}}"#)
        }
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-access-token")
        if request.httpMethod != "GET", failWrites { throw URLError(.timedOut) }
        if let rejection { return response(request, "{\"code\":\(rejection),\"message\":\"secret-server-content\"}") }
        return response(request, #"{"code":200,"data":[]}"#)
    }
    private func response(_ request: URLRequest, _ json: String) -> (Data, URLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

private final class DirectPeer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(request.value(forHTTPHeaderField: "X-Proxy") == nil, "Direct route must not forward proxy headers")
        let token = request.url!.path.hasSuffix("auth/token")
        let json = token ? #"{"code":200,"data":{"token":"secret-access-token","expiration":9999999999}}"# : #"{"code":200,"data":[]}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct QinglongProxyTests {
    static func main() async throws {
        let priorLogIDs = Set(HakoLogStore.shared.snapshot().entries.map(\.id))
        let routes = Routes(), frp = ProxyPeer(), sora = ProxyPeer()
        let cache = QinglongRequestTimingStore(fileURL: nil)
        var connection = QinglongConnection(address: "https://panel.example.com/panel", clientID: "secret-client-id", clientSecret: "secret-client-secret",
            headers: [QinglongHeader(name: "X-Proxy", value: "192.168.0.2:5700"), QinglongHeader(name: "X-Custom", value: "secret-custom-header")])
        let original = try JSONEncoder().encode(connection)
        let decoded = try JSONDecoder().decode(QinglongConnection.self, from: original)
        precondition(decoded.proxy == .sora)
        connection.proxy = .frp
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DirectPeer.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try QinglongClient(connection: connection, isLocal: { await routes.isLocal() }, frp: frp,
            sendSora: { try await sora.send($0) }, session: session, timings: cache)
        async let one = client.call(["crons", "123", "instances"])
        async let two = client.call(["crons", "456", "instances"])
        _ = try await (one, two)
        var counts = await frp.counts()
        precondition(counts.1 == 1 && counts.2 == 3, "Concurrent requests share authentication")
        await frp.resetIdentity()
        _ = try await client.call(["envs"])
        counts = await frp.counts()
        precondition(counts.1 == 2, "New FRP identity must acquire a fresh panel token")
        await routes.setLocal(true)
        _ = try await client.call(["envs"])
        let check1 = await frp.counts().2 == counts.2
        precondition(check1, "Trusted Wi-Fi must bypass FRP")
        await routes.setLocal(false)
        await frp.reject(403)
        do { _ = try await client.call(["envs"]); fatalError("Denied response accepted") }
        catch let failure as QinglongFailure { precondition(failure.status == 403) }
        await frp.reject(nil); await frp.setFailWrites()
        let beforeWrite = await frp.counts().2
        do { _ = try await client.call(["scripts"], method: "PUT", body: .fields(["content": "secret-script-content"])) ; fatalError("Write timeout accepted") }
        catch let failure as QinglongFailure { precondition(failure.outcomeUnknown) }
        let check2 = await frp.counts().2 == beforeWrite + 1
        precondition(check2, "Never retry an uncertain write")

        // A working direct session is deliberately supplied: proxy failures must
        // still fail, rather than falling back to that available direct path.
        await frp.setPrepareFails()
        do { _ = try await client.call(["envs"]); fatalError("FRP failure fell back to direct") } catch is QinglongFailure {}
        connection.proxy = .sora
        let soraClient = try QinglongClient(connection: connection, isLocal: { false }, frp: frp,
            sendSora: { try await sora.send($0) }, session: session, timings: cache)
        _ = try await soraClient.call(["crons", "999", "instances"])
        let unavailableSora = try QinglongClient(connection: connection, isLocal: { false }, frp: frp,
            sendSora: { _ in throw URLError(.cannotConnectToHost) }, session: session, timings: cache)
        do { _ = try await unavailableSora.call(["envs"]); fatalError("Sora failure fell back") } catch is QinglongFailure {}
        await routes.setLocal(true)
        let directSora = try QinglongClient(connection: connection, isLocal: { await routes.isLocal() }, frp: frp,
            sendSora: { _ in fatalError("Trusted Wi-Fi used Sora") }, session: session, timings: cache)
        _ = try await directSora.call(["envs"])

        let samples = await cache.snapshot()
        precondition(samples.contains { $0.route == .direct } && samples.contains { $0.route == .sora } && samples.contains { $0.route == .frp })
        precondition(samples.contains { $0.httpStatus == 200 && $0.replyCode == 403 && $0.outcome == "面板拒绝请求" })
        precondition(samples.contains { $0.httpStatus == nil && $0.outcome == "传输失败" })
        let instances = QinglongRequestGroup.grouped(samples).first { $0.interface.id == "GET.crons.instances" }!
        precondition(instances.summary(for: .frp)?.count == 2 && instances.summary(for: .sora)?.count == 1)
        let text = String(decoding: try JSONEncoder().encode(samples), as: UTF8.self)
        let logs = HakoLogStore.shared.snapshot().entries.filter { $0.source == .qinglong && !priorLogIDs.contains($0.id) }.map(\.text).joined()
        for sensitive in ["secret-access-token", "secret-client-id", "secret-client-secret", "secret-script-content", "secret-server-content", "secret-custom-header", "panel.example.com", "192.168.0.2"] {
            precondition(!text.contains(sensitive) && !logs.contains(sensitive), "Sensitive request data persisted")
        }
        let unknown = QinglongRequestInterface.classify(["secret-path", "secret-id"], method: "secret-method")
        precondition(unknown.id == "OTHER.other")
        await cache.clear()
        let check3 = await cache.snapshot().isEmpty
        precondition(check3)
        try await persistence(samples[0])
        print("Qinglong proxy tests passed: route selection, no fallback, authentication identity, concurrent auth, uncertain writes, safe grouping/logging, persistence and clear.")
    }

    private static func persistence(_ sample: QinglongRequestSample) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("timings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = QinglongRequestTimingStore(fileURL: file)
        for _ in 0...QinglongRequestTimingStore.capacity { store.record(sample) }
        let check4 = await store.snapshot().count == QinglongRequestTimingStore.capacity
        precondition(check4)
        try await Task.sleep(nanoseconds: 400_000_000)
        let loaded = QinglongRequestTimingStore(fileURL: file)
        let check5 = await loaded.snapshot().count == QinglongRequestTimingStore.capacity
        precondition(check5)
        store.record(sample)
        await store.clear()
        try await Task.sleep(nanoseconds: 400_000_000)
        let empty = QinglongRequestTimingStore(fileURL: file)
        let check6 = await empty.snapshot().isEmpty
        precondition(check6, "Pending saves must not resurrect cleared statistics")
    }
}
