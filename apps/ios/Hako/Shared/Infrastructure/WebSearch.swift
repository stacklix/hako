import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct WebSearchSource: Codable, Identifiable, Equatable {
    let title: String
    let url: URL
    var photo: URL?
    var credit: String?
    var id: URL { photo ?? url }

    static func valid(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false &&
            url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    static func pages(_ entries: [[String: Any]]) -> [(source: Self, snippet: String)] {
        var seen = Set<URL>()
        var result = [(Self, String)]()
        for entry in entries {
            guard let raw = entry["url"] as? String, let url = URL(string: raw),
                  valid(url), seen.insert(url).inserted else { continue }
            let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let page = Self(title: title.isEmpty ? (url.host ?? "") : String(title.prefix(200)), url: url)
            result.append((page, String((entry["snippet"] as? String ?? "").prefix(1200))))
            if result.count == 8 { break }
        }
        return result
    }
}

enum WebSearchProvider: String, Codable, CaseIterable {
    case model, qianfan, tavily

    var title: String {
        switch self {
        case .model: "模型自带搜索"
        case .qianfan: "百度千帆"
        case .tavily: "Tavily"
        }
    }
}

struct WebSearchSettings: Codable, Equatable {
    var provider: WebSearchProvider = .model
    var qianfanKey = ""
    var tavilyKey = ""

    var normalized: Self {
        Self(provider: provider, qianfanKey: qianfanKey.trimmingCharacters(in: .whitespacesAndNewlines),
             tavilyKey: tavilyKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var issue: String? {
        let settings = normalized
        for (service, key) in [(WebSearchProvider.qianfan, settings.qianfanKey), (.tavily, settings.tavilyKey)] {
            if provider == service && key.isEmpty { return "请填写\(service.title)的 API Key。" }
            if !key.utf8.allSatisfy({ (33...126).contains($0) }) { return "\(service.title)的 API Key 含有无效字符。" }
        }
        return nil
    }

    func request(_ query: String, photos: Bool, endpoints: [String: URL]) throws -> URLRequest {
        if let issue { throw HakoError(message: issue) }
        guard let url = endpoints[provider.rawValue], WebSearchSource.valid(url), url.query == nil, url.fragment == nil else {
            throw HakoError(message: "缺少有效的\(provider.title)接口配置。")
        }
        let key: String
        let body: [String: Any]
        switch provider {
        case .model: throw HakoError(message: "模型搜索需要使用当前模型配置。")
        case .qianfan:
            key = normalized.qianfanKey
            body = ["messages": [["role": "user", "content": query]], "search_source": "baidu_search_v2",
                    "edition": "standard", "resource_type_filter": [["type": photos ? "image" : "web", "top_k": 8]]]
        case .tavily:
            key = normalized.tavilyKey
            body = ["query": query, "search_depth": "basic", "max_results": 6,
                    "include_images": photos, "include_image_descriptions": photos]
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

struct WebSearchResults {
    let sources: [WebSearchSource]
    let evidence: String

    static func pages(_ rows: [[String: Any]]) -> Self {
        let hits = WebSearchSource.pages(rows)
        let text = hits.enumerated().map { i, hit in
            "[\(i + 1)] \(hit.source.title)\n\(hit.snippet)"
        }.joined(separator: "\n")
        return Self(sources: hits.map(\.source), evidence: text)
    }
}

extension WebSearchProvider {
    func decode(_ data: Data, status: Int, photos: Bool) throws -> WebSearchResults {
        switch status {
        case 200: break
        case 401, 403: throw HakoError(message: "\(title)鉴权失败，请检查 API Key 和搜索权限。")
        case 402, 429, 432: throw HakoError(message: "\(title)额度不足或请求过于频繁，请检查用量后重试。")
        default: throw HakoError(message: "\(title)搜索失败（HTTP \(status)）。")
        }
        guard self != .model, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error_code"] == nil, json["error"] == nil,
              let rows = json[self == .qianfan ? "references" : "results"] as? [[String: Any]] else {
            throw HakoError(message: "\(title)未返回有效结果，请检查搜索权限和额度。")
        }
        if photos { return WebSearchResults(sources: pictures(rows, json: json), evidence: "") }
        return .pages(rows.compactMap { row in
            if self == .qianfan, row["type"] as? String != "web" { return nil }
            var entry = row
            let snippet = (row["snippet"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            entry["snippet"] = snippet.isEmpty ? row["content"] : snippet
            return entry
        })
    }

    private func pictures(_ rows: [[String: Any]], json: [String: Any]) -> [WebSearchSource] {
        var hits = [WebSearchSource]()
        var seen = Set<URL>()
        func add(_ image: [String: Any], page: [String: Any]?) {
            guard hits.count < 3, let raw = image["url"] as? String, let photo = URL(string: raw),
                  WebSearchSource.publicPhoto(photo), !seen.contains(photo) else { return }
            let url = (page?["url"] as? String).flatMap { URL(string: $0) }
            let source = url.flatMap { WebSearchSource.valid($0) ? $0 : nil } ?? photo
            let label = (image["description"] as? String ?? image["caption"] as? String ?? page?["title"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tags = (label + " " + (page?["title"] as? String ?? "")).lowercased()
            guard !["ai生成", "ai绘画", "ai-generated", "ai generated", "插画", "示意图", "路线图"].contains(where: tags.contains) else { return }
            seen.insert(photo)
            hits.append(WebSearchSource(title: label.isEmpty ? "图片" : String(label.prefix(120)),
                                        url: source, photo: photo, credit: title + " · 图片搜索"))
        }
        for row in rows {
            if self == .qianfan, row["type"] as? String == "image", let image = row["image"] as? [String: Any] {
                add(image, page: row)
            } else if self == .tavily {
                for image in row["images"] as? [[String: Any]] ?? [] { add(image, page: row) }
            }
        }
        if self == .tavily {
            for image in json["images"] as? [[String: Any]] ?? [] { add(image, page: nil) }
        }
        return hits
    }
}

extension WebSearchSource {
    static func publicPhoto(_ url: URL) -> Bool {
        guard valid(url), let host = url.host?.lowercased(), host.contains("."),
              let suffix = host.components(separatedBy: ".").last,
              !["local", "localhost", "internal", "lan", "home", "arpa"].contains(suffix),
              suffix.range(of: "^[a-z]{2,63}$", options: .regularExpression) != nil else { return false }
        return host.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }
    }
}
