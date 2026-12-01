import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

actor ConnectionFRPStub: FRPHTTPAccess {
    private var current = UUID()
    private(set) var requests: [URLRequest] = []
    private(set) var preparations = 0
    private var unavailable = false
    private var rotateAfterResponse = false
    private var failRequest: (@Sendable (URLRequest) -> Bool)?
    private var disconnectResponse: (@Sendable (URLRequest) -> Bool)?
    private var disconnected = false
    private let respond: @Sendable (URLRequest) throws -> (Data, URLResponse)

    init(respond: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) { self.respond = respond }
    func prepareConnection() throws -> UUID {
        preparations += 1
        guard !unavailable else { throw FRPHTTPUnavailable(message: "Test proxy unavailable before dispatch") }
        return current
    }
    func connectionID() throws -> UUID {
        guard !disconnected else { throw FRPHTTPUnavailable(message: "Test proxy disconnected") }
        return current
    }
    func rotate() { current = UUID() }
    func setUnavailable(_ value: Bool) { unavailable = value }
    func rotateAfterNextResponse() { rotateAfterResponse = true }
    func failRequests(matching predicate: @escaping @Sendable (URLRequest) -> Bool) { failRequest = predicate }
    func disconnectAfterResponses(matching predicate: @escaping @Sendable (URLRequest) -> Bool) { disconnectResponse = predicate }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) throws -> (Data, URLResponse) {
        guard connectionID == current else { throw FRPHTTPUnavailable(message: "Test proxy session changed before dispatch") }
        requests.append(request)
        if failRequest?(request) == true { throw URLError(.networkConnectionLost) }
        let response = try respond(request)
        if rotateAfterResponse { rotateAfterResponse = false; current = UUID() }
        if disconnectResponse?(request) == true { disconnected = true }
        return response
    }
}
