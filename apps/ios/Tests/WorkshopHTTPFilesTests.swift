import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class FilesProtocol: URLProtocol {
    nonisolated(unsafe) static var reply: (URLRequest) throws -> (Int, [String: String], Data) = { _ in (500, [:], Data()) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, data) = try Self.reply(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}

@main @MainActor struct WorkshopHTTPFilesTests {
    static func main() async throws {
        let grants = try JSONDecoder().decode(WorkshopBrowserResponse.self, from: Data("""
        {"browsers":[
          {"id":"one","origin":"https://web.example.test","created":1000,
           "usage":{"lastUsed":3000,"browser":"Edge","operatingSystem":"Windows"}},
          {"id":"two","origin":"https://web.example.test","created":2000,"usage":null}
        ]}
        """.utf8))
        precondition(grants.browsers?.map(\.id) == ["one", "two"])
        let recent = grants.browsers?.first?.usage
        precondition(recent?.lastUsed == 3000 && recent?.browser == "Edge" && recent?.operatingSystem == "Windows")
        precondition(grants.browsers?.last?.usage == nil)
        try RouteTokenFixture.install(publicAddress: "https://first.example.test/base")
        let profile = WorkshopConnectionProfile(routeInstanceID: "home", localAddress: "http://192.168.1.8:8005", publicEnabled: true, computerID: "PC")
        let id = "11111111-1111-4111-8111-111111111111"
        let path = ["workshop", "v1", "images", id]
        let local = try profile.request(path: path, local: true)
        precondition(local.url?.absoluteString == "http://192.168.1.8:8005/workshop/v1/images/" + id)
        precondition(local.value(forHTTPHeaderField: "X-App-Id") == nil && local.value(forHTTPHeaderField: "X-App-Token") == nil)
        let first = try profile.request(path: path, local: false)
        precondition(first.url?.absoluteString == "https://first.example.test/base/workshop/v1/images/" + id)
        precondition(first.value(forHTTPHeaderField: "X-App-Id") == "code-home" && first.value(forHTTPHeaderField: "X-App-Token") == "host-code-home")
        precondition(first.value(forHTTPHeaderField: "X-Workshop-Computer-Id") == "PC")
        try RouteTokenFixture.usePublicAddress("https://second.example.test/other")
        let changed = try profile.request(path: path, local: false)
        precondition(changed.url?.host == "second.example.test" && changed.url?.path.hasPrefix("/other/") == true,
                     "HTTP file requests must follow the current workshop public entry, including its path prefix")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FilesProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let html = Data("<h1>原型 👋</h1>".utf8)
        let digest = String(repeating: "a", count: 64)
        let request = try profile.request(path: ["workshop", "v1", "artifacts", id, "0123456789abcdef01234567"], local: false)
        FilesProtocol.reply = { incoming in
            precondition(incoming.httpMethod == "GET" && incoming.url == request.url)
            return (200, ["Content-Type": "text/html; charset=utf-8", "ETag": "\"" + digest + "\""], html)
        }
        let read = try await WorkshopHTTPFiles.artifact(request: request, cached: nil, local: false, using: session)
        precondition(read.0 == html && read.1 == digest)
        FilesProtocol.reply = { incoming in
            precondition(incoming.value(forHTTPHeaderField: "If-None-Match") == "\"" + digest + "\"")
            return (304, ["ETag": "\"" + digest + "\""], Data())
        }
        let cached = try await WorkshopHTTPFiles.artifact(request: request, cached: read, local: false, using: session)
        precondition(cached.0 == html && cached.1 == digest)
        for status in [302, 401, 404, 500] {
            FilesProtocol.reply = { _ in (status, [:], Data()) }
            do { _ = try await WorkshopHTTPFiles.artifact(request: request, cached: nil, local: false, using: session); preconditionFailure("Invalid HTTP status accepted") } catch { }
        }
        FilesProtocol.reply = { _ in (200, ["Content-Type": "text/html", "ETag": "invalid"], html) }
        do { _ = try await WorkshopHTTPFiles.artifact(request: request, cached: nil, local: false, using: session); preconditionFailure("Invalid artifact revision accepted") } catch { }
        FilesProtocol.reply = { _ in throw URLError(.cancelled) }
        do { _ = try await WorkshopHTTPFiles.artifact(request: request, cached: nil, local: false, using: session); preconditionFailure("Cancelled HTTP request succeeded") } catch { }
        print("PASS: HTTP files follow the workshop LAN/public route and token policy, entry changes, raw HTML, ETag reuse, errors and cancellation")
    }
}
