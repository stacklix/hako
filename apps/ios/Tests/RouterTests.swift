import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class RouterTestNetwork: @unchecked Sendable {
    private let lock = NSLock()
    private var local = false
    func set(_ value: Bool) { lock.lock(); defer { lock.unlock() }; local = value }
    func value() -> Bool { lock.lock(); defer { lock.unlock() }; return local }
}

final class RouterMockProtocol: URLProtocol {
    nonisolated(unsafe) static var contentType = "application/json"
    nonisolated(unsafe) static var handle: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { throw CocoaError(.fileReadUnknown) }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw stream.streamError ?? CocoaError(.fileReadUnknown) }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
    override func startLoading() {
        do {
            precondition(request.httpMethod == "POST", "Network classification must not probe router HTTP pages")
            precondition(request.value(forHTTPHeaderField: "X-Proxy") == nil, "Removed proxy headers must never be generated")

            let (status, data) = try Self.handle!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                         httpVersion: nil, headerFields: ["Content-Type": Self.contentType])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}

@main struct RouterTests {
    static func component(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"))!
    }
    static func loginSessionDecoding() throws {
        for token in ["会话🙂 +/?#", "with space"] {
            for wire in [token, component(token), component(component(token))] {
                let decoded = try RouterLoginSession.decode(wire)
                assert(decoded == token)
            }
        }
        for token in ["plain-session", "a+b/c?d#e%f|[]", "会话🙂 +/%?#", "with space", String(repeating: "x", count: 1_024)] {
            let wire = component(component(token))
            let decoded = try RouterLoginSession.decode(wire)
            assert(decoded == token)
            assert(!RouterLoginSession.metadata(wire).contains(wire))
        }
        let failures: [(Any?, RouterLoginSession.Failure)] = [
            (nil, .missing), (NSNull(), .type), (123, .type), (["private": "do-not-log"], .type),
            ("", .empty), ("invalid%ZZ", .encoding), ("%FF", .encoding), ("%25", .encoding),
            (String(repeating: "x", count: 4_097), .length), (String(repeating: "%41", count: 13_000), .length)
        ]
        for (value, reason) in failures {
            do { _ = try RouterLoginSession.decode(value); fatalError("Malformed login session accepted") }
            catch let error as RouterLoginSession.Failure { assert(error == reason) }
        }
        assert(!RouterLoginSession.metadata(["private": "do-not-log"]).contains("do-not-log"))
    }
    static func expectFailure(_ body: () throws -> Void) {
        do { try body(); fatalError("Expected validation failure") } catch { }
    }
    // Synthetic wire fixture: these tests do not claim authenticated hardware verification.
    static func fixture() -> [String: Any] {
        ["error_code": 0,
         "network": ["lan": ["ipaddr": "192.168.0.1", "netmask": "255.255.255.0"]],
         "system": ["sys_mode": ["mode": "0"]],
         "hosts_info": ["offline_host": [], "blocked_host": [], "online_host": [
            ["host_1": ["mac": "02-11-22-33-44-55", "ip": "192.168.0.10", "hostname": "%E7%94%B5%E8%84%91", "type": "0", "up_speed": "1024", "down_speed": 2048]]
         ]],
         "ip_mac_bind": ["user_bind": [
            ["user_bind_1": ["mac": "02-aa-bb-cc-dd-ee", "ip": "192.168.0.20", "hostname": "NAS"]]
         ]]]
    }

    static func main() async throws {
        try RouteTokenFixture.install(publicAddress: "https://router.example.com")
        try loginSessionDecoding()
        try customHeaders()
        try storedConfiguration()
        bindingStatus()
        try forwardPresentation()
        try ipv6Addresses()
        try await ipv6Queries()
        try await ipv6ConfigurationTransport()
        for address in ["https://u:p@example.com", "https://example.com/?token=x", "file:///tmp/router", "https://example.com/#x", "https://example.com/a/../b"] {
            expectFailure { _ = try RouterConnection(address: address, password: "admin").normalized() }
        }
        let snapshot = try RouterSnapshot(fixture())
        assert(snapshot.devices.count == 1 && snapshot.devices[0].name == "电脑")
        assert(snapshot.devices[0].connection == "有线" && snapshot.devices[0].download == 2048)
        assert(snapshot.bindings[0].mac == "02-AA-BB-CC-DD-EE")
        var orderedFixture = fixture()
        orderedFixture["hosts_info"] = ["offline_host": [], "blocked_host": [], "online_host": [
            ["host_1": ["mac": "02-11-22-33-44-01", "ip": "192.168.0.11", "hostname": "Beta", "type": "0"]],
            ["host_2": ["mac": "02-11-22-33-44-02", "ip": "192.168.0.12", "hostname": "Z-local", "type": "0", "is_cur_host": "1"]],
            ["host_3": ["mac": "02-11-22-33-44-03", "ip": "192.168.0.13", "hostname": "Alpha", "type": "0"]]
        ]]
        let ordered = try RouterSnapshot(orderedFixture)
        assert(ordered.onlineDevices.map(\.name) == ["Z-local", "Alpha", "Beta"])
        assert(ordered.onlineDevices.first?.isCurrent == true)
        assert(RouterPassword.encode("admin") == "WaQ7xbhc9TefbwK")
        assert(RouterAddress.ipv4("192.168.000.1") == nil)
        assert(RouterAddress.ipv4("256.1.1.1") == nil)
        for ip in ["127.0.0.1", "8.8.8.8", "172.32.0.1", "192.169.0.1", "192.168.0.1/path"] {
            expectFailure { _ = try RouterConnection(address: ip, password: "admin").normalized() }
        }
        for ip in ["http://10.0.0.1", "http://192.168.0.1", "https://router.example.com/panel", "https://203.0.113.4:9443"] {
            _ = try RouterConnection(address: ip, password: "admin").normalized()
        }
        for mac in ["ff:ff:ff:ff:ff:ff", "00:00:00:00:00:00", "01:11:22:33:44:55", "00:11:22:33:44:5g"] {
            expectFailure { _ = try RouterAddress.mac(mac) }
        }
        let normalizedMAC = try RouterAddress.mac("02:11:22:33:44:55")
        assert(normalizedMAC == "02-11-22-33-44-55")
        for ip in ["192.168.0.0", "192.168.0.255", "192.168.0.1", "192.168.1.30", "192.168.0.20", "192.168.0.10"] {
            expectFailure { _ = try RouterBindingDraft(ip: ip, mac: "02:88:88:88:88:88").validated(in: snapshot) }
        }
        _ = try RouterBindingDraft(ip: "192.168.0.30", mac: "02:88:88:88:88:88", name: "电视").validated(in: snapshot)
        expectFailure { _ = try RouterBindingDraft(ip: "192.168.0.30", mac: "02:aa:bb:cc:dd:ee").validated(in: snapshot) }
        _ = try RouterBindingDraft(ip: "192.168.0.20", mac: "02:aa:bb:cc:dd:ee", name: "NAS").validated(in: snapshot, replacing: "user_bind_1")
        var malformed = fixture()
        malformed["ip_mac_bind"] = ["user_bind": "not a table"]
        expectFailure { _ = try RouterSnapshot(malformed) }
        malformed = fixture(); malformed["network"] = ["lan": ["ipaddr": "192.168.0.1", "netmask": "255.0.255.0"]]
        expectFailure { _ = try RouterSnapshot(malformed) }
        assert(!RouterSnapshot.validSection("user_bind_1/anything"))
        var relayFixture = fixture()
        relayFixture["system"] = ["sys_mode": ["mode": "1"]]
        assert(tryValue { try RouterSnapshot(relayFixture).routerMode } == false)
        var stateFixture = fixture()
        stateFixture["hosts_info"] = ["offline_host": [], "online_host": [
            ["host_info_1": ["mac": "02-11-22-33-44-55", "ip": "192.168.0.10", "hostname": "电脑", "type": "0"]]
        ], "blocked_host": [["host_info_1": ["mac": "02-11-22-33-44-55", "ip": "192.168.0.10", "hostname": "电脑", "type": "0", "blocked": "1"]]]]
        let merged = try RouterSnapshot(stateFixture)
        assert(merged.devices.count == 1 && merged.blockedDevices.count == 1 && merged.onlineDevices.isEmpty)
        let wireless = try RouterJSON(["wireless": ["wlan_bs": ["bs_enable": "0"], "wlan_host_2g": ["ssid": "Old", "enable": "1", "key": "testpass1", "encryption": "1"]]])
        let wifiChange = try RouterConfigurationChange.wifi(section: "wlan_host_2g", enabled: true, ssid: "新网络", password: "testpass2", original: wireless["wireless"]["wlan_host_2g"])
        _ = try wifiChange.payload(current: wireless, snapshot: snapshot)
        let changedWireless = try RouterJSON(["wireless": ["wlan_bs": ["bs_enable": "1"], "wlan_host_2g": ["ssid": "Old"]]])
        expectFailure { _ = try wifiChange.payload(current: changedWireless, snapshot: snapshot) }
        expectFailure { _ = try RouterConfigurationChange.wifi(section: "wlan_host_2g", enabled: true, ssid: "A", password: "short", original: .null) }
        let noForward = try RouterJSON(["firewall": ["redirect": []]])
        let forwardDraft = RouterForwardDraft(ip: "192.168.0.30", externalStart: "443", externalEnd: "", internalPort: "8443", proto: "tcp", wan: "0")
        let forwardChange = try forwardDraft.change(current: noForward, snapshot: snapshot)
        assert(forwardChange.section == "redirect_1")
        expectFailure { _ = try forwardChange.payload(current: noForward, snapshot: RouterSnapshot(relayFixture)) }
        let occupiedForward = try RouterJSON(["firewall": ["redirect": [["redirect_1": ["src_dport_start": "440", "src_dport_end": "450", "proto": "all", "wan_port": "0"]]]]])
        expectFailure { _ = try forwardDraft.change(current: occupiedForward, snapshot: snapshot) }
        let noSchedules = try RouterJSON(["time_switch": ["general": ["enable": "0"], "time_switch": []]])
        let scheduleChange = try RouterScheduleDraft(name: "夜间", start: "23:30", end: "07:00").change(resource: .wirelessSchedule, current: noSchedules)
        assert(scheduleChange.section == "time_switch_1" && scheduleChange.fields["mon"] == "1")
        expectFailure { _ = try RouterScheduleDraft(name: "无日期", days: Array(repeating: false, count: 7)).change(resource: .wirelessSchedule, current: noSchedules) }
        assert(!RouterScheduleDraft.validTime("24:00") && !RouterScheduleDraft.validTime("7:00") && RouterScheduleDraft.validTime("07:00"))
        let portData = try RouterJSON(["port_manage": ["dev_info": [["mac": "02-11-22-33-44-55", "phy_info": [["phy": "0", "type": "SFP", "role": "wan1", "status": "1", "nego_rate": "1000MF"]]]]]])
        assert(RouterPort.all(portData).first?.rate == "1 Gbps · 全双工")

        try await selectedPublicPresentationAndResponses()
        try await directPublicAccess()
        try await dualAddressAccess()
        try await localOnlyAccess()
        try await connectionRouting()
        print("Router public/private selection, pinned operations, isolated sessions, password login/stok renewal, no proxy, single-dispatch writes, parsing and redaction passed")
    }
    static func forwardPresentation() throws {
        let data = try RouterJSON(["firewall": ["redirect": [
            ["redirect_1": ["src_dport_start": "8000", "src_dport_end": "8000", "dest_ip": "192.168.0.10", "dest_port": "8080", "proto": "tcp", "wan_port": "0"]],
            ["redirect_2": ["src_dport_start": "5000", "src_dport_end": "5005", "dest_ip": "192.168.0.20", "dest_port": "6000", "proto": "all", "wan_port": "2"]]
        ]]])
        let rows = RouterForwardMapping.all(data)
        precondition(rows.count == 2 && rows[0].id == "redirect_1")
        precondition(rows[0].externalPorts == "8000" && rows[0].targetAddress == "192.168.0.10:8080")
        precondition(rows[0].wanTitle == "全部 WAN" && rows[0].protocolTitle == "TCP")
        precondition(rows[1].externalPorts == "5000–5005" && rows[1].protocolTitle == "TCP + UDP" && rows[1].wanTitle == "WAN 2")
        precondition(rows[1].targetAddress == "192.168.0.20:6000", "Display the returned target port without inventing unreported internal ranges")
        precondition(rows[1].matches("udp") && rows[1].matches("WAN 2") && rows[1].matches("6000") && rows[1].matches("192.168.0.20") && !rows[0].matches("udp"))
        precondition(rows[1].original == data["firewall"]["redirect"].rows[1].1, "Keep the exact source row for edit/delete concurrency checks")
        let missing = RouterForwardMapping(id: "redirect_3", original: .null)
        precondition(!missing.hasTarget && missing.wanTitle == "未提供接口" && missing.targetAddress == "未提供目标地址")
        precondition(RouterForwardMapping.all(.null).isEmpty)
    }
    static func bindingStatus() {
        let first = RouterBinding(id: "user_bind_1", ip: "192.168.0.2", mac: "02-AA-BB-CC-DD-EE", name: "NAS")
        let second = RouterBinding(id: "user_bind_2", ip: "192.168.0.5", mac: first.mac, name: "NAS")
        let records = [first, second]
        let exact = RouterBindingStatus(ip: "192.168.0.5", mac: "02:aa:bb:cc:dd:ee", bindings: records)
        precondition(exact.state == .bound && exact.preferredRecord == second && exact.records.count == 2,
            "Show actual binding records and edit the current IP match instead of the first MAC match")
        let other = RouterBindingStatus(ip: "192.168.0.9", mac: first.mac, bindings: records)
        precondition(other.state == .otherIP && other.ips == "192.168.0.2、192.168.0.5",
            "A MAC bound to a different IP must not label the current IP as bound")
        precondition(exact.title == "已绑定" && other.title == "已绑定",
            "Binding status describes the MAC record; recorded IPs show the actual bound addresses")
        precondition(RouterBindingStatus(ip: first.ip, mac: "02-AA-BB-CC-DD-FF", bindings: records).state == .unbound,
            "An IP binding for another MAC does not bind this device")
        precondition(RouterBindingStatus(ip: first.ip, mac: "", bindings: records).state == .invalidMAC)
        precondition(RouterBindingStatus(ip: first.ip, mac: first.mac, bindings: []).state == .unbound,
            "Opening an editor or carrying an old original record never means a binding still exists")
    }
    static func storedConfiguration() throws {
        let empty = try RouterConnection.decodeStored(nil)
        precondition(empty == nil, "Never-configured storage is an ordinary empty state")
        let connection = RouterConnection(address: "https://router.example.com", password: "private-password",
            headers: [.init(name: "X-App-Token", value: "private-header")])
        let decoded = try RouterConnection.decodeStored(JSONEncoder().encode(connection))
        precondition(decoded == connection)
        for address in ["", "192.168.0.1", "not a URL"] {
            let incomplete = RouterConnection(address: address, password: "")
            let editable = try RouterConnection.decodeStored(JSONEncoder().encode(incomplete))
            precondition(editable == incomplete, "Validation cannot turn a successful storage read into a read/lock error")
            expectFailure { _ = try editable!.normalized() }
        }
        for data in [Data(), Data("broken".utf8), Data("{\"address\":42}".utf8)] {
            do { _ = try RouterConnection.decodeStored(data); fatalError("Invalid stored data accepted as empty") }
            catch is DecodingError { }
        }
    }
    static func customHeaders() throws {
        let base = RouterConnection(address: "https://router.example.com", password: "admin",
            headers: [.init(name: " X-App-Token ", value: "public-header-secret"), .init()],
            localHeaders: [.init(name: "X-App-Token", value: "local-header-secret")])
        let normalized = try base.normalized()
        precondition(normalized.headers?.count == 1 && normalized.headers?.first?.name == "X-App-Token")
        precondition(normalized.localHeaders?.first?.value == "local-header-secret", "Each address may use a different value for the same header")
        precondition(tryValue { try JSONDecoder().decode(RouterConnection.self, from: JSONEncoder().encode(normalized)) } == normalized)
        for headers in [[RouterHeader(name: "Bad Header", value: "x")], [.init(name: "", value: "x")],
                        [.init(name: "X-Token", value: "first"), .init(name: "x-token", value: "second")],
                        [.init(name: "X-Token", value: "x\r\nInjected: true")], [.init(name: "X-Token", value: "x\t")]] {
            var value = base; value.headers = headers
            expectFailure { _ = try value.normalized() }
            value = base; value.localHeaders = headers
            expectFailure { _ = try value.normalized() }
        }
        for name in ["Host", "Content-Length", "Content-Type", "Accept", "Referer", "Connection", "Transfer-Encoding", "Cookie", "X-Proxy"] {
            var value = base; value.headers = [.init(name: name, value: "x")]
            expectFailure { _ = try value.normalized() }
            value = base; value.localHeaders = [.init(name: name, value: "x")]
            expectFailure { _ = try value.normalized() }
        }
    }
    static func selectedPublicPresentationAndResponses() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel(); RouterMockProtocol.contentType = "application/json" }
        let connection = RouterConnection(address: "https://old.invalid", password: "admin", localAddress: "http://192.168.0.1", publicEnabled: true, routeAuthenticationEnabled: true)
        try RouteTokenFixture.usePublicAddress("https://chosen.example:8443", name: "公网直连")
        let chosen = try HakoRouteTokens.publicConnection()
        let display = connection.accessPresentation(route: .internet, publicConnection: chosen)
        precondition(display.address == chosen.address && display.title == "公网直连 · chosen.example:8443")
        precondition(connection.accessPresentation(route: nil, publicConnection: chosen) == display, "The initial header must also use the selected public entry")
        precondition(connection.accessPresentation(route: .local, publicConnection: chosen).address == "http://192.168.0.1")
        precondition(connection.accessPresentation(route: .frp, publicConnection: chosen).title == RouterRoute.frp.title + " · 192.168.0.1")
        precondition(connection.accessPresentation(route: .internet, publicConnection: nil).address.isEmpty, "Missing shared selection must never show the old address")
        let client = try RouterClient(connection: connection, session: session)
        var requests = 0
        RouterMockProtocol.contentType = "text/html;charset=UTF-8"
        RouterMockProtocol.handle = { request in
            requests += 1
            precondition(request.url?.host == "chosen.example" && request.url?.port == 8443)
            precondition(request.value(forHTTPHeaderField: "X-App-Id") == "router")
            var result = fixture(); result["stok"] = "selected-session"
            return (200, try JSONSerialization.data(withJSONObject: result))
        }
        _ = try await client.read()
        precondition(requests == 2, "Valid TP-LINK JSON must work even when its MIME type says text/html")
        try RouteTokenFixture.usePublicAddress("https://second.example", name: "备用入口")
        let next = connection.accessPresentation(route: .internet, publicConnection: try HakoRouteTokens.publicConnection())
        precondition(next.address == "https://second.example" && next.title == "备用入口 · second.example")
        requests = 0
        RouterMockProtocol.handle = { request in
            requests += 1
            precondition(request.url?.host == "second.example")
            var result = fixture(); result["stok"] = "second-session"
            return (200, try JSONSerialization.data(withJSONObject: result))
        }
        _ = try await client.read()
        precondition(requests == 2, "Changing the selected entry must create a fresh endpoint and login")
        for (status, body, expected) in [
            (200, "<!doctype html><html>private-page-content</html>", "HTML 网页"),
            (200, "{\"data\":\"private-json-content\"}", "缺少 error_code"),
            (200, "[]", "JSON 数组"),
            (200, "running", "健康检查 running"),
            (401, "private-denial", "HTTP 401"),
            (403, "private-denial", "HTTP 403"),
            (502, "private-upstream-detail", "HTTP 502")
        ] {
            var count = 0
            RouterMockProtocol.handle = { _ in count += 1; return (status, Data(body.utf8)) }
            let candidate = try RouterClient(connection: connection, session: session)
            do { _ = try await candidate.read(); preconditionFailure("Unexpected response accepted") }
            catch let error as RouterFailure {
                precondition(error.message.contains(expected) && !error.outcomeUnknown)
                precondition(!error.message.contains("private-"))
            }
            precondition(count == 1, "A wrong upstream response must not retry or switch targets")
        }
        let logs = HakoLogStore.shared.snapshot().entries.map(\.text).joined(separator: "\n")
        precondition(logs.contains("访问入口：https://second.example") && logs.contains("响应类型：HTML 网页"))
        precondition(logs.contains("路由认证：已启用") && logs.contains("App ID：router"))
        for secret in ["private-page-content", "private-json-content", "private-denial", "private-upstream-detail", "host-router"] { precondition(!logs.contains(secret)) }
    }

    static func directPublicAccess() async throws {
        try RouteTokenFixture.usePublicAddress("https://router.example.com:9443/panel")
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let connection = RouterConnection(address: "https://router.example.com:9443/panel/", password: "admin")
        let client = try RouterClient(connection: connection, session: session)
        let token = "会话🙂 with space/?#", escaped = component(token)
        var logins = 0, reads = 0, writes = 0, expireRead = false, failWrite = false
        RouterMockProtocol.handle = { request in
            precondition(request.url!.host == "router.example.com" && request.url!.port == 9443 && request.url!.scheme == "https")
            precondition(request.value(forHTTPHeaderField: "Referer") == "https://router.example.com:9443/panel/")
            precondition(request.value(forHTTPHeaderField: "X-Proxy") == nil)
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if let login = body["login"] as? [String: String] {
                logins += 1
                precondition(request.url!.absoluteString == "https://router.example.com:9443/panel/" && login["password"] == RouterPassword.encode("admin"))
                return (200, try JSONSerialization.data(withJSONObject: ["error_code":0,"stok":escaped]))
            }
            precondition(request.url!.absoluteString.contains("/panel/stok=" + escaped + "/ds"))
            if body["method"] as? String == "get" {
                reads += 1
                if expireRead { expireRead = false; return (200, Data("{\"error_code\":-40401}".utf8)) }
                return (200, try JSONSerialization.data(withJSONObject: fixture()))
            }
            writes += 1
            if failWrite { throw URLError(.timedOut) }
            return (200, Data("{\"error_code\":0}".utf8))
        }
        _ = try await client.read(); _ = try await client.read()
        precondition(logins == 1 && reads == 2)
        expireRead = true; _ = try await client.read()
        precondition(logins == 2 && reads == 4, "Only reads renew expired sessions once")
        let draft = try RouterBindingDraft(ip:"192.168.0.30",mac:"02:88:88:88:88:88",name:"电视").validated(in: RouterSnapshot(fixture()))
        try await client.save(draft, replacing: nil)
        precondition(writes == 1)
        failWrite = true
        do { try await client.reboot(); fatalError("Expected uncertain write") }
        catch let failure as RouterFailure { precondition(failure.outcomeUnknown) }
        precondition(writes == 2, "An uncertain write must never be retried")
        let before = reads
        RouterMockProtocol.handle = { _ in reads += 1; return (502, Data("private-server-error".utf8)) }
        do { _ = try await client.read(); fatalError("Expected HTTP failure") } catch is RouterFailure {}
        precondition(reads == before + 1)
        let logs = HakoLogStore.shared.snapshot().entries.map(\.text).joined()
        for secret in [token, escaped, RouterPassword.encode("admin"), "private-server-error"] { precondition(!logs.contains(secret)) }
        let route = await client.currentRoute(); precondition(route == .internet)
    }
    static func dualAddressAccess() async throws {
        try RouteTokenFixture.usePublicAddress("https://router.example.com:9443/public")
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let network = RouterTestNetwork()
        let connection = RouterConnection(address: "https://router.example.com:9443/public/", password: "admin", localAddress: "http://192.168.0.1/local/",
            headers: [.init(name: "X-App-Id", value: "public-app"), .init(name: "X-App-Token", value: "public-header-secret"), .init(name: "X-Public-Only", value: "public-only-secret")],
            localHeaders: [.init(name: "X-App-Token", value: "local-header-secret"), .init(name: "X-Local-Only", value: "local-only-secret")])
        let normalized = try connection.normalized()
        precondition(normalized.localAddress == "http://192.168.0.1/local")
        let roundTrip = try JSONDecoder().decode(RouterConnection.self, from: JSONEncoder().encode(normalized))
        precondition(roundTrip == normalized)
        var invalid = connection; invalid.localAddress = "https://u:p@example.com"
        expectFailure { _ = try invalid.normalized() }
        let client = try RouterClient(connection: connection, session: session, isLocal: { network.value() })
        var logins: [String: Int] = [:], calls: [String] = []
        RouterMockProtocol.handle = { request in
            let host = request.url!.host!, local = host == "192.168.0.1"
            precondition(request.value(forHTTPHeaderField: "X-App-Id") == nil,
                         "Child-owned routing headers must never be sent; routing is disabled")
            precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil)
            precondition(request.value(forHTTPHeaderField: local ? "X-Public-Only" : "X-Local-Only") == nil)
            precondition(request.value(forHTTPHeaderField: local ? "X-Local-Only" : "X-Public-Only") == (local ? "local-only-secret" : "public-only-secret"))
            calls.append(host)
            let base = local ? "http://192.168.0.1/local/" : "https://router.example.com:9443/public/"
            precondition(request.value(forHTTPHeaderField: "Referer") == base)
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil {
                logins[host, default: 0] += 1
                precondition(request.url!.absoluteString == base)
                // A network change during login cannot move this operation's API/write.
                network.set(!local)
                return (200, Data("{\"error_code\":0,\"stok\":\"session-\(host)\"}".utf8))
            }
            precondition(request.url!.absoluteString.hasPrefix(base + "stok=session-" + host + "/ds"))
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        _ = try await client.read()
        precondition(calls == ["router.example.com", "router.example.com"])
        _ = try await client.read()
        precondition(Array(calls.suffix(2)) == ["192.168.0.1", "192.168.0.1"])
        _ = try await client.read()
        network.set(true); try await client.reboot()
        precondition(logins == ["router.example.com": 1, "192.168.0.1": 1], "Keep separate reusable sessions for both addresses")
        let before = calls.count
        RouterMockProtocol.handle = { request in calls.append(request.url!.host!); throw URLError(.cannotConnectToHost) }
        do { _ = try await client.read(); fatalError("Expected local connection failure") } catch is RouterFailure {}
        precondition(calls.count == before + 1 && calls.last == "192.168.0.1", "Never fall back to the public address")
        let route = await client.currentRoute(); precondition(route == .local)
        let single = try RouterClient(connection: RouterConnection(address: "https://router.example.com", password: "admin",
            headers: [.init(name: "X-App-Token", value: "public-header-secret")]), session: session, isLocal: { true })
        RouterMockProtocol.handle = { request in
            precondition(request.url!.host == "router.example.com")
            precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil)
            var response = fixture(); response["stok"] = "single"
            return (200, try JSONSerialization.data(withJSONObject: response))
        }
        _ = try await single.read()
        var noLocalHeaders = connection; noLocalHeaders.localHeaders = nil
        let isolated = try RouterClient(connection: noLocalHeaders, session: session, isLocal: { true })
        RouterMockProtocol.handle = { request in
            precondition(request.url!.host == "192.168.0.1")
            precondition(request.value(forHTTPHeaderField: "X-App-Token") == nil, "LAN must not inherit public credentials")
            precondition(request.value(forHTTPHeaderField: "X-Public-Only") == nil)
            var response = fixture(); response["stok"] = "isolated"
            return (200, try JSONSerialization.data(withJSONObject: response))
        }
        _ = try await isolated.read()
        let logs = HakoLogStore.shared.snapshot().entries.map(\.text).joined()
        for value in ["public-header-secret", "local-header-secret", "public-only-secret", "local-only-secret"] {
            precondition(!logs.contains(value), "Custom header values must not be logged")
        }
    }
    static func localOnlyAccess() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let connection = RouterConnection(address: " \n ", password: "admin", localAddress: "http://192.168.0.1/local/",
            headers: [.init(name: "X-App-Id", value: "unused-public")],
            localHeaders: [.init(name: "X-Service", value: "local")])
        let normalized = try connection.normalized()
        precondition(normalized.address.isEmpty && normalized.localAddress == "http://192.168.0.1/local")
        let restored = try JSONDecoder().decode(RouterConnection.self, from: JSONEncoder().encode(normalized))
        precondition(restored == normalized)
        var requests = 0
        RouterMockProtocol.handle = { request in
            requests += 1
            precondition(request.url?.host == "192.168.0.1")
            precondition(request.value(forHTTPHeaderField: "X-App-Id") == nil)
            precondition(request.value(forHTTPHeaderField: "X-Service") == "local")
            var response = fixture(); response["stok"] = "local-only"
            return (200, try JSONSerialization.data(withJSONObject: response))
        }
        let outside = try RouterClient(connection: connection, session: session, isLocal: { false })
        do { _ = try await outside.read(); fatalError("Local-only access outside trusted Wi-Fi must fail before dispatch") }
        catch let failure as RouterFailure { precondition(!failure.outcomeUnknown && failure.message.contains("可信 Wi-Fi")) }
        precondition(requests == 0)
        let inside = try RouterClient(connection: connection, session: session, isLocal: { true })
        _ = try await inside.read()
        precondition(requests == 2)
        var missing = connection; missing.localAddress = nil
        expectFailure { _ = try missing.normalized() }
    }
    static func tryValue<T>(_ body: () throws -> T) -> T { try! body() }
}
