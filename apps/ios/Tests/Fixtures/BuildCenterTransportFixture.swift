import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HTTPTransport {
    static let shared = URLSession.shared
    static func data(for request: URLRequest, using session: URLSession = .shared, secrets: [String] = []) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}
