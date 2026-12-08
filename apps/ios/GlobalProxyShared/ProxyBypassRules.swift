import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum ProxyBypassKind: String, Codable, CaseIterable, Identifiable {
    case domain, domainSuffix, ip, cidr
    var id: Self { self }
    var title: String {
        switch self { case .domain: "域名"; case .domainSuffix: "域名及子域名"; case .ip: "IP 地址"; case .cidr: "IP 网段" }
    }
    var placeholder: String {
        switch self { case .domain, .domainSuffix: "example.com"; case .ip: "192.168.1.10 或 fd00::10"; case .cidr: "192.168.1.0/24 或 fd00::/8" }
    }
}

struct ProxyIPAddress: Equatable {
    let bytes: [UInt8]
    init?(bytes: [UInt8]) {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        self.bytes = bytes
    }
    init?(_ text: String) {
        for (family, size) in [(AF_INET, 4), (AF_INET6, 16)] {
            var value = [UInt8](repeating: 0, count: size)
            if text.withCString({ inet_pton(family, $0, &value) }) == 1 { bytes = value; return }
        }
        return nil
    }
    var text: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        bytes.withUnsafeBytes { _ = inet_ntop(bytes.count == 4 ? AF_INET : AF_INET6, $0.baseAddress!, &buffer, socklen_t(buffer.count)) }
        return String(cString: buffer)
    }
}

struct ProxyIPNetwork {
    let address: ProxyIPAddress
    let prefix: Int
    init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = ProxyIPAddress(String(parts[0])),
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let prefix = Int(parts[1]), (0...address.bytes.count * 8).contains(prefix) else { return nil }
        self.address = address; self.prefix = prefix
    }
    func contains(_ other: ProxyIPAddress) -> Bool {
        guard other.bytes.count == address.bytes.count else { return false }
        for i in address.bytes.indices {
            let bits = min(8, max(0, prefix - i * 8))
            let mask = bits == 0 ? UInt8(0) : UInt8(255 << (8 - bits) & 255)
            if address.bytes[i] & mask != other.bytes[i] & mask { return false }
        }
        return true
    }
}

struct ProxyBypassRule: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind = ProxyBypassKind.domain
    var value = ""

    static func domain(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    func validated() throws -> Self {
        var next = self
        next.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .domain, .domainSuffix:
            next.value = Self.domain(next.value)
            let labels = next.value.split(separator: ".", omittingEmptySubsequences: false)
            guard !next.value.isEmpty, next.value.utf8.count <= 253, ProxyIPAddress(next.value) == nil,
                  labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-" && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else {
                throw ProxyFailure("请填写有效域名，不包含协议、端口、路径或通配符。")
            }
        case .ip:
            guard let ip = ProxyIPAddress(next.value) else { throw ProxyFailure("请填写有效的 IPv4 或 IPv6 地址。") }
            next.value = ip.text
        case .cidr:
            guard let network = ProxyIPNetwork(next.value) else { throw ProxyFailure("请填写有效 CIDR 网段，例如 192.168.1.0/24 或 fd00::/8。") }
            next.value = network.address.text + "/" + String(network.prefix)
        }
        return next
    }
    func matches(_ host: String) -> Bool {
        let name = Self.domain(host)
        switch kind {
        case .domain: return name == value
        case .domainSuffix: return name == value || name.hasSuffix("." + value)
        case .ip: return ProxyIPAddress(host) == ProxyIPAddress(value)
        case .cidr: return ProxyIPAddress(host).map { ProxyIPNetwork(value)?.contains($0) == true } ?? false
        }
    }
}

struct ProxyBypassConfiguration: Codable, Equatable {
    var rules: [ProxyBypassRule] = []
    func validated() throws -> Self {
        guard rules.count <= 256, Set(rules.map(\.id)).count == rules.count else { throw ProxyFailure("直连规则最多 256 条，标识不能重复。") }
        var next = self; next.rules = try rules.map { try $0.validated() }; return next
    }
}

struct ProxyBypassPolicy {
    let rules: [ProxyBypassRule]
    let proxyHosts: Set<String>
    let localNetwork: Bool
    static let localNetworks = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8", "fc00::/7", "fe80::/10", "::1/128"]
        .map { ProxyIPNetwork($0)! }

    init(configuration: ProxyBypassConfiguration, proxyHosts: [String], localNetwork: Bool) {
        rules = configuration.rules; self.proxyHosts = Set(proxyHosts.map(ProxyBypassRule.domain)); self.localNetwork = localNetwork
    }
    func isDirect(_ host: String) -> Bool {
        if proxyHosts.contains(ProxyBypassRule.domain(host)) { return true }
        if rules.contains(where: { $0.matches(host) }) { return true }
        guard localNetwork, var ip = ProxyIPAddress(host) else { return false }
        if ip.bytes.count == 16, ip.bytes.prefix(12) == Array(repeating: UInt8(0), count: 10) + [255, 255] {
            ip = ProxyIPAddress(bytes: Array(ip.bytes.suffix(4)))!
        }
        return Self.localNetworks.contains { $0.contains(ip) }
    }
}
