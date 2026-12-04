import Foundation

@MainActor enum WorkshopLocalSocket {
    // LAN sockets follow the system HTTP/PAC policy, like the other child apps.
    private static let session = HTTPTransport.makeSession(requestTimeout: 8)

    static func open(_ profile: WorkshopConnectionProfile, local: Bool) async throws -> (any WorkshopSocketConnection, Data) {
        var components = URLComponents(url: try profile.baseURL(local: local).appendingPathComponent("workshop/v1"), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        try HakoRouteTokens.apply(to: &request, identity: profile.routeIdentity, enabled: !local)
        let result = try await open(request, local: local)
        do {
            if !profile.computerID.isEmpty { try WorkshopNetworkConfiguration.requireComputer(result.1, agentID: profile.computerID) }
            return result
        } catch { result.0.closeWorkshop(); throw error }
    }

    static func open(_ endpoints: [LocalNetworkEndpoint], computerID: String) async throws -> (any WorkshopSocketConnection, Data) {
        var failure: Error = URLError(.cannotConnectToHost)
        for endpoint in endpoints {
            try Task.checkCancellation()
            do {
                let (connection, hello) = try await open(endpoint, path: "/workshop/v1")
                do { try WorkshopNetworkConfiguration.requireComputer(hello, agentID: computerID) }
                catch { connection.closeWorkshop(); throw error }
                return (connection, hello)
            } catch is CancellationError { throw CancellationError() }
            catch { failure = error }
        }
        throw failure
    }

    static func open(_ endpoint: LocalNetworkEndpoint, path: String, commandToken: String? = nil) async throws -> (any WorkshopSocketConnection, Data) {
        guard endpoint.isValid, let url = endpoint.url(scheme: "ws", path: path) else { throw CocoaError(.coderReadCorrupt) }
        var request = URLRequest(url: url)
        if let commandToken { request.setValue(commandToken, forHTTPHeaderField: "X-Hako-Command") }
        return try await open(request, local: true)
    }

    private static func open(_ request: URLRequest, local: Bool) async throws -> (any WorkshopSocketConnection, Data) {
        let socket = session.webSocketTask(with: request)
        let started = ContinuousClock.now
        var stage = "welcome"
        socket.resume()
        var timedOut = false
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            timedOut = true
            socket.closeWorkshop()
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                let hello = try await socket.receiveWorkshopData()
                try Task.checkCancellation()
                stage = "protocol"
                try WorkshopSocketFrame.requireWelcome(hello)
                HakoLog.record(.codeWorkshop, "局域网连接握手成功", detail: "route=direct; proxyPolicy=system")
                return (socket, hello)
            } catch {
                socket.closeWorkshop()
                let failure: Error = timedOut ? URLError(.timedOut) : error
                let elapsed = started.duration(to: .now).components
                let milliseconds = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
                let response = (socket.response as? HTTPURLResponse).map { String($0.statusCode) } ?? "none"
                let underlying = (failure as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
                HakoLog.record(.codeWorkshop, Task.isCancelled ? .warning : .error, "局域网连接握手失败",
                    detail: "stage=\(stage); route=direct; proxyPolicy=system; elapsedMs=\(milliseconds); http=\(response); error=\(WorkshopSocketDiagnostics.error(failure)); underlying=\(underlying.map { WorkshopSocketDiagnostics.error($0) } ?? "none")")
                if let message = WorkshopNetworkConfiguration.handshakeFailureMessage(
                    status: (socket.response as? HTTPURLResponse)?.statusCode, local: local) {
                    throw HakoError(message: message)
                }
                throw failure
            }
        } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
    }
}
