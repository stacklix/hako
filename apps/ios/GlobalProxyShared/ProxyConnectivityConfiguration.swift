import Foundation

// Kept separately from the client list: all protocols share this user supplied
// destination, and adding a check does not rewrite existing client credentials.
struct ProxyConnectivityAddress: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var address = ""

    func destination() throws -> URL {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ProxyFailure("请填写 HTTPS 检测地址。") }
        guard text.utf8.count <= 4096, !text.contains(where: { $0.isWhitespace || $0.isNewline }),
              var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.url != nil else {
            throw ProxyFailure("请填写完整的 HTTPS 检测地址，不包含用户名、密码或片段。")
        }
        parts.scheme = "https"; parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard let url = parts.url else { throw ProxyFailure("HTTPS 检测地址无效。") }
        return url
    }

    func validated() throws -> Self {
        _ = try destination()
        return Self(id: id, address: address.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @discardableResult
    static func validateResponse(status: Int, url: URL?, destination: URL) throws -> Int {
        guard let url, let actual = try? Self(address: url.absoluteString).destination(),
              let expected = try? Self(address: destination.absoluteString).destination(), actual == expected else {
            throw ProxyFailure("HTTPS 检测响应地址不匹配。")
        }
        // Connectivity is established by a valid HTTPS response, irrespective
        // of the site's application-level status. Keep it for display only.
        return status
    }

    static let failureMessage = "代理 HTTPS 转发验证失败，请检查代理密码、服务端转发和检测地址。"
}

// Private app/provider message protocol; never written into saved client data.
struct ProxyConnectivityRequest: Codable {
    enum Action: String, Codable { case test, cancel }
    var action: Action
    var id: UUID
    var clientID: UUID?
    var address: String?
}

struct ProxyConnectivityReply: Codable {
    var status: Int?
    var error: String?
}

struct ProxyConnectivityConfiguration: Codable, Equatable {
    var addresses: [ProxyConnectivityAddress] = []

    func validated() throws -> Self {
        guard addresses.count <= 32, Set(addresses.map(\.id)).count == addresses.count else {
            throw ProxyFailure("检测地址最多 32 个，标识不能重复。")
        }
        let values = try addresses.map { try $0.validated() }
        guard Set(try values.map { try $0.destination().absoluteString }).count == values.count else {
            throw ProxyFailure("此检测地址已经添加。")
        }
        return Self(addresses: values)
    }
}
