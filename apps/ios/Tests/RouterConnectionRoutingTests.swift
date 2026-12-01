import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension RouterTests {
    static func connectionRouting() async throws {
        for enabled: Bool? in [nil, true, false] {
            for hasPublic in [true, false] {
                for hasLocal in [true, false] {
                    for trusted in [true, false] {
                        for useProxy in [true, false] {
                            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
                            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
                            var connection = RouterConnection(address: hasPublic ? "https://router.example.com" : "", password: "admin",
                                localAddress: hasLocal ? "http://192.168.0.1" : nil,
                                headers: [.init(name: "X-App-Id", value: "public-only")],
                                localHeaders: [.init(name: "X-Service", value: "local-only")], localUsesProxy: useProxy, publicEnabled: enabled)
                            let effectivePublic = enabled ?? hasPublic
                            if effectivePublic && !hasPublic || !effectivePublic && !hasLocal && enabled != false || useProxy && !hasLocal {
                                expectFailure { _ = try connection.normalized() }; continue
                            }
                            let normalized = try connection.normalized()
                            let roundTrip = try JSONDecoder().decode(RouterConnection.self, from: JSONEncoder().encode(normalized))
                            precondition(roundTrip == normalized)
                            let proxy = ConnectionFRPStub { request in
                                var response = fixture(); response["stok"] = "proxy-token"
                                return (try JSONSerialization.data(withJSONObject: response),
                                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                            }
                            var directRequests: [URLRequest] = []
                            RouterMockProtocol.handle = { request in
                                directRequests.append(request)
                                var response = fixture(); response["stok"] = "direct-token"
                                return (200, try JSONSerialization.data(withJSONObject: response))
                            }
                            let expected: RouterRoute? = trusted && hasLocal ? .local : effectivePublic ? .internet : useProxy ? .frp : nil
                            let client = try RouterClient(connection: connection, session: session, frp: proxy, isLocal: { trusted })
                            if expected == nil {
                                do { _ = try await client.read(); fatalError("No available route must fail before dispatch") }
                                catch let error as RouterFailure { precondition(!error.outcomeUnknown) }
                            } else { _ = try await client.read() }
                            let proxied = await proxy.requests, preparations = await proxy.preparations
                            precondition(preparations == (expected == .frp ? 1 : 0))
                            precondition(proxied.count == (expected == .frp ? 2 : 0))
                            precondition(directRequests.count == (expected == .local || expected == .internet ? 2 : 0))
                            let route = await client.currentRoute(); precondition(route == expected)
                            for request in directRequests + proxied {
                                precondition(request.url?.host == (expected == .internet ? "router.example.com" : "192.168.0.1"))
                                precondition(request.value(forHTTPHeaderField: "X-App-Id") == (expected == .internet ? "public-only" : nil))
                                precondition(request.value(forHTTPHeaderField: "X-Service") == (expected == .internet ? nil : "local-only"))
                            }
                            // Disabling is persistent and does not remove any public credentials.
                            connection.publicEnabled = false
                            if hasLocal || !useProxy {
                                let saved = try connection.normalized()
                                precondition(saved.address == connection.address && saved.headers == connection.headers)
                            }
                        }
                    }
                }
            }
        }
        var dormant = RouterConnection(address: "unfinished:// address", password: "admin", localAddress: "http://192.168.0.1",
            headers: [.init(name: "unfinished:name", value: "retained")], publicEnabled: false)
        let saved = try dormant.normalized()
        precondition(saved.address == dormant.address && saved.headers == dormant.headers)
        dormant.publicEnabled = true; expectFailure { _ = try dormant.normalized() }
        dormant.publicEnabled = false
        dormant.localAddress = nil
        let disabled = try dormant.normalized()
        precondition(!disabled.hasEnabledEndpoint, "Public-only connection can be explicitly disabled without adding a LAN address")
        precondition(disabled.address == dormant.address && disabled.password == dormant.password && disabled.headers == dormant.headers)
        let restoredDisabled = try JSONDecoder().decode(RouterConnection.self, from: JSONEncoder().encode(disabled))
        precondition(restoredDisabled == disabled && !restoredDisabled.usesPublicConnection)
        try await proxySessionIsolation()
        try await tabScopedConnectionTests()
        print("Router route matrix, public disable preservation, proxy session isolation and single-dispatch writes passed")
    }

    private static func tabScopedConnectionTests() async throws {
        for publicEnabled in [true, false] {
            for trusted in [true, false] {
                for useProxy in [true, false] {
                    for local in [true, false] {
                        let connection = RouterConnection(address: "https://router.example.com", password: "admin",
                            localAddress: "http://192.168.0.1", headers: [.init(name: "X-App-Token", value: "public-only")],
                            localHeaders: [.init(name: "X-Service", value: "local-only")], localUsesProxy: useProxy, publicEnabled: publicEnabled)
                        let before = connection
                        if !local && !publicEnabled {
                            expectFailure { _ = try connection.forConnectionTest(local: false) }
                            continue
                        }
                        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [RouterMockProtocol.self]
                        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
                        var direct: [URLRequest] = []
                        RouterMockProtocol.handle = { request in
                            direct.append(request); var response = fixture(); response["stok"] = "tab-test"
                            return (200, try JSONSerialization.data(withJSONObject: response))
                        }
                        let proxy = ConnectionFRPStub { request in
                            var response = fixture(); response["stok"] = "proxy-tab-test"
                            return (try JSONSerialization.data(withJSONObject: response), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                        }
                        let candidate = try connection.forConnectionTest(local: local)
                        let client = try RouterClient(connection: candidate, session: session, frp: proxy, isLocal: { trusted })
                        let unavailable = local && !trusted && (publicEnabled || !useProxy)
                        if unavailable {
                            do { _ = try await client.read(); fatalError("Local tab must not test the public address") }
                            catch is RouterFailure { }
                        } else { _ = try await client.read() }
                        let proxied = await proxy.requests
                        precondition(direct.count + proxied.count == (unavailable ? 0 : 2))
                        precondition(proxied.count == (local && !trusted && !publicEnabled && useProxy ? 2 : 0))
                        for request in direct + proxied {
                            precondition(request.url?.host == (local ? "192.168.0.1" : "router.example.com"))
                            precondition(request.value(forHTTPHeaderField: "X-App-Token") == (local ? nil : "public-only"))
                            precondition(request.value(forHTTPHeaderField: "X-Service") == (local ? "local-only" : nil))
                        }
                        precondition(connection == before, "Tests must not mutate saved configuration")
                    }
                }
            }
        }
        var incomplete = RouterConnection(address: "unfinished", password: "admin", localAddress: "http://192.168.0.1", publicEnabled: true)
        _ = try incomplete.forConnectionTest(local: true)
        incomplete.address = "https://router.example.com"; incomplete.localAddress = "unfinished"
        _ = try incomplete.forConnectionTest(local: false)
        incomplete.localAddress = nil
        expectFailure { _ = try incomplete.forConnectionTest(local: true) }
        print("Router tab tests: fixed destination, scoped headers, proxy eligibility and independent draft validation passed")
    }

    private static func proxySessionIsolation() async throws {
        let proxy = ConnectionFRPStub { request in
            var response = fixture(); response["stok"] = "proxy-session"
            return (try JSONSerialization.data(withJSONObject: response),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let connection = RouterConnection(password: "admin", localAddress: "http://192.168.0.1", localUsesProxy: true)
        let client = try RouterClient(connection: connection, frp: proxy, isLocal: { false })
        _ = try await client.read()
        await proxy.rotate(); _ = try await client.read()
        var requests = await proxy.requests
        precondition(requests.count == 4, "A new proxy connection requires a fresh router login")
        await proxy.rotate(); await proxy.rotateAfterNextResponse()
        do { _ = try await client.read(); fatalError("Changed proxy connection accepted") } catch is CancellationError { }
        requests = await proxy.requests
        precondition(requests.count == 5, "Stop before API dispatch if the proxy changes after login")
        _ = try await client.read()
        await proxy.failRequests { request in
            guard let data = request.httpBody, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (body["system"] as? [String: Any])?["reboot"] != nil
        }
        let before = await proxy.requests.count
        do { try await client.reboot(); fatalError("Interrupted write accepted") }
        catch let failure as RouterFailure { precondition(failure.outcomeUnknown) }
        let after = await proxy.requests.count
        precondition(after == before + 2, "One prerequisite read and one write; no replay")
        await proxy.setUnavailable(true)
        do { _ = try await client.read(); fatalError("Unavailable proxy accepted") } catch is FRPHTTPUnavailable { }
        let afterFailure = await proxy.requests.count
        precondition(afterFailure == after, "Never send direct/public HTTP after a proxy preparation failure")
        await proxy.setUnavailable(false)
        await proxy.failRequests { _ in false }
        await proxy.disconnectAfterResponses { request in
            guard let data = request.httpBody, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (body["system"] as? [String: Any])?["reboot"] != nil
        }
        do { try await client.reboot(); fatalError("Lost post-send identity accepted") }
        catch let failure as RouterFailure { precondition(failure.outcomeUnknown, "Post-send disconnect must not be described as unsent") }
    }
}
