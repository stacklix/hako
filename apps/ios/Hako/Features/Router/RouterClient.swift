import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

protocol RouterAccess: Sendable {
    func currentRoute() async -> RouterRoute?
    func read() async throws -> RouterSnapshot
    func save(_ draft: RouterBindingDraft, replacing: RouterBinding?) async throws
    func remove(_ binding: RouterBinding) async throws
    func read(_ resource: RouterResource) async throws -> RouterJSON
    func changeDevice(_ device: RouterDevice, change: RouterDeviceChange) async throws
    func apply(_ change: RouterConfigurationChange) async throws
    func wake(mac: String) async throws
    func reboot() async throws
}

actor RouterClient: RouterAccess {
    private var internet: (address: String, client: RouterEndpointClient)?
    private let publicConnection: RouterConnection?
    private let publicSession: URLSession?
    private let local: RouterEndpointClient?
    private let isLocal: @Sendable () async throws -> Bool
    private let frp: (any FRPHTTPAccess)?
    private let proxyConnection: RouterConnection?
    private let hasEnabledEndpoint: Bool
    private var proxyEndpoint: (UUID, RouterEndpointClient)?
    private var route: RouterRoute?
    private var selectedRouteTitle: String?

    init(connection: RouterConnection, session: URLSession? = nil, frp: (any FRPHTTPAccess)? = nil,
         isLocal: @escaping @Sendable () async throws -> Bool = { false }) throws {
        let value = try connection.normalized()
        hasEnabledEndpoint = value.hasEnabledEndpoint
        self.isLocal = isLocal
        self.frp = frp
        publicConnection = value.usesPublicConnection ? value : nil
        publicSession = session
        if let address = value.localAddress {
            var localConnection = value; localConnection.address = address
            localConnection.headers = value.localHeaders
            localConnection.publicEnabled = true
            proxyConnection = value.localUsesProxy == true ? localConnection : nil
            local = try RouterEndpointClient(connection: localConnection, session: session, route: .local)
        } else { local = nil; proxyConnection = nil }
    }

    func currentRoute() -> RouterRoute? { route }
    func currentRouteTitle() -> String? { selectedRouteTitle }
    private func endpoint() async throws -> RouterEndpointClient {
        try Task.checkCancellation()
        guard hasEnabledEndpoint else {
            route = nil; selectedRouteTitle = nil
            throw RouterFailure(message: "公网连接已关闭且未配置内网地址，请在连接设置中开启公网或填写内网地址。")
        }
        let trusted = try await isLocal()
        try Task.checkCancellation()
        if trusted, let local { route = .local; selectedRouteTitle = RouterRoute.local.title; return local }
        if var value = publicConnection {
            let selectedPublic = try HakoRouteTokens.publicConnection()
            let address = selectedPublic.address
            if internet?.address != address {
                value.address = address
                internet = (address, try RouterEndpointClient(connection: value, session: publicSession, route: .internet))
            }
            route = .internet; selectedRouteTitle = selectedPublic.name
            return internet!.client
        }
        if let proxyConnection {
            guard let frp else { throw RouterFailure(message: "内网代理不可用，请检查主应用的 FRP 配置。") }
            let id = try await frp.prepareConnection()
            try Task.checkCancellation()
            if proxyEndpoint?.0 != id {
                proxyEndpoint = (id, try RouterEndpointClient(connection: proxyConnection, session: nil, route: .frp,
                                                              proxy: FRPHTTPRoute(access: frp, id: id)))
            }
            route = .frp; selectedRouteTitle = RouterRoute.frp.title
            return proxyEndpoint!.1
        }
        route = nil; selectedRouteTitle = nil
        throw RouterFailure(message: "仅配置了内网地址，请连接已登记的可信 Wi-Fi，或启用内网代理后重试。")
    }
    // Choose once for the whole operation, including prerequisite reads and writes.
    // Each endpoint owns its own login task and stok; failure never switches targets.
    func read() async throws -> RouterSnapshot { try await endpoint().read() }
    func read(_ resource: RouterResource) async throws -> RouterJSON { try await endpoint().read(resource) }
    func save(_ draft: RouterBindingDraft, replacing original: RouterBinding?) async throws { try await endpoint().save(draft, replacing: original) }
    func remove(_ binding: RouterBinding) async throws { try await endpoint().remove(binding) }
    func changeDevice(_ device: RouterDevice, change: RouterDeviceChange) async throws { try await endpoint().changeDevice(device, change: change) }
    func apply(_ change: RouterConfigurationChange) async throws { try await endpoint().apply(change) }
    func wake(mac: String) async throws { try await endpoint().wake(mac: mac) }
    func reboot() async throws { try await endpoint().reboot() }
}

private actor RouterEndpointClient {
    private let connection: RouterConnection
    private let session: URLSession
    private let ownsSession: Bool
    private let route: RouterRoute
    private let proxy: FRPHTTPRoute?
    private var token: String?
    private var authentication: Task<String, Error>?
    private static let expired = "路由器会话已过期，请刷新后重新登录。"
    init(connection: RouterConnection, session: URLSession?, route: RouterRoute, proxy: FRPHTTPRoute? = nil) throws {
        self.route = route
        self.proxy = proxy
        self.connection = try connection.normalized(); ownsSession = session == nil
        self.session = session ?? HTTPTransport.makeSession(requestTimeout: 15, resourceTimeout: 25)
    }
    deinit { authentication?.cancel(); if ownsSession { session.invalidateAndCancel() } }
    private func login() async throws -> String {
        try Task.checkCancellation()
        if let token { return token }
        if let authentication { return try await authentication.value }
        let task = Task { () throws -> String in
            let response = try await post(["method": "do", "login": ["password": RouterPassword.encode(connection.password)]], token: nil, interface: .login)
            do { return try RouterLoginSession.decode(response["stok"]) }
            catch let failure as RouterLoginSession.Failure {
                HakoLog.record(.hako, .error, "路由器登录未返回有效会话",
                    detail: "响应码：0\n会话字段：\(failure.rawValue)\n\(RouterLoginSession.metadata(response["stok"]))")
                throw RouterFailure(message: "路由器已响应，但没有返回可用登录会话（\(failure.rawValue)）。")
            }
        }
        authentication = task
        defer { authentication = nil }
        let result = try await task.value
        try Task.checkCancellation()
        token = result; return result
    }
    func read() async throws -> RouterSnapshot {
        do { return try await snapshot() }
        catch let error as RouterFailure where error.message == Self.expired {
            token = nil; return try await snapshot()
        }
    }
    private func snapshot() async throws -> RouterSnapshot {
        try RouterSnapshot(await post([
            "method": "get", "hosts_info": ["table": ["online_host", "offline_host", "blocked_host"]],
            "ip_mac_bind": ["table": "user_bind"], "network": ["name": "lan"], "system": ["name": "sys_mode"]
        ], token: try await login(), interface: .snapshot))
    }

    func save(_ draft: RouterBindingDraft, replacing original: RouterBinding?) async throws {
        let current = try await read()
        guard current.routerMode else { throw RouterFailure(message: "AP 或无线中继模式下不能管理 IP/MAC 绑定。") }
        if let original, !current.bindings.contains(original) {
            throw RouterFailure(message: "此绑定已在路由器上改变，请刷新列表后重新编辑。")
        }
        let value = try draft.validated(in: current, replacing: original?.id)
        let fields = ["ip": value.ip, "mac": value.mac, "hostname": value.name]
        let body: [String: Any]
        if let original {
            body = ["method": "set", "ip_mac_bind": [original.id: fields]]
        } else {
            body = ["method": "add", "ip_mac_bind": ["table": "user_bind", "name": current.nextBindingName, "para": fields]]
        }
        _ = try await post(body, token: try await login(), interface: original == nil ? .bindingAdd : .bindingSet, mutation: true)
    }

    func remove(_ binding: RouterBinding) async throws {
        let current = try await read()
        guard current.routerMode else { throw RouterFailure(message: "AP 或无线中继模式下不能管理 IP/MAC 绑定。") }
        guard current.bindings.contains(binding), RouterSnapshot.validSection(binding.id) else {
            throw RouterFailure(message: "此绑定已在路由器上改变，请刷新列表后重新操作。")
        }
        _ = try await post(["method": "delete", "ip_mac_bind": ["name": [binding.id]]], token: try await login(), interface: .bindingDelete, mutation: true)
    }

    func read(_ resource: RouterResource) async throws -> RouterJSON {
        var body = resource.query; body["method"] = resource.method
        do { return try await resourceData(resource, body: body) }
        catch let error as RouterFailure where error.message == Self.expired {
            token = nil
            return try await resourceData(resource, body: body)
        }
    }
    private func resourceData(_ resource: RouterResource, body: [String: Any]) async throws -> RouterJSON {
        var data = try RouterJSON(await post(body, token: try await login(), interface: .read(resource)))
        try resource.validate(data)
        if resource == .internet {
            let names = RouterIPv6.additionalWANStatusNames(data)
            if !names.isEmpty {
                let protocolNames = names.flatMap { name -> [String] in
                    let suffix = String(name.dropFirst("wanv6_status".count))
                    return ["ipv6_info", "wanv6", "pppoev6", "dhcpcv6", "staticv6", "pppoe"].map { $0 + suffix }
                }
                let networkNames = names + names.map { $0.replacingOccurrences(of: "wanv6_status", with: "wan_status") }
                let extra = try RouterJSON(await post(["method": "get", "network": ["name": networkNames], "protocol": ["name": protocolNames]],
                    token: try await login(), interface: .read(resource)))
                guard names.allSatisfy({ extra["network"][$0].exists }) else { throw RouterFailure.incompatible }
                var fields = data.object, network = data["network"].object
                for name in networkNames where extra["network"][name].exists { network[name] = extra["network"][name] }
                fields["network"] = .object(network)
                fields["protocol"] = .object(data["protocol"].object.merging(extra["protocol"].object) { _, new in new })
                data = .object(fields)
            }
        }
        return data
    }

    func changeDevice(_ device: RouterDevice, change: RouterDeviceChange) async throws {
        let snapshot = try await read()
        guard let current = snapshot.devices.first(where: { $0.mac == device.mac }),
              current.name == device.name, current.blocked == device.blocked,
              current.uploadLimit == device.uploadLimit, current.downloadLimit == device.downloadLimit else {
            throw RouterFailure(message: "设备设置已改变，请刷新详情后重新操作。")
        }
        if case .limit = change {
            let capabilities = try await read(.capabilities)["function"]["new_module_spec"]
            if capabilities["hnat"].enabled {
                let acceleration = try await post(["method": "get", "hnat": ["name": "main"]], token: try await login(), interface: .acceleration)
                if try RouterJSON(acceleration)["hnat"]["main"]["enable"].enabled {
                    throw RouterFailure(message: "当前已开启硬件加速，请在路由器中核对加速与限速设置后重试。")
                }
            }
        }
        let (action, fields) = try change.fields(for: current)
        _ = try await post(["method": "do", "hosts_info": [action: fields]], token: try await login(), interface: .device(action), mutation: true)
    }

    func apply(_ change: RouterConfigurationChange) async throws {
        let snapshot = try await read()
        let current = try await read(change.resource)
        let payload = try change.payload(current: current, snapshot: snapshot)
        _ = try await post(payload, token: try await login(), interface: .write(change), mutation: true)
        if let draft = change.ipv6WAN, draft.needsConnect(current: current) {
            do {
                _ = try await post(["method": "do", "network": ["change_wanv6_status": ["proto": draft.key("pppoev6"), "operate": "connect"]]],
                                   token: try await login(), interface: .write(change), mutation: true)
            } catch {
                throw RouterFailure(message: "IPv6 配置已提交，但拨号连接结果尚未确认。请刷新核对，勿重复保存。", outcomeUnknown: true)
            }
        }
    }

    func wake(mac: String) async throws {
        let value = try RouterAddress.mac(mac)
        _ = try await read()
        _ = try await post(["method": "do", "wake_on_lan": ["wake_device": [["key": ["mac": value]]]]], token: try await login(), interface: .wake, mutation: true)
    }
    func reboot() async throws {
        _ = try await read()
        _ = try await post(["method": "do", "system": ["reboot": NSNull()]], token: try await login(), interface: .reboot, mutation: true)
        token = nil
    }

    private func post(_ body: [String: Any], token: String?, interface: RouterRequestInterface, mutation: Bool = false) async throws -> [String: Any] {
        try Task.checkCancellation()
        let escapedToken = token.map(Self.escapeComponent) ?? ""
        let path = token.map { _ in "/stok=\(escapedToken)/ds" } ?? "/"
        guard let url = URL(string: connection.address + path) else { throw RouterFailure.incompatible }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("\(connection.address)/", forHTTPHeaderField: "Referer")
        for header in connection.headers ?? [] where !HakoRouteTokens.isRoutingHeader(header.name) { request.setValue(header.value, forHTTPHeaderField: header.name) }
        try HakoRouteTokens.apply(to: &request, appID: "router", enabled: route == .internet && connection.routeAuthenticationEnabled == true)
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.encodeStrings(body))
        let started = ContinuousClock.now
        let requestID = UUID().uuidString
        let modules = body.keys.filter { $0 != "method" }.sorted().joined(separator: ", ")
        var httpStatus: Int?, replyCode: Int?
        var outcome = "未发送"
        var logLevel = HakoLogLevel.error
        defer {
            let duration = started.duration(to: .now).components
            let elapsed = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
            HakoLog.record(.hako, logLevel, "路由器请求 · \(interface.title) · \(route.title)",
                detail: "请求 ID：\(requestID)\n接口：\(interface.id)\n代理类型：\(route.title)\n模块：\(modules)\n耗时：\(String(format: "%.1f ms", elapsed))\nHTTP 状态：\(httpStatus.map(String.init) ?? "无响应")\n路由器响应码：\(replyCode.map(String.init) ?? "未取得")\n结果：\(outcome)\n范围：单次 HTTP 调用至完整响应或失败，不含此前单独的登录请求。")
        }
        let data: Data, response: URLResponse
        do {
            let secrets = [connection.password, RouterPassword.encode(connection.password), token ?? "", escapedToken]
                + (connection.headers ?? []).map(\.value)
            let outgoing = request
            (data, response) = try await HTTPTransport.logContext.withValue("路由器请求 ID：\(requestID)\n接口：\(interface.id)\n代理类型：\(route.title)\n模块：\(modules)") {
                try await HTTPTransport.metadataOnly.withValue(true) {
                    if let proxy { return try await proxy.data(for: outgoing, secrets: secrets) }
                    return try await HTTPTransport.data(for: outgoing, using: session, secrets: secrets, logBody: false)
                }
            }
            httpStatus = (response as? HTTPURLResponse)?.statusCode
            outcome = "收到响应"
            try Task.checkCancellation()
        } catch {
            if let unavailable = error as? FRPHTTPUnavailable {
                outcome = "代理在发送前不可用"
                throw RouterFailure(message: unavailable.localizedDescription)
            }
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            outcome = cancelled ? "已取消" : "传输失败"
            if cancelled { logLevel = .warning }
            if mutation {
                outcome = "写入结果待核对：传输中断或取消"
                throw RouterFailure(message: "请求已发送但未确认结果，请刷新核对路由器状态，勿重复提交。", outcomeUnknown: true)
            }
            if cancelled { throw error }
            throw RouterFailure(message: "无法连接路由器，请核对访问地址及当前网络。")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 4 * 1024 * 1024,
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = result["error_code"] as? Int else {
            outcome = "响应格式异常"
            throw RouterFailure(message: "路由器响应异常，请刷新核对当前状态。", outcomeUnknown: mutation)
        }
        replyCode = code
        guard code == 0 else {
            outcome = "路由器拒绝请求"
            if code == -40401, token != nil { self.token = nil; throw RouterFailure(message: Self.expired) }
            if token == nil {
                throw RouterFailure(message: "管理员登录失败（\(code)），请检查密码；若已锁定，请稍后再试。")
            }
            throw RouterFailure(message: "路由器拒绝请求（\(code)），请刷新核对固件支持情况。")
        }
        logLevel = .info
        return result
    }

    private static func encodeStrings(_ value: Any) -> Any {
        // The firmware's JSON.stringify replacer applies encodeURIComponent to every string value.
        if let text = value as? String {
            return escapeComponent(text)
        }
        if let array = value as? [Any] { return array.map(encodeStrings) }
        if let object = value as? [String: Any] { return object.mapValues(encodeStrings) }
        return value
    }
    private static func escapeComponent(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
