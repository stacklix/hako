import CryptoKit
import Foundation

/// Longbridge's simulated account signs the exact bytes sent to the quote API.
struct LongbridgeRequest {
    static let keys: Set<String> = ["longbridge.app-key", "longbridge.app-secret", "longbridge.access-token"]
    typealias Operation = LongbridgePrices.Operation
    enum Failure: LocalizedError {
        case configuration, missing, malformed, denied, limited
        var errorDescription: String? {
            switch self {
            case .configuration: "未配置有效的长桥大陆入口。"
            case .missing: "请在主应用设置的「金融 API Token」中填写长桥模拟账户凭据。"
            case .malformed: "长桥返回的行情不完整或与请求不匹配。"
            case .denied: "长桥拒绝了请求，请检查模拟账户凭据和行情权限。"
            case .limited: "长桥请求过于频繁，请稍后重试。"
            }
        }
    }

    let values: [String: String]
    func make(_ operation: Operation, body: [String: Any], now: Date = .now,
              endpoint: URL? = LongbridgeEndpoint.mainland) throws -> URLRequest {
        guard let endpoint else { throw Failure.configuration }
        guard let key = values["longbridge.app-key"], let secret = values["longbridge.app-secret"],
              let token = values["longbridge.access-token"], [key, secret, token].allSatisfy({
                  !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) }
              }) else { throw Failure.missing }
        let payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let timestamp = String(Int64(now.timeIntervalSince1970))
        let headers = "authorization;x-api-key;x-timestamp"
        func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
            bytes.map { String(format: "%02x", $0) }.joined()
        }
        let digest = hex(Insecure.SHA1.hash(data: payload))
        let canonical = "POST|\(operation.rawValue)||authorization:\(token)\nx-api-key:\(key)\nx-timestamp:\(timestamp)\n|\(headers)|\(digest)"
        let text = "HMAC-SHA256|" + hex(Insecure.SHA1.hash(data: Data(canonical.utf8)))
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(secret.utf8))))
        var request = URLRequest(url: endpoint.appendingPathComponent(operation.rawValue), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        request.setValue(timestamp, forHTTPHeaderField: "X-Timestamp")
        request.setValue("HMAC-SHA256 SignedHeaders=\(headers), Signature=\(signature)", forHTTPHeaderField: "X-Api-Signature")
        request.setValue("true", forHTTPHeaderField: "X-Papertrading")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }
}
