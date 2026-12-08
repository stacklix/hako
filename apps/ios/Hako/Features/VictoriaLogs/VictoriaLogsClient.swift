import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct VLogsClient: Sendable {
    let connection: VLogsConnection
    let session: URLSession
    private let localSession: URLSession
    private static let trustedLANSession = HTTPTransport.makeSession()
    let frp: (any FRPHTTPAccess)?
    let isLocal: @Sendable () async throws -> Bool
    init(connection: VLogsConnection, session: URLSession? = nil,
         frp: (any FRPHTTPAccess)? = nil, isLocal: @escaping @Sendable () async throws -> Bool = { false }) throws {
        self.connection = try connection.normalized(); self.session = session ?? HTTPTransport.shared
        self.localSession = session ?? Self.trustedLANSession; self.frp = frp; self.isLocal = isLocal
    }
    func operation() async throws -> VLogsOperation {
        let trusted = try await isLocal(); try Task.checkCancellation()
        if trusted && connection.local.configured { return selected(connection.local, route: nil, title: "可信内网直连", directLAN: true) }
        if connection.publicEnabled {
            var endpoint = connection.internet
            let selectedPublic = try HakoRouteTokens.publicConnection()
            endpoint.address = selectedPublic.address
            return selected(endpoint, route: nil, title: selectedPublic.name, publicAuthentication: true)
        }
        if connection.localUsesProxy && connection.local.configured {
            guard let frp else { throw VLogsFailure(message: "内网代理不可用，请检查主应用 FRP 设置。") }
            let id = try await frp.prepareConnection(); try Task.checkCancellation()
            return selected(connection.local, route: FRPHTTPRoute(access: frp, id: id), title: "FRP / SOCKS5 内网代理")
        }
        throw VLogsFailure(message: "请连接可信 Wi-Fi，或启用公网连接 / 内网代理。失败不会自动更换地址。")
    }
    private func selected(_ endpoint: VLogsEndpoint, route: FRPHTTPRoute?, title: String, directLAN: Bool = false, publicAuthentication: Bool = false) -> VLogsOperation {
        VLogsOperation(endpoint: endpoint, authentication: connection.authentication, username: connection.username,
                       password: connection.password, token: connection.token, session: directLAN ? localSession : session, route: route, routeTitle: title,
                       publicAuthentication: publicAuthentication)
    }
}

struct VLogsOperation: Sendable {
    let endpoint: VLogsEndpoint
    let authentication: String
    let username: String
    let password: String
    let token: String
    let session: URLSession
    let route: FRPHTTPRoute?
    let routeTitle: String
    var displayRouteTitle: String {
        publicAuthentication ? HakoPublicConnection.connectionLabel(name: routeTitle, address: endpoint.address) : routeTitle
    }
    var publicAuthentication = false
    var secrets: [String] { [username, password, token] + endpoint.headers.map(\.value) }
    private func diagnosticContext(_ request: URLRequest) -> String {
        HTTPLogRedactor(request: request, secrets: secrets).text("访问链路：\(routeTitle)\n方法：\(request.httpMethod ?? "POST")\nURL：" + HakoLog.safeURL(request.url?.absoluteString ?? ""))
    }
    func request(_ path: String = "query", parameters: [String: String]) throws -> URLRequest {
        guard ["query", "tail"].contains(path), let base = URL(string: endpoint.address) else { throw VLogsFailure(message: "日志接口地址无效。") }
        let url = base.appendingPathComponent("select").appendingPathComponent("logsql").appendingPathComponent(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = "POST"
        if endpoint.headersEnabled { for header in endpoint.headers where !HakoRouteTokens.isRoutingHeader(header.name) { request.setValue(header.value, forHTTPHeaderField: header.name) } }
        try HakoRouteTokens.apply(to: &request, appID: "victoria-logs", enabled: publicAuthentication && endpoint.routeAuthenticationEnabled == true)
        if authentication == "bearer" { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if authentication == "basic" { request.setValue("Basic " + Data((username + ":" + password).utf8).base64EncodedString(), forHTTPHeaderField: "Authorization") }
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/stream+json", forHTTPHeaderField: "Accept")
        // Encode form components, not URL query components: literal semicolons
        // are invalid in Go's form parser, and '+' would be decoded as a space.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = parameters.merging(["allow_partial_response": "0"], uniquingKeysWith: { _, mandatory in mandatory })
            .sorted { $0.key < $1.key }.map {
                $0.key.addingPercentEncoding(withAllowedCharacters: allowed)! + "="
                    + $0.value.addingPercentEncoding(withAllowedCharacters: allowed)!
            }.joined(separator: "&")
        request.httpBody = Data(form.utf8)
        return request
    }
    func rows(query: String, window: VLogsWindow?, limit: Int, offset: Int = 0) async throws -> [[String: String]] {
        guard (1...10_001).contains(limit), (0...10_000).contains(offset), limit <= 10_001 - offset else { throw VLogsFailure(message: "查询条数无效。") }
        // The query API has no offset argument. Fetch a bounded prefix without
        // changing the user's pipes or ordering, then take the requested page.
        var parameters = ["query": query, "limit": String(limit + offset), "timeout": "30s"]
        if let window { parameters["start"] = VLogsFormat.timestamp(window.start); parameters["end"] = VLogsFormat.timestamp(window.end) }
        let request = try request(parameters: parameters)
        do {
            let result = try await HTTPTransport.metadataOnly.withValue(true) {
                try await HTTPTransport.logSource.withValue(.victoriaLogs) {
                    try await HTTPTransport.logContext.withValue(diagnosticContext(request)) {
                        if let route { return try await route.data(for: request, secrets: secrets) }
                        return try await HTTPTransport.data(for: request, using: session, source: .victoriaLogs, secrets: secrets, logBody: false)
                    }
                }
            }
            try Task.checkCancellation()
            return Array(try Self.decode(result.0, response: result.1).dropFirst(offset).prefix(limit))
        } catch {
            if HTTPTransport.isTaskCancellation(error) { throw CancellationError() }
            if error is VLogsFailure || error is FRPHTTPUnavailable { throw error }
            throw VLogsFailure(message: "无法读取日志，请检查选定地址、网络与代理后重试。")
        }
    }
    static func decode(_ data: Data, response: URLResponse) throws -> [[String: String]] {
        guard let http = response as? HTTPURLResponse else { throw VLogsFailure(message: "日志响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            let message: String
            switch http.statusCode {
            case 401, 403: message = "鉴权失败或无查询权限，请检查认证与请求头。"
            case 300..<400: message = "服务端返回重定向，请填写最终平台根地址。"
            case 400, 422: message = "平台拒绝查询，请检查 LogsQL 语法、字段名称及平台支持的管道。"
            case 404: message = "未找到 VictoriaLogs 查询接口，请核对平台根地址。"
            case 429: message = "查询过于频繁，请稍后重试。"
            default: message = "读取日志失败（HTTP \(http.statusCode)），请稍后重试。"
            }
            throw VLogsFailure(message: message)
        }
        guard data.count <= 8 * 1024 * 1024 else { throw VLogsFailure(message: "查询结果超过 8 MiB，请缩小范围或减少每次加载条数。") }
        let lines = data.split(separator: 10).filter { !$0.allSatisfy { $0 == 13 || $0 == 32 || $0 == 9 } }
        return try lines.map { line in
            guard line.count <= 256 * 1024 else { throw VLogsFailure(message: "单条日志超过 256 KiB，已停止读取。") }
            do { return try JSONDecoder().decode([String: String].self, from: Data(line)) }
            catch { throw VLogsFailure(message: "日志响应不是有效的 JSON Lines，未展示不完整结果。") }
        }
    }
    func facets(field: String, query: String, window: VLogsWindow) async throws -> [VLogsFacet] {
        guard ["server", "service", "status", "level"].contains(field) else { throw VLogsFailure(message: "统计字段无效。") }
        let values = try await rows(query: query + " | stats by (\(field)) count() as hits", window: window, limit: 10_001)
        guard values.count < 10_001 else { throw VLogsFailure(message: "分组超过 10000 项，请缩小时间范围后刷新。") }
        return try values.map { row in
            guard let raw = row["hits"], let count = Int64(raw), count >= 0 else { throw VLogsFailure(message: "统计结果格式错误。") }
            return VLogsFacet(value: row[field] ?? "", count: count)
        }.sorted { $0.count == $1.count ? $0.value < $1.value : $0.count > $1.count }
    }
    func groups(query: String, window: VLogsWindow, grouping: VLogsGrouping = VLogsGrouping()) async throws -> [VLogsGroup] {
        let values = try await rows(query: query + " | stats by (server, service, request.host) count() as hits", window: window, limit: 10_001)
        guard values.count < 10_001 else { throw VLogsFailure(message: "分组超过 10000 项，请缩小时间范围后刷新。") }
        return try VLogsGroup.grouped(values, grouping: grouping)
    }
    func tail(query: VLogsQuery, receive: @escaping @Sendable (VLogsRecord) async throws -> Void) async throws {
        let request = try request("tail", parameters: ["query": try query.validatedExpression(), "start_offset": "0s", "refresh_interval": "2s"])
        let handler: @Sendable (String) async throws -> Void = { line in
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard line.utf8.count <= 256 * 1024,
                  let fields = try? JSONDecoder().decode([String: String].self, from: Data(line.utf8)), fields["_time"] != nil else {
                throw VLogsFailure(message: "实时日志格式无效或单条过大，已停止连接。")
            }
            try await receive(VLogsRecord(fields: fields))
        }
        if let route {
            guard let streaming = route.access as? any FRPHTTPLineAccess else { throw VLogsFailure(message: "当前代理不支持实时传输，请更新 Agent；历史查询仍可使用。") }
            try await HTTPTransport.metadataOnly.withValue(true) {
                try await HTTPTransport.logSource.withValue(.victoriaLogs) { try await streaming.lines(for: request, connectionID: route.id, receive: handler) }
            }
        } else {
            let configuration = session.configuration
            configuration.timeoutIntervalForResource = 24 * 60 * 60
            let streaming = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
            defer { streaming.invalidateAndCancel() }
            try await HakoHTTPLineStream.read(request, session: streaming, receive: handler)
        }
    }
}
