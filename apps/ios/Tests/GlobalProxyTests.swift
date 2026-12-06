import Foundation

@main struct GlobalProxyTests {
    static func main() throws {
        var config = ProxyConfiguration()
        config.trustedSSIDs = ["Home", "é"]
        precondition(config.scope(ssid: "Home", wifi: true) == .local)
        precondition(config.scope(ssid: "Home", wifi: false) == .publicServer)
        precondition(config.scope(ssid: nil, wifi: true) == .publicServer)
        precondition(config.scope(ssid: "Guest", wifi: true) == .publicServer)
        config.mode = .local
        precondition(config.scope(ssid: nil, wifi: false) == .local)
        config.mode = .publicServer
        precondition(config.scope(ssid: "Home", wifi: true) == .publicServer)
        var endpoint = ProxyEndpoint(host: "  mihomo.example.com ", port: "7890", authentication: true, username: "u\nname", password: "pass\nword: 'value'")
        let validated = try endpoint.validated()
        precondition(validated.host == "mihomo.example.com")
        config.mode = .automatic
        precondition(config.scope(ssid: "e\u{301}", wifi: true) == .publicServer)
        // The host has identified Home but the extension's first SSID lookup is
        // nil. Starting the tunnel must use the same local endpoint as the UI.
        let observationTime = Date(timeIntervalSince1970: 1_800_000_000)
        let hostContext = ProxyTunnelStartContext(trustedWiFi: true, observedAt: observationTime)
        let startContext = ProxyTunnelStartContext(options: hostContext.options)!
        precondition(config.scope(ssid: nil, wifi: true, startContext: startContext, at: observationTime) == .local)
        precondition(config.scope(ssid: "", wifi: true, startContext: startContext, at: observationTime) == .local)
        precondition(config.scope(ssid: "Home", wifi: true, startContext: startContext, at: observationTime) == .local)
        // A real network change overrides the startup observation, even if it
        // is still fresh; expired observations cannot survive a delayed start.
        precondition(config.scope(ssid: "Guest", wifi: true, startContext: startContext, at: observationTime) == .publicServer)
        precondition(config.scope(ssid: nil, wifi: false, startContext: startContext, at: observationTime) == .publicServer)
        precondition(config.scope(ssid: nil, wifi: true, startContext: startContext, at: observationTime.addingTimeInterval(31)) == .publicServer)
        precondition(config.scope(ssid: nil, wifi: true, startContext: startContext, at: observationTime.addingTimeInterval(-1)) == .publicServer)
        let untrustedContext = ProxyTunnelStartContext(trustedWiFi: false, observedAt: observationTime)
        precondition(config.scope(ssid: nil, wifi: true, startContext: untrustedContext, at: observationTime) == .publicServer)
        precondition(config.scope(ssid: "Home", wifi: true, startContext: untrustedContext, at: observationTime) == .local)
        precondition(ProxyTunnelStartContext(options: nil) == nil)
        precondition(ProxyTunnelStartContext(options: [:]) == nil)
        config.mode = .publicServer
        precondition(config.scope(ssid: nil, wifi: true, startContext: startContext, at: observationTime) == .publicServer)
        config.mode = .local
        precondition(config.scope(ssid: nil, wifi: false, startContext: untrustedContext, at: observationTime) == .local)
        config.mode = .automatic
        let yaml = try endpoint.tunnelConfiguration(resolvedHost: "203.0.113.2")
        precondition(yaml.contains("udp: 'udp'") && !yaml.contains("udp-address"))
        precondition(yaml.contains(ProxyDNSConfiguration.tunnelConfiguration))
        precondition(ProxyDNSConfiguration.address == "198.18.0.2")
        precondition(ProxyDNSConfiguration.mappedNetwork == "198.19.0.0")
        precondition(!yaml.contains("1.1.1.1") && !yaml.contains("8.8.8.8"))
        precondition(yaml.contains("u\\nname") && yaml.contains("pass\\nword"))
        precondition(yaml.components(separatedBy: "\n").filter { $0.contains("password:") }.count == 1)
        for bad in ["", "0", "65536", "-1", "7.5", "http"] {
            endpoint.port = bad
            do { _ = try endpoint.validated(); preconditionFailure("Accepted invalid port") } catch { }
        }
        endpoint.port = "7890"; endpoint.host = "https://example.com"
        do { _ = try endpoint.validated(); preconditionFailure("Accepted URL as host") } catch { }
        endpoint.host = "2001:db8::2"; endpoint.password = String(repeating: "密", count: 86)
        do { _ = try endpoint.validated(); preconditionFailure("Accepted oversized SOCKS5 password") } catch { }
        endpoint.password = "p"; precondition(endpoint.address == "[2001:db8::2]:7890")

        // An unconfigured public endpoint must explain the automatic selection,
        // while trusted Wi-Fi and manual local mode use the saved local endpoint.
        var localOnly = ProxyConfiguration()
        localOnly.local = ProxyEndpoint(host: "192.168.0.2", port: "7890")
        localOnly.trustedSSIDs = ["Home"]
        func failureMessage(_ configuration: ProxyConfiguration, scope: ProxyScope) -> String {
            do { _ = try configuration.validatedEndpoint(for: scope); preconditionFailure("Accepted missing or invalid endpoint") }
            catch { return error.localizedDescription }
        }
        for ssid: String? in [nil, "Guest"] {
            let scope = localOnly.scope(ssid: ssid, wifi: true)
            precondition(scope == .publicServer)
            let message = failureMessage(localOnly, scope: scope)
            precondition(message.contains("未识别到可信 Wi-Fi") && message.contains("填写公网地址和端口"))
            precondition(message.contains("连接方式改为「内网」"))
        }
        let trustedScope = localOnly.scope(ssid: "Home", wifi: true)
        let trustedEndpoint = try localOnly.validatedEndpoint(for: trustedScope)
        precondition(trustedEndpoint == localOnly.local)
        let startupScope = localOnly.scope(ssid: nil, wifi: true, startContext: startContext, at: observationTime)
        let startupEndpoint = try localOnly.validatedEndpoint(for: startupScope)
        precondition(startupEndpoint == localOnly.local)
        localOnly.mode = .local
        let manualScope = localOnly.scope(ssid: nil, wifi: false)
        let manualEndpoint = try localOnly.validatedEndpoint(for: manualScope)
        precondition(manualEndpoint == localOnly.local)
        localOnly.local.port = "0"
        precondition(failureMessage(localOnly, scope: .local).hasPrefix("内网代理配置无效："))
        localOnly.local.host = "  "
        precondition(failureMessage(localOnly, scope: .local).contains("填写内网地址和端口"))
        localOnly.mode = .publicServer
        let publicMessage = failureMessage(localOnly, scope: .publicServer)
        precondition(publicMessage.contains("当前使用公网入口") && !publicMessage.contains("自动模式"))

        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        var ledger = ProxyTrafficLedger()
        let boundary = date("2026-12-01T00:00:00+08:00")
        ledger.beginSession(at: boundary.addingTimeInterval(-1))
        ledger.record(ProxyByteCount(upload: 101, download: 1001), from: boundary.addingTimeInterval(-1), to: boundary.addingTimeInterval(1), scope: .local, calendar: calendar)
        precondition(ledger.session.bytes == ProxyByteCount(upload: 101, download: 1001))
        precondition(ledger.session.seconds == 2)
        precondition(ledger.total(.today, at: boundary, calendar: calendar).bytes == ProxyByteCount(upload: 51, download: 501))
        precondition(ledger.total(.month, at: boundary, calendar: calendar).bytes.upload == 51)
        let november = ledger.total(.month, at: boundary.addingTimeInterval(-1), calendar: calendar)
        precondition(november.bytes.upload == 50 && november.seconds == 1)
        let sessionID = ledger.sessionID
        ledger.record(ProxyByteCount(upload: 200, download: 300), from: boundary.addingTimeInterval(1), to: boundary.addingTimeInterval(3), scope: .publicServer, calendar: calendar)
        precondition(ledger.sessionID == sessionID && ledger.session.local.upload == 101 && ledger.session.publicServer.upload == 200)
        precondition(ledger.session.seconds == 4)
        let saved = ledger.total(.today, at: boundary, calendar: calendar)
        ledger.beginSession(at: boundary.addingTimeInterval(4))
        precondition(ledger.sessionID != sessionID && ledger.session.bytes.total == 0)
        precondition(ledger.total(.today, at: boundary, calendar: calendar) == saved)
        for index in 0..<80 {
            let start = boundary.addingTimeInterval(Double(index + 10))
            ledger.record(ProxyByteCount(upload: 1, download: 2), from: start, to: start.addingTimeInterval(1), scope: .local, calendar: calendar)
        }
        precondition(ledger.samples.count == 60 && ledger.session.bytes.upload == 80)
        precondition(ProxyTrafficLedger.duration(754) == "12:34")
        precondition(ProxyTrafficLedger.duration(3601) == "01:00:01")
        let roundTrip = try JSONDecoder().decode(ProxyTrafficLedger.self, from: JSONEncoder().encode(ledger))
        precondition(roundTrip.session == ledger.session && roundTrip.buckets.count == ledger.buckets.count)
        var errors = ProxyTrafficErrorReporter()
        var failedSession = ProxyTrafficLedger()
        failedSession.error = "未识别到可信 Wi-Fi"
        precondition(errors.message(from: failedSession, active: false) == nil, "Opening a disconnected screen must not replay a saved error")
        precondition(errors.message(from: failedSession, active: true) == nil, "Starting again must not replay the previous session's error")
        failedSession.beginSession()
        failedSession.error = "未识别到可信 Wi-Fi"
        precondition(errors.message(from: failedSession, active: false) == failedSession.error, "A new failed attempt must still report its error")
        precondition(errors.message(from: failedSession, active: false) == nil)
        var attachedErrors = ProxyTrafficErrorReporter()
        precondition(attachedErrors.message(from: failedSession, active: true) == failedSession.error)
        print("Global proxy routing, validation, YAML escaping, hourly/monthly accounting, reconnect continuity and persistence checks passed")
    }
}
