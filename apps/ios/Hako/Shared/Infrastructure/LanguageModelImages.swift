import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import ImageIO
#endif

extension LanguageModelConfiguration {
    var supportsImageAPI: Bool {
        guard format != .anthropic else { return false }
        return LanguageModelProvider.matching(self).map { $0 == .openAI } ?? true
    }

    var generationModel: String? {
        guard supportsImageAPI, let id = imageModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else { return nil }
        return id
    }
}

/// These are single HTTP calls, independent of the streaming chat client's retry policy.
struct LanguageModelMedia {
    let configuration: LanguageModelConfiguration
    private static let session = HTTPTransport.makeSession(requestTimeout: 180, resourceTimeout: 300)

    private func request(_ path: String) throws -> URLRequest {
        var request = URLRequest(url: try configuration.serviceRoot().appendingPathComponent(path))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = configuration.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if configuration.format == .anthropic {
            request.setValue(token, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func modelsRequest() throws -> URLRequest {
        var value = try request("models")
        value.timeoutInterval = 15
        return value
    }

    func imageRequest(prompt: String, test: Bool = false) throws -> URLRequest {
        guard let model = configuration.generationModel else {
            throw LanguageModelError.invalid("请先在大模型配置中选择生图模型。")
        }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32_000).contains(text.count) else {
            throw LanguageModelError.invalid("请填写 1 至 32000 个字符的图片描述。")
        }
        var value = try request("images/generations")
        value.httpMethod = "POST"
        value.timeoutInterval = 180
        value.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "prompt": text, "n": 1, "size": "1024x1024"]
        if test { body["quality"] = "low" }
        value.httpBody = try JSONSerialization.data(withJSONObject: body)
        return value
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await HTTPTransport.data(for: request, using: Self.session,
            secrets: [configuration.token], logBody: false, marketUsage: nil, marketGate: nil)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw LanguageModelError.unreadable }
        guard (200..<300).contains(http.statusCode) else {
            throw LanguageModelClient(configuration: configuration).apiError(status: http.statusCode, data: data)
        }
        return data
    }

    static func modelList(_ data: Data) throws -> [LanguageModelInfo] {
        struct ListResponse: Decodable {
            struct Entry: Decodable {
                let id: String
                let contextWindow: Int?

                enum CodingKeys: String, CodingKey { case id, context_length, max_input_tokens }

                init(from decoder: any Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    id = try fields.decode(String.self, forKey: .id)
                    // Read provider context/input capacity, never the output limit max_tokens.
                    let capacity = (try? fields.decode(Int.self, forKey: .context_length)) ??
                        (try? fields.decode(Int.self, forKey: .max_input_tokens))
                    contextWindow = capacity.flatMap { $0 > 0 ? $0 : nil }
                }
            }
            let data: [Entry]
        }
        guard data.count <= 4_000_000, let list = try? JSONDecoder().decode(ListResponse.self, from: data)
        else { throw LanguageModelError.unreadable }
        var models: [String: LanguageModelInfo] = [:]
        for entry in list.data {
            let id = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            // Conflicting duplicate capacities use the smaller advertised limit.
            let capacity = [models[id]?.contextWindow, entry.contextWindow].compactMap { $0 }.min()
            models[id] = LanguageModelInfo(id: id, contextWindow: capacity)
        }
        return models.values.sorted { $0.id < $1.id }
    }

    static func imageData(_ data: Data) throws -> Data {
        struct Images: Decodable {
            struct Item: Decodable { let b64_json: Data }
            let data: [Item]
        }
        guard data.count <= 24_000_000,
              let result = try? JSONDecoder().decode(Images.self, from: data),
              let image = result.data.first?.b64_json, !image.isEmpty else {
            throw LanguageModelError.invalid("生图接口未返回有效的 Base64 图片，请检查模型和接口格式。")
        }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_000_000 / height,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw LanguageModelError.invalid("返回的图片损坏或尺寸过大。")
        }
        #endif
        return image
    }

    @concurrent func models() async throws -> [LanguageModelInfo] {
        try Self.modelList(await send(modelsRequest()))
    }

    @concurrent func generate(prompt: String, test: Bool = false) async throws -> Data {
        try Self.imageData(await send(imageRequest(prompt: prompt, test: test)))
    }
}
