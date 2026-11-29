import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// A local rejection proves no request was dispatched. Never classify this as
// an uncertain panel mutation or retry it over a different route.
struct QinglongProxySetupFailure: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

extension QinglongConnection {
    func soraRequest(_ request: URLRequest) throws -> URLRequest {
        var outgoing = request
        let configured = soraTarget?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let header = request.value(forHTTPHeaderField: "X-Proxy") ?? ""
        let target: String
        if !configured.isEmpty { target = configured }
        else if !header.isEmpty { target = header }
        else if let url = request.url,
                let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host {
            target = host + ":" + String(parts.port ?? (parts.scheme == "https" ? 443 : 80))
        } else { target = "" }
        guard HakoHTTPProxy.validTarget(target) else {
            throw QinglongProxySetupFailure(message: "请在青龙连接设置填写“Sora 转发目标”（代理端可访问的 IP:端口）；面板访问地址为 IP 时可留空。")
        }
        outgoing.setValue(target, forHTTPHeaderField: "X-Proxy")
        return outgoing
    }
}
