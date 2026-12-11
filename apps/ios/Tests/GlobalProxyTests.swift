import Foundation

@main struct GlobalProxyTests {
    static func main() throws {
        func rejectsCheck(_ action: () throws -> Void) {
            do { try action(); preconditionFailure("Invalid connectivity configuration/response accepted") } catch { }
        }
        let checkAddress = ProxyConnectivityAddress(address: "  https://check.example/health?mode=proxy  ")
        let checked = try checkAddress.validated(), destination = try checked.destination()
        precondition(checked.id == checkAddress.id && checked.address == "https://check.example/health?mode=proxy")
        let checks = ProxyConnectivityConfiguration(addresses: [checked, .init(address: "https://[2001:db8::1]:9443/check")])
        let savedChecks = try JSONDecoder().decode(ProxyConnectivityConfiguration.self, from: JSONEncoder().encode(checks)).validated()
        precondition(savedChecks == checks)
        for address in ["", "http://check.example/", "ftp://check.example/", "https:///", "https://user:password@check.example/",
                        "https://check.example/#section", "https://check.example:0/", "https://check.example:65536/", "https://check.example/a b"] {
            rejectsCheck { _ = try ProxyConnectivityAddress(address: address).destination() }
        }
        rejectsCheck { _ = try ProxyConnectivityConfiguration(addresses: [checked, checked]).validated() }
        rejectsCheck { _ = try ProxyConnectivityConfiguration(addresses: [checked, .init(address: checked.address)]).validated() }
        rejectsCheck { _ = try ProxyConnectivityConfiguration(addresses: (0..<33).map { .init(address: "https://check.example/\($0)") }).validated() }
        for status in [200, 204, 299, 301, 302, 307, 308, 401, 403, 404, 429, 500, 503] {
            let receivedStatus = try ProxyConnectivityAddress.validateResponse(status: status, url: destination, destination: destination)
            precondition(receivedStatus == status, "Any valid HTTPS response proves connectivity; preserve its status for display")
        }
        let rootURL = URL(string: "https://check.example")!
        try ProxyConnectivityAddress.validateResponse(status: 204, url: URL(string: "https://check.example/"), destination: rootURL)
        try ProxyConnectivityAddress.validateResponse(status: 200, url: URL(string: "https://CHECK.example:443/"), destination: rootURL)
        rejectsCheck { try ProxyConnectivityAddress.validateResponse(status: 200, url: URL(string: "https://check.example/other"), destination: rootURL) }
        let testID = UUID(), clientID = UUID()
        let request = ProxyConnectivityRequest(action: .test, id: testID, clientID: clientID, address: rootURL.absoluteString)
        let decodedRequest = try JSONDecoder().decode(ProxyConnectivityRequest.self, from: JSONEncoder().encode(request))
        precondition(decodedRequest.action == .test && decodedRequest.id == testID && decodedRequest.clientID == clientID)
        let cancel = ProxyConnectivityRequest(action: .cancel, id: testID)
        precondition(cancel.clientID == nil && cancel.address == nil)
        let reply = try JSONDecoder().decode(ProxyConnectivityReply.self, from: JSONEncoder().encode(ProxyConnectivityReply(status: 204)))
        precondition(reply.status == 204 && reply.error == nil)
        // A response still has to belong to the requested HTTPS destination.
        rejectsCheck { try ProxyConnectivityAddress.validateResponse(status: 200, url: URL(string: "http://check.example/"), destination: destination) }
        rejectsCheck { try ProxyConnectivityAddress.validateResponse(status: 200, url: URL(string: "https://other.example/"), destination: destination) }
        rejectsCheck { try ProxyConnectivityAddress.validateResponse(status: 200, url: nil, destination: destination) }
        // Manual verification's relay must never take the direct bypass path.
        let checkPolicy = ProxyBypassPolicy(configuration: .init(), proxyHosts: [], localNetwork: false)
        precondition(!checkPolicy.isDirect("check.example") && !checkPolicy.isDirect("192.168.0.1"))
        let connectedCard = ProxyActivityState(phase: .connected, client: "test", address: "", scope: "内网", protocolName: "SOCKS5")
        precondition(connectedCard.title(stale: false) == "最近确认：已连接")
        precondition(connectedCard.title(stale: true) == "最近确认：已连接")
        precondition(connectedCard.staleDate() == nil, "A local snapshot does not claim a background heartbeat")
        var closingCard = connectedCard; closingCard.phase = .stopping
        let stopStarted = Date(timeIntervalSince1970: 100)
        precondition(!closingCard.canStop && closingCard.title(stale: false) == "正在关闭")
        precondition(closingCard.title(stale: true) == "关闭未确认")
        precondition(closingCard.staleDate(at: stopStarted) == stopStarted.addingTimeInterval(15),
                     "An interrupted close action must become retryable after its confirmation deadline")
        closingCard.phase = .stopUnconfirmed
        precondition(closingCard.canStop && closingCard.title(stale: false) == "关闭未确认")
        precondition(closingCard.staleDate() == nil)
        let decodedCard = try JSONDecoder().decode(ProxyActivityState.self, from: JSONEncoder().encode(connectedCard))
        precondition(decodedCard == connectedCard)
        // Profile reloads can still report the previous disconnected state.
        // Only the system acknowledgement of the submitted request ends handoff.
        var handoff = ProxyConnectionHandoff()
        precondition(!handoff.isPreparing(systemActive: false, confirmedConnected: false))
        let firstRequest = UUID(), secondRequest = UUID()
        let submittedAt = Date(timeIntervalSince1970: 100)
        handoff.begin(firstRequest)
        precondition(handoff.isPreparing(systemActive: false, confirmedConnected: false))
        handoff.observe(connected: false, disconnecting: false)
        handoff.observe(connected: true, disconnecting: false)
        precondition(handoff.pending, "Preference loading is not acknowledgement of this start")
        precondition(!handoff.expire(firstRequest, at: submittedAt.addingTimeInterval(1000)), "A system permission dialog has no start-confirmation deadline")
        handoff.submitted(firstRequest, at: submittedAt)
        handoff.observe(connected: false, disconnecting: false)
        precondition(handoff.pending, "A delayed disconnected notification must not flash the idle UI")
        precondition(!handoff.expire(firstRequest, at: submittedAt.addingTimeInterval(9)))
        precondition(!handoff.expire(firstRequest, systemActive: true, at: submittedAt.addingTimeInterval(100)), "A real connecting VPN is allowed to finish its probes")
        handoff.observe(connected: true, disconnecting: false)
        precondition(!handoff.pending && !handoff.expire(firstRequest, at: submittedAt.addingTimeInterval(10)))
        precondition(handoff.isPreparing(systemActive: true, confirmedConnected: false),
                     "System connection acknowledgement must retain preparation copy until live statistics confirm this session")
        precondition(!handoff.isPreparing(systemActive: true, confirmedConnected: true),
                     "Confirmed forwarding must switch directly from preparation copy to connection duration")
        precondition(!handoff.isPreparing(systemActive: false, confirmedConnected: false),
                     "A genuine disconnected or failed session must still show idle copy")
        handoff.begin(secondRequest); handoff.submitted(secondRequest, at: submittedAt)
        handoff.finish(firstRequest)
        precondition(handoff.pending && !handoff.expire(firstRequest, at: submittedAt.addingTimeInterval(11)), "Old replies cannot end a newer handoff")
        precondition(handoff.expire(secondRequest, at: submittedAt.addingTimeInterval(10)) && !handoff.pending,
                     "An unacknowledged start must expire instead of spinning forever")
        handoff.begin(firstRequest); handoff.finish(firstRequest)
        precondition(!handoff.pending)
        handoff.begin(firstRequest); handoff.submitted(firstRequest, at: submittedAt)
        handoff.observe(connected: false, disconnecting: true)
        precondition(!handoff.pending, "A real disconnect must remain visible")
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
        precondition(config.isTrustedNetwork(ssid: "Home", wifi: true))
        for ssid: String? in [nil, "", "Guest", "e\u{301}"] { precondition(!config.isTrustedNetwork(ssid: ssid, wifi: true)) }
        precondition(!config.isTrustedNetwork(ssid: "Home", wifi: false))
        let observationTime = Date(timeIntervalSince1970: 1_800_000_000)
        let hostContext = ProxyTunnelStartContext(trustedWiFi: true, observedAt: observationTime)
        let startContext = ProxyTunnelStartContext(options: hostContext.options)!
        precondition(config.isTrustedNetwork(ssid: nil, wifi: true, startContext: startContext, at: observationTime))
        precondition(!config.isTrustedNetwork(ssid: "Guest", wifi: true, startContext: startContext, at: observationTime))
        precondition(!config.isTrustedNetwork(ssid: nil, wifi: false, startContext: startContext, at: observationTime))
        precondition(!config.isTrustedNetwork(ssid: nil, wifi: true, startContext: startContext, at: observationTime.addingTimeInterval(31)))
        precondition(!config.isTrustedNetwork(ssid: nil, wifi: true, startContext: startContext, at: observationTime.addingTimeInterval(-1)))
        precondition(ProxyTunnelStartContext(options: nil) == nil && ProxyTunnelStartContext(options: [:]) == nil)
        var endpoint = ProxyEndpoint(host: "  mihomo.example.com ", port: "7890", authentication: true, username: "u\nname", password: "pass\nword: 'value'")
        let validated = try endpoint.validated()
        precondition(validated.host == "mihomo.example.com")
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

        let localClient = ProxyClient(scope: .local, name: "家中", endpoint: ProxyEndpoint(host: "192.168.0.2", port: "7890"))
        var trojan = ProxyEndpoint(host: "proxy.example.com", protocolKind: .trojan)
        trojan.connectionPort = "443"; trojan.trojan.password = "trojan-secret"
        let publicClient = ProxyClient(scope: .publicServer, name: "公网 v6", endpoint: trojan, addressType: .ipv6)
        let alternate = ProxyClient(scope: .publicServer, name: "公网 v4", endpoint: trojan)
        let localV6 = ProxyClient(scope: .local, name: "内网 v6", endpoint: ProxyEndpoint(host: "fd00::2", port: "7890"), addressType: .ipv6)
        let anotherV6 = ProxyClient(scope: .publicServer, name: "备用 v6", endpoint: trojan, addressType: .ipv6)
        var multi = ProxyConfiguration()
        do { _ = try multi.connectionCandidates(); preconditionFailure("Empty list accepted") } catch { }
        for client in [alternate, publicClient, localClient, localV6, anotherV6] { try multi.add(client) }
        precondition(multi.selectedID == nil, "Adding clients must not silently designate one")
        precondition((try! multi.connectionCandidates()).map(\.id) == [localV6, localClient, publicClient, anotherV6, alternate].map(\.id))
        multi.mode = .ordered
        precondition((try! multi.connectionCandidates()).map(\.id) == [alternate, publicClient, localClient, localV6, anotherV6].map(\.id))
        let reversed = multi.clients.reversed().map(\.id)
        try multi.reorder(reversed)
        precondition((try! multi.connectionCandidates()).map(\.id) == reversed)
        multi.mode = .specified
        do { _ = try multi.connectionCandidates(); preconditionFailure("Specified mode needs an explicit selection") } catch { }
        try multi.select(publicClient.id)
        precondition((try! multi.connectionCandidates()).map(\.id) == [publicClient.id])
        let unchanged = multi
        do { try multi.reorder([localClient.id]); preconditionFailure("Invalid reorder accepted") } catch { }
        do { try multi.select(UUID()); preconditionFailure("Missing selection accepted") } catch { }
        do { try multi.add(alternate); preconditionFailure("Duplicate ID accepted") } catch { }
        let moved = ProxyClient(id: alternate.id, scope: .local, name: alternate.name, endpoint: alternate.endpoint)
        do { try multi.update(moved); preconditionFailure("Changed network scope") } catch { }
        precondition(multi == unchanged)
        var renamed = publicClient; renamed.name = "  新名称  "; try multi.update(renamed)
        precondition(multi.selectedClient?.name == "新名称")
        precondition(!multi.changesConnection(comparedTo: unchanged))
        var changed = multi; var changedClient = publicClient
        changedClient.endpoint.host = "other.example.com"; try changed.update(changedClient)
        precondition(changed.changesConnection(comparedTo: multi))
        var nonSelected = alternate; nonSelected.endpoint.host = "other.example.com"; try multi.update(nonSelected)
        precondition(!multi.changesConnection(comparedTo: unchanged))
        let decoded = try JSONDecoder().decode(ProxyConfiguration.self, from: JSONEncoder().encode(multi)).validated()
        precondition(decoded == multi)
        multi.remove(publicClient.id)
        precondition(multi.selectedClient == nil)
        do { _ = try multi.connectionCandidates(); preconditionFailure("Specified mode silently fell back") } catch { }
        multi.mode = .automatic
        precondition(!(try! multi.connectionCandidates()).isEmpty)
        try multi.add(publicClient)
        for (host, family) in [("192.0.2.1", ProxyAddressType.ipv6), ("2001:db8::1", .ipv4)] {
            let invalid = ProxyClient(scope: .publicServer, name: "wrong", endpoint: ProxyEndpoint(host: host, port: "443"), addressType: family)
            do { _ = try invalid.validated(); preconditionFailure("Mismatched address family accepted") } catch { }
        }
        // Exercise the same serial attempt driver used by PacketTunnelProvider.
        var work: [() -> Void] = []
        let sequence = ProxyCandidateSequence { work.append($0) }
        var tried: [UUID] = [], replies: [ProxyCandidateSequence.Reply] = []
        var outcomes: [Result<(ProxyClient, String), Error>] = []
        func attempt(_ client: ProxyClient, _ index: Int, _ reply: @escaping ProxyCandidateSequence.Reply) {
            tried.append(client.id); replies.append(reply)
        }
        let ordered = [localV6, localClient, publicClient]
        sequence.start(ordered, attempt: attempt) { outcomes.append($0) }
        precondition(tried == [localV6.id])
        replies[0](.failure(ProxyFailure("IPv6 unavailable")))
        replies[0](.failure(ProxyFailure("duplicate callback")))
        precondition(work.count == 1 && outcomes.isEmpty)
        work.removeFirst()()
        precondition(tried == [localV6.id, localClient.id])
        replies[1](.success("192.168.0.2"))
        precondition(outcomes.count == 1 && (try! outcomes[0].get().0.id) == localClient.id && work.isEmpty)
        sequence.start(ordered, attempt: attempt) { outcomes.append($0) }
        replies[2](.failure(ProxyFailure("unreachable")))
        sequence.cancel(); work.removeFirst()()
        precondition(tried.count == 3 && outcomes.count == 1)
        sequence.start([publicClient], attempt: attempt) { outcomes.append($0) }
        replies[2](.success("stale address"))
        precondition(outcomes.count == 1)
        replies[3](.failure(ProxyFailure("refused"))); work.removeFirst()()
        precondition(outcomes.count == 2)
        do { _ = try outcomes[1].get(); preconditionFailure("Failure lost") }
        catch { precondition(error.localizedDescription.contains("公网 v6") && error.localizedDescription.contains("refused")) }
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
        ledger.activityState = .init(phase: .connected, client: publicClient.name, address: publicClient.endpoint.address,
                                     scope: publicClient.scope.title, protocolName: publicClient.endpoint.protocolKind.title)
        let confirmed = try JSONDecoder().decode(ProxyTrafficLedger.self, from: JSONEncoder().encode(ledger))
        precondition(confirmed.activityState?.phase == .connected && confirmed.activityState?.protocolName == "Trojan")
        precondition(confirmed.activityState?.client == publicClient.name && confirmed.activityState?.address == publicClient.endpoint.address,
                     "Provider messages must retain the actual connected client, not the first SOCKS5 candidate")
        ledger.error = "上次连接失败"
        ledger.beginSession(at: boundary.addingTimeInterval(4))
        precondition(ledger.sessionID != sessionID && ledger.session.bytes.total == 0)
        precondition(!ledger.connected && ledger.scope == nil && ledger.address.isEmpty && ledger.error == nil && ledger.activityState == nil,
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
