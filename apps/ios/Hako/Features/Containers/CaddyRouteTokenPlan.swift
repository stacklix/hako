import Foundation

enum CaddyRouteTokenPlan {
    static func definitions(_ configuration: CaddyProxyConfiguration) throws -> [HakoRouteApplication] {
        var values: [String: HakoRouteApplication] = [:]
        for rule in configuration.sites.flatMap(\.rules) where rule.kind == .service {
            try HakoRouteTokenVault.validateAppID(rule.service)
            var value = HakoRouteApplication(id: rule.service, title: rule.name.isEmpty ? rule.service : rule.name)
            value.requiresToken = rule.requiresToken || values[rule.service]?.requiresToken == true
            values[rule.service] = value
        }
        return values.values.sorted { $0.id < $1.id }
    }
    static func applications(_ configuration: CaddyProxyConfiguration) throws -> [String] {
        let services = configuration.sites.flatMap(\.rules).filter { $0.kind == .service }
        for rule in services { try HakoRouteTokenVault.validateAppID(rule.service) }
        return Set(services.filter(\.requiresToken).map(\.service)).sorted()
    }
    static func rotated(_ configuration: CaddyProxyConfiguration,
                        generate: () -> String = CaddyProxyToken.generate) throws -> CaddyProxyConfiguration {
        let ids = try applications(configuration)
        guard !ids.isEmpty else { throw CaddyProxyError("当前配置没有需要 Token 认证的应用。") }
        return replacing(configuration, tokens: Dictionary(uniqueKeysWithValues: ids.map { ($0, generate()) }))
    }
    static func replacing(_ configuration: CaddyProxyConfiguration, tokens: [String: String]) -> CaddyProxyConfiguration {
        var next = configuration
        for s in next.sites.indices {
            for r in next.sites[s].rules.indices {
                let rule = next.sites[s].rules[r]
                if rule.kind == .service, rule.requiresToken, let token = tokens[rule.service] {
                    next.sites[s].rules[r].token = token
                    next.sites[s].rules[r].routeTokenConfirmed = true
                }
            }
        }
        return next
    }
    static func tokens(_ configuration: CaddyProxyConfiguration) throws -> [String: String] {
        var tokens: [String: String] = [:]
        for rule in configuration.sites.flatMap(\.rules) where rule.kind == .service && rule.requiresToken {
            guard !rule.token.isEmpty, tokens[rule.service].map({ $0 == rule.token }) ?? true else {
                throw CaddyProxyError("同一 App ID 必须使用同一 Token，请重新选择或轮换路由 Token。")
            }
            tokens[rule.service] = rule.token
        }
        return tokens
    }
    static func prepared(configuration: CaddyProxyConfiguration, vault: HakoRouteTokenVault) throws -> [String: String] {
        _ = try applications(configuration)
        let tokens = try tokens(configuration)
        let state = try vault.snapshot()
        guard state.pending == nil else { throw HakoRouteTokenError.pending }
        // The configuration being applied is authoritative. Preparation only
        // returns candidates; the host publishes them after reload and readback.
        return tokens
    }
    /// An edited application's candidate is shared by all its authenticated rules.
    static func mergingEdit(previous: CaddyProxyConfiguration, next: CaddyProxyConfiguration) throws -> CaddyProxyConfiguration {
        var changes: [String: String] = [:]
        for site in next.sites {
            for rule in site.rules where rule.kind == .service && rule.requiresToken {
                let original = previous.sites.first { $0.id == site.id }?.rules.first { $0.id == rule.id }
                guard original?.service != rule.service || original?.token != rule.token || original?.requiresToken != true ||
                      (rule.routeTokenConfirmed == true && original?.routeTokenConfirmed != true) else { continue }
                guard changes[rule.service].map({ $0 == rule.token }) ?? true else {
                    throw CaddyProxyError("同一 App ID 的候选 Token 冲突，请逐项核对。")
                }
                changes[rule.service] = rule.token
            }
        }
        return replacing(next, tokens: changes)
    }
}
