import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension QinglongTests {
    static func connectionRouting() async throws {
        for enabled: Bool? in [nil, true, false] {
            for hasPublic in [true, false] {
                for hasLocal in [true, false] {
                    for trusted in [true, false] {
                        for useProxy in [true, false] {
                            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [QinglongMockProtocol.self]
                            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
                            var connection = QinglongConnection(address: hasPublic ? "https://panel.example.com" : "", clientID: "demo", clientSecret: "sample",
                                headers: [.init(name: "X-App-Id", value: "public-only")], allowHTTP: true,
                                localAddress: hasLocal ? "http://192.168.0.2:5700" : nil,
                                localHeaders: [.init(name: "X-Service", value: "local-only")], localUsesProxy: useProxy, publicEnabled: enabled)
                            let effectivePublic = enabled ?? hasPublic
                            if effectivePublic && !hasPublic || !effectivePublic && !hasLocal || useProxy && !hasLocal {
                                do { _ = try connection.normalized(); fatalError("Invalid route configuration accepted") } catch is QinglongFailure { }
                                continue
                            }
                            let normalized = try connection.normalized()
                            let restored = try JSONDecoder().decode(QinglongConnection.self, from: JSONEncoder().encode(normalized))
                            precondition(restored == normalized)
                            let proxy = ConnectionFRPStub { request in
                                (Data(routingResponse(request).utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                            }
                            var direct: [URLRequest] = []
                            QinglongMockProtocol.respond { request in direct.append(request); return (200, routingResponse(request)) }
                            let expected = trusted && hasLocal ? "local" : effectivePublic ? "public" : useProxy ? "proxy" : "none"
                            let client = try QinglongClient(connection: connection, session: session, frp: proxy, isLocal: { trusted })
                            if expected == "none" {
                                do { _ = try await client.call(["envs"]); fatalError("No available route must fail before dispatch") }
                                catch let error as QinglongFailure { precondition(!error.outcomeUnknown) }
                            } else { _ = try await client.call(["envs"]) }
                            let proxied = await proxy.requests, preparations = await proxy.preparations
                            precondition(preparations == (expected == "proxy" ? 1 : 0))
                            precondition(proxied.count == (expected == "proxy" ? 2 : 0))
                            precondition(direct.count == (expected == "local" || expected == "public" ? 2 : 0))
                            for request in direct + proxied {
                                precondition(request.url?.host == (expected == "public" ? "panel.example.com" : "192.168.0.2"))
                                precondition(request.value(forHTTPHeaderField: "X-App-Id") == (expected == "public" ? "public-only" : nil))
                                precondition(request.value(forHTTPHeaderField: "X-Service") == (expected == "public" ? nil : "local-only"))
                            }
                            connection.publicEnabled = false
                            if hasLocal {
                                let saved = try connection.normalized()
                                precondition(saved.address == connection.address && saved.headers == connection.headers)
                            }
                        }
                    }
                }
            }
        }
        var dormant = QinglongConnection(address: "unfinished:// address", clientID: "demo", clientSecret: "sample",
            headers: [.init(name: "unfinished:name", value: "retained")], allowHTTP: true,
            localAddress: "http://192.168.0.2:5700", publicEnabled: false)
        let saved = try dormant.normalized()
        precondition(saved.address == dormant.address && saved.headers == dormant.headers)
        dormant.publicEnabled = true
        do { _ = try dormant.normalized(); fatalError("Invalid enabled public address accepted") } catch is QinglongFailure { }
        try await proxySessionIsolation()
        try await tabScopedConnectionTests()
        print("Qinglong route matrix, public disable preservation, proxy token isolation and single-dispatch writes passed")
    }

    private static func tabScopedConnectionTests() async throws {
        for publicEnabled in [true, false] {
            for trusted in [true, false] {
                for useProxy in [true, false] {
                    for local in [true, false] {
                        let connection = QinglongConnection(address: "https://panel.example.com", clientID: "demo", clientSecret: "sample",
                            headers: [.init(name: "X-App-Token", value: "public-only")], allowHTTP: true,
                            localAddress: "http://192.168.0.2:5700", localHeaders: [.init(name: "X-Service", value: "local-only")],
                            localUsesProxy: useProxy, publicEnabled: publicEnabled)
                        let before = connection
                        if !local && !publicEnabled {
                            do { _ = try connection.forConnectionTest(local: false); fatalError("Disabled public test accepted") } catch is QinglongFailure { }
                            continue
                        }
                        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [QinglongMockProtocol.self]
                        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
                        var direct: [URLRequest] = []
                        QinglongMockProtocol.respond { request in direct.append(request); return (200, routingResponse(request)) }
                        let proxy = ConnectionFRPStub { request in
                            (Data(routingResponse(request).utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                        }
                        let candidate = try connection.forConnectionTest(local: local)
                        let client = try QinglongClient(connection: candidate, session: session, frp: proxy, isLocal: { trusted })
                        let unavailable = local && !trusted && (publicEnabled || !useProxy)
                        if unavailable {
                            do { try await client.testConnection(); fatalError("Local tab must not test the public address") } catch is QinglongFailure { }
                        } else { try await client.testConnection() }
                        let proxied = await proxy.requests
                        precondition(direct.count + proxied.count == (unavailable ? 0 : 1))
                        precondition(proxied.count == (local && !trusted && !publicEnabled && useProxy ? 1 : 0))
                        for request in direct + proxied {
                            precondition(request.url?.host == (local ? "192.168.0.2" : "panel.example.com"))
                            precondition(request.value(forHTTPHeaderField: "X-App-Token") == (local ? nil : "public-only"))
                            precondition(request.value(forHTTPHeaderField: "X-Service") == (local ? "local-only" : nil))
                        }
                        precondition(connection == before)
                    }
                }
            }
        }
        var incomplete = QinglongConnection(address: "unfinished", clientID: "demo", clientSecret: "sample", allowHTTP: true,
            localAddress: "http://192.168.0.2:5700", publicEnabled: true)
        _ = try incomplete.forConnectionTest(local: true)
        incomplete.address = "https://panel.example.com"; incomplete.localAddress = "unfinished"
        _ = try incomplete.forConnectionTest(local: false)
        incomplete.localAddress = nil
        do { _ = try incomplete.forConnectionTest(local: true); fatalError("Missing local test address accepted") } catch is QinglongFailure { }
        print("Qinglong tab tests: fixed destination, scoped headers, proxy eligibility and independent draft validation passed")
    }

    private static func routingResponse(_ request: URLRequest) -> String {
        request.url!.path.hasSuffix("auth/token")
            ? "{\"code\":200,\"data\":{\"token\":\"proxy-token\",\"expiration\":9999999999}}"
            : "{\"code\":200,\"data\":[]}"
    }
    private static func proxySessionIsolation() async throws {
        let proxy = ConnectionFRPStub { request in
            (Data(routingResponse(request).utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let connection = QinglongConnection(clientID: "demo", clientSecret: "sample", allowHTTP: true,
            localAddress: "http://192.168.0.2:5700", localUsesProxy: true)
        let client = try QinglongClient(connection: connection, frp: proxy, isLocal: { false })
        _ = try await client.call(["envs"])
        await proxy.rotate(); _ = try await client.call(["envs"])
        var requests = await proxy.requests
        precondition(requests.count == 4, "A new proxy connection requires a new application token")
        await proxy.rotate(); await proxy.rotateAfterNextResponse()
        do { _ = try await client.call(["envs"]); fatalError("Changed proxy connection accepted") } catch is CancellationError { }
        requests = await proxy.requests
        precondition(requests.count == 5, "Stop before API dispatch if the proxy changes after authentication")
        _ = try await client.call(["envs"])
        await proxy.failRequests { $0.httpMethod == "PUT" }
        let before = await proxy.requests.count
        do { _ = try await client.call(["envs"], method: "PUT", body: .array([])); fatalError("Interrupted write accepted") }
        catch let failure as QinglongFailure { precondition(failure.outcomeUnknown) }
        let after = await proxy.requests.count
        precondition(after == before + 1, "An interrupted write must never be replayed")
        await proxy.setUnavailable(true)
        do { _ = try await client.call(["envs"]); fatalError("Unavailable proxy accepted") } catch is FRPHTTPUnavailable { }
        let afterFailure = await proxy.requests.count
        precondition(afterFailure == after)
        await proxy.setUnavailable(false)
        await proxy.failRequests { _ in false }
        await proxy.disconnectAfterResponses { $0.httpMethod == "PUT" }
        do { _ = try await client.call(["envs"], method: "PUT", body: .array([])); fatalError("Lost post-send identity accepted") }
        catch let failure as QinglongFailure { precondition(failure.outcomeUnknown, "Post-send disconnect must not be described as unsent") }
    }
}
