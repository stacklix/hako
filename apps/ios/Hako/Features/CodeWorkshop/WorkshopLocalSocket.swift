import Foundation

@MainActor enum WorkshopLocalSocket {
    // LAN sockets follow the system HTTP/PAC policy, like the other child apps.
    private static let session = HTTPTransport.makeSession(requestTimeout: 8)

    @MainActor final class Calls {
        private var session: URLSession?

        deinit { session?.finishTasksAndInvalidate() }

        func renew() {
            // Keep other in-flight calls alive, especially unacknowledged writes.
            session?.finishTasksAndInvalidate()
            session = nil
        }

        func post(_ data: Data, profile: WorkshopConnectionProfile, local: Bool) async throws -> Data {
            let request = try profile.request(path: WorkshopCipher.callPath, local: local)
            let http = session ?? HTTPTransport.makeSession(requestTimeout: 15, resourceTimeout: 30, delegate: WorkshopNoRedirect())
            session = http
            return try await WorkshopCipher.post(data, request: request, computerID: profile.computerID, session: http)
        }
    }

    static func paired(_ id: String) -> Bool { WorkshopCipher.paired(id) }

    static func pair(_ profile: WorkshopConnectionProfile, local: Bool, code: String) async throws -> String {
        var request = try profile.request(path: ["workshop", "v1", "pair"], local: local)
        let cipher = try WorkshopCipher.sign(&request, method: "POST", path: "/workshop/v1/pair",
            computerID: profile.computerID, pairingKey: WorkshopCipher.pairingKey(code))
        let (data, response) = try await session.data(for: HakoHTTPUserAgent.applying(to: request))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw HakoShareError("工坊配对失败，请检查手机配对码是否有效、电脑地址和两端时间。")
        }
        return try cipher.accept(data, expected: profile.computerID)
    }

    static func open(_ profile: WorkshopConnectionProfile, local: Bool) async throws -> (any WorkshopSocketConnection, Data) {
        var request = try profile.request(path: ["workshop", "v1"], local: local)
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        guard let url = components.url else { throw URLError(.badURL) }
        request.url = url
        let cipher = try WorkshopCipher.sign(&request, method: "GET", path: "/workshop/v1", computerID: profile.computerID)
        let result = try await open(request, local: local, cipher: cipher)
        do {
            if !profile.computerID.isEmpty { try WorkshopNetworkConfiguration.requireComputer(result.1, agentID: profile.computerID) }
            return result
        } catch { result.0.closeWorkshop(); throw error }
    }

    private static func open(_ request: URLRequest, local: Bool, cipher: WorkshopCipher) async throws -> (any WorkshopSocketConnection, Data) {
        let socket = session.webSocketTask(with: HakoHTTPUserAgent.applying(to: request))
        let channel = PairedWorkshopSocket(socket: socket, cipher: cipher)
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
                let hello = try await channel.receiveWorkshopData()
                try Task.checkCancellation()
                stage = "protocol"
                try WorkshopSocketFrame.requireWelcome(hello)
                HakoLog.record(.codeWorkshop, "局域网连接握手成功", detail: "route=direct; proxyPolicy=system")
                return (channel, hello)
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

@MainActor private final class PairedWorkshopSocket: WorkshopSocketConnection {
    let socket: URLSessionWebSocketTask
    let cipher: WorkshopCipher
    init(socket: URLSessionWebSocketTask, cipher: WorkshopCipher) { self.socket = socket; self.cipher = cipher }
    var workshopUsable: Bool { socket.workshopUsable }
    var workshopCloseCode: Int? { socket.workshopCloseCode }
    func closeWorkshop() { socket.closeWorkshop() }
    func sendWorkshop(_ message: URLSessionWebSocketTask.Message) async throws {
        let bytes: Data
        switch message {
        case .data(let data): bytes = data
        case .string(let text): bytes = Data(text.utf8)
        @unknown default: throw URLError(.badServerResponse)
        }
        try await socket.send(.data(try cipher.encode(bytes)))
    }
    func receiveWorkshopData() async throws -> Data {
        guard case .data(let data) = try await socket.receive() else { throw URLError(.badServerResponse) }
        return try cipher.decode(data)
    }
}
