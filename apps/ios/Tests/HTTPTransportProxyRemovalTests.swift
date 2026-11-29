import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class UnexpectedNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { preconditionFailure("Removed proxy request reached the network") }
    override func stopLoading() {}
}

@main struct HTTPTransportProxyRemovalTests {
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UnexpectedNetwork.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for method in ["GET", "POST", "PUT", "DELETE"] {
            var request = URLRequest(url: URL(string: "https://example.invalid/private")!)
            request.httpMethod = method
            request.setValue("192.168.0.2:5700", forHTTPHeaderField: "X-Proxy")
            do { _ = try await HTTPTransport.data(for: request, using: session); fatalError("Removed proxy request sent") }
            catch HTTPTransport.TransportFailure.removedProxy {}
            do { _ = try await HTTPTransport.download(for: request, using: session, source: .hako); fatalError("Removed proxy download sent") }
            catch HTTPTransport.TransportFailure.removedProxy {}
        }
        print("Removed Sora HTTP proxy headers rejected before any read, mutation or download reaches the network")
    }
}
