import Foundation

// The latest screen owns the refresh even if a cancelled request is still
// unwinding. An older response must never finish or overwrite its successor.
struct MihomoRefreshState {
    private var current: UUID?
    mutating func begin() -> UUID { let token = UUID(); current = token; return token }
    func owns(_ token: UUID) -> Bool { current == token }
    mutating func invalidate() { current = nil }
    mutating func finish(_ token: UUID) -> Bool {
        guard owns(token) else { return false }
        current = nil
        return true
    }
}

enum MihomoTab: String, CaseIterable, Identifiable {
    case overview = "概览", nodes = "线路", subscriptions = "订阅", connections = "连接", more = "设置", routing = "分流"
    var id: Self { self }
    var symbol: String {
        switch self { case .overview: return "chart.bar.xaxis"; case .nodes: return "point.3.connected.trianglepath.dotted"; case .subscriptions: return "doc.text"; case .connections: return "arrow.left.arrow.right"; case .more: return "ellipsis"; case .routing: return "arrow.triangle.branch" }
    }
    var resourceKeys: [String] {
        switch self {
        case .overview: return ["version", "configs", "connections", "proxies", "rules", "profiles", "kernel"]
        case .nodes: return ["proxies", "rules"]
        case .subscriptions: return ["profiles"]
        case .connections: return ["connections"]
        case .more: return ["kernel", "info", "profiles"]
        case .routing: return ["configs", "rules", "proxies"]
        }
    }
}

struct MihomoReadIssue: Identifiable, Equatable {
    let message: String
    var resources: [String]
    var id: String { message }

    static func visible(_ errors: [String: String], tab: MihomoTab) -> [Self] {
        // A route-selection failure is current; per-resource failures may be left from an older refresh.
        let keys = errors["route"] == nil ? tab.resourceKeys : ["route"]
        var issues: [Self] = []
        for key in keys {
            guard let error = errors[key], !error.isEmpty else { continue }
            let text = summary(error)
            if let index = issues.firstIndex(where: { $0.message == text }) { issues[index].resources.append(key) }
            else { issues.append(Self(message: text, resources: [key])) }
        }
        return issues
    }
    static func summary(_ error: String) -> String {
        guard let range = error.range(of: #"HTTP\s+\d{3}"#, options: .regularExpression),
              let code = Int(error[range].split(whereSeparator: \.isWhitespace).last ?? "") else { return error }
        switch code {
        case 401: return "鉴权失败（HTTP 401），请检查对应 API 的凭据。"
        case 403: return "访问被拒绝（HTTP 403），请检查服务端权限。"
        case 500: return "服务处理失败（HTTP 500），请稍后刷新。"
        case 502, 504: return "网关暂时无法访问服务（HTTP \(code)），请稍后刷新。"
        case 503: return "服务暂不可用（HTTP 503），请稍后刷新。"
        default: return error
        }
    }
    static func title(_ key: String) -> String {
        ["route": "访问链路", "version": "内核版本", "configs": "运行配置", "connections": "连接与累计流量",
         "proxies": "策略组与节点", "rules": "分流与兜底规则", "profiles": "订阅与配置", "kernel": "内核状态", "info": "管理服务信息"][key] ?? key
    }
}
