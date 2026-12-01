import Foundation

struct MihomoNodeLatency: Equatable {
    enum Band: Equatable { case untested, timeout, fast, medium, slow }
    let milliseconds: Int?
    let band: Band
    init(proxy: MihomoJSON?) {
        guard let entry = proxy?["history"].array?.last, let delay = entry["delay"].int, delay >= 0 else {
            milliseconds = nil; band = .untested; return
        }
        milliseconds = delay > 0 ? delay : nil
        band = delay == 0 ? .timeout : delay < 150 ? .fast : delay <= 300 ? .medium : .slow
    }
    var text: String {
        if let milliseconds { return "\(milliseconds) ms" }
        return band == .timeout ? "超时" : "未测试"
    }
    var sortKey: Int { milliseconds ?? Int.max }
}

enum MihomoNodePresentation {
    static func typeTitle(_ type: String) -> String {
        ["selector": "手动选择", "urltest": "自动测速", "fallback": "故障转移", "loadbalance": "负载均衡", "relay": "链式代理"][type.lowercased()] ?? (type.isEmpty ? "类型未读取" : type)
    }
    static func ordered(_ names: [String], selected: String, byDelay: Bool, proxies: [String: MihomoJSON]) -> [String] {
        var seen: Set<String> = []
        let unique = names.filter { !$0.isEmpty && seen.insert($0).inserted }
        let ordered = byDelay ? unique.enumerated().sorted { a, b in
            let left = MihomoNodeLatency(proxy: proxies[a.element]).sortKey
            let right = MihomoNodeLatency(proxy: proxies[b.element]).sortKey
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element) : unique
        return ordered.filter { $0 == selected } + ordered.filter { $0 != selected }
    }
}

extension MihomoRouting {
    /// Show a bounded preview in server order, including the real catch-all when present.
    static func summaryIndices(_ rules: [MihomoJSON]) -> [Int] {
        guard !rules.isEmpty else { return [] }
        var indices = Array(rules.indices.prefix(3))
        if let match = rules.firstIndex(where: { $0["type"].text.caseInsensitiveCompare("MATCH") == .orderedSame }), !indices.contains(match) {
            indices = Array(indices.prefix(2)) + [match]
        }
        return indices.sorted()
    }
}
