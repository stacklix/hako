import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HakoServerCompatibility {
    private static let invalidMetadata = "服务端返回的版本信息无效，请检查 Hako 服务端版本。"

    private struct Versions: Decodable {
        let serverVersion: String
        let minimumIosVersion: String?
    }

    struct Result: Sendable {
        let serverVersion: String?
        let warning: String?
    }

    static func check(origin: String) async throws -> Result {
        guard var components = URLComponents(string: origin),
              components.scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else { throw URLError(.badURL) }
        components.path = "/api/v1/version"
        guard let url = components.url else { throw URLError(.badURL) }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        let (data, response) = try await HTTPTransport.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 || status == 405 {
            return Result(serverVersion: nil, warning: "服务端未提供客户端最低版本信息，请确认服务器地址并升级 Hako 服务端。")
        }
        guard status == 200 else { throw URLError(.badServerResponse) }
        let iosVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return evaluate(data, iosVersion: iosVersion)
    }

    static func evaluate(_ data: Data, iosVersion: String) -> Result {
        guard let versions = try? JSONDecoder().decode(Versions.self, from: data),
              parse(versions.serverVersion) != nil else {
            return Result(serverVersion: nil, warning: invalidMetadata)
        }
        guard let minimumText = versions.minimumIosVersion, let minimumIOS = parse(minimumText) else {
            return Result(serverVersion: versions.serverVersion, warning: invalidMetadata)
        }
        guard let client = parse(iosVersion) else {
            return Result(serverVersion: versions.serverVersion, warning: "无法读取 Hako iOS 版本，请重新安装 Hako。")
        }
        let warning = client.lexicographicallyPrecedes(minimumIOS)
            ? "Hako iOS 当前为 \(iosVersion)，服务端要求最低版本 \(minimumText)。请升级 Hako iOS（仅提示，不影响继续使用）。" : nil
        return Result(serverVersion: versions.serverVersion, warning: warning)
    }

    private static func parse(_ version: String) -> [Int32]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return nil
        }
        let numbers = parts.compactMap { Int32($0) }
        return numbers.count == 3 ? numbers : nil
    }
}
