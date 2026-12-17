import Foundation
import CryptoKit

final class WorkshopNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// A grant belongs to one Kage instance. The share extension uses the same
/// device-only Keychain group, never the connection backup or its routing token.
@MainActor final class WorkshopCipher {
    private let key: SymmetricKey
    private let nonce: String
    private var stream: String?
    private var incoming: UInt64 = 0
    private var outgoing: UInt64 = 0

    private static func account(_ id: String) -> String { "workshop-pair:" + id }
    static func paired(_ id: String) -> Bool {
        !id.isEmpty && (try? HakoShareKeychain.load(Data.self, account: account(id)))?.count == 32
    }
    static func forget(_ id: String) throws { try HakoShareKeychain.remove(account: account(id)) }
    static func pairingKey(_ input: String) throws -> Data {
        let code = input.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard code.utf8.count == 8, code.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw HakoShareError("请输入 8 位大写字母和数字组成的工坊手机配对码，如 ABCD-1234。")
        }
        return Data(SHA256.hash(data: Data(("hako-workshop-v1:" + code).utf8)))
    }

    private init(_ data: Data) {
        key = SymmetricKey(data: data)
        nonce = "\(Int64(Date().timeIntervalSince1970 * 1000)).\(UUID().uuidString)"
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    private func mac(_ message: String) -> String {
        Self.hex(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key))
    }

    @discardableResult static func sign(_ request: inout URLRequest, method: String, path: String,
                                        computerID: String, digest: String = "", pairingKey: Data? = nil) throws -> WorkshopCipher {
        guard let material = try pairingKey ?? HakoShareKeychain.load(Data.self, account: account(computerID)), material.count == 32 else {
            throw HakoShareError("请先在工坊连接设置中使用 Kage 的工坊手机配对码完成配对。")
        }
        let cipher = WorkshopCipher(material)
        let message = ["workshop-v1", cipher.nonce, method, path, computerID, digest, ""].joined(separator: "\n")
        request.httpMethod = method
        if !computerID.isEmpty { request.setValue(computerID, forHTTPHeaderField: "X-Workshop-Computer-Id") }
        request.setValue(cipher.nonce + "." + cipher.mac(message), forHTTPHeaderField: "X-Workshop-Auth")
        return cipher
    }

    static let callPath = ["workshop", "v1", "call"]

    // Each POST has its own signed nonce. Direction and computer identity are
    // authenticated so responses cannot be exchanged between concurrent calls.
    static func post(_ data: Data, request base: URLRequest, computerID: String, session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        guard !computerID.isEmpty else { throw HakoShareError("请先配对执行电脑。") }
        guard data.count <= 17 * 1024 else { throw HakoShareError("工坊请求过大。") }
        var request = base
        let cipher = try sign(&request, method: "POST", path: "/" + callPath.joined(separator: "/"), computerID: computerID)
        let context = "hako-agent-lan-v1:workshop-call:" + cipher.nonce + ":" + computerID + ":"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        guard let body = try AES.GCM.seal(data, using: cipher.key, authenticating: Data((context + "client").utf8)).combined
        else { throw URLError(.badServerResponse) }
        request.httpBody = body
        let (bytes, response) = try await session.data(for: HakoHTTPUserAgent.applying(to: request))
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401, 403: throw HakoShareError("工坊认证失败，请检查电脑配对、连接凭据和两端时间。")
        case 404, 405: throw HakoShareError("电脑未提供工坊 HTTP 接口，请确认 Kage 已更新至 1.13.0 或更高版本，并检查反向代理路径。")
        default: throw URLError(.badServerResponse)
        }
        guard (28...65564).contains(bytes.count) else { throw URLError(.badServerResponse) }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: cipher.key,
                                authenticating: Data((context + "server").utf8))
    }

    func accept(_ data: Data, expected: String) throws -> String {
        struct Receipt: Decodable { let computerId: String; let grant: String; let proof: String }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        let id = receipt.computerId
        guard !id.isEmpty, expected.isEmpty || expected == id, receipt.proof == mac("paired\n" + nonce + "\n" + id + "\n" + receipt.grant) else {
            throw HakoShareError("无法验证工坊配对回执，请检查电脑身份。")
        }
        let encoded = Array(receipt.grant.utf8)
        guard encoded.count == 120, encoded.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            throw HakoShareError("工坊授权无效，请重新配对。")
        }
        var wrapped = Data()
        for index in stride(from: 0, to: encoded.count, by: 2) {
            guard let byte = UInt8(String(decoding: encoded[index..<(index + 2)], as: UTF8.self), radix: 16) else {
                throw HakoShareError("工坊授权无效，请重新配对。")
            }
            wrapped.append(byte)
        }
        let material = try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: key,
            authenticating: Data(("hako-agent-lan-v1:workshop-pair:" + nonce + ":" + id).utf8))
        guard material.count == 32 else { throw HakoShareError("工坊授权无效，请重新配对。") }
        try HakoShareKeychain.save(material, account: Self.account(id))
        return id
    }

    func encode(_ data: Data) throws -> Data {
        guard let stream else { throw URLError(.badServerResponse) }
        let aad = Data((stream + "client:\(outgoing)").utf8)
        guard let result = try AES.GCM.seal(data, using: key, authenticating: aad).combined else { throw URLError(.badServerResponse) }
        outgoing += 1
        return result
    }

    func decode(_ data: Data) throws -> Data {
        var bytes = data
        if stream == nil {
            guard data.count >= 44 else { throw URLError(.badServerResponse) }
            stream = "hako-agent-lan-v1:workshop:" + nonce + ":" + Self.hex(data.prefix(16)) + ":"
            bytes = Data(data.dropFirst(16))
        }
        guard let stream else { throw URLError(.badServerResponse) }
        let aad = Data((stream + "server:\(incoming)").utf8)
        let result = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: aad)
        incoming += 1
        return result
    }
}
