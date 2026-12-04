import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct RouterIPv6Address: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case global = "全局单播（GUA）"
        case uniqueLocal = "唯一本地（ULA）"
        case linkLocal = "链路本地"
        case multicast = "组播"
        case loopback = "回环"
        case mapped = "IPv4 映射"
        case siteLocal = "站点本地（已弃用）"
        case other = "其他 IPv6 类型"
        case unknown = "地址类型无法识别"
    }

    let value: String
    let kind: Kind
    let id: String

    init?(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        self.value = value
        let parts = value.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        var bytes = [UInt8](repeating: 0, count: 16)
        let valid = String(parts[0]).withCString { source in
            bytes.withUnsafeMutableBytes { inet_pton(AF_INET6, source, $0.baseAddress) == 1 }
        }
        guard valid else { kind = .unknown; id = value; return }
        // Firmware uses :: for an unassigned address. It is not a router address.
        guard !bytes.allSatisfy({ $0 == 0 }) else { return nil }
        id = bytes.map { String(format: "%02x", $0) }.joined() + (parts.count == 2 ? "%" + parts[1] : "")
        if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes[15] == 1 { kind = .loopback }
        else if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 { kind = .mapped }
        else if bytes[0] == 255 { kind = .multicast }
        else if bytes[0] & 0xfe == 0xfc { kind = .uniqueLocal }
        else if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { kind = .linkLocal }
        else if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0xc0 { kind = .siteLocal }
        else if bytes[0] & 0xe0 == 0x20 { kind = .global }
        else { kind = .other }
    }
}

struct RouterIPv6Interface: Identifiable, Sendable {
    let id: String
    let title: String
    let isWAN: Bool
    let status: RouterJSON

    var addresses: [RouterIPv6Address] {
        var seen = Set<String>()
        return ["ip6addr", "local_ip6addr"].compactMap { RouterIPv6Address(status[$0].text) }
            .filter { seen.insert($0.id).inserted }
    }
    var localAddressProvided: Bool { RouterIPv6Address(status["local_ip6addr"].text) != nil }
    var prefix: String {
        let value = status["prefix"].text, length = status["prefixlen"].text
        guard !value.isEmpty else { return "" }
        return length.isEmpty ? value : value + "/" + length
    }
    var protocolTitle: String {
        let proto = status["proto"].text
        switch proto {
        case "pppoev6": return "PPPoE"
        case "dhcpv6": return "DHCPv6"
        case "staticv6": return "静态 IPv6"
        case "bridgev6": return "桥接"
        case "dhcpsv6": return "DHCPv6 地址分配"
        case "slaac": return "SLAAC"
        case "rdnss": return "SLAAC + RDNSS"
        default: return proto.uppercased()
        }
    }
}

struct RouterIPv6WANDraft: Equatable, Sendable {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case pppoe = "pppoev6", dhcp = "dhcpcv6", fixed = "staticv6", bridge = "bridgev6"
        var id: String { rawValue }
        var title: String {
            switch self { case .pppoe: "PPPoE"; case .dhcp: "自动获取（DHCPv6 / SLAAC）"; case .fixed: "静态 IPv6"; case .bridge: "桥接" }
        }
    }
    let index: Int
    var mode: Mode
    var ipConfig: String
    var pd: Bool
    var automaticDNS: Bool
    var primaryDNS: String
    var secondaryDNS: String
    var address: String
    var gateway: String
    var shareIPv4: Bool
    var username: String
    var password: String
    static func key(_ name: String, index: Int) -> String { name + (index == 1 ? "" : "_\(index)") }
    func key(_ name: String) -> String { Self.key(name, index: index) }
    static func enabled(_ data: RouterJSON, index: Int) -> Bool? {
        switch data["protocol"][key("ipv6_info", index: index)]["enable"].text {
        case "on": true; case "off": false; default: nil
        }
    }
    init(data: RouterJSON, index: Int) {
        self.index = index
        mode = Mode(rawValue: data["protocol"][Self.key("wanv6", index: index)]["wan_type"].text) ?? .dhcp
        let config = data["protocol"][Self.key(mode.rawValue, index: index)]
        ipConfig = config["ip_config"].text
        pd = config["pd_mode"].text == "prefix"
        automaticDNS = config["dns_mode"].text == "dynamic"
        primaryDNS = config["pri_dns"].text
        secondaryDNS = config["snd_dns"].text
        address = config[mode == .fixed ? "ip6addr" : "specific_ip"].text
        gateway = config["ip6gw"].text
        shareIPv4 = config["sharev4"].text == "1"
        username = config["username"].text; password = config["password"].text
    }
    static func unavailableReason(_ data: RouterJSON, index: Int) -> String? {
        guard (1...2).contains(index), enabled(data, index: index) == true else { return "请先开启此 WAN 的 IPv6。" }
        guard data["network"][key("wanv6_status", index: index)].exists,
              data["function"]["new_module_spec"]["ipv6"].enabled else { return "固件未提供此 WAN 的 IPv6 状态。" }
        guard Mode(rawValue: data["protocol"][key("wanv6", index: index)]["wan_type"].text) != nil else {
            return "固件未返回可识别的 WAN IPv6 配置，请刷新后核对。"
        }
        return nil
    }
    func sections(current: RouterJSON) throws -> [String: [String: String]] {
        if let reason = Self.unavailableReason(current, index: index) { throw RouterFailure(message: reason) }
        guard current["function"]["new_module_spec"]["ipv6"].enabled else { throw RouterFailure.incompatible }
        if mode == .bridge {
            guard RouterIPv6.additionalWANStatusNames(current).isEmpty else {
                throw RouterFailure(message: "双 WAN 模式不支持 IPv6 桥接。")
            }
            return [key("wanv6"): ["wan_type": mode.rawValue]]
        }
        guard current["protocol"][key(mode.rawValue)].exists else { throw RouterFailure.incompatible }
        var values: [String: String] = [:]
        if mode == .fixed {
            values["ip6addr"] = try Self.address(address, title: "IPv6 地址")
            values["ip6gw"] = try Self.address(gateway, title: "IPv6 网关", linkLocal: true)
        } else {
            guard ["auto", "dhcpv6", "slaac"].contains(ipConfig) || (mode == .pppoe && ipConfig == "static") else {
                throw RouterFailure(message: "请选择 IPv6 地址获取协议。")
            }
            values["ip_config"] = ipConfig
            if ipConfig == "static" { values["specific_ip"] = try Self.address(address, title: "IPv6 地址") }
            else {
                if pd, !RouterIPv6.additionalWANStatusNames(current).isEmpty {
                    let other = index == 1 ? 2 : 1
                    guard Self.enabled(current, index: other) == false,
                          current["function"]["new_module_spec"]["support_ipv6_host_ctrl"].enabled else {
                        throw RouterFailure(message: "当前双 WAN IPv6 状态不支持开启前缀授权，请先核对其他 WAN 的 IPv6 设置。")
                    }
                }
                values["pd_mode"] = pd ? "prefix" : "non_temp"
            }
            values["dns_mode"] = automaticDNS ? "dynamic" : "manual"
        }
        if mode == .fixed || !automaticDNS {
            values["pri_dns"] = try Self.address(primaryDNS, title: "主 DNS")
            let secondary = secondaryDNS.trimmingCharacters(in: .whitespacesAndNewlines)
            values["snd_dns"] = secondary.isEmpty || secondary == "::" ? "::" : try Self.address(secondary, title: "备用 DNS")
        }
        if mode == .pppoe {
            values["sharev4"] = shareIPv4 ? "1" : "0"
            if shareIPv4 {
                guard current["network"][key("wan_status")]["proto"].text == "pppoe" else {
                    throw RouterFailure(message: "当前 WAN 的 IPv4 上网方式不是 PPPoE，无法复用拨号链路。")
                }
                let credentials = current["protocol"][key("pppoe")]
                guard !credentials["username"].text.isEmpty else { throw RouterFailure(message: "未读取到 IPv4 拨号配置，请刷新后重试。") }
                values["username"] = credentials["username"].text; values["password"] = credentials["password"].text
            } else {
                guard !username.isEmpty, username.utf8.count <= 63, password.utf8.count <= 63,
                      !username.contains(where: { $0.isNewline }), !password.contains(where: { $0.isNewline }) else {
                    throw RouterFailure(message: "请输入拨号账号；账号和密码最多 63 个 UTF-8 字节，不能包含换行。")
                }
                values["username"] = username; values["password"] = password
            }
        }
        return [key("wanv6"): ["wan_type": mode.rawValue], key(mode.rawValue): values]
    }
    static func address(_ value: String, title: String, linkLocal: Bool = false) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("%"), let address = RouterIPv6Address(text),
              address.kind == .global || address.kind == .uniqueLocal || (linkLocal && address.kind == .linkLocal) else {
            throw RouterFailure(message: "\(title)须为有效的 IPv6 单播地址。")
        }
        return text
    }
    func change(original: RouterJSON) -> RouterConfigurationChange {
        .init(resource: .internet, module: "protocol", section: key("wanv6"), fields: [:],
              original: original["protocol"], requiresRouterMode: true, ipv6WAN: self)
    }
    func needsConnect(current: RouterJSON) -> Bool {
        guard mode == .pppoe else { return false }
        let config = current["protocol"][key("pppoev6")]
        return current["protocol"][key("wanv6")]["wan_type"].text != mode.rawValue ||
            config["sharev4"].text != (shareIPv4 ? "1" : "0") ||
            (!shareIPv4 && (config["username"].text != username || config["password"].text != password))
    }
    static func switchChange(data: RouterJSON, index: Int, enabled: Bool) throws -> RouterConfigurationChange {
        guard Self.enabled(data, index: index) != nil else { throw RouterFailure.incompatible }
        var fields = ["enable": enabled ? "on" : "off"]
        if index != 1 { fields["index"] = String(index) }
        return .init(resource: .internet, module: "protocol", section: "switch_ipv6", fields: fields,
                     original: data["protocol"][key("ipv6_info", index: index)], requiresRouterMode: true)
    }
}

struct RouterIPv6LAN: Sendable {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case dhcp = "dhcpsv6", slaac = "slaac", rdnss = "rdnss"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .dhcp: "DHCPv6"
            case .slaac: "SLAAC + DHCPv6 DNS"
            case .rdnss: "SLAAC + RDNSS"
            }
        }
    }
    let data: RouterJSON
    var mode: Mode? { Mode(rawValue: data["protocol"]["lanv6"]["proto"].text) }
    var unavailableReason: String? {
        guard data["protocol"]["ipv6_info"]["enable"].text == "on" else { return "请先在原厂页面开启 IPv6。" }
        guard ["pppoev6", "dhcpcv6", "dhcpv6", "staticv6"].contains(data["network"]["wanv6_status"]["proto"].text) else {
            return "当前 IPv6 上网方式不支持修改 LAN 地址分配。"
        }
        guard let mode, data["network"]["lanv6_status"]["proto"].text == mode.rawValue else {
            return "LAN 地址分配状态尚未确认，请刷新后核对。"
        }
        // Preserve the configured prefix, including :: for automatic PD. Never
        // copy the currently leased prefix into the persistent configuration.
        guard Mode.allCases.allSatisfy({
            let config = data["protocol"][$0.rawValue]
            return config["prefixlen"].text == "64" &&
                RouterIPv6LAN.validPrefix(config["prefix"].text)
        }), let lease = Int(data["protocol"]["dhcpsv6"]["lease_time"].text), (60...172800).contains(lease) else {
            return "固件未提供完整的 LAN IPv6 配置，请在原厂页面核对。"
        }
        return nil
    }
    private static func validPrefix(_ value: String) -> Bool {
        if value == "::" { return true }
        guard let address = RouterIPv6Address(value), [.global, .uniqueLocal].contains(address.kind) else { return false }
        return address.id.suffix(16) == String(repeating: "0", count: 16)
    }
    func change(mode: Mode) throws -> RouterConfigurationChange {
        if let reason = unavailableReason { throw RouterFailure(message: reason) }
        return .init(resource: .internet, module: "protocol", section: "lanv6", fields: ["proto": mode.rawValue],
                     original: data["protocol"], requiresRouterMode: true)
    }
    // Match the original firmware's atomic LAN save: select the mode and set
    // its /64 prefix together, preserving the DHCP pool and lease time.
    func payload(mode: Mode) throws -> [String: Any] {
        guard unavailableReason == nil, let current = self.mode else { throw RouterFailure.incompatible }
        return ["method": "set", "protocol": ["lanv6": ["proto": mode.rawValue],
            mode.rawValue: ["prefix": data["protocol"][current.rawValue]["prefix"].text, "prefixlen": "64"]]]
    }
}

struct RouterIPv6Firewall: Sendable {
    let data: RouterJSON
    var supported: Bool? {
        let bridge = data["network"]["wanv6_status"]["proto"].text == "bridgev6"
        let value = data["function"]["new_module_spec"][bridge ? "bridgev6_firewall_switch" : "ipv6_firewall_switch"].text
        return value == "1" ? true : value == "0" ? false : nil
    }
    var enabled: Bool? {
        switch data["firewall"]["ipv6_firewall"]["enable"].text {
        case "on": true
        case "off": false
        default: nil
        }
    }
    func change(enabled: Bool) throws -> RouterConfigurationChange {
        guard supported == true, self.enabled != nil else {
            throw RouterFailure(message: "固件未提供可修改的 IPv6 防火墙状态，请刷新后核对。")
        }
        return .init(resource: .internet, module: "firewall", section: "ipv6_firewall",
                     fields: ["enable": enabled ? "on" : "off"], original: data["firewall"]["ipv6_firewall"])
    }
}

enum RouterIPv6 {
    // The authenticated TL-XDR5480 page uses wanv6_status for WAN1 and
    // wanv6_status_2 for WAN2 when both ports are enabled. Disabled ports
    // are not queried. LAN's own addresses come from lanv6_status.
    static func additionalWANStatusNames(_ data: RouterJSON) -> [String] {
        let count = data["port_manage"]["mwan"].rows.filter { $0.1["enable"].enabled }.count
        return count > 1 ? (2...count).map { "wanv6_status_\($0)" } : []
    }

    static func interfaces(_ data: RouterJSON) -> [RouterIPv6Interface] {
        let network = data["network"]
        let others = network.object.keys.compactMap { key -> Int? in
            guard key.hasPrefix("wanv6_status_"), let number = Int(key.dropFirst("wanv6_status_".count)), number >= 2 else { return nil }
            return number
        }.sorted()
        var values: [RouterIPv6Interface] = []
        if network["wanv6_status"].exists {
            values.append(.init(id: "wanv6_status", title: others.isEmpty ? "WAN" : "WAN 1", isWAN: true, status: network["wanv6_status"]))
        }
        for number in others {
            let key = "wanv6_status_\(number)"
            values.append(.init(id: key, title: "WAN \(number)", isWAN: true, status: network[key]))
        }
        if network["lanv6_status"].exists {
            values.append(.init(id: "lanv6_status", title: "LAN", isWAN: false, status: network["lanv6_status"]))
        }
        return values
    }
}
