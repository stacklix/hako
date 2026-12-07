import Foundation
import CryptoKit

enum HakoShareWorkshopCache {
    // Bind cached metadata to the exact connection, including its credentials,
    // without writing credentials into the shared filesystem.
    private static func key(_ route: HakoShareRoute) -> String {
        let headers = route.headers.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        let data = try! JSONEncoder().encode([ [route.id, route.computerID, route.baseURL.absoluteString] ] + headers)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func load(_ route: HakoShareRoute) -> HakoShareWorkshopCatalog? {
        try? HakoShareInbox.shared().workshopCatalog(key: key(route))?.catalog
    }

    static func save(_ catalog: HakoShareWorkshopCatalog, route: HakoShareRoute, savedAt: Date = .now) throws {
        try HakoShareInbox.shared().saveWorkshopCatalog(.init(catalog: catalog, savedAt: savedAt), key: key(route))
    }
}

private final class HakoShareNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Uses the same workshop/1 socket RPC and verified HTTP image upload as the app.
/// Mutating requests keep the share UUID, even when the acknowledgement is lost.
@MainActor
final class HakoShareWorkshopClient {
    let route: HakoShareRoute
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?

    init(route: HakoShareRoute) {
        self.route = route
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration, delegate: HakoShareNoRedirect(), delegateQueue: nil)
    }

    func close() { socket?.cancel(with: .goingAway, reason: nil); socket = nil; session.invalidateAndCancel() }

    func catalog(cursor: String? = nil) async throws -> HakoShareWorkshopCatalog {
        var parameters: [String: Any] = [:]
        if let cursor { parameters["cursor"] = cursor }
        return try JSONDecoder().decode(HakoShareWorkshopCatalog.self, from: await call("applications.list", parameters))
    }

    func send(item: HakoShareItem, images: [HakoSharedImage], target: HakoShareWorkshopTarget,
              inbox: HakoShareInbox, progress: @escaping (String) -> Void) async throws -> HakoShareDelivery {
        guard item.imageIDs == images.map(\.id), images.count <= 3, target.routeID == route.id else {
            throw HakoShareError("消息图片或目标已变化，请重新选择会话。")
        }
        var delivery = try inbox.delivery(for: item.id) ?? HakoShareDelivery(state: .prepared, target: target)
        guard delivery.target == target else { throw HakoShareError("本次重试必须使用原会话，避免重复发送。") }
        if delivery.state == .sent { return delivery }
        for (index, image) in images.enumerated() {
            try Task.checkCancellation()
            progress("正在上传图片 \(index + 1)/\(images.count)…")
            try await upload(image)
        }
        progress(delivery.state == .unconfirmed ? "正在核对原消息…" : "正在发送到会话…")
        delivery.state = .submitting
        try inbox.saveDelivery(delivery, for: item.id)
        do {
            let data = try await call(target.method, target.parameters(item: item))
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard object?["id"] as? String == item.id.uuidString.lowercased() else { throw URLError(.badServerResponse) }
            if target.operationID != nil {
                delivery.threadID = target.threadID
                delivery.operationID = target.operationID
            } else {
                delivery.threadID = object?["threadId"] as? String
                delivery.operationID = object?["id"] as? String
                guard delivery.threadID?.isEmpty == false else { throw URLError(.badServerResponse) }
            }
            delivery.state = .sent; delivery.completedAt = .now
            try inbox.saveDelivery(delivery, for: item.id)
            return delivery
        } catch {
            delivery.state = .unconfirmed
            try? inbox.saveDelivery(delivery, for: item.id)
            throw HakoShareError("发送结果尚未确认，截图已保留。重试会使用原请求标识核对，避免重复发送。\n" + error.localizedDescription)
        }
    }

    private func connect() async throws -> URLSessionWebSocketTask {
        if let socket { return socket }
        var request = try route.request(["workshop", "v1"])
        guard var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        request.url = parts.url
        let socket = session.webSocketTask(with: HakoHTTPUserAgent.applying(to: request))
        socket.maximumMessageSize = 2_097_152
        socket.resume()
        do {
            let timeout = Task { try? await Task.sleep(for: .seconds(15)); if !Task.isCancelled { socket.cancel(with: .goingAway, reason: nil) } }
            defer { timeout.cancel() }
            let data = try await receive(socket)
            let hello = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard hello?["kind"] as? String == "welcome", hello?["protocol"] as? String == "hako.workshop/1",
                  route.computerID.isEmpty || hello?["computerId"] as? String == route.computerID else {
                throw HakoShareError("连接的电脑身份或工坊协议不匹配，请检查连接设置。")
            }
            self.socket = socket
            return socket
        } catch {
            let status = (socket.response as? HTTPURLResponse)?.statusCode
            socket.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { throw CancellationError() }
            throw HakoShareError(HakoShareConnectionFailure.message(error, route: route, status: status))
        }
    }

    private func call(_ method: String, _ parameters: [String: Any]) async throws -> Data {
        let socket = try await connect()
        let id = UUID().uuidString
        let frame: [String: Any] = ["id": id, "kind": "call", "computerId": route.computerID, "method": method, "params": parameters]
        let data = try JSONSerialization.data(withJSONObject: frame)
        guard data.count <= 16 * 1024 else { throw HakoShareError("消息过长，请缩短补充说明。") }
        let timeout = Task { try? await Task.sleep(for: .seconds(30)); if !Task.isCancelled { socket.cancel(with: .goingAway, reason: nil) } }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await socket.send(.string(String(decoding: data, as: UTF8.self)))
            while true {
                try Task.checkCancellation()
                let response = try await receive(socket)
                guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any] else { throw URLError(.badServerResponse) }
                guard object["id"] as? String == id else { continue }
                if let failure = object["error"] as? [String: Any] {
                    throw HakoShareError(failure["message"] as? String ?? "工坊拒绝了本次请求。")
                }
                guard let result = object["result"] else { throw URLError(.badServerResponse) }
                return try JSONSerialization.data(withJSONObject: result)
            }
        } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
    }

    private func receive(_ socket: URLSessionWebSocketTask) async throws -> Data {
        switch try await socket.receive() {
        case .data(let data): return data
        case .string(let text): return Data(text.utf8)
        @unknown default: throw URLError(.badServerResponse)
        }
    }

    private func upload(_ image: HakoSharedImage) async throws {
        guard !image.data.isEmpty, image.data.count <= HakoShareInbox.maximumImageBytes else { throw HakoShareError("图片超过 2 MB。") }
        let id = image.id.uuidString.lowercased()
        let hash = SHA256.hash(data: image.data).map { String(format: "%02x", $0) }.joined()
        var request = try route.request(["workshop", "v1", "images", id])
        request.httpMethod = "PUT"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(hash, forHTTPHeaderField: "X-Content-SHA256")
        let (data, response) = try await session.upload(for: HakoHTTPUserAgent.applying(to: request), from: image.data)
        struct Receipt: Decodable { let id: String; let total: Int; let sha256: String }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw HakoShareError("图片上传未成功，请检查电脑连接和工坊认证配置。")
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.id == id, receipt.total == image.data.count, receipt.sha256 == hash else { throw URLError(.badServerResponse) }
    }
}
