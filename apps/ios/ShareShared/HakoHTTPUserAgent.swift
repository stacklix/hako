import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Domain rules are shared by the host and share extension and read at dispatch time.
enum HakoHTTPUserAgent {
    static let storageKey = "hako.network.domainUserAgents"
    static let defaults = UserDefaults(suiteName: "group.me.stackli.hako")!
    static let versionVariable = "{app_version}"
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }
    static func expanded(_ template: String, appVersion: String = appVersion) -> String {
        template.replacingOccurrences(of: versionVariable, with: appVersion)
    }
    struct Rule: Codable, Equatable, Identifiable {
        var domain: String
        var userAgent: String
        var id: String { domain }
    }
    enum InvalidValue: LocalizedError {
        case domain, characters, length, duplicate, empty
        var errorDescription: String? {
            switch self {
            case .domain: "请输入完整域名，或在域名前加 *. 匹配子域名。请省略协议、端口和路径。"
            case .characters: "User-Agent 只能包含可打印的英文字符、数字、空格和符号，不能包含换行。"
            case .length: "User-Agent 不能超过 2048 个字符。"
            case .duplicate: "此域名已配置 User-Agent，请编辑原有规则。"
            case .empty: "请填写 User-Agent；不需要此规则时可将其删除。"
            }
        }
    }
    static func normalizedDomain(_ value: String) throws -> String {
        let domain = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostname = domain.hasPrefix("*.") ? domain.dropFirst(2) : domain[...]
        let labels = hostname.split(separator: ".", omittingEmptySubsequences: false)
        guard !hostname.isEmpty, hostname.utf8.count <= 253, labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { throw InvalidValue.domain }
        return domain
    }
    static func normalized(_ value: String) throws -> String {
        guard value.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else { throw InvalidValue.characters }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.utf8.count <= 2048 else { throw InvalidValue.length }
        return trimmed
    }
    static func validated(_ rules: [Rule]) throws -> [Rule] {
        var seen = Set<String>()
        return try rules.map { rule in
            let domain = try normalizedDomain(rule.domain), value = try normalized(rule.userAgent)
            guard !value.isEmpty else { throw InvalidValue.empty }
            guard seen.insert(domain).inserted else { throw InvalidValue.duplicate }
            return Rule(domain: domain, userAgent: value)
        }.sorted { $0.domain < $1.domain }
    }
    static func load(defaults: UserDefaults = defaults) throws -> [Rule] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        return try validated(JSONDecoder().decode([Rule].self, from: data))
    }
    static func save(_ rules: [Rule], defaults: UserDefaults = defaults) throws {
        let rules = try validated(rules)
        if rules.isEmpty { defaults.removeObject(forKey: storageKey) }
        else { defaults.set(try JSONEncoder().encode(rules), forKey: storageKey) }
    }
    static func value(for url: URL?, defaults: UserDefaults = defaults, appVersion: String = appVersion) -> String? {
        guard let host = url?.host?.lowercased(), let rules = try? load(defaults: defaults) else { return nil }
        let exact = rules.first { $0.domain == host }
        let match = exact ?? rules.lazy
            .filter { $0.domain.hasPrefix("*.") && host.count >= $0.domain.count && host.hasSuffix($0.domain.dropFirst()) }
            .max { $0.domain.count < $1.domain.count }
        return match.map { expanded($0.userAgent, appVersion: appVersion) }
    }
    static func applying(to request: URLRequest, defaults: UserDefaults = defaults, appVersion: String = appVersion) -> URLRequest {
        // An explicit child request header has higher priority than host domain rules.
        let explicit = request.value(forHTTPHeaderField: "User-Agent")
        guard let value = explicit.map({ expanded($0, appVersion: appVersion) }) ?? value(for: request.url, defaults: defaults, appVersion: appVersion),
              value != explicit else { return request }
        var result = request
        result.setValue(value, forHTTPHeaderField: "User-Agent")
        return result
    }
}

#if canImport(WebKit) && os(iOS)
import WebKit
extension HakoHTTPUserAgent {
    @MainActor static func apply(to webView: WKWebView, mainRequest: URLRequest) {
        // WebKit may include its previous automatic UA in navigationAction.request.
        // It is not a child override: choose again for the new main-page host.
        webView.customUserAgent = value(for: mainRequest.url)
    }
}
#endif
