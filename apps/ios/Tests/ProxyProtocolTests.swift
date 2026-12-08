import Foundation

@main enum ProxyProtocolTests {
    static func bytes(_ hex: String) -> Data {
        var data = Data(), position = hex.startIndex
        while position < hex.endIndex { let end = hex.index(position, offsetBy: 2); data.append(UInt8(hex[position..<end], radix: 16)!); position = end }
        return data
    }
    static func rejects(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("Invalid protocol data accepted") } catch { }
    }
    static func main() throws {
        let destination = Data([3, 11]) + Data("example.com".utf8) + Data([1, 187])
        let domainTarget = try ProxyProtocolWire.target(destination)
        precondition(domainTarget.host == "example.com" && domainTarget.port == 443 && domainTarget.length == destination.count)
        let ipv4Target = try ProxyProtocolWire.target(Data([1,192,168,1,1,0,80]))
        precondition(ipv4Target.host == "192.168.1.1" && ipv4Target.port == 80)
        let ipv6Target = try ProxyProtocolWire.target(Data([4]) + Data(ProxyIPAddress("fd00::1")!.bytes) + Data([1,187]))
        precondition(ipv6Target.host == "fd00::1" && ipv6Target.port == 443)
        rejects { _ = try ProxyProtocolWire.target(Data([3,1,0,0,80])) }
        rejects { _ = try ProxyProtocolWire.target(Data([1,192])) }
        let payload = destination + Data("wire-fixture".utf8)
        let expected: [ProxyShadowsocksCipher: String] = [
            .chacha20Poly1305: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1fad5311ae28726da3a52292d8401f02740fb983c3ce5d825d5be9428b2bc98d0005947059f4d8c7b2800b501766600c7a0615d80021b3fc1b54701fc8c7",
            .aes128GCM: "000102030405060708090a0b0c0d0e0f5c35a26d408d283ce5caa0ddddcb7b8da776ff1a7ea18456ee41050a92f7f43411061d7dc45ac55fb0ce80849dc2c38cd15234d783daf5df52830e2ac3",
            .aes256GCM: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f7ebe7cdb29788db458c784e4658dc349247ef62bba0d4b25261b49e432d754ab993166776cbf00337dc901b158235a1925c468415e3c84770e0ce9c3c3"
        ]
        for cipher in ProxyShadowsocksCipher.allCases {
            var settings = ProxyShadowsocksSettings(); settings.password = "password"; settings.cipher = cipher
            let salt = Data((0..<cipher.keySize).map(UInt8.init))
            let encoder = try ProxyShadowsocksEncoder(settings: settings, salt: salt)
            let wire = try encoder.encode(payload)
            precondition(wire == bytes(expected[cipher]!), "Independent Python cryptography fixture mismatch")
            let window = ProxySaltWindow(), decoder = ProxyShadowsocksDecoder(settings: settings, acceptSalt: window.insert)
            var output = Data()
            for byte in wire { output.append(try decoder.decode(Data([byte]))) }
            try decoder.finish(); precondition(output == payload)
            let later = Data(repeating: 0x9a, count: 65536), encodedLater = try encoder.encode(later)
            output = Data()
            for chunk in stride(from: 0, to: encodedLater.count, by: 777) {
                output.append(try decoder.decode(Data(encodedLater.dropFirst(chunk).prefix(777))))
            }
            precondition(output == later); try decoder.finish()
            rejects { _ = try ProxyShadowsocksDecoder(settings: settings, acceptSalt: window.insert).decode(wire) }
            for index in [cipher.keySize, wire.count - 1] {
                var corrupt = wire; corrupt[index] ^= 1
                rejects { _ = try ProxyShadowsocksDecoder(settings: settings, acceptSalt: { _ in true }).decode(corrupt) }
            }
            var wrong = settings; wrong.password = "incorrect"
            rejects { _ = try ProxyShadowsocksDecoder(settings: wrong, acceptSalt: { _ in true }).decode(wire) }
            let truncated = ProxyShadowsocksDecoder(settings: settings, acceptSalt: { _ in true })
            _ = try truncated.decode(Data(wire.dropLast())); rejects { try truncated.finish() }
            let datagram = try ProxyShadowsocksDatagram.encode(payload, settings: settings), replay = ProxySaltWindow()
            let plain = try ProxyShadowsocksDatagram.decode(datagram, settings: settings, acceptSalt: replay.insert)
            precondition(plain == payload)
            rejects { _ = try ProxyShadowsocksDatagram.decode(datagram, settings: settings, acceptSalt: replay.insert) }
            var corruptUDP = datagram; corruptUDP[corruptUDP.count - 1] ^= 1
            rejects { _ = try ProxyShadowsocksDatagram.decode(corruptUDP, settings: settings, acceptSalt: { _ in true }) }
            let secondDatagram = try ProxyShadowsocksDatagram.encode(payload, settings: settings)
            precondition(datagram.prefix(cipher.keySize) != secondDatagram.prefix(cipher.keySize))
        }
        let header = ProxyProtocolCrypto.trojanHeader(password: "password", command: 1, address: destination)
        precondition(header == Data("d63dc919e201d7bc4c825630d2cf25fdc93d4b2f0d46706d29038d01\r\n".utf8) + Data([1]) + destination + Data([13,10]))
        precondition(ProxyProtocolCrypto.trojanHeader(password: "password", command: 3, address: destination)[58] == 3)
        for address in [destination, ProxyProtocolWire.unspecifiedAddress, Data([4]) + Data(repeating: 0, count: 18)] {
            let addressLength = try ProxyProtocolWire.addressLength(address); precondition(addressLength == address.count)
            for count in 0..<address.count {
                let incompleteLength = try ProxyProtocolWire.addressLength(Data(address.prefix(count))); precondition(incompleteLength == nil)
            }
            let datagram = address + Data("udp-payload".utf8), wire = try ProxyProtocolWire.trojanDatagram(datagram)
            let decoder = ProxyTrojanDatagramDecoder(); var decoded: [Data] = []
            for byte in wire + wire { decoded.append(contentsOf: try decoder.decode(Data([byte]))) }
            precondition(decoded == [datagram, datagram]); try decoder.finish()
            let truncated = ProxyTrojanDatagramDecoder(); _ = try truncated.decode(Data(wire.dropLast()))
            rejects { try truncated.finish() }
            var corrupt = wire; corrupt[address.count + 2] = 0
            rejects { _ = try ProxyTrojanDatagramDecoder().decode(corrupt) }
        }
        rejects { _ = try ProxyProtocolWire.addressLength(Data([2])) }
        rejects { _ = try ProxyProtocolWire.addressLength(Data([3, 0])) }
        rejects { _ = try ProxyTrojanDatagramDecoder().decode(Data(repeating: 0, count: 131073)) }
        print("Proxy wire fixtures, three AEAD ciphers, fragmentation, authentication, replay rejection and Trojan TCP/UDP checks passed")
    }
}
