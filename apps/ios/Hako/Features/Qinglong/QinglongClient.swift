import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

actor QinglongClient {
    let connection: QinglongConnection
    private let session: URLSession
    private let ownsSession: Bool
    private let isLocal: @Sendable () async throws -> Bool
    private let frp: any FRPHTTPAccess
    private let sendSora: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let timings: QinglongRequestTimingStore
    private var token: String?
    private var expiration: TimeInterval = 0
    private struct Selection: Equatable, Sendable {
        let route: QinglongRoute
        let connectionID: UUID?
    }
    private struct Authentication {
        let id: UUID
        let selection: Selection
        let task: Task<(String, TimeInterval), Error>
    }
    private var selection: Selection?
    private var authentication: Authentication?

    init(connection: QinglongConnection, isLocal: @escaping @Sendable () async throws -> Bool,
         frp: any FRPHTTPAccess,
         sendSora: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
         session: URLSession? = nil, timings: QinglongRequestTimingStore = .shared) throws {
        self.connection = try connection.normalized()
        self.isLocal = isLocal; self.frp = frp; self.sendSora = sendSora; self.timings = timings
        ownsSession = session == nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = []; config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 60
        self.session = session ?? URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }
    deinit { authentication?.task.cancel(); if ownsSession { session.invalidateAndCancel() } }

    private func selectRoute() async throws -> Selection {
        let route: QinglongRoute = try await isLocal() ? .direct : connection.proxy.route
        try Task.checkCancellation()
        // Never retain an old route's token if preparing the new route fails.
        if selection?.route != route { invalidateAuthentication(); selection = nil }
        let id = route == .frp ? try await frp.prepareConnection() : nil
        try Task.checkCancellation()
        let next = Selection(route: route, connectionID: id)
        if selection != next { invalidateAuthentication() }
        selection = next
        return next
    }
    private func invalidateAuthentication() {
        token = nil; expiration = 0; authentication?.task.cancel(); authentication = nil
    }
    private func require(_ selected: Selection) throws {
        try Task.checkCancellation()
        guard selection == selected else { throw CancellationError() }
    }
    private func accessToken(_ selected: Selection) async throws -> String {
        try require(selected)
        if let token, expiration > Date().timeIntervalSince1970 + 60 { return token }
        if let authentication, authentication.selection == selected {
            let value = try await authentication.task.value
            try require(selected)
            return value.0
        }
        let id = UUID()
        let task = Task<(String, TimeInterval), Error> {
            let request = try connection.request(["auth", "token"], query: [
                URLQueryItem(name: "client_id", value: connection.clientID),
                URLQueryItem(name: "client_secret", value: connection.clientSecret)])
            let root = try await self.execute(request, path: ["auth", "token"], selected: selected)
            let token = root["data"]["token"].text
            guard !token.isEmpty, let expiry = root["data"]["expiration"].int else {
                throw QinglongFailure(message: "面板未返回有效的访问令牌。")
            }
            return (token, TimeInterval(expiry))
        }
        authentication = Authentication(id: id, selection: selected, task: task)
        defer { if authentication?.id == id { authentication = nil } }
        let result = try await task.value
        try require(selected)
        token = result.0; expiration = result.1
        return result.0
    }
    func testConnection() async throws {
        do { _ = try await accessToken(selectRoute()) }
        catch is CancellationError { throw CancellationError() }
        catch let failure as QinglongProxySetupFailure { throw QinglongFailure(message: failure.message) }
        catch let failure as QinglongFailure { throw failure }
        catch { throw QinglongFailure(message: "无法连接青龙，请检查所选代理、地址、网络与应用凭据。") }
    }

    func call(_ path: [String], query: [URLQueryItem] = [], method: String = "GET", body: QinglongJSON? = nil) async throws -> QinglongJSON {
        try Task.checkCancellation()
        let selected: Selection, credential: String
        do {
            selected = try await selectRoute()
            credential = try await accessToken(selected)
        } catch is CancellationError { throw CancellationError() }
        catch let failure as QinglongProxySetupFailure { throw QinglongFailure(message: failure.message) }
        catch let failure as QinglongFailure { throw failure }
        catch { throw QinglongFailure(message: "无法准备青龙连接，请检查所选代理及主应用网络配置。") }
        try require(selected)
        var request = try connection.request(path, query: query, method: method)
        request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        do { return try await execute(request, path: path, selected: selected) }
        catch let failure as QinglongProxySetupFailure { throw QinglongFailure(message: failure.message) }
        catch let failure as QinglongFailure {
            if failure.status == 401, selection == selected { token = nil; expiration = 0 }
            if method != "GET", failure.outcomeUnknown || failure.status == nil {
                throw QinglongFailure(message: "操作结果未确认，请先刷新远端状态后再操作。", status: failure.status, outcomeUnknown: true)
            }
            throw failure
        } catch {
            if method == "GET", Task.isCancelled || error is CancellationError { throw CancellationError() }
            let unknown = method != "GET" && !(error is FRPHTTPUnavailable)
            throw QinglongFailure(message: unknown ? "请求结果尚未确认，请刷新远端状态后再操作，避免重复执行。" : "无法访问青龙，请检查所选代理及网络后刷新。", outcomeUnknown: unknown)
        }
    }

    private func execute(_ request: URLRequest, path: [String], selected: Selection) async throws -> QinglongJSON {
        let interface = QinglongRequestInterface.classify(path, method: request.httpMethod ?? "GET")
        let id = UUID().uuidString, started = ContinuousClock.now
        var httpStatus: Int?, replyCode: Int?, outcome = "未发送"
        defer {
            let duration = started.duration(to: .now).components
            let elapsed = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
            timings.record(QinglongRequestSample(id: id, time: .now, interface: interface, route: selected.route,
                milliseconds: elapsed, httpStatus: httpStatus, replyCode: replyCode, outcome: outcome))
            HakoLog.record(.qinglong, outcome == "收到响应" ? .info : .warning, "青龙请求 · \(interface.title) · \(selected.route.title)",
                detail: "请求 ID：\(id)\n接口：\(interface.id)\n代理类型：\(selected.route.title)\n耗时：\(String(format: "%.1f ms", elapsed))\nHTTP 状态：\(httpStatus.map(String.init) ?? "无响应")\n业务状态：\(replyCode.map(String.init) ?? "未取得")\n结果：\(outcome)")
        }
        do {
            try require(selected)
            var routed = request
            if selected.route == .sora { routed = try connection.soraRequest(request) }
            else { routed.setValue(nil, forHTTPHeaderField: "X-Proxy") }
            let outgoing = routed, session = self.session, frp = self.frp, sora = self.sendSora
            let context = "青龙请求 ID：\(id)\n接口：\(interface.id)\n代理类型：\(selected.route.title)"
            // Metadata-only also propagates through the host FRP/Sora transports.
            // No URLs, custom headers, bodies, response content or credentials in logs.
            let (data, response) = try await HTTPTransport.logSource.withValue(.qinglong) {
                try await HTTPTransport.logContext.withValue(context) {
                    try await HTTPTransport.metadataOnly.withValue(true) {
                        switch selected.route {
                        case .frp:
                            guard let identity = selected.connectionID else { throw FRPHTTPUnavailable(message: "FRP 尚未连接。") }
                            return try await frp.data(for: outgoing, connectionID: identity, secrets: [])
                        case .direct:
                            return try await HTTPTransport.routedData(for: outgoing, source: .qinglong) {
                                try await session.data(for: outgoing)
                            }
                        case .sora:
                            return try await HTTPTransport.routedData(for: outgoing, source: .qinglong) {
                                try await sora(outgoing)
                            }
                        }
                    }
                }
            }
            httpStatus = (response as? HTTPURLResponse)?.statusCode
            replyCode = (try? JSONDecoder().decode(QinglongJSON.self, from: data))?["code"].int
            outcome = "响应格式异常"
            let root = try Self.response(data, response: response)
            if path == ["auth", "token"], root["data"]["token"].text.isEmpty || root["data"]["expiration"].int == nil {
                throw QinglongFailure(message: "面板未返回有效的访问令牌。")
            }
            try require(selected)
            outcome = "收到响应"
            return root
        } catch let failure as QinglongFailure {
            outcome = failure.status == nil ? "响应格式异常" : "面板拒绝请求"
            throw failure
        } catch {
            outcome = error is QinglongProxySetupFailure ? "未发送：Sora 转发目标未配置或无效"
                : error is FRPHTTPUnavailable ? "未发送：FRP 会话不可用"
                : error is CancellationError || (error as? URLError)?.code == .cancelled ? "已取消" : "传输失败"
            throw error
        }
    }

    private static func response(_ data: Data, response: URLResponse) throws -> QinglongJSON {
        guard let http = response as? HTTPURLResponse else { throw QinglongFailure(message: "面板响应无效。") }
        let root = try? JSONDecoder().decode(QinglongJSON.self, from: data)
        let code = root?["code"].int
        let status = (200..<300).contains(http.statusCode) ? code ?? http.statusCode : http.statusCode
        guard (200..<300).contains(http.statusCode), code == 200, let root else {
            let message: String
            switch status {
            case 401: message = "应用凭据或 Token 已失效，请检查连接设置后重新刷新。"
            case 403: message = "没有此模块权限，请在青龙应用设置中授权后刷新。"
            case 404, 410: message = "当前青龙版本未提供此接口，或资源已不存在。"
            case 409: message = "远端内容发生变化，请重新读取后再编辑。"
            case 413: message = "内容超过面板允许的大小，未完成保存。"
            case 300..<400: message = "面板返回重定向，请配置最终访问地址。"
            default: message = "青龙请求失败（\(status)），请检查参数或面板状态。"
            }
            throw QinglongFailure(message: message, status: status, outcomeUnknown: !(200..<500).contains(status))
        }
        return root
    }

    func list(_ resource: QinglongResource) async throws -> [QinglongItem] {
        if resource == .tasks {
            var result: [QinglongItem] = [], seen = Set<String>()
            for page in 1...100 {
                let root = try await call([resource.rawValue], query: [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "size", value: "100")])
                let data = root["data"], items = try QinglongParsing.items(data, resource: resource)
                for item in items {
                    guard seen.insert(item.id).inserted else { throw QinglongFailure(message: "任务分页发生变化，请重新刷新。") }
                    result.append(item)
                }
                if let total = data["total"].int {
                    if result.count >= total { return result }
                    if items.isEmpty { throw QinglongFailure(message: "任务列表未完整返回，请重新刷新。") }
                } else { return result }
            }
            throw QinglongFailure(message: "任务数量超过单次读取上限。")
        }
        let path = resource == .configs ? ["configs", "files"] : [resource.rawValue]
        return try QinglongParsing.items(try await call(path)["data"], resource: resource)
    }

    func file(_ item: QinglongItem) async throws -> String {
        try QinglongParsing.file(item.filename, directory: item.directory)
        let query: [URLQueryItem] = item.resource == .configs
            ? [URLQueryItem(name: "path", value: item.filePath)]
            : [URLQueryItem(name: "file", value: item.filename), URLQueryItem(name: "path", value: item.directory)]
        let data = try await call([item.resource.rawValue, "detail"], query: query)["data"]
        if case .string(let text) = data { return text }
        if case .string(let text) = data["content"] { return text }
        throw QinglongFailure(message: "面板返回的文件内容格式不受支持。")
    }

    func saveFile(_ item: QinglongItem, content: String, creating: Bool = false) async throws {
        try QinglongParsing.file(item.filename, directory: item.directory)
        let body: QinglongJSON = item.resource == .configs
            ? .fields(["name": item.filePath, "content": content])
            : .fields(["filename": item.filename, "path": item.directory, "content": content])
        _ = try await call(item.resource == .configs ? ["configs", "save"] : ["scripts"], method: creating || item.resource == .configs ? "POST" : "PUT", body: body)
    }

    func createScriptDirectory(name: String, directory: String) async throws {
        try QinglongParsing.file(name, directory: directory)
        try QinglongScriptTree.path(name, allowsRoot: false)
        try QinglongScriptTree.path(directory)
        let entries = try await list(.scripts)
        guard directory.isEmpty || entries.contains(where: { $0.isDirectory && $0.filePath == directory }) else { throw QinglongFailure(message: "创建位置已不存在，请重新打开目录。") }
        let target = [directory, name].filter { !$0.isEmpty }.joined(separator: "/")
        guard !entries.contains(where: { $0.filePath == target }) else { throw QinglongFailure(message: "此目录已存在同名文件或文件夹。") }
        // The API requires filename even for its directory-creation branch.
        _ = try await call(["scripts"], method: "POST", body: .fields(["filename": name, "path": directory, "directory": name]))
    }

    func relocateScript(_ item: QinglongItem, name: String, directory: String) async throws {
        let entries = try await list(.scripts)
        let target = try QinglongScriptTree.destination(for: item, name: name, directory: directory, entries: entries)
        // rename joins both names against path. Root-relative names support moving
        // files AND whole folders in one request, without copying/deleting content.
        _ = try await call(["scripts", "rename"], method: "PUT", body: .fields(["path": "", "filename": item.filePath, "newFilename": target]))
    }

    func createDependency(name: String, type: QinglongDependencyType) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw QinglongFailure(message: "请输入依赖包名。") }
        let dependency: QinglongJSON = .object(["name": .string(name), "type": .number(Double(type.rawValue))])
        _ = try await call([QinglongResource.dependencies.rawValue], method: "POST", body: .array([dependency]))
    }

    func saveEnvironment(_ item: QinglongItem?, fields: [String: String], enabled: Bool) async throws -> QinglongEnvironmentSaveResult {
        let payload = item?.editPayload(fields) ?? .fields(fields)
        let root = try await call(["envs"], method: item == nil ? "POST" : "PUT", body: item == nil ? .array([payload]) : payload)
        let raw = root["data"].array?.first ?? root["data"]
        let returned = QinglongItem(resource: .envs, raw: raw)
        let saved = returned.numberID != nil ? returned : item
        guard let saved, saved.numberID != nil else {
            return QinglongEnvironmentSaveResult(item: nil, stateError: "变量内容已保存，但面板未返回变量编号。请关闭后核对列表，不要重复新增。")
        }
        if (item?.disabled ?? false) == enabled {
            do { try await action(enabled ? "enable" : "disable", item: saved) }
            catch { return QinglongEnvironmentSaveResult(item: saved, stateError: "变量内容已保存，启用状态未确认：" + error.localizedDescription) }
        }
        return QinglongEnvironmentSaveResult(item: saved, stateError: nil)
    }

    func saveTask(_ item: QinglongItem?, fields: [String: String], enabled: Bool?) async throws -> QinglongTaskSaveResult {
        var values = fields
        if item == nil, values["name"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { values.removeValue(forKey: "name") }
        let payload = item?.editPayload(values) ?? .fields(values)
        let root: QinglongJSON
        do { root = try await call(["crons"], method: item == nil ? "POST" : "PUT", body: payload) }
        catch let failure as QinglongFailure where item == nil && failure.outcomeUnknown {
            return QinglongTaskSaveResult(item: nil, stateError: "任务创建结果未确认，请关闭后回到列表核对，不要重复新增。")
        }
        let raw = root["data"].array?.first ?? root["data"]
        let returned = QinglongItem(resource: .tasks, raw: raw)
        guard let saved = returned.numberID != nil ? returned : item, saved.numberID != nil else {
            return QinglongTaskSaveResult(item: nil, stateError: "任务内容已保存，但面板未返回任务编号。请关闭后核对列表，不要重复新增。")
        }
        if let enabled {
            do { try await action(enabled ? "enable" : "disable", item: saved) }
            catch { return QinglongTaskSaveResult(item: saved, stateError: "任务内容已保存，自动执行状态未确认：" + error.localizedDescription) }
        }
        return QinglongTaskSaveResult(item: saved, stateError: nil)
    }

    func action(_ action: String, item: QinglongItem) async throws {
        guard let id = item.numberID else { throw QinglongFailure(message: "此资源缺少有效编号。") }
        _ = try await call([item.resource.rawValue, action], method: "PUT", body: .array([.number(Double(id))]))
    }

    func delete(_ item: QinglongItem) async throws {
        let body: QinglongJSON
        if item.resource == .scripts {
            try QinglongParsing.file(item.filename, directory: item.directory)
            try QinglongScriptTree.path(item.filePath, allowsRoot: false)
            let entries = try await list(.scripts)
            guard entries.contains(where: { $0.filePath == item.filePath && $0.isDirectory == item.isDirectory }) else { throw QinglongFailure(message: "文件或目录已改变，请刷新列表。") }
            body = .fields(["filename": item.filename, "path": item.directory, "type": item.isDirectory ? "directory" : "file"])
        } else {
            guard let id = item.numberID else { throw QinglongFailure(message: "此资源缺少有效编号。") }
            body = .array([.number(Double(id))])
        }
        _ = try await call([item.resource.rawValue], method: "DELETE", body: body)
    }

    func log(_ item: QinglongItem) async throws -> String {
        guard let id = item.numberID else { throw QinglongFailure(message: "任务编号无效。") }
        let root = try await call([item.resource.rawValue, String(id), "log"], query: [URLQueryItem(name: "tail", value: "true"), URLQueryItem(name: "limit", value: "262144")])
        if case .string(let value) = root["data"] { return value }
        if case .string(let value) = root["data"]["content"] { return value }
        throw QinglongFailure(message: "日志尚未生成，或当前面板的日志格式不受支持。")
    }
    func latestOutcome(_ item: QinglongItem) async throws -> QinglongOutcome? {
        guard let id = item.numberID else { return nil }
        let root = try await call(["crons", String(id), "instances"])
        guard let records = root["data"].array else { return nil }
        return records.max(by: { ($0["started_at"].int ?? 0) < ($1["started_at"].int ?? 0) }).map { QinglongOutcome(raw: $0) }
    }
}
