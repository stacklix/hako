import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private enum RouterTestTimings { static let store = RouterRequestTimingStore(fileURL: nil) }

private actor RouterTestNetwork {
    var local: Bool
    init(local: Bool) { self.local = local }
    func setLocal(_ value: Bool) { local = value }
}

private actor RouterTestGate {
    private var entered = false
    private var arrival: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    func pause() async {
        entered = true; arrival?.resume(); arrival = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { arrival = $0 }
    }
    func release() { releaseWaiter?.resume(); releaseWaiter = nil }
}

private actor RouterTestFRP: FRPHTTPAccess {
    private let session: URLSession
    private var id = UUID()
    private var available = true
    private var rotateAfterResponse = false
    private var gate: RouterTestGate?
    private(set) var preparations = 0
    private(set) var sends = 0
    private var reconnectOnDemand = false
    init(session: URLSession) { self.session = session }
    func setAvailable(_ value: Bool) { available = value }
    func setReconnectOnDemand() { reconnectOnDemand = true }
    func reconnect() { id = UUID(); available = true }
    func rotateOnNextResponse() { rotateAfterResponse = true }
    func pauseNextRequest(_ gate: RouterTestGate) { self.gate = gate }
    func prepareConnection() async throws -> UUID {
        preparations += 1
        if !available && reconnectOnDemand { id = UUID(); available = true }
        return try await connectionID()
    }
    func connectionID() async throws -> UUID {
        guard available else { throw FRPHTTPUnavailable(message: "FRP 尚未连接，请先配置并连接。") }
        return id
    }
    func data(for request: URLRequest, connectionID: UUID, secrets: [String]) async throws -> (Data, URLResponse) {
        guard available, id == connectionID else { throw FRPHTTPUnavailable(message: "FRP 连接已变更，请刷新。") }
        assert(request.url?.host == "192.168.0.1" && request.value(forHTTPHeaderField: "Referer") == "http://192.168.0.1/")
        assert(request.value(forHTTPHeaderField: "X-Proxy") == nil)
        if let gate { self.gate = nil; await gate.pause(); try Task.checkCancellation() }
        sends += 1
        var marked = request
        // Test-only marker proves that the injected FRP transport handled this request.
        marked.setValue("frp", forHTTPHeaderField: "X-Test-Transport")
        let outgoing = marked, session = session
        let result = try await HTTPTransport.routedData(for: request, secrets: secrets) { try await session.data(for: outgoing) }
        if rotateAfterResponse { id = UUID(); rotateAfterResponse = false }
        return result
    }
}

private final class RouterMockProtocol: URLProtocol {
    nonisolated(unsafe) static var handle: ((URLRequest) throws -> (Int, Data))?
    nonisolated(unsafe) static var expectedFRP = false
    nonisolated(unsafe) static var expectedSora = false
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
            precondition(request.value(forHTTPHeaderField: "X-Proxy") == (Self.expectedSora ? "192.168.0.1:80" : nil),
                         "Only explicitly selected Sora requests may carry the proxy control header")
            precondition(request.value(forHTTPHeaderField: "X-Test-Transport") == (Self.expectedFRP ? "frp" : nil),
                         "All logins, reads, mutations and retries must keep the selected route")
            let (status, data) = try Self.handle!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                         httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}

@main struct RouterTests {
    static func timingGroups() async throws {
        func sample(_ id: Int, _ interface: RouterRequestInterface, _ route: RouterRoute, _ milliseconds: Double, status: Int? = 200) -> RouterRequestSample {
            RouterRequestSample(id: String(id), time: Date(timeIntervalSince1970: Double(id)), interface: interface,
                route: route, milliseconds: milliseconds, httpStatus: status, replyCode: status == nil ? nil : 0,
                outcome: status == nil ? "传输失败" : "收到响应")
        }
        let values = [sample(1, .read(.wan), .frp, 100), sample(3, .read(.wan), .frp, 300, status: nil),
                      sample(4, .read(.wan), .sora, 50), sample(5, .read(.guest), .frp, 20), sample(6, .snapshot, .direct, 200)]
        let groups = RouterRequestGroup.grouped(values + [sample(7, .read(.wan), .frp, .nan)])
        assert(groups.count == 3, "Different logical APIs sharing /ds must not be merged")
        let wan = groups.first { $0.id == "read.wan" }!
        let frp = wan.summary(for: .frp)!, sora = wan.summary(for: .sora)!
        assert(frp.count == 2 && frp.responses == 1 && frp.average == 200 && frp.minimum == 100 && frp.maximum == 300 && frp.latest == 300)
        assert(sora.count == 1 && sora.average == 50 && wan.summary(for: .direct) == nil)
        let encoded = try JSONEncoder().encode(values)
        assert(tryValue { try JSONDecoder().decode([RouterRequestSample].self, from: encoded) } == values)

        let store = RouterRequestTimingStore(fileURL: nil)
        for id in 0..<(RouterRequestTimingStore.capacity + 2) { store.record(sample(id, .snapshot, .frp, 10)) }
        let kept = await store.snapshot()
        assert(kept.count == RouterRequestTimingStore.capacity && kept.first?.id == "1001" && kept.last?.id == "2")
        await store.clear()
        let empty = await store.snapshot(); assert(empty.isEmpty)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hako-router-timings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try encoded.write(to: file)
        let persistent = RouterRequestTimingStore(fileURL: file)
        let loaded = await persistent.snapshot(); assert(loaded.count == values.count)
        await persistent.clear()
        let onDisk = try JSONDecoder().decode([RouterRequestSample].self, from: Data(contentsOf: file))
        assert(onDisk.isEmpty, "Clearing comparisons must also clear persistent samples")
    }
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
        try loginSessionDecoding()
        try await timingGroups()
        let existing = try JSONDecoder().decode(RouterConnection.self, from: Data(#"{"address":"192.168.0.1","password":"admin"}"#.utf8))
        assert(existing.proxy == .frp)
        for mode in RouterProxyMode.allCases {
            let value = RouterConnection(password: "admin", proxyMode: mode)
            let decoded = try JSONDecoder().decode(RouterConnection.self, from: JSONEncoder().encode(value.normalized()))
            assert(decoded == value && decoded.proxy == mode, "Saved proxy selection was lost during normalization or encoding")
        }
        // URLSession may deliver POST bytes through a stream to URLProtocol on macOS.
        let bytes = Data((0..<9_000).map { UInt8($0 % 256) })
        var request = URLRequest(url: URL(string: "https://example.invalid/")!)
        request.httpBody = bytes
        let directBody = try RouterMockProtocol.body(request)
        assert(directBody == bytes)
        request.httpBody = nil
        request.httpBodyStream = InputStream(data: bytes)
        let streamedBody = try RouterMockProtocol.body(request)
        assert(streamedBody == bytes)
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
        for ip in ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.0.1"] {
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
        let draft = try RouterBindingDraft(ip: "192.168.0.30", mac: "02:88:88:88:88:88", name: "电视").validated(in: snapshot)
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

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouterMockProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = RouterConnection(password: "admin")
        for route in RouterRoute.allCases {
            let connection = RouterConnection(password: "admin", proxyMode: route == .sora ? .sora : .frp)
            let network = RouterTestNetwork(local: route == .direct)
            let frp = RouterTestFRP(session: session)
            RouterMockProtocol.expectedFRP = route == .frp
            RouterMockProtocol.expectedSora = route == .sora
            let client = try RouterClient(connection: connection, isLocal: { await network.local }, session: session, frp: frp, timings: RouterTestTimings.store)
            var requests: [[String: Any]] = []
            var paths: [String] = []
            RouterMockProtocol.handle = { request in
                paths.append(request.url!.path)
                let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
                requests.append(body)
                let method = body["method"] as! String
                if body["login"] != nil {
                    assert(request.url!.path == "/")
                    assert((body["login"] as! [String: String])["password"] == RouterPassword.encode("admin"))
                    return (200, try JSONSerialization.data(withJSONObject: ["error_code": 0, "stok": "test-token"]))
                }
                assert(request.url!.path == "/stok=test-token/ds")
                if method == "get" { return (200, try JSONSerialization.data(withJSONObject: fixture())) }
                return (200, Data("{\"error_code\":0}".utf8))
            }
            let before = HakoLogStore.shared.snapshot().entries.filter { $0.message.hasPrefix("路由器请求 ·") }.count
            _ = try await client.read()
            let measured = HakoLogStore.shared.snapshot().entries.filter { $0.message.hasPrefix("路由器请求 ·") }
            assert(measured.count == before + 2, "Each login and HTTP read must have one timing summary")
            for entry in measured.prefix(2) {
                assert(entry.message.contains(route.title) && entry.detail.contains("代理类型：" + route.title))
                assert(entry.detail.range(of: #"耗时：[0-9]+\.[0-9] ms"#, options: .regularExpression) != nil)
                assert(entry.detail.contains("HTTP 状态：200") && entry.detail.contains("请求 ID："))
            }
            let recorded = await RouterTestTimings.store.snapshot()
            assert(recorded[0].interface == .snapshot && recorded[1].interface == .login)
            assert(recorded[0].route == route && recorded[1].route == route)
            assert(recorded[0].id != recorded[1].id)
            let selectedRoute = await client.currentRoute()
            assert(selectedRoute == route)
            try await client.save(draft, replacing: nil)
            let added = requests.last!["ip_mac_bind"] as! [String: Any]
            assert(requests.last!["method"] as! String == "add")
            assert(added["table"] as! String == "user_bind")
            assert(added["name"] as! String == "user_bind_2")
            assert((added["para"] as! [String: String])["mac"] == draft.mac)
            assert((added["para"] as! [String: String])["hostname"] == "%E7%94%B5%E8%A7%86")
            try await client.remove(snapshot.bindings[0])
            assert(requests.last!["method"] as! String == "delete")
            assert((requests.last!["ip_mac_bind"] as! [String: Any])["name"] as! [String] == ["user_bind_1"])
            let beforeRelay = requests.count
            RouterMockProtocol.handle = { _ in (200, try JSONSerialization.data(withJSONObject: relayFixture)) }
            do { try await client.save(draft, replacing: nil); fatalError("Expected router-mode restriction") }
            catch { assert(requests.count == beforeRelay) }

            var mutations = 0
            RouterMockProtocol.handle = { request in
                let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
                if body["method"] as? String == "set" {
                    mutations += 1
                    let fields = (body["wireless"] as! [String: Any])["wlan_host_2g"] as! [String: String]
                    assert(fields["ssid"] == "%E6%96%B0%E7%BD%91%E7%BB%9C")
                    return (200, Data("{\"error_code\":0}".utf8))
                }
                var result = body["wireless"] != nil ? wireless.raw as! [String: Any] : fixture()
                result["error_code"] = 0
                return (200, try JSONSerialization.data(withJSONObject: result))
            }
            try await client.apply(wifiChange)
            assert(mutations == 1)

            // Expired reads reauthenticate once. An invalid password is tried once.
            var attempts = 0
            RouterMockProtocol.handle = { request in
                attempts += 1
                let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
                if attempts == 1 { return (200, Data("{\"error_code\":-40401}".utf8)) }
                if body["login"] != nil { return (200, Data("{\"error_code\":0,\"stok\":\"new-token\"}".utf8)) }
                return (200, try JSONSerialization.data(withJSONObject: fixture()))
            }
            _ = try await client.read()
            assert(attempts == 3)
            let badClient = try RouterClient(connection: connection, isLocal: { await network.local }, session: session, frp: frp, timings: RouterTestTimings.store)
            attempts = 0
            RouterMockProtocol.handle = { _ in attempts += 1; return (200, Data("{\"error_code\":-40401}".utf8)) }
            do { _ = try await badClient.read(); fatalError("Expected authentication failure") } catch { assert(attempts == 1) }

            let emptySessionClient = try RouterClient(connection: connection, isLocal: { await network.local }, session: session, frp: frp, timings: RouterTestTimings.store)
            attempts = 0
            RouterMockProtocol.handle = { _ in attempts += 1; return (200, Data("{\"error_code\":0}".utf8)) }
            do { _ = try await emptySessionClient.read(); fatalError("Missing login session accepted") }
            catch let error as RouterFailure {
                assert(attempts == 1 && error.message.contains("没有返回可用登录会话"))
                assert(!error.message.contains("固件"), "A missing session does not prove incompatible firmware")
            }

            // A lost write response must never cause an automatic second write.
            var writes = 0
            RouterMockProtocol.handle = { request in
                let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
                if body["method"] as? String == "add" { writes += 1; throw URLError(.timedOut) }
                return (200, try JSONSerialization.data(withJSONObject: fixture()))
            }
            do { try await client.save(draft, replacing: nil); fatalError("Expected ambiguous write") }
            catch let error as RouterFailure { assert(error.outcomeUnknown && writes == 1) }
            let symbolClient = try RouterClient(connection: connection, isLocal: { await network.local }, session: session, frp: frp, timings: RouterTestTimings.store)
            let symbolToken = "会话🙂 a+b/c?d#e%f|[]"
            let encodedToken = component(symbolToken)
            let wireToken = component(encodedToken)
            RouterMockProtocol.handle = { request in
                if request.url!.path == "/" {
                    return (200, try JSONSerialization.data(withJSONObject: ["error_code": 0, "stok": wireToken]))
                }
                assert(request.url!.absoluteString.contains("/stok=" + encodedToken + "/ds"))
                return (200, try JSONSerialization.data(withJSONObject: fixture()))
            }
            _ = try await symbolClient.read()
            let unicodeClient = try RouterClient(connection: connection, isLocal: { await network.local }, session: session, frp: frp, timings: RouterTestTimings.store)
            let unicodeToken = "会话🙂 with space/?#"
            let unicodeEncoded = component(unicodeToken)
            RouterMockProtocol.handle = { request in
                if request.url!.path == "/" {
                    return (200, try JSONSerialization.data(withJSONObject: ["error_code": 0, "stok": unicodeEncoded]))
                }
                assert(request.url!.absoluteString.contains("/stok=" + unicodeEncoded + "/ds"))
                return (200, try JSONSerialization.data(withJSONObject: fixture()))
            }
            _ = try await unicodeClient.read()
            let entries = HakoLogStore.shared.snapshot().entries
            assert(!entries.map(\.text).joined().contains("test-token"))
            assert(!entries.map(\.text).joined().contains("new-token"))
            assert(!entries.map(\.text).joined().contains(symbolToken))
            assert(!entries.map(\.text).joined().contains(encodedToken))
            assert(!entries.map(\.text).joined().contains(wireToken))
            assert(!entries.map(\.text).joined().contains(unicodeToken))
            assert(!entries.map(\.text).joined().contains(unicodeEncoded))
            if route != .direct {
                let unavailable = try RouterClient(connection: connection, isLocal: { await network.local }, session: session, frp: frp, timings: RouterTestTimings.store)
                var failures = 0
                RouterMockProtocol.handle = { _ in failures += 1; throw URLError(.cannotConnectToHost) }
                do { _ = try await unavailable.read(); fatalError("Expected proxy failure") }
                catch let error as RouterFailure {
                    assert(failures == 1 && error.message.contains(route.title + " 连接失败"))
                }
                let entry = HakoLogStore.shared.snapshot().entries.first { $0.message.hasPrefix("路由器请求 ·") }!
                assert(entry.message.contains(route.title) && entry.detail.contains("结果：传输失败") && entry.detail.contains("HTTP 状态：无响应"))
                if route == .sora {
                    let preparations = await frp.preparations, sends = await frp.sends
                    assert(preparations == 0 && sends == 0, "Sora must not prepare or send through FRP")
                }
            } else {
                let preparations = await frp.preparations
                let sends = await frp.sends
                assert(preparations == 0 && sends == 0, "LAN must never touch FRP")
            }
        }
        RouterMockProtocol.expectedSora = false
        let compared = RouterRequestGroup.grouped(await RouterTestTimings.store.snapshot())
        let snapshotGroup = compared.first { $0.id == "read.snapshot" }!
        for route in RouterRoute.allCases {
            assert(snapshotGroup.summary(for: route) != nil, "The same client API must share a comparison group across all transports")
        }
        // Even with Sora selected for public access, trusted Wi-Fi remains direct.
        RouterMockProtocol.expectedFRP = false
        let localFRP = RouterTestFRP(session: session)
        await localFRP.setAvailable(false)
        let localSoraClient = try RouterClient(connection: RouterConnection(password: "admin", proxyMode: .sora),
                                             isLocal: { true }, session: session, frp: localFRP, timings: RouterTestTimings.store)
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil { return (200, Data("{\"error_code\":0,\"stok\":\"local-session\"}".utf8)) }
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        _ = try await localSoraClient.read()
        let localSelected = await localSoraClient.currentRoute(), localPreparations = await localFRP.preparations
        assert(localSelected == .direct && localPreparations == 0)
        // A saved, disconnected FRP route is prepared before login/read; current
        // identity checks never reconnect, and a fresh FRP session requires login.
        let demandFRP = RouterTestFRP(session: session)
        await demandFRP.setAvailable(false)
        await demandFRP.setReconnectOnDemand()
        do { _ = try await demandFRP.connectionID(); fatalError("identity checks must not connect") } catch {}
        let demandClient = try RouterClient(connection: connection, isLocal: { false }, session: session, frp: demandFRP, timings: RouterTestTimings.store)
        var demandLogins = 0
        RouterMockProtocol.expectedFRP = true
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil {
                demandLogins += 1
                return (200, Data("{\"error_code\":0,\"stok\":\"demand-token\"}".utf8))
            }
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        _ = try await demandClient.read()
        let firstPreparations = await demandFRP.preparations
        assert(firstPreparations == 1 && demandLogins == 1)
        await demandFRP.setAvailable(false)
        do { _ = try await demandFRP.connectionID(); fatalError("identity check reconnected") } catch {}
        _ = try await demandClient.read()
        let secondPreparations = await demandFRP.preparations
        assert(secondPreparations == 2 && demandLogins == 2)

        // A network transition is reevaluated on refresh. Sessions are not reused
        // across routes. Only the injected host state determines the route.
        let switchingNetwork = RouterTestNetwork(local: true)
        let switchingFRP = RouterTestFRP(session: session)
        let switchingClient = try RouterClient(connection: connection, isLocal: { await switchingNetwork.local }, session: session, frp: switchingFRP, timings: RouterTestTimings.store)
        var logins = 0
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil {
                logins += 1
                return (200, Data("{\"error_code\":0,\"stok\":\"switch-token\"}".utf8))
            }
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        for local in [true, false, true] {
            await switchingNetwork.setLocal(local)
            RouterMockProtocol.expectedFRP = !local
            _ = try await switchingClient.read()
            let selected = await switchingClient.currentRoute()
            assert(selected == (local ? .direct : .frp))
        }
        assert(logins == 3)
        // Foreground speed polling reads only WAN state, keeps the existing
        // session on the same route, and reselects transport after network changes.
        var speedReads = 0
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil {
                logins += 1
                return (200, Data("{\"error_code\":0,\"stok\":\"switch-token\"}".utf8))
            }
            assert(body["method"] as? String == "get" && body.count == 2)
            assert((body["network"] as? [String: Any])?["name"] as? [String] == ["wan_status", "wanv6_status"],
                "Speed polling must not repeatedly fetch devices, bindings or configuration")
            speedReads += 1
            return (200, try JSONSerialization.data(withJSONObject: ["error_code": 0, "network": [
                "wan_status": ["link_status": "1", "down_speed": speedReads * 1024, "up_speed": speedReads * 512],
                "wanv6_status": ["link_status": "1"]]]))
        }
        for local in [true, false, false, true] {
            await switchingNetwork.setLocal(local)
            RouterMockProtocol.expectedFRP = !local
            let wan = try await switchingClient.read(.wan)["network"]["wan_status"]
            assert(wan["down_speed"].text == String(speedReads * 1024) && wan["up_speed"].text == String(speedReads * 512))
        }
        assert(speedReads == 4 && logins == 5, "Repeated WAN reads must reuse sessions until the host route changes")
        var wakeRequests = 0, rebootRequests = 0
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["wake_on_lan"] != nil { wakeRequests += 1 }
            if (body["system"] as? [String: Any])?["reboot"] != nil { rebootRequests += 1 }
            if body["login"] != nil { return (200, Data("{\"error_code\":0,\"stok\":\"action-token\"}".utf8)) }
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        // Wake/reboot also consult host state before sending once.
        await switchingNetwork.setLocal(false)
        RouterMockProtocol.expectedFRP = true
        try await switchingClient.wake(mac: "02:11:22:33:44:55")
        await switchingNetwork.setLocal(true)
        RouterMockProtocol.expectedFRP = false
        try await switchingClient.reboot()
        assert(wakeRequests == 1 && rebootRequests == 1)
        // The same route with a new FRP session must reauthenticate, and an unavailable
        // FRP connection must not issue even a login through the direct URLSession.
        await switchingNetwork.setLocal(false)
        RouterMockProtocol.expectedFRP = true
        var remoteLogins = 0, remoteRequests = 0
        RouterMockProtocol.handle = { request in
            remoteRequests += 1
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil { remoteLogins += 1; return (200, Data("{\"error_code\":0,\"stok\":\"remote-session\"}".utf8)) }
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        _ = try await switchingClient.read()
        await switchingFRP.reconnect()
        _ = try await switchingClient.read()
        assert(remoteLogins == 2)
        let requestsBeforeDisconnect = remoteRequests
        await switchingFRP.setAvailable(false)
        do { _ = try await switchingClient.read(); fatalError("Disconnected FRP accepted") }
        catch { assert(remoteRequests == requestsBeforeDisconnect && error.localizedDescription.contains("FRP")) }

        await switchingFRP.reconnect()
        _ = try await switchingClient.read()
        var writesAfterSwitch = 0
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["method"] as? String == "add" { writesAfterSwitch += 1 }
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        // A host reconnection between the preflight read and write must stop before dispatch.
        await switchingFRP.rotateOnNextResponse()
        do { try await switchingClient.save(draft, replacing: nil); fatalError("Write crossed FRP sessions") }
        catch let error as RouterFailure { assert(!error.outcomeUnknown && writesAfterSwitch == 0) }

        // A route change during login must cancel the old authentication task;
        // its completion must not overwrite or clear the new direct session.
        let racingNetwork = RouterTestNetwork(local: false), racingFRP = RouterTestFRP(session: session)
        let racingClient = try RouterClient(connection: connection, isLocal: { await racingNetwork.local }, session: session, frp: racingFRP, timings: RouterTestTimings.store)
        let gate = RouterTestGate()
        await racingFRP.pauseNextRequest(gate)
        RouterMockProtocol.expectedFRP = true
        let oldRead = Task { try await racingClient.read() }
        await gate.waitUntilEntered()
        await racingNetwork.setLocal(true)
        RouterMockProtocol.expectedFRP = false
        var directLogins = 0
        RouterMockProtocol.handle = { request in
            let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
            if body["login"] != nil { directLogins += 1; return (200, Data("{\"error_code\":0,\"stok\":\"current-route\"}".utf8)) }
            assert(request.url!.path == "/stok=current-route/ds")
            return (200, try JSONSerialization.data(withJSONObject: fixture()))
        }
        _ = try await racingClient.read()
        await gate.release()
        do { _ = try await oldRead.value; fatalError("Obsolete route login wasn't cancelled") }
        catch { assert(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        _ = try await racingClient.read()
        let obsoleteSends = await racingFRP.sends
        assert(directLogins == 1 && obsoleteSends == 0)
        print("Router validation, saved proxy modes, direct/FRP/Sora routing, per-interface timing groups, bounded cache, reconnect authentication, no fallback and single-dispatch mutation tests passed")
    }
    static func tryValue<T>(_ body: () throws -> T) -> T { try! body() }
}
