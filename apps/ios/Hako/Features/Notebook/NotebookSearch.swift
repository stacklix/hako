import Foundation

struct NotebookSearchPlan {
    let query: String
    let photos: [String]

    init(_ arguments: [String: Any], enabled: Bool) throws {
        let invalid = HakoError(message: "请重新指定要搜索的公开关键词。")
        guard enabled, let web = arguments["query"] as? String, let terms = arguments["photos"] as? [String],
              terms.count <= 3 else { throw invalid }
        query = web.notebookTrimmed
        var unique = [String]()
        for term in terms.map(\.notebookTrimmed) where !term.isEmpty && !unique.contains(term) {
            guard term.count <= 60 else { throw invalid }
            unique.append(term)
        }
        photos = unique
        guard query.count <= 160, !query.isEmpty || !photos.isEmpty else { throw invalid }
        for value in [query] + photos {
            guard !value.contains(where: \.isNewline),
                  value.range(of: #"(?i)://|@|bearer\s|sk-[a-z0-9]{10}|[0-9]{11,}"#, options: .regularExpression) == nil
            else { throw invalid }
        }
    }
}

struct NotebookCommons: Decodable {
    let endpoint: URL
    let mediaHosts: [String]

    static let bundled: Self? = {
        guard let file = Bundle.main.url(forResource: "notebook-photo-search", withExtension: "json"),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    func permits(_ url: URL) -> Bool {
        WebSearchSource.valid(url) && mediaHosts.contains(url.host?.lowercased() ?? "")
    }

    func url(for term: String) throws -> URL {
        guard WebSearchSource.valid(endpoint) else { throw HakoError(message: "请检查图片搜索配置。") }
        let query = [
            "action": "query", "format": "json", "formatversion": "2", "generator": "search",
            "gsrnamespace": "6", "gsrlimit": "12", "gsrsearch": term + " filemime:image/jpeg",
            "prop": "imageinfo", "iiprop": "url|mime|extmetadata|size", "iiurlwidth": "960",
            "iiextmetadatafilter": "Artist|LicenseShortName|Categories"
        ]
        return endpoint.appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
    }

    func results(_ data: Data, term: String) throws -> [WebSearchSource] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil else { throw HakoError(message: "图片搜索服务暂时不可用，请稍后重试。") }
        let query = object["query"] as? [String: Any]
        let pages = query?["pages"] as? [[String: Any]] ?? []
        let transport = ["railway station", "metro station", "train station", "车站", "火车", "地铁", "站台"]
        let wantsTransit = term.contains("站") || term.localizedCaseInsensitiveContains("station")
        var seen = Set<URL>()
        var hits = [WebSearchSource]()
        for page in pages.sorted(by: { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }) {
            guard let title = page["title"] as? String,
                  let image = (page["imageinfo"] as? [[String: Any]])?.first,
                  image["mime"] as? String == "image/jpeg",
                  let thumb = image["thumburl"] as? String, let photo = URL(string: thumb), permits(photo),
                  let description = image["descriptionurl"] as? String, let source = URL(string: description),
                  WebSearchSource.valid(source), source.host == endpoint.host, seen.insert(source).inserted,
                  let meta = image["extmetadata"] as? [String: [String: Any]] else { continue }
            func field(_ key: String) -> String { meta[key]?["value"] as? String ?? "" }
            let tags = (title + " " + field("Categories")).lowercased()
            if ["ai-generated", "ai generated", "generated with ai", "midjourney", "stable diffusion", "illustrations", "maps of "].contains(where: tags.contains) { continue }
            if !wantsTransit && transport.contains(where: tags.contains) { continue }
            let author = field("Artist").replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&").notebookTrimmed
            let license = field("LicenseShortName").notebookTrimmed
            let credit = [String(author.prefix(100)), license].filter { !$0.isEmpty }.joined(separator: " · ")
            let name = title.hasPrefix("File:") ? String(title.dropFirst(5)) : title
            hits.append(WebSearchSource(title: name, url: source, photo: photo, credit: credit))
            if hits.count == 3 { break }
        }
        return hits
    }
}
