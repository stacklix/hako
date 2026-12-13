import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class UserAgentEcho: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Data((request.value(forHTTPHeaderField: "User-Agent") ?? "absent").utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private actor UserAgentProxy: FRPHTTPAccess {
    let id = UUID()
    func prepareConnection() -> UUID { id }
    func connectionID() -> UUID { id }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) -> (Data, URLResponse) {
        precondition(connectionID == id)
        return (Data((request.value(forHTTPHeaderField: "User-Agent") ?? "absent").utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
@main struct HTTPUserAgentTests {
    static func main() async throws {
        let name = "hako.user-agent.tests." + UUID().uuidString
        let isolated = UserDefaults(suiteName: name)!
        defer { isolated.removePersistentDomain(forName: name) }
        var request = URLRequest(url: URL(string: "https://EXAMPLE.invalid:8443/test")!)
        request.httpMethod = "POST"; request.httpBody = Data("body".utf8)
        request.setValue("credential", forHTTPHeaderField: "Authorization")
        precondition(HakoHTTPUserAgent.applying(to: request, defaults: isolated).value(forHTTPHeaderField: "User-Agent") == nil)
        try HakoHTTPUserAgent.save([.init(domain: " Example.Invalid ", userAgent: "  Domain/1.0 (iOS)  ")], defaults: isolated)
        let prepared = HakoHTTPUserAgent.applying(to: request, defaults: isolated)
        precondition(prepared.value(forHTTPHeaderField: "User-Agent") == "Domain/1.0 (iOS)")
        precondition(prepared.httpMethod == request.httpMethod && prepared.httpBody == request.httpBody && prepared.url == request.url)
        precondition(prepared.value(forHTTPHeaderField: "Authorization") == "credential" && request.value(forHTTPHeaderField: "User-Agent") == nil)
        for host in ["other.invalid", "sub.example.invalid", "example.invalid.attacker.test"] {
            var other = request; other.url = URL(string: "https://" + host)!
            precondition(HakoHTTPUserAgent.applying(to: other, defaults: isolated).value(forHTTPHeaderField: "User-Agent") == nil)
        }
        var child = request; child.setValue("Mozilla/5.0", forHTTPHeaderField: "uSeR-aGeNt")
        precondition(HakoHTTPUserAgent.applying(to: child, defaults: isolated).value(forHTTPHeaderField: "User-Agent") == "Mozilla/5.0")
        for value in ["Hako\r\nX-Injected: yes", "Hako\tUA", "Hako\u{7f}", "中文", String(repeating: "x", count: 2049), " "] {
            do { try HakoHTTPUserAgent.save([.init(domain: "example.invalid", userAgent: value)], defaults: isolated); preconditionFailure("Invalid UA accepted") } catch { }
            let saved = try HakoHTTPUserAgent.load(defaults: isolated)
            precondition(saved.first?.userAgent == "Domain/1.0 (iOS)")
        }
        for domain in ["https://example.invalid", "example.invalid:443", "example.invalid/path", "bad..invalid",
                       "*", "*.", "*example.invalid", "api.*.invalid", "*.*.invalid", "*.example.invalid:443"] {
            do { _ = try HakoHTTPUserAgent.normalizedDomain(domain); preconditionFailure("Invalid domain accepted") } catch { }
        }
        do {
            try HakoHTTPUserAgent.save([.init(domain: "EXAMPLE.invalid", userAgent: "A"), .init(domain: "example.invalid", userAgent: "B")], defaults: isolated)
            preconditionFailure("Duplicate domain accepted")
        } catch { }
        let template = "Hako/{app_version} (iOS)"
        try wildcardMatching(defaults: isolated, template: template)
        try HakoHTTPUserAgent.save([.init(domain: "example.invalid", userAgent: template)], defaults: isolated)
        let savedTemplate = try HakoHTTPUserAgent.load(defaults: isolated)
        precondition(savedTemplate.first?.userAgent == template)
        for version in ["0.13.43", "1.0.0"] {
            precondition(HakoHTTPUserAgent.applying(to: request, defaults: isolated, appVersion: version).value(forHTTPHeaderField: "User-Agent") == "Hako/\(version) (iOS)")
            precondition(HakoHTTPUserAgent.value(for: request.url, defaults: isolated, appVersion: version) == "Hako/\(version) (iOS)")
        }
        precondition(HakoHTTPUserAgent.expanded("{app_version}/{app_version}", appVersion: "1.2.3") == "1.2.3/1.2.3")
        var childTemplate = child; childTemplate.setValue("Child/{app_version}", forHTTPHeaderField: "User-Agent")
        precondition(HakoHTTPUserAgent.applying(to: childTemplate, defaults: isolated, appVersion: "9.8.7").value(forHTTPHeaderField: "User-Agent") == "Child/9.8.7")
        try HakoHTTPUserAgent.save([], defaults: isolated)
        precondition(isolated.object(forKey: HakoHTTPUserAgent.storageKey) == nil)
        let shared = HakoHTTPUserAgent.defaults, original = HakoHTTPUserAgent.defaults.object(forKey: HakoHTTPUserAgent.storageKey)
        defer {
            if let original { shared.set(original, forKey: HakoHTTPUserAgent.storageKey) }
            else { shared.removeObject(forKey: HakoHTTPUserAgent.storageKey) }
        }
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [UserAgentEcho.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let proxy = UserAgentProxy(), route = FRPHTTPRoute(access: proxy, id: proxy.id)
        var subdomainRequest = request
        subdomainRequest.url = URL(string: "https://api.example.invalid/test")
        for (domain, value, routedRequest) in [
            ("example.invalid", "Domain-A/1.0", request),
            ("example.invalid", template, request),
            ("*.example.invalid", template, subdomainRequest),
        ] {
            let expected = HakoHTTPUserAgent.expanded(value)
            try HakoHTTPUserAgent.save([.init(domain: domain, userAgent: value)])
            let (data, _) = try await HTTPTransport.data(for: routedRequest, using: session, logBody: false, marketUsage: nil, marketGate: nil)
            precondition(String(decoding: data, as: UTF8.self) == expected)
            let (proxied, _) = try await route.data(for: routedRequest, secrets: [])
            precondition(String(decoding: proxied, as: UTF8.self) == expected)
            let (uploaded, _) = try await HTTPTransport.routedData(for: routedRequest) { prepared in
                precondition(prepared.httpBody == Data("body".utf8))
                return (Data((prepared.value(forHTTPHeaderField: "User-Agent") ?? "absent").utf8), HTTPURLResponse(url: prepared.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            precondition(String(decoding: uploaded, as: UTF8.self) == expected)
            var childRequest = child
            childRequest.url = routedRequest.url
            let (explicit, _) = try await HTTPTransport.data(for: childRequest, using: session, logBody: false, marketUsage: nil, marketGate: nil)
            precondition(String(decoding: explicit, as: UTF8.self) == "Mozilla/5.0")
        }
        try HakoHTTPUserAgent.save([])
        precondition(HakoHTTPUserAgent.applying(to: request).value(forHTTPHeaderField: "User-Agent") == nil)
        print("HTTP User-Agent: exact and wildcard matching, precedence, defaults, live changes and direct/proxy/upload dispatch passed")
    }

    static func wildcardMatching(defaults: UserDefaults, template: String) throws {
        let rules: [HakoHTTPUserAgent.Rule] = [
            .init(domain: " *.EXAMPLE.Invalid ", userAgent: template),
            .init(domain: "*.dev.example.invalid", userAgent: "Dev/1.0"),
            .init(domain: "api.dev.example.invalid", userAgent: "API/1.0"),
        ]
        try HakoHTTPUserAgent.save(rules, defaults: defaults)
        let saved = try HakoHTTPUserAgent.load(defaults: defaults)
        precondition(saved.contains(.init(domain: "*.example.invalid", userAgent: template)))
        do {
            try HakoHTTPUserAgent.save(rules + [.init(domain: "*.example.invalid", userAgent: "Duplicate")], defaults: defaults)
            preconditionFailure("Duplicate wildcard accepted")
        } catch HakoHTTPUserAgent.InvalidValue.duplicate { }

        let cases: [(authority: String, expected: String?)] = [
            ("CDN.example.invalid:8443", "Hako/1.2.3 (iOS)"),
            ("dev.example.invalid", "Hako/1.2.3 (iOS)"),
            ("cdn.deep.dev.example.invalid", "Dev/1.0"),
            ("api.dev.example.invalid", "API/1.0"),
            ("example.invalid", nil),
            ("otherexample.invalid", nil),
            ("api.example.invalid.attacker.test", nil),
        ]
        for (authority, expected) in cases {
            let url = URL(string: "https://" + authority)!
            precondition(HakoHTTPUserAgent.value(for: url, defaults: defaults, appVersion: "1.2.3") == expected)
        }
    }
}
