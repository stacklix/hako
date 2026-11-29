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
    private let connection: RouterConnection
    private var route: RouterRoute?
    private let isLocal: @Sendable () async throws -> Bool
    private let session: URLSession
    private let frp: any FRPHTTPAccess
    private let timings: RouterRequestTimingStore
    private let ownsSession: Bool
    private var token: String?
    private struct Selection: Equatable, Sendable {
        let route: RouterRoute
        let connectionID: UUID?
    }
    private struct Authentication {
        let id: UUID
        let selection: Selection
        let task: Task<String, Error>
    }
    private var selection: Selection?
    private var authentication: Authentication?

    init(connection: RouterConnection, isLocal: @escaping @Sendable () async throws -> Bool,
         session: URLSession? = nil, frp: any FRPHTTPAccess, timings: RouterRequestTimingStore = .shared) throws {
        self.connection = try connection.normalized()
        self.isLocal = isLocal
        self.frp = frp
        self.timings = timings
        self.session = session ?? HTTPTransport.makeSession(requestTimeout: 15, resourceTimeout: 25, useSystemProxy: false)
        ownsSession = session == nil
    }
    deinit { authentication?.task.cancel(); if ownsSession { session.invalidateAndCancel() } }

    func currentRoute() -> RouterRoute? { route }

    private func selectRoute() async throws -> Selection {
        // The host owns network classification. The child only selects transport.
        let local = try await isLocal()
        try Task.checkCancellation()
        let next: RouterRoute = local ? .direct : connection.proxy.route
        if next != route { invalidateAuthentication(); selection = nil }
        route = next
        let id = next == .frp ? try await frp.prepareConnection() : nil
        try Task.checkCancellation()
        let selected = Selection(route: next, connectionID: id)
        if selected != selection { invalidateAuthentication() }
        selection = selected
        return selected
    }
    private func invalidateAuthentication() {
        token = nil; authentication?.task.cancel(); authentication = nil
    }

    private func login(_ selected: Selection) async throws -> String {
        try require(selected)
        if let token { return token }
        if let authentication, authentication.selection == selected {
            let value = try await authentication.task.value
            try require(selected)
            return value
        }
        let id = UUID()
        let task = Task { () throws -> String in
            let response = try await post(["method": "do", "login": ["password": RouterPassword.encode(connection.password)]], token: nil, selected: selected, interface: .login)
            do { return try RouterLoginSession.decode(response["stok"]) }
            catch let failure as RouterLoginSession.Failure {
                HakoLog.record(.hako, .error, "路由器登录未返回有效会话",
                    detail: "响应码：0\n会话字段：\(failure.rawValue)\n\(RouterLoginSession.metadata(response["stok"]))\n传输：\(selected.route.title)")
                throw RouterFailure(message: "路由器已响应，但没有返回可用登录会话（\(failure.rawValue)）。")
            }
        }
        authentication = Authentication(id: id, selection: selected, task: task)
        defer { if authentication?.id == id { authentication = nil } }
        let value = try await task.value
        try require(selected)
        token = value
        return value
    }

    func read() async throws -> RouterSnapshot {
        try await readSnapshot(selectRoute())
    }
    private func readSnapshot(_ selected: Selection) async throws -> RouterSnapshot {
        // Only reads may reauthenticate/retry. Mutations are sent once.
        do { return try await snapshot(selected) }
        catch let error as RouterFailure where error.message == Self.expired {
            token = nil
            return try await snapshot(selected)
        }
    }
    private func snapshot(_ selected: Selection) async throws -> RouterSnapshot {
        let token = try await login(selected)
        return try RouterSnapshot(await post([
            "method": "get", "hosts_info": ["table": ["online_host", "offline_host", "blocked_host"]],
            "ip_mac_bind": ["table": "user_bind"], "network": ["name": "lan"], "system": ["name": "sys_mode"]
        ], token: token, selected: selected, interface: .snapshot))
    }

    func save(_ draft: RouterBindingDraft, replacing original: RouterBinding?) async throws {
        let selected = try await selectRoute()
        let current = try await readSnapshot(selected)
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
        _ = try await post(body, token: try await login(selected), selected: selected, interface: original == nil ? .bindingAdd : .bindingSet, mutation: true)
    }

    func remove(_ binding: RouterBinding) async throws {
        let selected = try await selectRoute()
        let current = try await readSnapshot(selected)
        guard current.routerMode else { throw RouterFailure(message: "AP 或无线中继模式下不能管理 IP/MAC 绑定。") }
        guard current.bindings.contains(binding), RouterSnapshot.validSection(binding.id) else {
            throw RouterFailure(message: "此绑定已在路由器上改变，请刷新列表后重新操作。")
        }
        _ = try await post(["method": "delete", "ip_mac_bind": ["name": [binding.id]]], token: try await login(selected), selected: selected, interface: .bindingDelete, mutation: true)
    }

    func read(_ resource: RouterResource) async throws -> RouterJSON {
        try await read(resource, selected: selectRoute())
    }
    private func read(_ resource: RouterResource, selected: Selection) async throws -> RouterJSON {
        var body = resource.query; body["method"] = resource.method
        do { return try await resourceData(resource, body: body, selected: selected) }
        catch let error as RouterFailure where error.message == Self.expired {
            token = nil
            return try await resourceData(resource, body: body, selected: selected)
        }
    }
    private func resourceData(_ resource: RouterResource, body: [String: Any], selected: Selection) async throws -> RouterJSON {
        let data = try RouterJSON(await post(body, token: try await login(selected), selected: selected, interface: .read(resource)))
        try resource.validate(data)
        return data
    }

    func changeDevice(_ device: RouterDevice, change: RouterDeviceChange) async throws {
        let selected = try await selectRoute()
        let snapshot = try await readSnapshot(selected)
        guard let current = snapshot.devices.first(where: { $0.mac == device.mac }),
              current.name == device.name, current.blocked == device.blocked,
              current.uploadLimit == device.uploadLimit, current.downloadLimit == device.downloadLimit else {
            throw RouterFailure(message: "设备设置已改变，请刷新详情后重新操作。")
        }
        if case .limit = change {
            let capabilities = try await read(.capabilities, selected: selected)["function"]["new_module_spec"]
            if capabilities["hnat"].enabled {
                let acceleration = try await post(["method": "get", "hnat": ["name": "main"]], token: try await login(selected), selected: selected, interface: .acceleration)
                if try RouterJSON(acceleration)["hnat"]["main"]["enable"].enabled {
                    throw RouterFailure(message: "当前已开启硬件加速，请在路由器中核对加速与限速设置后重试。")
                }
            }
        }
        let (action, fields) = try change.fields(for: current)
        _ = try await post(["method": "do", "hosts_info": [action: fields]], token: try await login(selected), selected: selected, interface: .device(action), mutation: true)
    }

    func apply(_ change: RouterConfigurationChange) async throws {
        let selected = try await selectRoute()
        let snapshot = try await readSnapshot(selected)
        let current = try await read(change.resource, selected: selected)
        let payload = try change.payload(current: current, snapshot: snapshot)
        _ = try await post(payload, token: try await login(selected), selected: selected, interface: .write(change), mutation: true)
    }

    func wake(mac: String) async throws {
        let value = try RouterAddress.mac(mac)
        let selected = try await selectRoute()
        _ = try await readSnapshot(selected)
        _ = try await post(["method": "do", "wake_on_lan": ["wake_device": [["key": ["mac": value]]]]], token: try await login(selected), selected: selected, interface: .wake, mutation: true)
    }
    func reboot() async throws {
        let selected = try await selectRoute()
        _ = try await readSnapshot(selected)
        _ = try await post(["method": "do", "system": ["reboot": NSNull()]], token: try await login(selected), selected: selected, interface: .reboot, mutation: true)
        token = nil
    }

    private static let expired = "路由器会话已过期，请刷新后重新操作。"
    private func require(_ selected: Selection) throws {
        try Task.checkCancellation()
        guard selection == selected else { throw CancellationError() }
    }
    private func post(_ body: [String: Any], token: String?, selected: Selection, interface: RouterRequestInterface, mutation: Bool = false) async throws -> [String: Any] {
        try require(selected)
        let escapedToken = token.map(Self.escapeComponent) ?? ""
        let path = token.map { _ in "/stok=\(escapedToken)/ds" } ?? "/"
        guard let url = URL(string: "http://\(connection.address)\(path)") else { throw RouterFailure.incompatible }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("http://\(connection.address)/", forHTTPHeaderField: "Referer")
        if selected.route == .sora { request.setValue("\(connection.address):80", forHTTPHeaderField: "X-Proxy") }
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
            timings.record(RouterRequestSample(id: requestID, time: .now, interface: interface, route: selected.route,
                milliseconds: elapsed, httpStatus: httpStatus, replyCode: replyCode, outcome: outcome))
            HakoLog.record(.hako, logLevel, "路由器请求 · \(interface.title) · \(selected.route.title)",
                detail: "请求 ID：\(requestID)\n接口：\(interface.id)\n代理类型：\(selected.route.title)\n模块：\(modules)\n耗时：\(String(format: "%.1f ms", elapsed))\nHTTP 状态：\(httpStatus.map(String.init) ?? "无响应")\n路由器响应码：\(replyCode.map(String.init) ?? "未取得")\n结果：\(outcome)\n范围：单次 HTTP 调用至完整响应或失败，不含首次 FRP 建连。")
        }
        let data: Data, response: URLResponse
        do {
            let secrets = [connection.password, RouterPassword.encode(connection.password), token ?? "", escapedToken]
            let outgoing = request
            (data, response) = try await HTTPTransport.logContext.withValue("路由器请求 ID：\(requestID)\n接口：\(interface.id)\n代理类型：\(selected.route.title)\n模块：\(modules)") {
                if selected.route == .frp {
                    guard let id = selected.connectionID else { throw FRPHTTPUnavailable(message: "FRP 尚未连接。") }
                    return try await frp.data(for: outgoing, connectionID: id, secrets: secrets)
                } else {
                    return try await HTTPTransport.data(for: outgoing, using: session, secrets: secrets, logBody: false)
                }
            }
            httpStatus = (response as? HTTPURLResponse)?.statusCode
            outcome = "收到响应"
            try require(selected)
        } catch {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            outcome = error is FRPHTTPUnavailable ? "未发送：FRP 会话不可用" : cancelled ? "已取消" : "传输失败"
            if cancelled { logLevel = .warning }
            if mutation, !(error is FRPHTTPUnavailable) {
                outcome = "写入结果待核对：传输中断或取消"
                throw RouterFailure(message: "请求已发送但未确认结果，请刷新核对路由器状态，勿重复提交。", outcomeUnknown: true)
            }
            if cancelled { throw error }
            if selected.route != .direct {
                let detail = HTTPLogRedactor(request: request, secrets: [connection.password,
                    RouterPassword.encode(connection.password), token ?? "", escapedToken]).text(error.localizedDescription)
                let guidance = selected.route == .frp
                    ? "请核对“设置 → 网络配置 → FRP 配置”和被访问端网络；刷新时会按已保存的配置连接。"
                    : "请确认已登录 Sora，并在主应用“设置 → HTTP 代理”选择可访问路由器的在线 Agent。"
                throw RouterFailure(message: "\(selected.route.title) 连接失败：\(detail)\n\(guidance)")
            }
            throw RouterFailure(message: "无法连接路由器，请确认已接入同一局域网，并允许 Hako 访问本地网络。")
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
