import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct WorkshopBrowserResponse: Decodable {
    struct Browser: Decodable, Identifiable {
        struct Usage: Decodable {
            let lastUsed: Int64
            let browser: String
            let operatingSystem: String
        }
        let id: String
        let origin: String
        let created: Int64
        let usage: Usage?
    }
    let browsers: [Browser]?
    let code: String?
}

struct WorkshopConnectionProfile: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString.lowercased()
    var name = ""
    var routeInstanceID: String?
    // Local registration ownership is stable across public application-ID changes.
    var routeOwner: String { "code-workshop:" + id }
    var routeIdentity: HakoRouteIdentity {
        HakoRouteIdentity(application: .init(id: "code", name: "代码工坊"),
            service: .init(id: "api", name: "工坊 API"), instance: .init(id: routeInstanceID ?? "", name: name.isEmpty ? "执行电脑" : name))
    }
    func routeDefinitions() throws -> [HakoRouteApplication] { [try routeIdentity.definition(iconAsset: "CodeWorkshopIcon")] }
    var localAddress = ""
    var publicEnabled = false
    var computerID = ""
    var legacyComputerID: String?

    func request(path: [String], local: Bool) throws -> URLRequest {
        var url = try baseURL(local: local)
        for component in path { url.appendPathComponent(component) }
        var request = URLRequest(url: url)
        try HakoRouteTokens.apply(to: &request, identity: routeIdentity, enabled: !local)
        if !computerID.isEmpty { request.setValue(computerID, forHTTPHeaderField: "X-Workshop-Computer-Id") }
        return request
    }

    func baseURL(local: Bool) throws -> URL {
        if !local { return try HakoRouteTokens.publicURL() }
        let text = localAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var value = URLComponents(string: text), let scheme = value.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = value.host, !host.isEmpty,
              value.user == nil, value.password == nil, value.query == nil, value.fragment == nil,
              !value.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              local || scheme == "https" else { throw URLError(.badURL) }
        value.scheme = scheme
        while value.path.hasSuffix("/") { value.path.removeLast() }
        guard let url = value.url else { throw URLError(.badURL) }
        return url
    }
    func selectedLocal(trusted: Bool) throws -> Bool {
        if trusted, !localAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { _ = try baseURL(local: true); return true }
        if publicEnabled { _ = try baseURL(local: false); return false }
        throw URLError(.notConnectedToInternet)
    }
    func normalized() throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.routeInstanceID = routeInstanceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        value.localAddress = localAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 128,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw URLError(.badURL) }
        if !value.localAddress.isEmpty { value.localAddress = try baseURL(local: true).absoluteString }
        guard !value.localAddress.isEmpty || publicEnabled else { throw URLError(.badURL) }
        if value.name.isEmpty {
            value.name = (try? baseURL(local: !value.localAddress.isEmpty))?.host ?? "执行电脑"
        }
        return value
    }
}

enum WorkshopNetworkConfiguration {
    static func transportLabel(profile: WorkshopConnectionProfile, local: Bool, publicConnection: HakoPublicConnection?) throws -> String {
        let url: URL
        let title: String
        if local {
            url = try profile.baseURL(local: true); title = "内网直连"
        } else {
            guard let publicConnection, let selectedURL = URL(string: publicConnection.address) else { throw HakoPublicConnectionError.missing }
            url = selectedURL; title = publicConnection.name
        }
        return HakoPublicConnection.connectionLabel(name: title, address: url.absoluteString)
    }
    static func routeTokenMaterial(profiles: [WorkshopConnectionProfile], readToken: (String) throws -> String) -> Data {
        let ids = Set(profiles.filter(\.publicEnabled).compactMap { (try? $0.routeIdentity.validated())?.appID }).sorted()
        let values = ids.map { $0 + "\u{0}" + ((try? readToken($0)) ?? "") }
        return Data(values.joined(separator: "\u{0}").utf8)
    }
    struct Route: Equatable {
        let profiles: [WorkshopConnectionProfile]
        let trusted: Bool
        var publicAddress: String? = nil
    }

    static func handshakeFailureMessage(status: Int?, local: Bool) -> String? {
        guard let status, status == 401 || status == 403 else { return nil }
        if local {
            return "内网地址返回 HTTP \(status)，请检查工坊配对、电脑地址和两端时间。"
        }
        return "工坊外网认证未通过，请核对工坊配对、App ID 和公网路由 Token。"
    }

    static func connectionFailureMessage(_ error: Error) -> String {
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else { return error.localizedDescription }
        let message: String
        switch URLError.Code(rawValue: failure.code) {
        case .timedOut:
            message = "连接超时，未收到电脑的代码工坊握手响应。请检查手机与电脑是否互通，以及防火墙是否允许该端口。"
        case .cannotConnectToHost:
            message = "无法连接此端口，请确认电脑上的 Agent 已开启局域网服务。"
        case .notConnectedToInternet, .dataNotAllowed:
            message = "当前网络不可用，请检查 Wi-Fi 及系统设置中 Hako 的局域网权限。"
        case .networkConnectionLost:
            message = "与电脑的连接中断，请重试测试连接。"
        case .appTransportSecurityRequiresSecureConnection:
            message = "系统阻止了局域网明文连接，请检查应用的网络安全配置。"
        default:
            message = error.localizedDescription
        }
        return message + "（\(failure.domain) \(failure.code)）"
    }
    enum ConnectionError: LocalizedError {
        case wrongComputer
        var errorDescription: String? { "局域网地址对应的电脑与所选执行电脑不一致，请检查该电脑的地址配置。" }
    }
    static func requireComputer(_ hello: Data, agentID: String) throws {
        struct Welcome: Decodable { let computerId: String }
        guard try JSONDecoder().decode(Welcome.self, from: hello).computerId == agentID else {
            throw ConnectionError.wrongComputer
        }
    }
    static func endpoints(addresses: [String], port: Int) -> [LocalNetworkEndpoint] {
        var seen = Set<String>()
        return addresses.compactMap { address in
            guard seen.insert(address).inserted else { return nil }
            return LocalNetworkEndpoint(ip: address, port: port)
        }
    }
}
