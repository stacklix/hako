import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Use the production address vault; only its private persistence is replaced.
enum HakoRouteTokens {
    nonisolated(unsafe) static var publicData: Data?
    static let publicConnections = HakoPublicConnectionVault(read: { publicData }, save: { publicData = $0 })
    static func publicURL() throws -> URL { try publicConnections.currentURL() }
}

enum HTTPTransport {
    static let shared = URLSession.shared
    nonisolated(unsafe) static var beforeRequest: (@Sendable (URLRequest) async throws -> Void)?
    static func data(for request: URLRequest, using session: URLSession = .shared, secrets: [String] = []) async throws -> (Data, URLResponse) {
        try await beforeRequest?(request)
        return try await session.data(for: request)
    }
}
