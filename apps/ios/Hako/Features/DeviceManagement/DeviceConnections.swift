import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct KageProfile: Codable, Equatable, Identifiable {
    var id = ""
    var name = ""
    var localAddress = ""
    var publicEnabled = false
    var grant = Data()
    var direct = true
    var paired: Bool { !id.isEmpty && grant.count == 64 }
    var networkLabel: String {
        if localAddress.isEmpty { return "公网" }
        return publicEnabled ? "内网 · 公网" : "内网"
    }
    var owner: String { "devices:" + id }
    var identity: HakoRouteIdentity {
        HakoRouteIdentity(application: .init(id: "device", name: "设备管理"),
                          service: .init(id: "api", name: "设备直连"),
                          instance: .init(id: id, name: name.isEmpty ? id : name),
                          usesAssignedInstanceID: true)
    }

    func endpoint(local: Bool) throws -> DeviceEndpoint {
        if !id.isEmpty { _ = try identity.validated() }
        if !local {
            guard publicEnabled, !id.isEmpty else { throw HakoError(message: "请启用公网连接并填写设备 ID。") }
            let url = try HakoRouteTokens.publicURL()
            guard url.scheme?.lowercased() == "https" else { throw URLError(.badURL) }
            var base = URLRequest(url: url)
            try HakoRouteTokens.apply(to: &base, identity: identity, enabled: true)
            return DeviceEndpoint(base: base, local: false)
        }
        guard let url = URL(string: localAddress), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true else {
            throw HakoError(message: "请填写完整的内网访问地址，包含协议和设备端口。")
        }
        return DeviceEndpoint(base: URLRequest(url: url), local: true)
    }

    func selectedEndpoint(trusted: Bool) throws -> DeviceEndpoint {
        if trusted && !localAddress.isEmpty { return try endpoint(local: true) }
        guard publicEnabled else { throw HakoError(message: "请连接可信 Wi-Fi 或在直连配对中启用公网连接。") }
        return try endpoint(local: false)
    }
}

struct DeviceEndpoint {
    let base: URLRequest
    let local: Bool
    func request(_ path: String, socket: Bool = false) throws -> URLRequest {
        guard var url = base.url, path.hasPrefix("/agent/v1/") else { throw URLError(.badURL) }
        for part in path.split(separator: "/") {
            guard part != ".", part != ".." else { throw URLError(.badURL) }
            url.appendPathComponent(String(part))
        }
        if socket {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            parts?.scheme = url.scheme?.lowercased() == "https" ? "wss" : "ws"
            guard let target = parts?.url else { throw URLError(.badURL) }
            url = target
        }
        var request = base
        request.url = url
        return request
    }
}

struct KageConnections: Codable {
    var profiles: [KageProfile] = []
    var selectedID: String?
    private static let storage = SecureStorage.namespace("me.stackli.hako.device-pairing")
    private static let account = "devices"
    static func load() throws -> Self {
        guard let data = try storage.read(account: account) else { return .init() }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.profiles.allSatisfy(\.paired), Set(value.profiles.map(\.id)).count == value.profiles.count,
              value.selectedID == nil || value.profiles.contains(where: { $0.id == value.selectedID && $0.direct })
        else { throw CocoaError(.coderReadCorrupt) }
        return value
    }
    func save() throws {
        try Self.storage.save(JSONEncoder().encode(self), account: Self.account, accessibility: .whenUnlocked)
    }
}
