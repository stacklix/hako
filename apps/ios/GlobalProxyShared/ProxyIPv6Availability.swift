import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(Network)
import Network
#endif

enum ProxyIPv6Availability {
    static let unavailableMessage = "当前网络没有可用的 IPv6 地址，无法连接代理。请切换到支持 IPv6 的网络后重试。"

    struct InterfaceAddress {
        let name: String
        let address: ProxyIPAddress
        let isUp: Bool
    }

    static func isUsable(_ address: ProxyIPAddress) -> Bool {
        guard address.bytes.count == 16 else { return false }
        return !["::/128", "::1/128", "fe80::/10", "ff00::/8", "::ffff:0:0/96"].contains {
            ProxyIPNetwork($0)?.contains(address) == true
        }
    }

    static func hasAddress(on interfaces: Set<String>, addresses: [InterfaceAddress]) -> Bool {
        addresses.contains { interfaces.contains($0.name) && $0.isUp && isUsable($0.address) }
    }

    static func hasAddress(on interfaces: Set<String>) throws -> Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { throw ProxyFailure("无法读取当前网络的 IPv6 地址，请重试。") }
        defer { freeifaddrs(first) }
        var next = first
        var addresses: [InterfaceAddress] = []
        while let item = next {
            defer { next = item.pointee.ifa_next }
            guard let socket = item.pointee.ifa_addr, Int(socket.pointee.sa_family) == Int(AF_INET6) else { continue }
            var value = UnsafeRawPointer(socket).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
            guard let address = ProxyIPAddress(bytes: withUnsafeBytes(of: &value, Array.init)) else { continue }
            let flags = item.pointee.ifa_flags
            addresses.append(InterfaceAddress(name: String(cString: item.pointee.ifa_name), address: address,
                isUp: flags & UInt32(IFF_UP) != 0 && flags & UInt32(IFF_LOOPBACK) == 0))
        }
        return hasAddress(on: interfaces, addresses: addresses)
    }

#if canImport(Network)
    static func hasAddress(on path: Network.NWPath) throws -> Bool {
        guard path.status == .satisfied else { return false }
        let physicalTypes: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet]
        let names = Set(path.availableInterfaces.filter {
            physicalTypes.contains($0.type) && path.usesInterfaceType($0.type)
        }.map(\.name))
        return try hasAddress(on: names)
    }

    static func currentHasAddress() async throws -> Bool {
        try Task.checkCancellation()
        let paths = AsyncStream<Network.NWPath> { continuation in
            let monitor = NWPathMonitor()
            let timeout = Task {
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    continuation.finish()
                } catch { }
            }
            monitor.pathUpdateHandler = { path in
                continuation.yield(path)
                continuation.finish()
            }
            continuation.onTermination = { _ in
                timeout.cancel()
                monitor.pathUpdateHandler = nil
                monitor.cancel()
            }
            monitor.start(queue: DispatchQueue(label: "me.stackli.hako.proxy.ipv6-check"))
        }
        for await path in paths {
            try Task.checkCancellation()
            return try hasAddress(on: path)
        }
        try Task.checkCancellation()
        throw ProxyFailure("无法读取当前网络状态，请重试。")
    }
#endif
}
