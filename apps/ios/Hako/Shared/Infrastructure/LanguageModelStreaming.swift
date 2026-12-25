import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum LanguageModelHTTPEvent: Sendable {
    case sent
    case response(URLResponse)
    case data(Data)
}

struct LanguageModelHTTPStream {
    let events: AsyncThrowingStream<LanguageModelHTTPEvent, Error>
    var cancel: @Sendable () -> Void = {}
}

enum LanguageModelTimeout {
    static let idle: TimeInterval = 600
}

final class LanguageModelStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<LanguageModelHTTPEvent, Error>.Continuation
    // URLSession delivers callbacks serially on its delegate queue.
    private var sent = false
    private var received = 0

    private init(_ continuation: AsyncThrowingStream<LanguageModelHTTPEvent, Error>.Continuation) {
        self.continuation = continuation
    }

    static func open(_ request: URLRequest) -> LanguageModelHTTPStream {
        let (events, continuation) = AsyncThrowingStream<LanguageModelHTTPEvent, Error>.makeStream()
        let delegate = LanguageModelStreamDelegate(continuation)
        // Do not impose a short total deadline on a stream that is still delivering data.
        let session = HTTPTransport.makeSession(requestTimeout: LanguageModelTimeout.idle, delegate: delegate)
        continuation.onTermination = { _ in session.invalidateAndCancel() }
        session.dataTask(with: HakoHTTPUserAgent.applying(to: request)).resume()
        return .init(events: events, cancel: { session.invalidateAndCancel() })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard !sent, totalBytesExpectedToSend > 0, totalBytesSent >= totalBytesExpectedToSend else { return }
        sent = true
        continuation.yield(.sent)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        continuation.yield(.response(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received += data.count
        guard received <= 8 * 1024 * 1024 else {
            continuation.finish(throwing: LanguageModelError.invalid("模型回复过长，请缩小请求范围。"))
            dataTask.cancel()
            return
        }
        continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation.finish(throwing: error) }
        else { continuation.finish() }
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Keep byte fragments until a whole SSE line is available, including split UTF-8 characters.
struct LanguageModelSSEDecoder {
    private var buffer = Data()
    private var lines: [String] = []
    private var eventSize = 0

    mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        guard buffer.count + eventSize <= 1024 * 1024 else { throw LanguageModelError.unreadable }
        var events: [String] = []
        while let end = buffer.firstIndex(of: 10) {
            let bytes = buffer[..<end]
            guard var line = String(data: bytes, encoding: .utf8) else { throw LanguageModelError.unreadable }
            buffer.removeSubrange(...end)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.isEmpty {
                if !lines.isEmpty { events.append(lines.joined(separator: "\n")) }
                lines.removeAll(keepingCapacity: true)
                eventSize = 0
            } else if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5))
                if value.hasPrefix(" ") { value.removeFirst() }
                lines.append(value)
                eventSize += value.utf8.count
            }
        }
        return events
    }
}

struct LanguageModelStreamContent: Equatable, Sendable {
    var text = ""
    var thinking = ""
}

/// Tool arguments are accumulated here, never exposed as executable calls before the terminal event.
struct LanguageModelStreamAccumulator {
    let format: LanguageModelFormat
    private(set) var content = LanguageModelStreamContent()
    private(set) var finished = false
    private(set) var inputTokens: Int?
    private(set) var outputTokens: Int?

    private mutating func measure(_ raw: Any?) {
        guard let usage = raw as? [String: Any] else { return }
        func count(_ key: String) -> Int? {
            guard let n = usage[key] as? Int, (0...100_000_000).contains(n) else { return nil }
            return n
        }
        if let n = count(format == .openAI ? "prompt_tokens" : "input_tokens"), n > 0 {
            inputTokens = n + (count("cache_read_input_tokens") ?? 0) + (count("cache_creation_input_tokens") ?? 0)
        }
        if let n = count(format == .openAI ? "completion_tokens" : "output_tokens") { outputTokens = n }
    }
    private var stopReason: String?
    private var started = false
    private var calls: [Int: (id: String, name: String, arguments: String)] = [:]
    private var callMetadata: [Int: [String: Any]] = [:]
    private var responseOutput: [[String: Any]] = []
    private var blocks: [Int: [String: Any]] = [:]
    private var inputs: [Int: String] = [:]
    private var openBlocks: Set<Int> = []

    init(format: LanguageModelFormat) {
        self.format = format
    }

    mutating func append(_ event: String) throws {
        guard !finished else { return }
        if format == .openAI, event == "[DONE]" {
            guard stopReason != nil else { throw LanguageModelError.unreadable }
            finished = true
            return
        }
        guard let object = try JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any] else {
            throw LanguageModelError.unreadable
        }
        let type = object["type"] as? String
        if let error = object["error"], !(error is NSNull) {
            throw streamError(error as? [String: Any] ?? object)
        }
        if type == "error" {
            throw streamError(object)
        }
        switch format {
        case .openAI:
            measure(object["usage"])
            try appendOpenAI(object)
        case .responses: try appendResponses(object)
        case .anthropic: try appendAnthropic(object)
        }
    }

    // Provider messages can echo request data. Only present recognized error categories.
    private func streamError(_ error: [String: Any]) -> LanguageModelError {
        let code = error["code"] as? String
        let type = error["type"] as? String
        let param = error["param"] as? String
        if code == "invalid_function_parameters" || code == "invalid_tool_schema" ||
            param == "tools" || param?.hasPrefix("tools[") == true {
            return .invalid("模型服务拒绝了工具定义，请检查工具参数或所选模型的工具调用支持。")
        }
        switch code ?? type {
        case "context_length_exceeded": return .invalid("请求超出模型上下文长度，请缩短内容或新开会话。")
        case "rate_limit_exceeded", "rate_limit_error": return .invalid("模型请求频率受限，请稍后重试。")
        case "insufficient_quota": return .invalid("模型服务额度不足，请检查账户额度。")
        case "invalid_api_key", "authentication_error", "permission_error": return .invalid("模型服务拒绝了认证，请检查 API Token 和模型权限。")
        case "invalid_request_error": return .invalid("模型服务拒绝了请求参数，请检查模型和接口配置。")
        case "server_error", "overloaded_error": return .invalid("模型服务暂时不可用，请稍后重试。")
        default: return .invalid("模型服务在返回过程中报告错误，请重试。")
        }
    }

    private mutating func appendOpenAI(_ object: [String: Any]) throws {
        guard let choices = object["choices"] as? [[String: Any]] else { throw LanguageModelError.unreadable }
        guard let choice = choices.first(where: { ($0["index"] as? Int) == 0 }) else { return }
        if let reason = choice["finish_reason"] as? String {
            guard ["stop", "tool_calls", "content_filter"].contains(reason) else {
                throw LanguageModelError.invalid("模型回复未完整生成，请缩小请求范围后重试。")
            }
            stopReason = reason
        }
        guard let delta = choice["delta"] as? [String: Any] else { return }
        content.text += (delta["content"] as? String) ?? (delta["refusal"] as? String) ?? ""
        content.thinking += delta["reasoning_content"] as? String ?? ""
        for part in delta["tool_calls"] as? [[String: Any]] ?? [] {
            guard let index = part["index"] as? Int, index >= 0, index < 64 else { throw LanguageModelError.unreadable }
            var call = calls[index] ?? ("", "", "")
            call.id += part["id"] as? String ?? ""
            if let function = part["function"] as? [String: Any] {
                call.name += function["name"] as? String ?? ""
                call.arguments += function["arguments"] as? String ?? ""
            }
            if let metadata = part["extra_content"] { callMetadata[index] = ["extra_content": metadata] }
            calls[index] = call
        }
    }

    private mutating func appendResponses(_ object: [String: Any]) throws {
        switch object["type"] as? String {
        case "response.output_text.delta", "response.refusal.delta":
            content.text += object["delta"] as? String ?? ""
        case "response.reasoning_summary_text.delta":
            content.thinking += object["delta"] as? String ?? ""
        case "response.completed":
            guard let response = object["response"] as? [String: Any], response["status"] as? String == "completed",
                  let output = response["output"] as? [[String: Any]] else { throw LanguageModelError.unreadable }
            measure(response["usage"])
            responseOutput = output
            content.text = output.filter { $0["type"] as? String == "message" }
                .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .compactMap { $0["text"] as? String ?? $0["refusal"] as? String }.joined(separator: "\n")
            finished = true
        case "response.failed":
            let response = object["response"] as? [String: Any]
            throw streamError(response?["error"] as? [String: Any] ?? [:])
        case "response.incomplete":
            throw LanguageModelError.invalid("模型回复未完整生成，可能已达到输出上限。请降低推理强度、缩小请求范围后重试。")
        default: break
        }
    }

    private mutating func appendAnthropic(_ object: [String: Any]) throws {
        switch object["type"] as? String {
        case "message_start":
            measure((object["message"] as? [String: Any])?["usage"])
            started = true
        case "content_block_start":
            guard let index = object["index"] as? Int, index >= 0, index < 128, blocks[index] == nil,
                  let block = object["content_block"] as? [String: Any] else { throw LanguageModelError.unreadable }
            blocks[index] = block
            openBlocks.insert(index)
            content.text += block["text"] as? String ?? ""
            content.thinking += block["thinking"] as? String ?? ""
        case "content_block_delta":
            guard let index = object["index"] as? Int, openBlocks.contains(index), var block = blocks[index],
                  let delta = object["delta"] as? [String: Any] else { throw LanguageModelError.unreadable }
            switch delta["type"] as? String {
            case "text_delta":
                let text = delta["text"] as? String ?? ""
                block["text"] = (block["text"] as? String ?? "") + text
                content.text += text
            case "thinking_delta":
                let text = delta["thinking"] as? String ?? ""
                block["thinking"] = (block["thinking"] as? String ?? "") + text
                content.thinking += text
            case "citations_delta":
                if let citation = delta["citation"] as? [String: Any] {
                    block["citations"] = (block["citations"] as? [[String: Any]] ?? []) + [citation]
                }
            case "signature_delta": block["signature"] = (block["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
            case "input_json_delta": inputs[index, default: ""] += delta["partial_json"] as? String ?? ""
            default: break
            }
            blocks[index] = block
        case "content_block_stop":
            guard let index = object["index"] as? Int, openBlocks.remove(index) != nil else { throw LanguageModelError.unreadable }
            if let input = inputs[index], !input.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { throw LanguageModelError.unreadable }
                blocks[index]?["input"] = parsed
            }
        case "message_delta":
            measure(object["usage"])
            if let reason = (object["delta"] as? [String: Any])?["stop_reason"] as? String {
                guard ["end_turn", "tool_use", "stop_sequence", "refusal"].contains(reason) else {
                    throw LanguageModelError.invalid("模型回复未完整生成，请缩小请求范围后重试。")
                }
                stopReason = reason
            }
        case "message_stop":
            guard started, stopReason != nil, openBlocks.isEmpty else { throw LanguageModelError.unreadable }
            finished = true
        default: break
        }
    }

    func response() throws -> Data {
        guard finished else { throw LanguageModelError.incompleteResponse(retries: 0) }
        let body: [String: Any]
        switch format {
        case .openAI:
            var message: [String: Any] = ["role": "assistant", "content": content.text]
            if !content.thinking.isEmpty { message["reasoning_content"] = content.thinking }
            if !calls.isEmpty {
                message["tool_calls"] = try calls.keys.sorted().map { index -> [String: Any] in
                    let call = calls[index]!
                    guard !call.id.isEmpty, !call.name.isEmpty,
                          (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) is [String: Any] else { throw LanguageModelError.unreadable }
                    var item = callMetadata[index] ?? [:]
                    item["id"] = call.id; item["type"] = "function"
                    item["function"] = ["name": call.name, "arguments": call.arguments]
                    return item
                }
            }
            body = ["choices": [["message": message]]]
        case .responses: body = ["output": responseOutput]
        case .anthropic: body = ["content": blocks.keys.sorted().compactMap { blocks[$0] }]
        }
        return try JSONSerialization.data(withJSONObject: body)
    }
}
