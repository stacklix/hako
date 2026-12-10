import Foundation

@main struct GlobalProxyTests {
    static func main() throws {
        // An unavailable initial path must wait for readiness instead of ending
        // the tunnel. Duplicate updates keep one deadline, and readiness/stop
        // cancels it even if a stale deadline callback has already been queued.
        var deadlines: [DispatchWorkItem] = [], startupFailures = 0
        var startupWait: ProxyNetworkStartupWait? = ProxyNetworkStartupWait { deadlines.append($0) }
        startupWait!.begin { startupFailures += 1 }
        startupWait!.begin { startupFailures += 100 }
        precondition(deadlines.count == 1 && startupFailures == 0)
        startupWait!.cancel()
        deadlines[0].perform()
        precondition(startupFailures == 0, "A ready path must invalidate the initial failure deadline")
        startupWait!.begin { startupFailures += 1 }
        deadlines[0].perform()
        precondition(startupFailures == 0, "An older attempt cannot fail the new connection")
        deadlines[1].perform(); deadlines[1].perform()
        precondition(startupFailures == 1, "A persistent outage must report exactly one startup failure")
        startupWait!.begin { startupFailures += 10 }
        startupWait!.cancel(); deadlines[2].perform()
        precondition(startupFailures == 1, "Stopping must cancel the pending startup failure")
        startupWait!.begin { startupFailures += 100 }
        startupWait = nil; deadlines[3].perform()
        precondition(startupFailures == 1)

        for text in ["2001:db8::1", "2408:8256::1", "fd00::1"] {
            precondition(ProxyIPv6Availability.isUsable(ProxyIPAddress(text)!))
        }
        for text in ["192.0.2.1", "::", "::1", "fe80::1", "febf::1", "ff02::1", "::ffff:192.0.2.1"] {
            precondition(!ProxyIPv6Availability.isUsable(ProxyIPAddress(text)!))
        }
        let interfaceAddresses: [ProxyIPv6Availability.InterfaceAddress] = [
            .init(name: "en0", address: ProxyIPAddress("fe80::1")!, isUp: true),
            .init(name: "pdp_ip0", address: ProxyIPAddress("2408:8256::1")!, isUp: true),
            .init(name: "utun0", address: ProxyIPAddress("fd00::1")!, isUp: true),
            .init(name: "en1", address: ProxyIPAddress("2001:db8::1")!, isUp: false)
        ]
        precondition(!ProxyIPv6Availability.hasAddress(on: ["en0"], addresses: interfaceAddresses))
        precondition(ProxyIPv6Availability.hasAddress(on: ["pdp_ip0"], addresses: interfaceAddresses))
        precondition(!ProxyIPv6Availability.hasAddress(on: ["en1"], addresses: interfaceAddresses))
        precondition(!ProxyIPv6Availability.hasAddress(on: [], addresses: interfaceAddresses))

        let custom = try ProxyBypassConfiguration(rules: [
            .init(kind: .domain, value: " API.Example.Com. "),
            .init(kind: .domainSuffix, value: "example.org"),
            .init(kind: .ip, value: "203.0.113.10"),
            .init(kind: .cidr, value: "203.0.113.128/25"),
            .init(kind: .cidr, value: "2001:db8:1234::/48")
        ]).validated()
        let outside = ProxyBypassPolicy(configuration: custom, proxyHosts: ["Proxy.Example.Net", "2001:db8::1"], localNetwork: false)
        for host in ["proxy.example.net.", "api.example.com", "EXAMPLE.ORG", "a.b.example.org", "203.0.113.10", "203.0.113.128", "203.0.113.255", "2001:db8:1234::9"] {
            precondition(outside.isDirect(host), "Expected direct destination: \(host)")
        }
        for host in ["evil-example.org", "example.org.attacker.test", "other.example.com", "203.0.113.127", "203.0.114.1", "2001:db8:1235::1", "192.168.1.1", "fd00::1"] {
            precondition(!outside.isDirect(host), "Unexpected direct destination: \(host)")
        }
        let inside = ProxyBypassPolicy(configuration: .init(), proxyHosts: [], localNetwork: true)
        for host in ["10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.255.255", "169.254.1.1", "127.0.0.1", "fc00::1", "fdff::1", "fe80::1", "::1", "::ffff:192.168.1.1"] {
            precondition(inside.isDirect(host), "Expected LAN address: \(host)")
        }
        for host in ["172.15.255.255", "172.32.0.0", "192.169.0.1", "8.8.8.8", "2001:db8::1", "fe00::1", "198.19.0.5"] { precondition(!inside.isDirect(host)) }
        for (kind, value) in [(ProxyBypassKind.domain, "https://example.com"), (.domain, "a..com"), (.domain, "*.example.com"), (.domain, "-a.com"), (.ip, "256.1.2.3"), (.cidr, "10.0.0.0/33"), (.cidr, "::/129"), (.cidr, "10.0.0.0/-1")] {
            do { _ = try ProxyBypassRule(kind: kind, value: value).validated(); preconditionFailure("Invalid bypass rule accepted") } catch { }
        }
        let zero = ProxyIPNetwork("0.0.0.0/0")!
        precondition(zero.contains(ProxyIPAddress("203.0.113.255")!) && !zero.contains(ProxyIPAddress("2001:db8::1")!))
        let exact = ProxyIPNetwork("2001:db8::1/128")!
        precondition(exact.contains(ProxyIPAddress("2001:db8::1")!) && !exact.contains(ProxyIPAddress("2001:db8::2")!))
        let bypassRoundTrip = try JSONDecoder().decode(ProxyBypassConfiguration.self, from: JSONEncoder().encode(custom))
        precondition(bypassRoundTrip == custom)
        var config = ProxyConfiguration()
        config.trustedSSIDs = ["Home", "é"]
        precondition(config.scope(ssid: "Home", wifi: true) == .local)
        precondition(config.scope(ssid: "Home", wifi: false) == .publicServer)
        precondition(config.scope(ssid: nil, wifi: true) == .publicServer)
        precondition(config.scope(ssid: "Guest", wifi: true) == .publicServer)
        config.mode = .local
        precondition(config.scope(ssid: nil, wifi: false) == .local)
        precondition(!config.isTrustedNetwork(ssid: nil, wifi: false))
        config.mode = .publicServer
        precondition(config.scope(ssid: "Home", wifi: true) == .publicServer)
        precondition(config.isTrustedNetwork(ssid: "Home", wifi: true))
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
        let localClient = ProxyClient(scope: .local, name: "家中", endpoint: ProxyEndpoint(host: "192.168.0.2", port: "7890"))
        try localOnly.add(localClient)
        localOnly.trustedSSIDs = ["Home"]
        func failureMessage(_ configuration: ProxyConfiguration, scope: ProxyScope) -> String {
            do { _ = try configuration.validatedEndpoint(for: scope); preconditionFailure("Accepted missing or invalid endpoint") }
            catch { return error.localizedDescription }
        }
        for ssid: String? in [nil, "Guest"] {
            let scope = localOnly.scope(ssid: ssid, wifi: true)
            precondition(scope == .publicServer)
            let message = failureMessage(localOnly, scope: scope)
            precondition(message.contains("未识别到可信 Wi-Fi") && message.contains("添加并选择公网客户端"))
            precondition(message.contains("连接方式改为「内网」"))
        }
        let trustedScope = localOnly.scope(ssid: "Home", wifi: true)
        let trustedEndpoint = try localOnly.validatedEndpoint(for: trustedScope)
        precondition(trustedEndpoint == localClient.endpoint)
        let startupScope = localOnly.scope(ssid: nil, wifi: true, startContext: startContext, at: observationTime)
        let startupEndpoint = try localOnly.validatedEndpoint(for: startupScope)
        precondition(startupEndpoint == localClient.endpoint)
        localOnly.mode = .local
        let manualScope = localOnly.scope(ssid: nil, wifi: false)
        let manualEndpoint = try localOnly.validatedEndpoint(for: manualScope)
        precondition(manualEndpoint == localClient.endpoint)
        // Corrupted persisted endpoint data must fail before a tunnel starts.
        var malformed = try JSONSerialization.jsonObject(with: JSONEncoder().encode(localOnly)) as! [String: Any]
        var malformedClients = malformed["clients"] as! [[String: Any]]
        var malformedEndpoint = malformedClients[0]["endpoint"] as! [String: Any]
        malformedEndpoint["port"] = "0"; malformedClients[0]["endpoint"] = malformedEndpoint; malformed["clients"] = malformedClients
        let invalid = try JSONDecoder().decode(ProxyConfiguration.self, from: JSONSerialization.data(withJSONObject: malformed))
        precondition(failureMessage(invalid, scope: .local).hasPrefix("内网代理配置无效："))
        localOnly.remove(localClient.id)
        precondition(failureMessage(localOnly, scope: .local).contains("添加并选择内网客户端"))
        localOnly.mode = .publicServer
        let publicMessage = failureMessage(localOnly, scope: .publicServer)
        precondition(publicMessage.contains("当前使用公网入口") && !publicMessage.contains("自动模式"))

        var multi = ProxyConfiguration()
        try multi.add(localClient)
        var trojan = ProxyEndpoint(host: "proxy.example.com", protocolKind: .trojan)
        trojan.connectionPort = "443"
        trojan.trojan.password = "trojan-secret"
        let publicClient = ProxyClient(scope: .publicServer, name: "香港", endpoint: trojan)
        let alternate = ProxyClient(scope: .publicServer, name: "备用", endpoint: trojan)
        try multi.add(publicClient); try multi.add(alternate)
        precondition(multi.clients(in: .local).count == 1 && multi.clients(in: .publicServer).count == 2)
        precondition(multi.selectedClient(in: .publicServer)?.id == publicClient.id)
        try multi.select(alternate.id, in: .publicServer)
        precondition(multi.selectedClient(in: .local)?.id == localClient.id)
        do { try multi.select(localClient.id, in: .publicServer); preconditionFailure("Cross-scope selection accepted") } catch { }
        let unchanged = multi
        let moved = ProxyClient(id: alternate.id, scope: .local, name: alternate.name, endpoint: alternate.endpoint)
        do { try multi.update(moved); preconditionFailure("Moved an existing client") } catch { }
        precondition(multi == unchanged)
        do { try multi.add(alternate); preconditionFailure("Duplicate client ID accepted") } catch { }
        var renamed = alternate; renamed.name = "  日本 · 备用  "; try multi.update(renamed)
        precondition(multi.selectedClient(in: .publicServer)?.name == "日本 · 备用")
        precondition(!multi.changesConnection(comparedTo: unchanged, activeScope: .publicServer))
        var changed = multi; var changedClient = changed.selectedClient(in: .publicServer)!
        changedClient.endpoint.host = "other.example.com"; try changed.update(changedClient)
        precondition(changed.changesConnection(comparedTo: multi, activeScope: .publicServer))
        precondition(!changed.changesConnection(comparedTo: multi, activeScope: .local))
        let selectedEndpoint = try multi.validatedEndpoint(for: .publicServer), expectedTrojan = try trojan.validated()
        precondition(selectedEndpoint == expectedTrojan)
        let decoded = try JSONDecoder().decode(ProxyConfiguration.self, from: JSONEncoder().encode(multi)).validated()
        precondition(decoded == multi)
        multi.remove(publicClient.id); precondition(multi.selectedClient(in: .publicServer)?.id == alternate.id)
        multi.remove(alternate.id); precondition(multi.selectedClient(in: .publicServer) == nil)
        precondition(multi.selectedClient(in: .local)?.id == localClient.id)
        try multi.add(publicClient); precondition(multi.selectedClient(in: .publicServer)?.id == publicClient.id)
        for name in ["", "  ", "name\nline", String(repeating: "字", count: 41)] {
            do { try multi.add(ProxyClient(scope: .local, name: name, endpoint: localClient.endpoint)); preconditionFailure("Invalid client name accepted") } catch { }
        }
        var protocols = ProxyEndpoint(host: "proxy.example.com", port: "7890", authentication: true, username: "u", password: "socks")
        precondition(protocols.hasInsecurePassword(in: .publicServer) && !protocols.hasInsecurePassword(in: .local))
        protocols.authentication = false; precondition(!protocols.hasInsecurePassword(in: .publicServer))
        protocols.authentication = true; protocols.password = ""; precondition(!protocols.hasInsecurePassword(in: .publicServer))
        protocols.password = "socks"; protocols.protocolKind = .trojan
        precondition(!protocols.hasInsecurePassword(in: .publicServer) && protocols.connectionPort.isEmpty)
        protocols.connectionPort = "443"
        do { _ = try protocols.validated(); preconditionFailure("Empty Trojan password accepted") } catch { }
        protocols.connectionPassword = "tls"; precondition(protocols.tlsServerName == protocols.host)
        protocols.trojan.serverName = " tls.example.com "; let tls = try protocols.validated(); precondition(tls.tlsServerName == "tls.example.com")
        protocols.trojan.serverName = "https://wrong"; do { _ = try protocols.validated(); preconditionFailure("Invalid SNI accepted") } catch { }
        protocols.protocolKind = .shadowsocks; precondition(protocols.connectionPort.isEmpty)
        protocols.connectionPort = "8388"
        protocols.connectionPassword = "ss"; _ = try protocols.validated()
        protocols.shadowsocks.cipher = .aes256GCM
        protocols.protocolKind = .socks5; precondition(protocols.connectionPort == "7890" && protocols.connectionPassword == "socks")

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
        ledger.connected = true; ledger.scope = .publicServer; ledger.address = "[2001:db8::1]:9443"
        ledger.error = "上次连接失败"
        ledger.beginSession(at: boundary.addingTimeInterval(4))
        precondition(ledger.sessionID != sessionID && ledger.session.bytes.total == 0)
        precondition(!ledger.connected && ledger.scope == nil && ledger.address.isEmpty && ledger.error == nil,
                     "A new connection must not expose the previous endpoint, scope or failure")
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
