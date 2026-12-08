import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MihomoClient: Sendable {
    let connection: MihomoConnection
    let session: URLSession
    private let localSession: URLSession
    private static let trustedLANSession = HTTPTransport.makeSession()
    let frp: (any FRPHTTPAccess)?
    let isLocal: @Sendable () async throws -> Bool
    init(connection: MihomoConnection, session: URLSession? = nil,
         frp: (any FRPHTTPAccess)? = nil, isLocal: @escaping @Sendable () async throws -> Bool = { false }) throws {
        self.connection = try connection.normalized()
        self.session = session ?? HTTPTransport.shared
        self.localSession = session ?? Self.trustedLANSession
        self.frp = frp; self.isLocal = isLocal
    }
    func operation() async throws -> MihomoOperation {
        let trusted = try await isLocal()
        try Task.checkCancellation()
        if trusted && connection.local.configured { return selected(connection.local, route: nil, title: "可信内网直连", directLAN: true) }
        if connection.publicEnabled {
            var endpoint = connection.internet
            let selectedPublic = try HakoRouteTokens.publicConnection()
            endpoint.core = selectedPublic.address; endpoint.control = selectedPublic.address
            return selected(endpoint, route: nil, title: selectedPublic.name, publicAuthentication: true)
        }
        if connection.localUsesProxy && connection.local.configured {
            guard let frp else { throw MihomoFailure(message: "内网代理不可用，请检查主应用 FRP 设置。") }
            let id = try await frp.prepareConnection()
            try Task.checkCancellation()
            return selected(connection.local, route: FRPHTTPRoute(access: frp, id: id), title: "FRP / SOCKS5 内网代理")
        }
        throw MihomoFailure(message: "请连接已登记的可信 Wi-Fi，或开启公网连接 / 内网使用代理。连接失败不会自动更换地址。")
    }
    private func selected(_ endpoint: MihomoEndpoint, route: FRPHTTPRoute?, title: String, directLAN: Bool = false, publicAuthentication: Bool = false) -> MihomoOperation {
        MihomoOperation(endpoint: endpoint, secret: connection.secret, controlToken: connection.controlToken,
                        session: directLAN ? localSession : session, route: route, routeTitle: title, publicAuthentication: publicAuthentication,
                        routeIdentities: [.core: connection.routeIdentity("core"), .control: connection.routeIdentity("control")])
    }
}

struct MihomoOperation: Sendable {
    enum API: String, CaseIterable, Identifiable, Sendable {
        case core, control
        var id: String { rawValue }
        var title: String { self == .core ? "内核 API" : "配置管理 API" }
    }
    let endpoint: MihomoEndpoint
    let secret: String
    let controlToken: String
    let session: URLSession
    let route: FRPHTTPRoute?
    let routeTitle: String
    var displayRouteTitle: String {
        publicAuthentication ? HakoPublicConnection.connectionLabel(name: routeTitle, address: endpoint.core) : routeTitle
    }
    let publicAuthentication: Bool
    let routeIdentities: [API: HakoRouteIdentity]
    private var secrets: [String] { [secret, controlToken] + endpoint.headerSecrets }
    private func diagnosticContext(_ api: API, request: URLRequest) -> String {
        let policy = route != nil ? "主应用 FRP / SOCKS5" : "遵循系统代理设置"
        let value = "API：\(api == .core ? "Clash API" : "Control API")\n访问链路：\(routeTitle)\nHTTP 代理：\(policy)\n方法：\(request.httpMethod ?? "GET")\nURL："
            + HakoLog.safeURL(request.url?.absoluteString ?? "")
        return HTTPLogRedactor(request: request, secrets: secrets).text(value)
    }
    func request(_ api: API, _ path: [String], method: String = "GET", body: MihomoJSON? = nil,
                 query: [URLQueryItem] = []) throws -> URLRequest {
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw MihomoFailure(message: "接口路径无效。")
        }
        let address = api == .core ? endpoint.core : endpoint.control
        guard var url = URL(string: address) else { throw MihomoFailure(message: "API 地址无效。") }
        let components = (api == .control ? ["api", "control"] : []) + path
        // Encode names as single path components, including names containing '?' or '#'.
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        for component in components { parts.percentEncodedPath += "/" + component.addingPercentEncoding(withAllowedCharacters: allowed)! }
        if !query.isEmpty { parts.queryItems = query }
        guard let resolved = parts.url else { throw MihomoFailure(message: "API 路径无效。") }
        url = resolved
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = method
        let http = api == .core ? endpoint.coreHTTP : endpoint.controlHTTP
        if http.enabled {
            for header in http.values where !header.isAppAuthentication {
                request.setValue(header.value, forHTTPHeaderField: header.name)
            }
        }
        guard let identity = routeIdentities[api] else { throw HakoRouteTokenError.declaration }
        try HakoRouteTokens.apply(to: &request, identity: identity,
                                  enabled: publicAuthentication && http.routeAuthenticationEnabled == true)
        let credential = api == .core ? secret : controlToken
        if !credential.isEmpty { request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { request.httpBody = try JSONEncoder().encode(body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }
    func call(_ api: API, _ path: [String], method: String = "GET", body: MihomoJSON? = nil,
              query: [URLQueryItem] = []) async throws -> MihomoJSON {
        let request = try request(api, path, method: method, body: body, query: query)
        try Task.checkCancellation()
        do {
            let result = try await HTTPTransport.metadataOnly.withValue(true) {
                try await HTTPTransport.logSource.withValue(.mihomo) {
                    try await HTTPTransport.logContext.withValue(diagnosticContext(api, request: request)) {
                        if let route { return try await route.data(for: request, secrets: secrets) }
                        return try await HTTPTransport.data(for: request, using: session, source: .mihomo, secrets: secrets, logBody: false)
                    }
                }
            }
            return try Self.response(result.0, result.1)
        } catch let failure as FRPHTTPUnavailable { throw failure }
        catch let failure as MihomoFailure { throw failure }
        catch {
            if method == "GET", Task.isCancelled { throw CancellationError() }
            throw MihomoFailure(message: method == "GET" ? "无法读取数据，请检查选定地址、网络与代理后刷新。" : "操作结果未确认；请先刷新远端状态，避免重复执行。", outcomeUnknown: method != "GET")
        }
    }
    static func response(_ data: Data, _ response: URLResponse) throws -> MihomoJSON {
        guard let http = response as? HTTPURLResponse else { throw MihomoFailure(message: "API 响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            let message: String
            switch http.statusCode {
            case 401: message = "鉴权失败，请检查对应 API 的 Bearer 凭据、X-App-Id 和 X-App-Token。"
            case 403: message = "服务端拒绝此操作，请检查对应 API 的访问权限与 Header。"
            case 404, 405: message = "服务端未提供此接口，或资源已不存在。"
            case 409: message = "远端配置已变化或有冲突，请刷新后重试。"
            case 300..<400: message = "服务端返回重定向，请填写最终 API 根地址。"
            default: message = "服务端请求失败（HTTP \(http.statusCode)）；请检查参数及服务端状态。"
            }
            throw MihomoFailure(message: message, status: http.statusCode, outcomeUnknown: http.statusCode >= 500)
        }
        if data.isEmpty { return .null }
        guard data.count <= 8 * 1024 * 1024, let root = try? JSONDecoder().decode(MihomoJSON.self, from: data) else {
            throw MihomoFailure(message: "API 返回格式错误或内容过大；操作结果需重新核验。", outcomeUnknown: true)
        }
        if root.object["error"] != nil || root["ok"] == .bool(false) {
            throw MihomoFailure(message: "服务端未完成操作，请刷新核验状态。", outcomeUnknown: true)
        }
        return root
    }
    func profiles() async throws -> [MihomoProfile] {
        let root = try await call(.control, ["profiles"])
        guard let values = root.array, values.allSatisfy({ !$0["id"].text.isEmpty }) else { throw MihomoFailure(message: "配置列表格式无效。") }
        return values.map { MihomoProfile(raw: $0) }
    }
    func test() async throws -> String {
        let version = try await call(.core, ["version"])
        guard !version["version"].text.isEmpty else { throw MihomoFailure(message: "地址未返回 Mihomo 版本。") }
        _ = try await profiles() // Authenticated control endpoint, unlike /info.
        return "内核 \(version["version"].text) 与配置管理均验证成功 · \(routeTitle)。测试未保存配置。"
    }
    func stream(_ api: API, _ path: [String], query: [URLQueryItem] = [],
                receive: @escaping @Sendable (String) async throws -> Void) async throws {
        let request = try request(api, path, query: query)
        do {
            if let route {
                guard let streaming = route.access as? any FRPHTTPLineAccess else { throw MihomoFailure(message: "当前宿主未提供 FRP 流式传输。连接和流量仍可按快照刷新。") }
                try await streaming.lines(for: request, connectionID: route.id, receive: receive)
            } else {
                let configuration = session.configuration
                configuration.timeoutIntervalForResource = 24 * 60 * 60
                let streamSession = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
                defer { streamSession.invalidateAndCancel() }
                try await HakoHTTPLineStream.read(request, session: streamSession, receive: receive)
            }
        } catch {
            if !HTTPTransport.isTaskCancellation(error) {
                let reason = HTTPLogRedactor(request: request, secrets: secrets).diagnosticText(error.localizedDescription)
                HakoLog.record(.mihomo, .error, "实时 API 请求失败", detail: diagnosticContext(api, request: request) + "\n错误：" + reason)
            }
            throw error
        }
    }
}
