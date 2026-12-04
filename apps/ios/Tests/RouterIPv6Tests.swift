import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension RouterTests {
    static func ipv6Fixture(dual: Bool = false) -> [String: Any] {
        ["error_code": 0, "network": [
            "wan_status": ["link_status": 1, "proto": "pppoe"],
            "wanv6_status": ["ip6addr": "2408::1", "ip6gw": "fe80::10", "prefix": "2408::", "prefixlen": "64",
                "pri_dns": "2408::53", "snd_dns": "2408::54", "proto": "pppoev6", "link_status": 1],
            "lanv6_status": ["ip6addr": "2408:1::1", "local_ip6addr": "fe80::1", "prefix": "2408:1::", "prefixlen": "64",
                "pri_dns": "2408::53", "snd_dns": "2408::54", "proto": "dhcpsv6"]],
         "port_manage": ["mwan": [["mwan_1": ["enable": dual ? "1" : "0"]], ["mwan_2": ["enable": dual ? "1" : "0"]]]],
         "protocol": ["ipv6_info": ["enable": "on"], "lanv6": ["proto": "dhcpsv6"],
            "dhcpsv6": ["prefix": "::", "prefixlen": "64", "start_ip": "4096", "end_ip": "8192", "lease_time": "86400"],
            "slaac": ["prefix": "::", "prefixlen": "64"], "rdnss": ["prefix": "::", "prefixlen": "64"],
            "wanv6": ["wan_type": "pppoev6"], "pppoev6": ["sharev4": "1", "ip_config": "auto", "pd_mode": "prefix", "dns_mode": "dynamic"],
            "dhcpcv6": ["ip_config": "auto", "pd_mode": "prefix", "dns_mode": "dynamic"],
            "staticv6": ["ip6addr": "::", "ip6gw": "::"], "pppoe": ["username": "test-isp", "password": "test-password"]],
         "firewall": ["ipv6_firewall": ["enable": "on"]],
         "function": ["new_module_spec": ["ipv6": "1", "ipv6_firewall_switch": "1", "support_ipv6_host_ctrl": "1"]]]
    }

    static func ipv6Addresses() throws {
        try ipv6Firewall()
        try ipv6Configuration()
        let types: [(String, RouterIPv6Address.Kind)] = [
            ("2408::1", .global), ("fd01::1", .uniqueLocal), ("fc00::1", .uniqueLocal),
            ("fe80::1", .linkLocal), ("febf::1%eth0", .linkLocal), ("fe7f::1", .other),
            ("ff02::1", .multicast), ("::1", .loopback), ("::ffff:192.0.2.1", .mapped),
            ("fec0::1", .siteLocal), ("64:ff9b::1", .other), ("not-an-address", .unknown)
        ]
        for (value, expected) in types {
            precondition(RouterIPv6Address(value)?.kind == expected, "IPv6 kind must be classified from the full address")
        }
        for value in ["", "  ", "::", "0:0:0:0:0:0:0:0"] {
            precondition(RouterIPv6Address(value) == nil, "Unassigned placeholders must not become router addresses")
        }
        let interfaces = RouterIPv6.interfaces(try RouterJSON(ipv6Fixture()))
        precondition(interfaces.map(\.title) == ["WAN", "LAN"])
        precondition(interfaces.flatMap(\.addresses).map(\.value) == ["2408::1", "2408:1::1", "fe80::1"],
            "Include all WAN/LAN own addresses; upstream gateway, DNS and prefixes are not router addresses")
        precondition(!interfaces[0].localAddressProvided && interfaces[1].localAddressProvided,
            "Do not invent a WAN link-local address from its gateway or MAC")
        precondition(interfaces[0].prefix == "2408::/64" && interfaces[1].protocolTitle == "DHCPv6 地址分配")
        let duplicate = RouterIPv6Interface(id: "lan", title: "LAN", isWAN: false,
            status: try RouterJSON(["ip6addr": "FE80:0:0:0:0:0:0:1", "local_ip6addr": "fe80::1"]))
        precondition(duplicate.addresses.count == 1, "Equivalent representations are deduplicated inside one interface")
        let shared = try RouterJSON(["network": ["wanv6_status": ["ip6addr": "fe80::1"], "lanv6_status": ["local_ip6addr": "fe80::1"]]])
        precondition(RouterIPv6.interfaces(shared).flatMap(\.addresses).count == 2, "The same link-local address on different interfaces stays scoped")
        let unknown = RouterIPv6Interface(id: "lan", title: "LAN", isWAN: false,
            status: try RouterJSON(["ip6addr": "invalid", "local_ip6addr": ""]))
        precondition(unknown.addresses.first?.value == "invalid" && unknown.addresses.first?.kind == .unknown,
            "Unexpected firmware values remain visible without invented classification")
        let singleWAN = try RouterJSON(ipv6Fixture()), dualWAN = try RouterJSON(ipv6Fixture(dual: true))
        precondition(RouterIPv6.additionalWANStatusNames(singleWAN).isEmpty)
        precondition(RouterIPv6.additionalWANStatusNames(dualWAN) == ["wanv6_status_2"])
        let speeds = RouterResource.wan.query["network"] as! [String: Any]
        precondition(speeds["name"] as! [String] == ["wan_status", "wanv6_status"], "Speed polling must not read LAN or the WAN port catalogue")
        var incomplete = ipv6Fixture(); incomplete["network"] = ["wan_status": ["link_status": 1], "wanv6_status": [:]]
        expectFailure { try RouterResource.internet.validate(RouterJSON(incomplete)) }
        for catalogue: Any in ["unavailable", [], [["mwan_1": [:]]], [["mwan_1": ["enable": "1"]], ["mwan_1": ["enable": "1"]]]] {
            var malformed = ipv6Fixture(); malformed["port_manage"] = ["mwan": catalogue]
            expectFailure { try RouterResource.internet.validate(RouterJSON(malformed)) }
        }
    }

    static func ipv6Queries() async throws {
        for dual in [false, true] {
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            var steps: [String] = []
            RouterMockProtocol.handle = { request in
                let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
                let response: [String: Any]
                if request.url!.path == "/" {
                    steps.append("login"); response = ["error_code": 0, "stok": "test-session"]
                } else {
                    precondition(body["method"] as? String == "get", "IPv6 inventory must never mutate configuration")
                    let names = (body["network"] as! [String: Any])["name"] as! [String]
                    if names == ["wanv6_status_2", "wan_status_2"] {
                        precondition(dual)
                        steps.append("wan2")
                        response = ["error_code": 0, "network": ["wanv6_status_2": ["ip6addr": "fd00::2", "local_ip6addr": "fe80::2", "proto": "dhcpv6"]]]
                    } else {
                        precondition(names == ["wan_status", "wanv6_status", "lanv6_status"])
                        precondition((body["port_manage"] as? [String: Any])?["table"] as? String == "mwan")
                        precondition((body["firewall"] as? [String: Any])?["name"] as? String == "ipv6_firewall")
                        precondition((body["function"] as? [String: Any])?["name"] as? String == "new_module_spec")
                        steps.append("internet"); response = ipv6Fixture(dual: dual)
                    }
                }
                return (200, try JSONSerialization.data(withJSONObject: response))
            }
            let client = try RouterClient(connection: .init(address: "http://192.168.0.1", password: "admin"), session: session, isLocal: { false })
            let result = try await client.read(.internet)
            let interfaces = RouterIPv6.interfaces(result)
            precondition(steps == (dual ? ["login", "internet", "wan2"] : ["login", "internet"]))
            precondition(interfaces.map(\.title) == (dual ? ["WAN 1", "WAN 2", "LAN"] : ["WAN", "LAN"]))
            precondition(interfaces.flatMap(\.addresses).count == (dual ? 5 : 3))
            if dual { precondition(interfaces[1].addresses.first?.kind == .uniqueLocal) }
        }
        // A failed second WAN read must be surfaced, not reported as a complete inventory.
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var reads = 0
        RouterMockProtocol.handle = { request in
            let response: [String: Any]
            if request.url!.path == "/" { response = ["error_code": 0, "stok": "test-session"] }
            else {
                reads += 1
                response = reads == 1 ? ipv6Fixture(dual: true) : ["error_code": 0, "network": [:]]
            }
            return (200, try JSONSerialization.data(withJSONObject: response))
        }
        let client = try RouterClient(connection: .init(address: "http://192.168.0.1", password: "admin"), session: session, isLocal: { false })
        do { _ = try await client.read(.internet); preconditionFailure("Missing WAN2 status accepted as a complete inventory") }
        catch let error as RouterFailure { precondition(error.message == RouterFailure.incompatible.message) }
        precondition(reads == 2)
        print("Router IPv6: WAN/LAN inventory, address scopes, placeholders, per-interface deduplication, separate gateway/DNS, dual WAN reads and incomplete status rejection passed")
    }

    static func ipv6ConfigurationTransport() async throws {
        for failAt in ["none", "set", "connect"] {
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouterMockProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let data = try RouterJSON(ipv6Fixture())
            var draft = RouterIPv6WANDraft(data: data, index: 1)
            draft.shareIPv4 = false; draft.username = "test-isp"; draft.password = "test-password"
            var sets = 0, connects = 0
            RouterMockProtocol.handle = { request in
                let body = try JSONSerialization.jsonObject(with: RouterMockProtocol.body(request)) as! [String: Any]
                let response: [String: Any]
                if request.url!.path == "/" { response = ["error_code": 0, "stok": "test-session"] }
                else if body["method"] as? String == "set" {
                    sets += 1
                    precondition(body["firewall"] == nil)
                    response = ["error_code": failAt == "set" ? 4 : 0]
                } else if body["method"] as? String == "do" {
                    connects += 1
                    precondition((body["network"] as! [String: [String: String]]) == ["change_wanv6_status": ["proto": "pppoev6", "operate": "connect"]])
                    response = ["error_code": failAt == "connect" ? 4 : 0]
                } else { response = body["hosts_info"] != nil ? fixture() : ipv6Fixture() }
                return (200, try JSONSerialization.data(withJSONObject: response))
            }
            let client = try RouterClient(connection: .init(address: "http://192.168.0.1", password: "admin"), session: session, isLocal: { false })
            do {
                try await client.apply(draft.change(original: data))
                precondition(failAt == "none")
            } catch let error as RouterFailure {
                precondition(failAt != "none")
                precondition(error.outcomeUnknown == (failAt == "connect"), "A failed connect after a successful config write must remain pending")
            }
            precondition(sets == 1 && connects == (failAt == "set" ? 0 : 1), "Never retry a write or connect action")
        }
    }

    static func ipv6Configuration() throws {
        let data = try RouterJSON(ipv6Fixture()), snapshot = try RouterSnapshot(fixture())
        let lan = RouterIPv6LAN(data: data)
        precondition(lan.mode == .dhcp && lan.unavailableReason == nil)
        for mode in RouterIPv6LAN.Mode.allCases {
            let change = try lan.change(mode: mode)
            let payload = try change.payload(current: data, snapshot: snapshot)
            let sections = payload["protocol"] as! [String: [String: String]]
            precondition(Set(sections.keys) == Set(["lanv6", mode.rawValue]))
            precondition(sections[mode.rawValue] == ["prefix": "::", "prefixlen": "64"], "Keep automatic PD, never persist leased prefixes")
            precondition(payload["firewall"] == nil && sections["wanv6"] == nil)
            var next = data.object, config = data["protocol"].object, network = data["network"].object
            config["lanv6"] = .object(["proto": .string(mode.rawValue)])
            next["protocol"] = .object(config)
            if mode != .dhcp { precondition(!change.confirmed(.object(next)), "A configured but not yet active LAN mode must remain unconfirmed") }
            var status = network["lanv6_status"]!.object; status["proto"] = .string(mode.rawValue)
            network["lanv6_status"] = .object(status); next["network"] = .object(network)
            precondition(change.confirmed(.object(next)))
        }
        var manual = data.object, config = data["protocol"].object
        var dhcp = config["dhcpsv6"]!.object; dhcp["prefix"] = .string("fd12:3456:789a:1::")
        config["dhcpsv6"] = .object(dhcp); manual["protocol"] = .object(config)
        let manualData = RouterJSON.object(manual)
        let change = try RouterIPv6LAN(data: manualData).change(mode: .rdnss)
        let sections = try change.payload(current: manualData, snapshot: snapshot)["protocol"] as! [String: [String: String]]
        precondition(sections["rdnss"]?["prefix"] == "fd12:3456:789a:1::")
        expectFailure { _ = try change.payload(current: data, snapshot: snapshot) }
        var ap = fixture(); ap["system"] = ["sys_mode": ["mode": "1"]]
        expectFailure { _ = try change.payload(current: manualData, snapshot: RouterSnapshot(ap)) }
        var draft = RouterIPv6WANDraft(data: data, index: 1)
        let ppp = try draft.sections(current: data)
        precondition(ppp["pppoev6"]?["username"] == "test-isp" && ppp["pppoev6"]?["sharev4"] == "1")
        precondition(!draft.needsConnect(current: data))
        draft.mode = .dhcp; draft.automaticDNS = false; draft.primaryDNS = "2408:8888::8"; draft.secondaryDNS = ""
        let wanChange = draft.change(original: data)
        let wanPayload = try wanChange.payload(current: data, snapshot: snapshot)
        let wanSections = wanPayload["protocol"] as! [String: [String: String]]
        precondition(wanSections["dhcpcv6"]?["snd_dns"] == "::" && wanSections["wanv6"] == ["wan_type": "dhcpcv6"])
        precondition(wanSections["pppoe"] == nil && wanPayload["firewall"] == nil)
        precondition(!wanChange.confirmed(data))
        var saved = data.object, savedProtocol = data["protocol"].object
        for (section, fields) in wanSections {
            savedProtocol[section] = .object((savedProtocol[section]?.object ?? [:]).merging(fields.mapValues(RouterJSON.string)) { _, new in new })
        }
        saved["protocol"] = .object(savedProtocol)
        precondition(wanChange.confirmed(.object(saved)))
        expectFailure { _ = try wanChange.payload(current: .object(saved), snapshot: snapshot) }
        for invalid in ["::", "fe80::1", "ff02::1", "192.168.0.1", "invalid"] {
            draft.primaryDNS = invalid
            expectFailure { _ = try draft.sections(current: data) }
        }
        draft = RouterIPv6WANDraft(data: data, index: 1); draft.mode = .fixed
        draft.address = "2408::10"; draft.gateway = "fe80::1"; draft.primaryDNS = "2408::53"
        let staticSections = try draft.sections(current: data)
        precondition(staticSections["staticv6"]?["ip6gw"] == "fe80::1")
        draft.mode = .bridge
        let bridgeSections = try draft.sections(current: data)
        precondition(bridgeSections.count == 1)
        expectFailure { _ = try draft.sections(current: RouterJSON(ipv6Fixture(dual: true))) }
        draft = RouterIPv6WANDraft(data: data, index: 1)
        draft.shareIPv4 = false; draft.username = "new-isp"; draft.password = "new-password"
        precondition(draft.needsConnect(current: data))
        let disable = try RouterIPv6WANDraft.switchChange(data: data, index: 1, enabled: false)
        let disablePayload = try disable.payload(current: data, snapshot: snapshot)
        precondition(disablePayload["method"] as? String == "do")
        precondition((disablePayload["protocol"] as! [String: [String: String]]) == ["switch_ipv6": ["enable": "off"]])
        config = data["protocol"].object; config["ipv6_info"] = .object(["enable": .string("off")])
        var off = data.object; off["protocol"] = .object(config)
        precondition(disable.confirmed(.object(off)))
        expectFailure { _ = try disable.payload(current: .object(off), snapshot: snapshot) }
        expectFailure { _ = try RouterIPv6LAN(data: .object(off)).change(mode: .slaac) }
        print("Router IPv6 configuration: LAN modes, preserved prefixes, WAN DNS/static/bridge/PPPoE, switch actions, stale state and invalid input rejection passed")
    }

    static func ipv6Firewall() throws {
        let on = try RouterJSON(ipv6Fixture()), snapshot = try RouterSnapshot(fixture())
        let firewall = RouterIPv6Firewall(data: on)
        precondition(firewall.supported == true && firewall.enabled == true)
        let disable = try firewall.change(enabled: false)
        let payload = try disable.payload(current: on, snapshot: snapshot)
        precondition(payload["method"] as? String == "set")
        precondition(((payload["firewall"] as? [String: Any])?["ipv6_firewall"] as? [String: String]) == ["enable": "off"],
            "Write only the IPv6 firewall flag, preserving IPv4 firewall and protocol settings")
        var offFixture = ipv6Fixture(); offFixture["firewall"] = ["ipv6_firewall": ["enable": "off"]]
        let off = try RouterJSON(offFixture)
        precondition(disable.confirmed(off) && !disable.confirmed(on))
        let enable = try RouterIPv6Firewall(data: off).change(enabled: true)
        precondition(enable.fields == ["enable": "on"])
        expectFailure { _ = try disable.payload(current: off, snapshot: snapshot) }
        for flag in ["0", ""] {
            var unavailable = ipv6Fixture(); unavailable["function"] = ["new_module_spec": ["ipv6_firewall_switch": flag]]
            let data = try RouterJSON(unavailable)
            expectFailure { _ = try RouterIPv6Firewall(data: data).change(enabled: false) }
            expectFailure { _ = try disable.payload(current: data, snapshot: snapshot) }
        }
        var unknown = ipv6Fixture(); unknown["firewall"] = ["ipv6_firewall": ["enable": "unknown"]]
        let unknownFirewall = RouterIPv6Firewall(data: try RouterJSON(unknown))
        precondition(unknownFirewall.enabled == nil, "Unknown state must not be shown as off")
        var bridge = ipv6Fixture(); bridge["network"] = ["wanv6_status": ["proto": "bridgev6"]]
        let unknownBridge = RouterIPv6Firewall(data: try RouterJSON(bridge))
        precondition(unknownBridge.supported == nil, "Bridge mode uses its own declared capability")
        bridge["function"] = ["new_module_spec": ["bridgev6_firewall_switch": "1"]]
        let supportedBridge = RouterIPv6Firewall(data: try RouterJSON(bridge))
        precondition(supportedBridge.supported == true)
    }
}
