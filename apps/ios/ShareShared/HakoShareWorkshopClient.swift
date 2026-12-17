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

/// Uses the same encrypted HTTP calls and verified image uploads as the app.
/// Mutating requests keep the share UUID, even when the acknowledgement is lost.
@MainActor
final class HakoShareWorkshopClient {
    let route: HakoShareRoute
    private let session: URLSession

    init(route: HakoShareRoute) {
        self.route = route
        session = HTTPTransport.makeSession(requestTimeout: 30, resourceTimeout: 120, delegate: WorkshopNoRedirect())
    }

    func close() { session.invalidateAndCancel() }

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

    private func call(_ method: String, _ parameters: [String: Any]) async throws -> Data {
        let id = UUID().uuidString
        let frame: [String: Any] = ["id": id, "method": method, "params": parameters]
        let body = try JSONSerialization.data(withJSONObject: frame)
        guard body.count <= 16 * 1024 else { throw HakoShareError("消息过长，请缩短补充说明。") }
        let request = try route.request(WorkshopCipher.callPath)
        let bytes: Data
        do { bytes = try await WorkshopCipher.post(body, request: request, computerID: route.computerID, session: session) }
        catch let error as URLError { throw HakoShareError(HakoShareConnectionFailure.message(error, route: route)) }
        guard let reply = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              reply["id"] as? String == id else { throw URLError(.badServerResponse) }
        if let failure = reply["error"] as? [String: Any] {
            throw HakoShareError(failure["message"] as? String ?? "工坊拒绝了本次请求。")
        }
        guard reply["kind"] as? String == "result", let result = reply["result"] else { throw URLError(.badServerResponse) }
        return try JSONSerialization.data(withJSONObject: result)
    }

    private func upload(_ image: HakoSharedImage) async throws {
        guard !image.data.isEmpty, image.data.count <= HakoShareInbox.maximumImageBytes else { throw HakoShareError("图片超过 2 MB。") }
        let id = image.id.uuidString.lowercased()
        let hash = SHA256.hash(data: image.data).map { String(format: "%02x", $0) }.joined()
        var request = try route.request(["workshop", "v1", "images", id])
        try WorkshopCipher.sign(&request, method: "PUT", path: "/workshop/v1/images/" + id, computerID: route.computerID, digest: hash)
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
