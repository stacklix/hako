import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension InvestmentAgentTests {
    static func modelDiscoveryAndImages() throws {
        let root = "https://fixture.invalid/gateway/v1"
        var config = LanguageModelConfiguration(format: .responses, baseURL: root + "/responses", token: "fixture")
        let discovery = try LanguageModelMedia(configuration: config).modelsRequest()
        precondition(discovery.url?.absoluteString == root + "/models" && discovery.httpMethod == "GET")
        precondition(discovery.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        let list = try LanguageModelMedia.modelList(Data(#"{"data":[{"id":"text"},{"id":"art"},{"id":"text"},{"id":" "}]}"#.utf8))
        precondition(list.map(\.id) == ["art", "text"])
        precondition((try? LanguageModelMedia.modelList(Data("{}".utf8))) == nil)
        precondition((try? LanguageModelMedia(configuration: config).imageRequest(prompt: "sun")) == nil)
        config.model = "chat"
        config.format = .openAI
        config.baseURL = root + "/chat/completions"
        config.imageModel = "art"
        let saved = try JSONDecoder().decode(LanguageModelConfiguration.self, from: JSONEncoder().encode(config))
        precondition(saved == config)
        let client = LanguageModelMedia(configuration: saved)
        let chat = try config.endpoint()
        precondition(chat.absoluteString == config.baseURL)
        for test in [true, false] {
            let request = try client.imageRequest(prompt: "sun", test: test)
            precondition(request.url?.absoluteString == root + "/images/generations" && request.httpMethod == "POST")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(json["model"] as? String == "art" && json["prompt"] as? String == "sun")
            precondition(json["n"] as? Int == 1 && json["size"] as? String == "1024x1024")
            precondition(json["quality"] as? String == (test ? "low" : nil))
            precondition(json["token"] == nil && json["messages"] == nil)
        }
        precondition((try? client.imageRequest(prompt: " ")) == nil)
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let image = try LanguageModelMedia.imageData(JSONSerialization.data(withJSONObject: ["data": [["b64_json": png]]]))
        precondition(image == Data(base64Encoded: png))
        precondition((try? LanguageModelMedia.imageData(Data(#"{"data":[{"b64_json":"!"}]}"#.utf8))) == nil)
        config.format = .anthropic
        precondition(config.generationModel == nil)
        config.baseURL = "http://fixture.invalid"
        precondition((try? LanguageModelMedia(configuration: config).modelsRequest()) == nil)
    }

    static func modelContextCapacity() throws {
        let data = Data(#"{"data":[{"id":" text ","context_length":1048576},{"id":"text","context_length":262144},{"id":"claude","max_input_tokens":200000,"max_tokens":32768},{"id":"missing","max_tokens":99999},{"id":"zero","context_length":0},{"id":"negative","context_length":-1},{"id":"invalid","context_length":"huge"},{"id":"fraction","context_length":1.5},{"id":"overflow","context_length":999999999999999999999999},{"id":" "}]}"#.utf8)
        let models = try LanguageModelMedia.modelList(data)
        precondition(models.count == 8)
        precondition(models.first { $0.id == "text" }?.contextWindow == 262144)
        precondition(models.first { $0.id == "claude" }?.contextWindow == 200000)
        for id in ["missing", "zero", "negative", "invalid", "fraction", "overflow"] {
            precondition(models.first { $0.id == id }?.contextWindow == nil)
        }
        var configuration = LanguageModelConfiguration(baseURL: "https://fixture.invalid/v1", model: "text", token: "fixture")
        configuration.recordModels(models)
        precondition(configuration.effectiveContextWindow == 262144)
        configuration.contextWindow = 128000
        precondition(configuration.effectiveContextWindow == 128000)
        configuration.selectModel("claude")
        precondition(configuration.contextWindow == nil && configuration.effectiveContextWindow == 200000)
        configuration.selectModel("missing")
        precondition(configuration.effectiveContextWindow == nil)
        configuration.selectModel("text")
        let saved = try JSONDecoder().decode(LanguageModelConfiguration.self, from: JSONEncoder().encode(configuration))
        precondition(saved == configuration && saved.effectiveContextWindow == 262144)
        for mutation in 0..<3 {
            var changed = saved
            if mutation == 0 { changed.token = "new-fixture" }
            if mutation == 1 { changed.baseURL = "https://other.invalid/v1" }
            if mutation == 2 { changed.format = .anthropic }
            precondition(changed.modelContextWindows == nil && changed.effectiveContextWindow == nil)
        }
        configuration.recordModels(try LanguageModelMedia.modelList(Data(#"{"data":[{"id":"text"}]}"#.utf8)))
        precondition(configuration.reportedContextWindow == nil)

        let preset = LanguageModelPreset.all.first { $0.provider == .kimiCode }!
        preset.configure(&configuration)
        configuration.token = "fixture"
        configuration.recordModels([.init(id: preset.model, contextWindow: 1048576),
                                    .init(id: preset.fastModel!, contextWindow: 262144)])
        precondition(configuration.effectiveContextWindow == 1048576)
        configuration.speed = .fast
        precondition(configuration.requestModel == preset.fastModel && configuration.effectiveContextWindow == 262144)
        configuration.selectModel("unknown-model")
        precondition(configuration.effectiveContextWindow == nil)

        var profiles = LanguageModelProfiles()
        configuration.selectModel(preset.model)
        let profile = LanguageModelProfile(name: "Fixture", configuration: configuration)
        try profiles.upsert(profile)
        try profiles.setModels(preset.fastModel, imageModel: nil, for: .notebook, expected: profile)
        precondition(profiles.profile(for: .notebook)?.configuration.effectiveContextWindow == 262144)
        precondition(profiles.active?.configuration.effectiveContextWindow == 1048576)
        try profiles.setModels("fresh-model", imageModel: nil, for: .financeData, expected: profile,
                               discovered: [.init(id: "fresh-model", contextWindow: 96000)])
        let restored = try JSONDecoder().decode(LanguageModelProfiles.self, from: JSONEncoder().encode(profiles))
        precondition(restored.profile(for: .financeData)?.configuration.effectiveContextWindow == 96000)
        precondition(restored.active?.configuration.model == preset.model)
    }

    static func modelPresetsConfigureOnlySupportedParameters() throws {
        try modelDiscoveryAndImages()
        try modelContextCapacity()
        try interfaceModelsKeepTheirProvider()
        try childModelsInheritOnlyTheMainConnection()
        precondition(Set(LanguageModelPreset.all.map(\.provider)) == Set(LanguageModelProvider.allCases))
        precondition(Set(LanguageModelPreset.all.map(\.id)).count == LanguageModelPreset.all.count)
        for preset in LanguageModelPreset.all {
            for speed in preset.speeds {
                for effort in preset.efforts.map(Optional.some) + [nil] {
                    var configuration = LanguageModelConfiguration()
                    preset.configure(&configuration)
                    configuration.token = "test-key"
                    configuration.speed = speed
                    configuration.reasoningEffort = effort
                    let client = LanguageModelClient(configuration: configuration)
                    let request = try client.request(system: "Test", messages: [client.userMessage("Hello")], tools: [])
                    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                    precondition(body["tools"] == nil)
                    if preset.provider == .openAI || preset.provider == .claude {
                        var search = client
                        search.requestsWebSearch = true
                        let lookup = try search.request(system: "Test", messages: [client.userMessage("Query")], tools: [])
                        let json = try JSONSerialization.jsonObject(with: lookup.httpBody!) as! [String: Any]
                        let tools = json["tools"] as! [[String: Any]]
                        precondition(tools.count == 1)
                        precondition(tools[0]["type"] as? String == (preset.provider == .openAI ? "web_search" : "web_search_20250305"))
                        precondition(lookup.url == request.url)
                    }
                    precondition((body["reasoning"] as? [String: String])?["summary"] == nil)
                    var summarizing = client
                    summarizing.requestsReasoningSummary = true
                    let summaryRequest = try summarizing.request(system: "Test", messages: [client.userMessage("Hello")], tools: [])
                    let summaryBody = try JSONSerialization.jsonObject(with: summaryRequest.httpBody!) as! [String: Any]
                    var expected = body
                    if preset.provider == .openAI && effort != "none" {
                        var reasoning = ["summary": "auto"]
                        reasoning["effort"] = effort
                        expected["reasoning"] = reasoning
                    }
                    let actualJSON = try JSONSerialization.data(withJSONObject: summaryBody, options: .sortedKeys)
                    let expectedJSON = try JSONSerialization.data(withJSONObject: expected, options: .sortedKeys)
                    precondition(actualJSON == expectedJSON, "Unexpected parameters for \(preset.model)")
                    switch preset.provider {
                    case .openAI:
                        precondition(request.url?.path == "/v1/responses" && body["messages"] == nil)
                        precondition(body["service_tier"] as? String == (speed == .standard ? "default" : speed.rawValue))
                        precondition((body["reasoning"] as? [String: String])?["effort"] == effort)
                    case .claude:
                        precondition(body["reasoning_effort"] == nil && (body["output_config"] as? [String: String])?["effort"] == effort)
                        precondition((body["thinking"] as? [String: String])?["type"] == "adaptive")
                        precondition((body["speed"] as? String == "fast") == (speed == .fast))
                    case .kimi, .kimiCode:
                        precondition(body["model"] as? String == (speed == .fast ? preset.fastModel : preset.model))
                        precondition(body["service_tier"] == nil && body["reasoning_effort"] as? String == effort)
                    case .miniMax where preset.model == "MiniMax-M3":
                        precondition(body["reasoning_effort"] == nil)
                        precondition((body["thinking"] as? [String: String])?["type"] == effort.map { $0 == "none" ? "disabled" : "adaptive" })
                    default: precondition(body["reasoning_effort"] as? String == effort && body["service_tier"] == nil)
                    }
                    let restored = try JSONDecoder().decode(LanguageModelConfiguration.self, from: JSONEncoder().encode(configuration))
                    precondition(restored == configuration)
                }
            }
        }
        var configured = LanguageModelConfiguration()
        let sol = LanguageModelPreset.all.first { $0.model == "gpt-6.1-sol" }!
        sol.configure(&configured); configured.token = "private-token"
        configured.reasoningEffort = "none"
        do { _ = try configured.endpoint(); preconditionFailure("Sol must reject unsupported none reasoning") }
        catch LanguageModelError.invalid { }
        let kimi = LanguageModelPreset.all.first { $0.provider == .kimi }!
        kimi.configure(&configured)
        precondition(configured.token.isEmpty, "Changing vendors must clear the previous vendor's credential")
        configured.baseURL = "https://api.moonshot.cn/v1"; configured.token = "regional-key"
        kimi.configure(&configured)
        precondition(configured.token == "regional-key" && configured.baseURL == "https://api.moonshot.cn/v1")
        let code = LanguageModelPreset.all.first { $0.provider == .kimiCode }!
        code.configure(&configured)
        precondition(configured.token.isEmpty && configured.model == "k3.1-pro")
        precondition(LanguageModelProvider.kimi.title == "Kimi 开放平台" && code.provider.title == "Kimi Code")
        for endpoint in code.provider.endpoints {
            configured.baseURL = endpoint.url
            configured.token = "code-fixture-key"
            code.configure(&configured)
            precondition(configured.baseURL == endpoint.url && configured.token == "code-fixture-key")
            precondition(LanguageModelPreset.matching(configured)?.provider == .kimiCode)
            let request = try LanguageModelClient(configuration: configured).request(system: "Test", messages: [], tools: [])
            precondition(request.url?.absoluteString == endpoint.url + "/chat/completions")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer code-fixture-key")
            let discovery = try LanguageModelMedia(configuration: configured).modelsRequest()
            precondition(discovery.url?.absoluteString == endpoint.url + "/models")
            precondition(discovery.value(forHTTPHeaderField: "Authorization") == "Bearer code-fixture-key")
            precondition(!configured.supportsImageAPI, "Code must not advertise an image generation endpoint")
            configured.reasoningEffort = "none"
            do { _ = try configured.endpoint(); preconditionFailure("Kimi Code cannot disable thinking") }
            catch LanguageModelError.invalid { }
            configured.reasoningEffort = "high"
            let restored = try JSONDecoder().decode(LanguageModelConfiguration.self, from: JSONEncoder().encode(configured))
            precondition(LanguageModelPreset.matching(restored)?.id == code.id)
        }
        configured.baseURL = LanguageModelProvider.kimi.baseURL
        precondition(LanguageModelPreset.matching(configured) == nil, "Code preset must not match the Open Platform")
        configured.baseURL = code.provider.baseURL
        kimi.configure(&configured)
        precondition(configured.token.isEmpty && configured.model.hasPrefix("kimi-"))
        let pro = LanguageModelPreset.all.first { $0.model == "deepseek-v4-pro" }!
        pro.configure(&configured); configured.token = "test"
        let client = LanguageModelClient(configuration: configured)
        do { _ = try client.request(system: "", messages: [client.userMessage("", images: [Data([1])])], tools: []); preconditionFailure("Text-only model accepted an image") }
        catch LanguageModelError.invalid { }
    }

    static func childModelsInheritOnlyTheMainConnection() throws {
        var profiles = LanguageModelProfiles()
        precondition(profiles.profile(for: .notebook) == nil)
        var configuration = LanguageModelConfiguration()
        LanguageModelPreset.all.first { $0.provider == .openAI }!.configure(&configuration)
        configuration.token = "main-fixture-token"
        configuration.imageModel = "fixture-image-default"
        let main = LanguageModelProfile(name: "Main", configuration: configuration)
        try profiles.upsert(main)
        for scope in LanguageModelScope.allCases { precondition(profiles.profile(for: scope) == main) }
        try profiles.setModels("fixture-notebook", imageModel: "fixture-image-child", for: .notebook, expected: main)
        try profiles.setModels("fixture-finance", imageModel: nil, for: .financeData, expected: main)
        let notebook = profiles.profile(for: .notebook)!
        precondition(notebook.configuration.model == "fixture-notebook" && notebook.configuration.generationModel == "fixture-image-child")
        precondition(profiles.profile(for: .financeData)?.configuration.model == "fixture-finance")
        precondition(profiles.profile(for: .investment) == main && profiles.profile(for: .victoriaLogs) == main)
        precondition(profiles.active == main && profiles.entries == [main])
        let request = try LanguageModelClient(configuration: notebook.configuration).request(system: "Test", messages: [], tools: [])
        let endpoint = try main.configuration.endpoint()
        precondition(request.url == endpoint)
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer main-fixture-token")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        precondition(body["model"] as? String == "fixture-notebook" && body["reasoning"] == nil && body["service_tier"] == nil)
        let restored = try JSONDecoder().decode(LanguageModelProfiles.self, from: JSONEncoder().encode(profiles))
        precondition(restored.profile(for: .notebook) == notebook && restored.active == main)
        let selectionData = try JSONEncoder().encode(restored.selection(for: .notebook))
        precondition(!String(decoding: selectionData, as: UTF8.self).contains("main-fixture-token"))

        var changedDefault = main
        changedDefault.configuration.selectModel("fixture-new-default")
        try profiles.upsert(changedDefault)
        precondition(profiles.profile(for: .investment) == changedDefault)
        precondition(profiles.profile(for: .notebook)?.configuration.model == "fixture-notebook")
        do {
            try profiles.setModels("stale", imageModel: nil, for: .notebook, expected: main)
            preconditionFailure("A stale selection changed the current model")
        } catch LanguageModelError.invalid { }
        try profiles.setModels(nil, imageModel: "", for: .notebook, expected: changedDefault)
        precondition(profiles.profile(for: .notebook)?.configuration.model == "fixture-new-default")
        precondition(profiles.profile(for: .notebook)?.configuration.generationModel == nil)
        precondition(profiles.active?.configuration.generationModel == "fixture-image-default")
        try profiles.setModels(nil, imageModel: nil, for: .notebook, expected: changedDefault)
        precondition(profiles.profile(for: .notebook) == changedDefault)

        var other = LanguageModelProfile(name: "Other")
        LanguageModelPreset.all.first { $0.provider == .kimiCode }!.configure(&other.configuration)
        other.configuration.token = "other-fixture-token"
        try profiles.upsert(other)
        try profiles.select(other.id)
        precondition(profiles.selection(for: .financeData) == nil && profiles.profile(for: .financeData) == other)
        try profiles.select(main.id)
        precondition(profiles.profile(for: .financeData)?.configuration.model == "fixture-finance")
        var changedService = changedDefault
        changedService.configuration = other.configuration
        try profiles.upsert(changedService)
        precondition(profiles.selection(for: .financeData) == nil && profiles.profile(for: .financeData) == changedService)
        try profiles.setModels("fixture-code-child", imageModel: nil, for: .financeData, expected: changedService)
        precondition(profiles.profile(for: .financeData)?.configuration.token == "other-fixture-token")
        precondition(LanguageModelProvider.matching(profiles.profile(for: .financeData)!.configuration) == .kimiCode)
        profiles.remove(changedService.id)
        precondition(profiles.active == other && profiles.selection(for: .financeData) == nil)
    }

    static func interfaceModelsKeepTheirProvider() throws {
        let ids = try LanguageModelMedia.modelList(Data(#"{"data":[{"id":"fixture-next"},{"id":"fixture-other"}]}"#.utf8))
        for provider in LanguageModelProvider.allCases {
            let preset = LanguageModelPreset.all.first { $0.provider == provider }!
            for endpoint in provider.endpoints {
                var configuration = LanguageModelConfiguration()
                preset.configure(&configuration)
                configuration.baseURL = endpoint.url
                configuration.token = "provider-fixture-key"
                configuration.imageModel = "fixture-image"
                configuration.contextWindow = 128_000
                for id in ids.map(\.id) {
                    configuration.selectModel(id)
                    precondition(LanguageModelProvider.matching(configuration) == provider)
                    precondition(configuration.baseURL == endpoint.url && configuration.token == "provider-fixture-key")
                    precondition(configuration.format == provider.format && configuration.imageModel == "fixture-image")
                    precondition(configuration.contextWindow == nil && configuration.speed == nil && configuration.reasoningEffort == nil)
                    precondition(LanguageModelPreset.matching(configuration) == nil)
                    let restored = try JSONDecoder().decode(LanguageModelConfiguration.self, from: JSONEncoder().encode(configuration))
                    precondition(LanguageModelProvider.matching(restored) == provider && restored == configuration)
                    precondition(restored.supportsImageAPI == (provider == .openAI))
                    let client = LanguageModelClient(configuration: restored)
                    let request = try client.request(system: "Test", messages: [], tools: [])
                    let expected = endpoint.url + "/" + provider.format.route.joined(separator: "/")
                    precondition(request.url?.absoluteString == expected)
                    let header = provider == .claude ? "x-api-key" : "Authorization"
                    precondition(request.value(forHTTPHeaderField: header) == (provider == .claude ? "provider-fixture-key" : "Bearer provider-fixture-key"))
                    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                    precondition(body["model"] as? String == id)
                    precondition(body["reasoning_effort"] == nil && body["reasoning"] == nil && body["thinking"] == nil)
                    precondition(body["speed"] == nil && body["service_tier"] == nil && body["output_config"] == nil)
                }
                var invalid = configuration
                invalid.speed = .fast
                precondition((try? invalid.endpoint()) == nil, "Unknown models cannot inherit speed parameters")
                invalid = configuration
                invalid.baseURL = "https://fixture.invalid/v1"
                precondition(LanguageModelProvider.matching(invalid) == nil && (try? invalid.endpoint()) == nil)
                invalid = configuration
                invalid.format = provider.format == .anthropic ? .openAI : .anthropic
                precondition(LanguageModelProvider.matching(invalid) == nil && (try? invalid.endpoint()) == nil)
                configuration.selectModel(preset.model)
                precondition(LanguageModelPreset.matching(configuration)?.id == preset.id)
                precondition(configuration.baseURL == endpoint.url && configuration.token == "provider-fixture-key")
                precondition(configuration.reasoningEffort == preset.defaultEffort)
                if let fast = preset.fastModel {
                    configuration.selectModel(fast)
                    precondition(configuration.model == fast && configuration.speed == .fast)
                    precondition(LanguageModelProvider.matching(configuration) == provider)
                    let client = LanguageModelClient(configuration: configuration)
                    let request = try client.request(system: "Test", messages: [], tools: [])
                    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                    precondition(body["model"] as? String == fast)
                }
            }
        }
        var custom = LanguageModelConfiguration(model: "fixture-old", token: "fixture")
        custom.selectModel("fixture-next")
        precondition(custom.model == "fixture-next" && custom.presetID == nil && LanguageModelProvider.matching(custom) == nil)
    }

    static func responsesPreserveToolsAndReasoningAcrossTurns() async throws {
        let wire: (Any) throws -> String = { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        let reasoning: [String: Any] = ["type": "reasoning", "id": "rs_1", "encrypted_content": "encrypted-fixture", "summary": []]
        let call: [String: Any] = ["type": "function_call", "id": "fc_1", "call_id": "call-1", "name": "probe", "arguments": #"{"value":"ping"}"#]
        let text: [String: Any] = ["type": "message", "id": "msg_1", "role": "assistant", "content": [["type": "output_text", "text": "完成"]]]
        var accumulator = LanguageModelStreamAccumulator(format: .responses)
        try accumulator.append(wire(["type": "response.output_text.delta", "delta": "完"]))
        precondition(accumulator.content.text == "完" && !accumulator.finished)
        do { _ = try accumulator.response(); preconditionFailure("Partial tool calls must not be executable") }
        catch LanguageModelError.incompleteResponse { }
        try accumulator.append(wire(["type": "response.completed", "response": ["status": "completed", "output": [reasoning, call, text]]]))
        var configuration = LanguageModelConfiguration()
        LanguageModelPreset.all[0].configure(&configuration); configuration.token = "fixture"
        let client = LanguageModelClient(configuration: configuration)
        let reply = try client.decode(accumulator.response())
        precondition(reply.text == "完成" && reply.calls.first?.id == "call-1" && reply.calls.first?.arguments?["value"] as? String == "ping")
        let tool = LanguageModelTool(name: "probe", description: "Test", properties: [:], required: [])
        let history = [client.userMessage("Question")] + reply.messages + client.toolMessages([(reply.calls[0], "ok")])
        let request = try client.request(system: "Test", messages: history, tools: [tool])
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let input = body["input"] as! [[String: Any]]
        precondition(input[1]["encrypted_content"] as? String == "encrypted-fixture")
        precondition(input[2]["call_id"] as? String == "call-1" && input.last?["call_id"] as? String == "call-1")
        precondition(body["store"] as? Bool == false && (body["tools"] as? [[String: Any]])?.first?["name"] as? String == "probe")
        precondition((body["tools"] as? [[String: Any]])?.first?["strict"] as? Bool == false)

        let delta = try wire(["type": "response.output_text.delta", "delta": "完"])
        let completed = try wire(["type": "response.completed", "response": ["status": "completed",
            "usage": ["input_tokens": 1050, "output_tokens": 23], "output": [reasoning, call, text]]])
        let streamed = LanguageModelClient(configuration: configuration, transport: { request in
            let (events, continuation) = AsyncThrowingStream<LanguageModelHTTPEvent, Error>.makeStream()
            continuation.yield(.sent)
            continuation.yield(.response(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                        headerFields: ["Content-Type": "text/event-stream"])!))
            for frame in [delta, completed] { continuation.yield(.data(Data(("data: " + frame + "\n\n").utf8))) }
            continuation.finish()
            return .init(events: events)
        })
        let streamedReply = try await streamed.complete(system: "Test", messages: [streamed.userMessage("Question")], tools: [tool])
        precondition(streamedReply.calls.first?.id == "call-1" && streamedReply.text == "完成" && streamedReply.messages.count == 3)

        precondition(streamedReply.inputTokens == 1050 && streamedReply.outputTokens == 23)
        var claude = LanguageModelStreamAccumulator(format: .anthropic)
        try claude.append(wire(["type": "message_start", "message": ["usage": [
            "input_tokens": 510, "cache_read_input_tokens": 508, "cache_creation_input_tokens": 32]]]))
        try claude.append(wire(["type": "message_delta", "usage": ["output_tokens": 60]]))
        precondition(claude.inputTokens == 1050 && claude.outputTokens == 60)
        var gemini = LanguageModelStreamAccumulator(format: .openAI)
        try gemini.append(wire(["choices": [["index": 0, "delta": ["tool_calls": [["index": 0, "id": "g1", "function": ["name": "probe", "arguments": "{}"], "extra_content": ["google": ["thought_signature": "signature"]]]]]]]]))
        try gemini.append(wire(["choices": [["index": 0, "delta": [:], "finish_reason": "tool_calls"]]]))
        try gemini.append(wire(["choices": [], "usage": ["prompt_tokens": 890, "completion_tokens": 36]]))
        try gemini.append("[DONE]")
        precondition(gemini.inputTokens == 890 && gemini.outputTokens == 36)
        let chat = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"))
        let result = try chat.decode(gemini.response())
        let metadata = (result.message["tool_calls"] as? [[String: Any]])?.first?["extra_content"] as? [String: [String: String]]
        precondition(metadata?["google"]?["thought_signature"] == "signature", "Gemini tool continuation lost its thought signature")
    }

    static func modelAPIErrorsExplainAndRedactCredentials() async throws {
        var stream = LanguageModelStreamAccumulator(format: .openAI)
        try stream.append(#"{"error":null,"choices":[{"index":0,"delta":{"content":"完成"},"finish_reason":"stop"}]}"#)
        try stream.append("[DONE]")
        precondition(stream.finished && stream.content.text == "完成")
        let errors: [(LanguageModelFormat, String, String)] = [
            (.openAI, #"{"error":{"type":"invalid_request_error","param":"tools[2].function.parameters","message":"private"}}"#, "工具定义"),
            (.responses, #"{"type":"error","code":"invalid_function_parameters","message":"private"}"#, "工具定义"),
            (.responses, #"{"type":"response.failed","response":{"error":{"code":"context_length_exceeded","message":"private"}}}"#, "上下文"),
            (.anthropic, #"{"type":"error","error":{"type":"rate_limit_error","message":"private"}}"#, "频率"),
            (.openAI, #"{"error":{"message":"private"}}"#, "报告错误")
        ]
        for (format, event, expected) in errors {
            var accumulator = LanguageModelStreamAccumulator(format: format)
            do { try accumulator.append(event); preconditionFailure("Stream error was ignored") }
            catch LanguageModelError.invalid(let detail) {
                precondition(detail.contains(expected) && !detail.contains("private") && !accumulator.finished)
            }
        }
        let client = LanguageModelClient(configuration: .init(model: "fixture", token: "sk-secret-token"), transport: { request in
            let (events, continuation) = AsyncThrowingStream<LanguageModelHTTPEvent, Error>.makeStream()
            continuation.yield(.response(HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!))
            continuation.yield(.data(Data(#"{"error":{"message":"Unsupported parameter for sk-secret-token; use a supported effort."}}"#.utf8)))
            continuation.finish()
            return .init(events: events)
        })
        do { _ = try await client.complete(system: "", messages: []); preconditionFailure("API error was ignored") }
        catch LanguageModelError.rejected(let code, let detail) {
            precondition(code == 400 && detail.contains("supported effort") && !detail.contains("sk-secret-token"))
        }
    }
}
