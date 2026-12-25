import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HakoShareWorkshopCatalog: Codable, Sendable {
    struct Application: Codable, Identifiable, Sendable {
        let id: String
        let name: String
        let path: String
    }
    struct Session: Codable, Identifiable, Sendable {
        struct Access: Codable, Sendable { let state: String }
        let id: String
        let title: String
        let applicationId: String
        let updatedAt: Int64
        let lastSentAt: Int64
        let state: String
        let operationId: String?
        let access: Access?
        var running: Bool { ["starting", "running", "waiting", "stopping", "finishing", "queued", "steering"].contains(state) }
    }
    let applications: [Application]
    let sessions: [Session]
    let nextCursor: String?

    var orderedApplications: [Application] {
        let latest = Dictionary(sessions.map { ($0.applicationId, max($0.updatedAt, $0.lastSentAt)) }, uniquingKeysWith: max)
        return applications.enumerated().sorted {
            let left = latest[$0.element.id] ?? 0, right = latest[$1.element.id] ?? 0
            return left == right ? $0.offset < $1.offset : left > right
        }.map(\.element)
    }
}

struct HakoShareCachedWorkshopCatalog: Codable, Sendable {
    let catalog: HakoShareWorkshopCatalog
    let savedAt: Date
}

enum HakoShareConnectionFailure {
    static func message(_ error: Error, route: HakoShareRoute, status: Int? = nil) -> String {
        if let status, status == 401 || status == 403 {
            return route.local ? "内网入口拒绝工坊连接（HTTP \(status)），请在主应用中检查工坊配对和电脑地址。" :
                "外网认证未通过（HTTP \(status)），请在 Hako 工坊设置中核对工坊配对、App ID 和路由 Token。"
        }
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else {
            if error is DecodingError { return "电脑返回的会话数据无法解析，请检查电脑端工坊服务。" }
            return (error as? HakoShareError)?.message ?? "无法连接工坊服务，请检查所选入口后重试。"
        }
        let reason: String
        switch URLError.Code(rawValue: failure.code) {
        case .secureConnectionFailed:
            reason = "与「\(route.name)」的 TLS 安全握手失败，尚未读取实时会话。请用 Hako 主应用测试同一入口，并检查该地址的 HTTPS 证书与网络代理。"
        case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            reason = "「\(route.name)」的 HTTPS 证书未通过系统验证，请检查证书有效期、信任链、域名及手机时间。"
        case .appTransportSecurityRequiresSecureConnection:
            reason = "系统网络安全策略阻止了此入口，请检查连接地址与服务端 TLS 配置。"
        case .timedOut:
            reason = "连接「\(route.name)」超时，请确认电脑在线且所选入口可访问。"
        case .notConnectedToInternet, .dataNotAllowed:
            reason = "当前网络不可用，请检查网络连接及 Hako 的网络权限。"
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            reason = "无法连接「\(route.name)」，请检查地址、端口与电脑端工坊服务。"
        case .networkConnectionLost:
            reason = "与「\(route.name)」的连接中断，请重试。"
        case .cancelled:
            reason = "工坊连接已取消。"
        default:
            reason = "连接「\(route.name)」失败，请检查所选入口后重试。"
        }
        // Numeric diagnostics only: NSError descriptions/userInfo can contain
        // authenticated URLs, headers or arbitrary server response text.
        var codes = "NSURLErrorDomain \(failure.code)"
        if let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError,
           [NSOSStatusErrorDomain, NSPOSIXErrorDomain, "kCFErrorDomainCFNetwork"].contains(underlying.domain) {
            codes += "；\(underlying.domain) \(underlying.code)"
        }
        if let domain = failure.userInfo["_kCFStreamErrorDomainKey"] as? NSNumber,
           let code = failure.userInfo["_kCFStreamErrorCodeKey"] as? NSNumber {
            codes += "；CFStream \(domain.intValue)/\(code.intValue)"
        }
        // Show the endpoint being used by this process, without credentials,
        // paths or query strings from the request or NSError.
        let endpoint: String
        if let host = route.baseURL.host {
            let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            endpoint = "\n连接入口：\(name):\(route.baseURL.port ?? (route.baseURL.scheme == "https" ? 443 : 80))"
        } else { endpoint = "" }
        return reason + "（\(codes)）" + endpoint
    }
}

struct HakoShareRoute: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let baseURL: URL
    let headers: [String: String]
    let computerID: String
    let local: Bool

    func request(_ path: [String]) throws -> URLRequest {
        guard let parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme, local ? ["http", "https"].contains(scheme) : scheme == "https",
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw HakoShareError("分享连接地址无效，请在 Hako 中检查工坊连接设置。")
        }
        var url = baseURL
        for component in path { url.appendPathComponent(component) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }
}

struct HakoShareSettings: Codable, Sendable {
    var routes: [HakoShareRoute]
    var assistantScope: String
}

struct HakoShareWorkshopTarget: Codable, Equatable, Sendable {
    let routeID: String
    let applicationID: String
    let applicationName: String
    let threadID: String
    let title: String
    let operationID: String?

    func parameters(item: HakoShareItem) -> [String: Any] {
        var parameters: [String: Any] = ["requestId": item.id.uuidString.lowercased(), "message": item.text,
                                       "imageIds": item.imageIDs.map { $0.uuidString.lowercased() }]
        if let operationID {
            parameters["operationId"] = operationID
        } else {
            if !threadID.isEmpty { parameters["threadId"] = threadID }
            parameters["applicationId"] = applicationID
            parameters["name"] = title
        }
        return parameters
    }

    var method: String { operationID == nil ? "turn.start" : "message.queue" }
}

struct HakoShareDelivery: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case prepared, submitting, unconfirmed, sent }
    var state: State
    let target: HakoShareWorkshopTarget?
    var threadID: String?
    var operationID: String?
    var completedAt: Date?
}

struct HakoShareAssistantReply: Codable, Sendable {
    let id: UUID
    let scope: String
    let modelKey: String
    let format: String
    let text: String
    let wireHistory: Data
    let completedAt: Date
    var pendingResponse: Data?
}

extension HakoShareInbox {
    func delivery(for id: UUID) throws -> HakoShareDelivery? {
        try readRecord(HakoShareDelivery.self, name: "delivery.json", id: id)
    }

    func saveDelivery(_ delivery: HakoShareDelivery, for id: UUID) throws {
        try writeRecord(delivery, name: "delivery.json", id: id)
    }

    func reply(for id: UUID) throws -> HakoShareAssistantReply? {
        try readRecord(HakoShareAssistantReply.self, name: "reply.json", id: id)
    }

    func saveReply(_ reply: HakoShareAssistantReply) throws {
        try writeRecord(reply, name: "reply.json", id: reply.id)
    }
}
