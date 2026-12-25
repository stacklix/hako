import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum LanguageModelFormat: String, Codable, CaseIterable, Identifiable {
    case openAI, responses, anthropic

    var id: Self { self }
    var title: String {
        switch self {
        case .openAI: "OpenAI 兼容 · Chat Completions"
        case .responses: "OpenAI · Responses"
        case .anthropic: "Anthropic 兼容 · Messages"
        }
    }
    var defaultURL: String {
        switch self {
        case .openAI, .responses: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        }
    }
    var route: [String] {
        switch self {
        case .openAI: ["chat", "completions"]
        case .responses: ["responses"]
        case .anthropic: ["messages"]
        }
    }
}

struct LanguageModelInfo: Equatable {
    let id: String
    let contextWindow: Int?
}

struct LanguageModelConfiguration: Codable, Equatable {
    var format = LanguageModelFormat.openAI {
        didSet { if format != oldValue { modelContextWindows = nil } }
    }
    var baseURL = LanguageModelFormat.openAI.defaultURL {
        didSet { if baseURL != oldValue { modelContextWindows = nil } }
    }
    var model = ""
    var imageModel: String?
    var token = "" {
        didSet { if token != oldValue { modelContextWindows = nil } }
    }
    var presetID: String? = nil
    var speed: LanguageModelSpeed? = nil
    var reasoningEffort: String? = nil
    var contextWindow: Int?
    var modelContextWindows: [String: Int]?

    var reportedContextWindow: Int? {
        modelContextWindows?[requestModel]
    }

    var effectiveContextWindow: Int? { contextWindow ?? reportedContextWindow }

    mutating func recordModels(_ models: [LanguageModelInfo]) {
        modelContextWindows = models.reduce(into: [:]) { windows, model in
            if let capacity = model.contextWindow { windows[model.id] = capacity }
        }
    }

    func endpoint() throws -> URL {
        if let preset = LanguageModelPreset.matching(self) {
            guard speed.map({ preset.speeds.contains($0) }) ?? true,
                  reasoningEffort.map({ preset.efforts.contains($0) }) ?? true else {
                throw LanguageModelError.invalid("所选模型不支持当前速度或推理强度，请重新选择。")
            }
        } else if (presetID != nil && LanguageModelProvider.matching(self) == nil) || speed != nil || reasoningEffort != nil {
            throw LanguageModelError.invalid("自定义接口请使用服务商默认参数，或重新选择内置模型。")
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LanguageModelError.invalid("请填写对话模型 ID。")
        }
        var url = try serviceRoot()
        for segment in format.route { url.appendPathComponent(segment) }
        return url
    }

    // Discovery and image generation share the configured prefix, even for a full chat endpoint.
    func serviceRoot() throws -> URL {
        guard let components = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil,
              components.query == nil, var url = components.url else {
            throw LanguageModelError.invalid("请填写有效的 HTTPS API 地址，地址中无需附加参数。")
        }
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              token.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw LanguageModelError.invalid("请填写有效的 API Token。")
        }
        let path = components.path.split(separator: "/")
        if path.suffix(format.route.count).map(String.init) == format.route {
            for _ in format.route { url.deleteLastPathComponent() }
        } else if path.isEmpty || (format == .anthropic && path.last != "v1") {
            url.appendPathComponent("v1")
        }
        return url
    }
}

struct LanguageModelProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var configuration = LanguageModelConfiguration()
}

enum LanguageModelScope: String, CaseIterable {
    case notebook, investment, financeData, victoriaLogs
}

struct LanguageModelSelection: Codable, Equatable {
    let profileID: UUID
    let format: LanguageModelFormat
    let baseURL: String
    let model: String?
    let imageModel: String?

    func belongs(to profile: LanguageModelProfile) -> Bool {
        profileID == profile.id && format == profile.configuration.format && baseURL == profile.configuration.baseURL
    }
}

struct LanguageModelProfiles: Codable {
    private(set) var entries: [LanguageModelProfile] = []
    private(set) var selectedID: UUID?
    private var modelSelections: [String: LanguageModelSelection]?
    var active: LanguageModelProfile? { entries.first { $0.id == selectedID } ?? entries.first }

    func selection(for scope: LanguageModelScope) -> LanguageModelSelection? {
        guard let profile = active, let selection = modelSelections?[scope.rawValue], selection.belongs(to: profile) else { return nil }
        return selection
    }

    func profile(for scope: LanguageModelScope) -> LanguageModelProfile? {
        guard var profile = active else { return nil }
        guard let selection = selection(for: scope) else { return profile }
        if let model = selection.model {
            profile.configuration.selectModel(model)
            profile.name = LanguageModelPreset.matching(profile.configuration)?.title ?? profile.configuration.model
        }
        if let image = selection.imageModel { profile.configuration.imageModel = image.isEmpty ? nil : image }
        return profile
    }

    mutating func setModels(_ model: String?, imageModel: String?, for scope: LanguageModelScope,
                           expected: LanguageModelProfile, discovered: [LanguageModelInfo]? = nil) throws {
        guard let profile = active, profile == expected else {
            throw LanguageModelError.invalid("主应用的默认配置已变更，请重新打开模型选择。")
        }
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let image = imageModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let model, model.isEmpty { throw LanguageModelError.invalid("请选择模型。") }
        var configuration = profile.configuration
        if let model { configuration.selectModel(model) }
        _ = try configuration.endpoint()
        if let discovered, let index = entries.firstIndex(where: { $0.id == profile.id }) {
            entries[index].configuration.recordModels(discovered)
        }
        if model == nil && imageModel == nil {
            modelSelections?[scope.rawValue] = nil
            return
        }
        if modelSelections == nil { modelSelections = [:] }
        modelSelections?[scope.rawValue] = .init(profileID: profile.id, format: configuration.format,
            baseURL: configuration.baseURL, model: model, imageModel: image)
    }

    private static let storage = SecureStorage.namespace("me.stackli.hako.language-model")
    private static let account = "profiles"

    @MainActor
    static func load(using storage: any SecretStorage = Self.storage) throws -> Self {
        guard let data = try storage.read(account: account) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    mutating func upsert(_ profile: LanguageModelProfile) throws {
        var profile = profile
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profile.name.isEmpty else { throw LanguageModelError.invalid("请填写配置名称。") }
        guard !entries.contains(where: { $0.id != profile.id && $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) else {
            throw LanguageModelError.invalid("这个配置名称已被使用，请换一个名称。")
        }
        _ = try profile.configuration.endpoint()
        if let index = entries.firstIndex(where: { $0.id == profile.id }) { entries[index] = profile }
        else { entries.append(profile) }
        selectedID = active?.id
    }

    mutating func select(_ id: UUID) throws {
        guard entries.contains(where: { $0.id == id }) else { throw LanguageModelError.invalid("这项模型配置已被删除。") }
        selectedID = id
    }

    mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        modelSelections = modelSelections?.filter { $0.value.profileID != id }
        selectedID = active?.id
    }

    @MainActor
    @discardableResult
    static func update(using storage: any SecretStorage = Self.storage, _ change: (inout Self) throws -> Void) throws -> Self {
        var profiles = try load(using: storage)
        try change(&profiles)
        try profiles.persist(using: storage)
        return profiles
    }

    @MainActor
    private func persist(using storage: any SecretStorage) throws {
        try storage.save(JSONEncoder().encode(self), account: Self.account, accessibility: .whenUnlocked)
        #if os(iOS) && !HAKO_SHARE_EXTENSION
        do { try HakoShareBridge.publishModel(self) }
        catch { HakoLog.record(.hako, .warning, "分享扩展模型配置尚未同步", detail: "主应用配置已保存，下次打开 Hako 时重试同步。") }
        #endif
    }
}

enum LanguageModelError: LocalizedError {
    case invalid(String)
    case response(Int)
    case rejected(Int, String)
    case unreadable
    case connection(URLError.Code, retries: Int)
    case incompleteResponse(retries: Int)

    // Manual retries are separate from the transport's bounded automatic retries.
    var allowsManualRetry: Bool {
        if case .invalid = self { return false }
        return true
    }

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .response(401), .response(403): "模型服务拒绝了认证，请检查 API Token 和模型权限。"
        case .response(404): "找不到模型或 API 路径，请核对 API 格式、地址和模型 ID。"
        case .response(413): "模型服务拒绝了这次请求，请减少图片大小或新开对话。"
        case .response(429): "模型服务请求受限，请稍后重试。"
        case .response(let code): "模型请求失败（HTTP \(code)）。"
        case .rejected(let code, let detail): "模型服务拒绝了请求（HTTP \(code)）。\(detail)"
        case .unreadable: "模型返回的内容无法读取，请检查 API 兼容格式。"
        case .incompleteResponse(let retries): "模型响应提前结束，内容未收全，已自动重试 \(retries) 次。请重试或检查模型接口。"
        case .connection(let code, let retries):
            switch code {
            case .notConnectedToInternet: "当前无法连接网络，请恢复网络后重试。"
            case .timedOut: "模型回复等待超时，已自动重试 \(retries) 次，请稍后重试。"
            case .networkConnectionLost: "模型服务连接中途断开，已自动重试 \(retries) 次，请稍后重试。"
            default: "暂时无法连接模型服务，请检查网络与接口地址后重试（\(code.rawValue)）。"
            }
        }
    }
}

struct LanguageModelTool {
    let name: String
    let description: String
    let properties: [String: [String: Any]]
    let required: [String]
    var parameterVariants: [[String: Any]] = []

    static func skillLoader(_ names: [String]) -> Self {
        .init(name: "load_skills", description: "按任务选择内置技能，可一次加载多项，本轮有效。",
              properties: ["skills": ["type": "array", "items": ["type": "string", "enum": names],
                                      "minItems": 1, "maxItems": names.count]], required: ["skills"])
    }

    func definition(for format: LanguageModelFormat) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "required": required,
                                     "additionalProperties": false]
        if !parameterVariants.isEmpty { schema["oneOf"] = parameterVariants }
        switch format {
        case .openAI:
            return ["type": "function", "function": ["name": name, "description": description, "parameters": schema]]
        case .responses:
            return ["type": "function", "name": name, "description": description, "parameters": schema, "strict": false]
        case .anthropic:
            return ["name": name, "description": description, "input_schema": schema]
        }
    }
}

struct LanguageModelCall {
    let id: String
    let name: String
    let arguments: [String: Any]?
    var rawArguments: String? = nil
}

struct LanguageModelReply {
    let message: [String: Any]
    let text: String
    let calls: [LanguageModelCall]
    var outputItems: [[String: Any]]? = nil
    var inputTokens: Int?
    var outputTokens: Int?
    var messages: [[String: Any]] { outputItems ?? [message] }
}

enum LanguageModelRequestProgress: Equatable, Sendable {
    case sending, waitingForResponse, receiving, receivedResponse
    case retrying(Int)

    var title: String {
        switch self {
        case .sending: "正在发送请求…"
        case .waitingForResponse: "请求已发送，等待模型响应…"
        case .receiving: "正在接收模型回复…"
        case .receivedResponse: "已收到响应，正在处理…"
        case .retrying(let attempt): "请求未完成，准备重试（\(attempt)/2）…"
        }
    }
}

struct LanguageModelClient {
    let configuration: LanguageModelConfiguration
    var requestsReasoningSummary = false
    var requestsWebSearch = false
    /// Opt in for prompts that reuse a stable tool schema across requests.
    var stablePromptEncoding = false
    typealias Transport = (URLRequest) async throws -> LanguageModelHTTPStream
    private let transport: Transport
    private let retryDelay: (Int) async throws -> Void

    init(configuration: LanguageModelConfiguration,
         transport: @escaping Transport = { LanguageModelStreamDelegate.open($0) },
         retryDelay: @escaping (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.configuration = configuration
        self.transport = transport
        self.retryDelay = retryDelay
    }

    func userMessage(_ text: String, images: [Data] = []) -> [String: Any] {
        if configuration.format == .openAI, images.isEmpty { return ["role": "user", "content": text] }
        var parts: [[String: Any]] = []
        if !text.isEmpty { parts.append(["type": configuration.format == .responses ? "input_text" : "text", "text": text]) }
        for image in images {
            let data = image.base64EncodedString()
            switch configuration.format {
            case .openAI: parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + data]])
            case .responses: parts.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + data])
            case .anthropic: parts.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data]])
            }
        }
        return ["role": "user", "content": parts]
    }

    func toolMessages(_ results: [(LanguageModelCall, String)]) -> [[String: Any]] {
        switch configuration.format {
        case .openAI:
            return results.map { ["role": "tool", "tool_call_id": $0.0.id, "content": $0.1] }
        case .responses:
            return results.map { ["type": "function_call_output", "call_id": $0.0.id, "output": $0.1] }
        case .anthropic:
            let content = results.map { ["type": "tool_result", "tool_use_id": $0.0.id, "content": $0.1] }
            return [["role": "user", "content": content]]
        }
    }

    func request(system: String, messages: [[String: Any]], tools: [LanguageModelTool]) throws -> URLRequest {
        if LanguageModelPreset.matching(configuration)?.images == false,
           messages.contains(where: { message in
               (message["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "image_url" }
           }) {
            throw LanguageModelError.invalid("当前模型不支持图片，请切换到支持图片的内置模型。")
        }
        var request = URLRequest(url: try configuration.endpoint())
        request.timeoutInterval = LanguageModelTimeout.idle
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let token = configuration.token.trimmingCharacters(in: .whitespacesAndNewlines)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body: [String: Any] = ["model": configuration.model.trimmingCharacters(in: .whitespacesAndNewlines), "stream": true]
        let definitions = tools.map { $0.definition(for: configuration.format) }
        if !definitions.isEmpty { body["tools"] = definitions }
        switch configuration.format {
        case .openAI:
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            body["messages"] = [["role": "system", "content": system]] + messages
        case .responses:
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            body["instructions"] = system
            body["input"] = messages
            body["store"] = false
            body["include"] = ["reasoning.encrypted_content"]
        case .anthropic:
            request.setValue(token, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["system"] = system
            body["messages"] = messages
            body["max_tokens"] = 4096
        }
        applyPreset(to: &body)
        if requestsWebSearch {
            guard tools.isEmpty else { throw LanguageModelError.invalid("网页检索请求不能同时修改笔记。") }
            switch configuration.format {
            case .responses:
                body["tools"] = [["type": "web_search"]]
                body["tool_choice"] = "required"
            case .anthropic:
                body["tools"] = [["type": "web_search_20250305", "name": "web_search", "max_uses": 2] as [String: Any]]
            case .openAI:
                throw LanguageModelError.invalid("当前接口未提供内置网页搜索。")
            }
        }
        if requestsReasoningSummary, configuration.format == .responses,
           LanguageModelPreset.matching(configuration)?.provider == .openAI,
           configuration.reasoningEffort != "none" {
            var reasoning = body["reasoning"] as? [String: String] ?? [:]
            reasoning["summary"] = "auto"
            body["reasoning"] = reasoning
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: stablePromptEncoding ? [.sortedKeys] : [])
        return request
    }

    func complete(system: String, messages: [[String: Any]], tools: [LanguageModelTool] = [],
                  onProgress: (@MainActor @Sendable (LanguageModelRequestProgress) -> Void)? = nil,
                  onContent: (@MainActor @Sendable (LanguageModelStreamContent) -> Void)? = nil) async throws -> LanguageModelReply {
        let request = try request(system: system, messages: messages, tools: tools)
        let requestID = UUID().uuidString
        // Retry only the model HTTP exchange. Tools and confirmed ledger writes are outside this loop.
        for attempt in 0...2 {
            try Task.checkCancellation()
            await onContent?(.init())
            await onProgress?(.sending)
            let started = ContinuousClock.now
            var status: Int?
            var receivedBytes = 0
            var errorBody = Data()
            var lastDataAt: ContinuousClock.Instant?
            do {
                let stream = try await transport(request)
                defer { stream.cancel() }
                var decoder = LanguageModelSSEDecoder()
                var accumulator = LanguageModelStreamAccumulator(format: configuration.format)
                var receiving = false
                var lastContent = LanguageModelStreamContent()
                var lastUpdate = started
                for try await event in stream.events {
                    try Task.checkCancellation()
                    switch event {
                    case .sent:
                        if !receiving { await onProgress?(.waitingForResponse) }
                    case .response(let response):
                        guard let http = response as? HTTPURLResponse else { throw LanguageModelError.unreadable }
                        status = http.statusCode
                        if !(200..<300).contains(http.statusCode) { continue }
                        if let type = http.mimeType, type != "text/event-stream" {
                            throw LanguageModelError.invalid("模型接口没有返回流式响应，请检查接口是否支持流式输出。")
                        }
                    case .data(let data):
                        receivedBytes += data.count
                        lastDataAt = .now
                        guard status != nil else { throw LanguageModelError.unreadable }
                        if let status, !(200..<300).contains(status) {
                            errorBody.append(data.prefix(max(0, 32_768 - errorBody.count)))
                            if errorBody.count >= 32_768 { throw apiError(status: status, data: errorBody) }
                            continue
                        }
                        let events = try decoder.append(data)
                        if !events.isEmpty && !receiving {
                            receiving = true
                            await onProgress?(.receiving)
                        }
                        for event in events { try accumulator.append(event) }
                        if accumulator.content != lastContent,
                           lastContent == .init() || lastUpdate.duration(to: .now) >= .milliseconds(80) {
                            lastContent = accumulator.content
                            lastUpdate = .now
                            await onContent?(lastContent)
                        }
                    }
                    if accumulator.finished { break }
                }
                try Task.checkCancellation()
                if let status, !(200..<300).contains(status) { throw apiError(status: status, data: errorBody) }
                var reply = try decode(accumulator.response())
                reply.inputTokens = accumulator.inputTokens
                reply.outputTokens = accumulator.outputTokens
                await onContent?(accumulator.content)
                await onProgress?(.receivedResponse)
                record(request, id: requestID, attempt: attempt, started: started, status: status,
                       receivedBytes: receivedBytes, lastDataAt: lastDataAt)
                return reply
            } catch {
                let error: Error = status.map { !(200..<300).contains($0) } == true
                    ? apiError(status: status!, data: errorBody) : error
                record(request, id: requestID, attempt: attempt, started: started, status: status,
                       receivedBytes: receivedBytes, lastDataAt: lastDataAt, error: error)
                try Task.checkCancellation()
                let failure: LanguageModelError
                switch error {
                case LanguageModelError.incompleteResponse:
                    failure = .incompleteResponse(retries: attempt)
                case let network as URLError where network.code != .cancelled:
                    failure = .connection(network.code, retries: attempt)
                    let transient: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed]
                    guard transient.contains(network.code) else { throw failure }
                default: throw error
                }
                guard attempt < 2 else { throw failure }
                await onProgress?(.retrying(attempt + 1))
                try await retryDelay(attempt + 1)
            }
        }
        throw LanguageModelError.unreadable
    }

    private func record(_ request: URLRequest, id: String, attempt: Int, started: ContinuousClock.Instant,
                        status: Int?, receivedBytes: Int, lastDataAt: ContinuousClock.Instant?, error: Error? = nil) {
        let duration = started.duration(to: .now).components
        let elapsed = Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
        let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
        let idleDuration = (lastDataAt ?? started).duration(to: .now).components
        let idleSeconds = Double(idleDuration.seconds) + Double(idleDuration.attoseconds) / 1e18
        var cause = error.map { $0 as NSError }.map { "\n错误：\($0.domain) \($0.code)" } ?? ""
        if let error, case LanguageModelError.incompleteResponse = error { cause += "\n原因：响应结束但未收到流式完成标记" }
        // Deliberately exclude the URL path, headers, prompt, images, tool data and response body.
        let detail = "请求编号：\(id)\n服务：\(request.url?.host ?? "未知")\n格式：\(configuration.format.rawValue)"
            + "\n尝试：\(attempt + 1)/3\n请求大小：\(request.httpBody?.count ?? 0) bytes"
            + "\n已接收：\(receivedBytes) bytes\n距最近数据：" + String(format: "%.1f 秒", idleSeconds)
            + "\n无数据等待上限：\(Int(LanguageModelTimeout.idle)) 秒"
            + "\nHTTP：\(status.map(String.init) ?? "未收到完整响应")\n耗时：\(String(format: "%.0f", elapsed)) ms" + cause
        HakoLog.record(.hako, error == nil ? .info : cancelled ? .warning : .error, "模型请求", detail: detail)
    }

    func decode(_ data: Data) throws -> LanguageModelReply {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LanguageModelError.unreadable
        }
        switch configuration.format {
        case .responses:
            guard let output = body["output"] as? [[String: Any]] else { throw LanguageModelError.unreadable }
            let calls = try output.filter { $0["type"] as? String == "function_call" }.map { item in
                guard let id = item["call_id"] as? String, !id.isEmpty, let name = item["name"] as? String, !name.isEmpty,
                      let arguments = item["arguments"] as? String,
                      let parsed = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any] else {
                    throw LanguageModelError.unreadable
                }
                return LanguageModelCall(id: id, name: name, arguments: parsed, rawArguments: arguments)
            }
            let text = output.filter { $0["type"] as? String == "message" }
                .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .compactMap { $0["text"] as? String ?? $0["refusal"] as? String }.joined(separator: "\n")
            return .init(message: ["role": "assistant", "content": text], text: text, calls: calls, outputItems: output)
        case .openAI:
            guard let choices = body["choices"] as? [[String: Any]], let choice = choices.first,
                  let message = choice["message"] as? [String: Any] else { throw LanguageModelError.unreadable }
            let calls = try (message["tool_calls"] as? [[String: Any]] ?? []).map { call in
                guard let id = call["id"] as? String, let function = call["function"] as? [String: Any],
                      let name = function["name"] as? String else { throw LanguageModelError.unreadable }
                let args = (function["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
                return LanguageModelCall(id: id, name: name, arguments: args as? [String: Any], rawArguments: function["arguments"] as? String)
            }
            var continuation: [String: Any] = ["role": "assistant", "content": message["content"] ?? NSNull()]
            if !calls.isEmpty { continuation["tool_calls"] = message["tool_calls"] }
            if let reasoning = message["reasoning_content"] as? String { continuation["reasoning_content"] = reasoning }
            let text = message["content"] as? String ?? message["refusal"] as? String ?? ""
            if calls.isEmpty, message["content"] as? String == nil { continuation["content"] = text }
            return LanguageModelReply(message: continuation, text: text, calls: calls)
        case .anthropic:
            guard let parts = body["content"] as? [[String: Any]] else { throw LanguageModelError.unreadable }
            let calls = try parts.filter { $0["type"] as? String == "tool_use" }.map { part in
                guard let id = part["id"] as? String, let name = part["name"] as? String else {
                    throw LanguageModelError.unreadable
                }
                let input = part["input"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]) }
                return LanguageModelCall(id: id, name: name, arguments: part["input"] as? [String: Any],
                                         rawArguments: input.map { String(decoding: $0, as: UTF8.self) })
            }
            let text = parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            return LanguageModelReply(message: ["role": "assistant", "content": parts], text: text, calls: calls)
        }
    }
}
