import Foundation

enum ProxyProtocolWire {
    static func target(_ bytes: Data) throws -> (host: String, port: UInt16, length: Int) {
        guard let length = try addressLength(bytes) else { throw ProxyFailure("代理目标地址不完整。") }
        let value = [UInt8](bytes.prefix(length))
        let host: String
        switch value[0] {
        case 1: host = ProxyIPAddress(bytes: Array(value[1..<5]))!.text
        case 4: host = ProxyIPAddress(bytes: Array(value[1..<17]))!.text
        default:
            guard let name = String(bytes: value[2..<(length - 2)], encoding: .utf8), !name.contains("\0"), !name.isEmpty else {
                throw ProxyFailure("代理目标域名无效。")
            }
            host = name
        }
        let port = UInt16(value[length - 2]) << 8 | UInt16(value[length - 1])
        return (host, port, length)
    }
    // ATYP + address + network-order port. A nil length means an incomplete frame.
    static func addressLength(_ bytes: Data) throws -> Int? {
        let bytes = [UInt8](bytes)
        guard let type = bytes.first else { return nil }
        let size: Int
        switch type {
        case 1: size = 7
        case 4: size = 19
        case 3:
            guard bytes.count >= 2 else { return nil }
            guard bytes[1] > 0 else { throw ProxyFailure("代理目标域名为空。") }
            size = Int(bytes[1]) + 4
        default: throw ProxyFailure("代理目标地址类型无效。")
        }
        return bytes.count >= size ? size : nil
    }
    static func loopbackAddress(port: UInt16) -> Data {
        Data([1, 127, 0, 0, 1, UInt8(port >> 8), UInt8(port & 255)])
    }
    static let unspecifiedAddress = Data([1, 0, 0, 0, 0, 0, 0])
    static func trojanDatagram(_ data: Data) throws -> Data {
        guard let address = try addressLength(data), data.count - address <= 65507 else { throw ProxyFailure("Trojan UDP 目标或数据长度无效。") }
        let count = data.count - address
        return Data(data.prefix(address)) + Data([UInt8(count >> 8), UInt8(count & 255), 13, 10]) + data.dropFirst(address)
    }
}

final class ProxyTrojanDatagramDecoder {
    private var buffer = Data()
    func decode(_ data: Data) throws -> [Data] {
        guard buffer.count + data.count <= 131072 else { throw ProxyFailure("Trojan UDP 接收缓冲区超限。") }
        buffer.append(data)
        var packets: [Data] = []
        while let address = try ProxyProtocolWire.addressLength(buffer) {
            guard buffer.count >= address + 4 else { break }
            let size = Int(buffer[address]) << 8 | Int(buffer[address + 1])
            guard size <= 65507, buffer[address + 2] == 13, buffer[address + 3] == 10 else { throw ProxyFailure("Trojan UDP 帧无效。") }
            guard buffer.count >= address + 4 + size else { break }
            packets.append(Data(buffer.prefix(address)) + buffer.dropFirst(address + 4).prefix(size))
            buffer = Data(buffer.dropFirst(address + 4 + size))
        }
        return packets
    }
    func finish() throws {
        guard buffer.isEmpty else { throw ProxyFailure("Trojan UDP 数据流提前结束。") }
    }
}

// Confined to the relay queue. Bounded duplicate detection across its sessions.
final class ProxySaltWindow {
    private var salts = Set<Data>()
    private var order: [Data] = []
    func insert(_ salt: Data) -> Bool {
        guard salts.insert(salt).inserted else { return false }
        order.append(salt)
        if order.count > 4096 { salts.remove(order.removeFirst()) }
        return true
    }
}
