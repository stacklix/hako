import Foundation
#if canImport(CryptoKit)
import CryptoKit
import CommonCrypto
import Security
#else
// Supplied only by the Linux protocol interoperability tests.
import ProxyOpenSSL
#endif

enum ProxyProtocolCrypto {
    static func random(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
#if canImport(CryptoKit)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw ProxyFailure("代理安全随机数生成失败。") }
#else
        guard proxy_random(&bytes, count) == 1 else { throw ProxyFailure("代理安全随机数生成失败。") }
#endif
        return Data(bytes)
    }

    static func digest(_ data: Data, sha224: Bool = false) -> Data {
#if canImport(CryptoKit)
        if !sha224 { return Data(Insecure.MD5.hash(data: data)) }
        var output = [UInt8](repeating: 0, count: 28)
        data.withUnsafeBytes { _ = CC_SHA224($0.baseAddress, CC_LONG(data.count), &output) }
#else
        var output = [UInt8](repeating: 0, count: sha224 ? 28 : 16)
        data.withUnsafeBytes { _ = proxy_digest($0.baseAddress, data.count, sha224 ? 1 : 0, &output) }
#endif
        return Data(output)
    }

    // EVP_BytesToKey without salt, as specified by Shadowsocks SIP004.
    static func masterKey(password: String, size: Int) -> Data {
        var result = Data(), previous = Data()
        while result.count < size {
            previous = digest(previous + Data(password.utf8)); result.append(previous)
        }
        return Data(result.prefix(size))
    }

    static func subkey(master: Data, salt: Data) throws -> Data {
#if canImport(CryptoKit)
        let key = HKDF<Insecure.SHA1>.deriveKey(inputKeyMaterial: SymmetricKey(data: master), salt: salt,
            info: Data("ss-subkey".utf8), outputByteCount: master.count)
        return key.withUnsafeBytes { Data($0) }
#else
        var result = [UInt8](repeating: 0, count: master.count)
        let status = master.withUnsafeBytes { m in salt.withUnsafeBytes { s in
            proxy_hkdf(m.baseAddress, master.count, s.baseAddress, salt.count, &result)
        } }
        guard status == 1 else { throw ProxyFailure("Shadowsocks 密钥派生失败。") }
        return Data(result)
#endif
    }

    static func crypt(_ data: Data, key: Data, nonce: Data, cipher: ProxyShadowsocksCipher, encrypt: Bool) throws -> Data {
#if canImport(CryptoKit)
        let key = SymmetricKey(data: key)
        if cipher == .chacha20Poly1305 {
            let nonce = try ChaChaPoly.Nonce(data: nonce)
            if encrypt {
                let box = try ChaChaPoly.seal(data, using: key, nonce: nonce)
                return box.ciphertext + box.tag
            }
            guard data.count >= 16 else { throw ProxyFailure("Shadowsocks 密文无效。") }
            return try ChaChaPoly.open(ChaChaPoly.SealedBox(nonce: nonce, ciphertext: data.dropLast(16), tag: data.suffix(16)), using: key)
        }
        let nonce = try AES.GCM.Nonce(data: nonce)
        if encrypt {
            let box = try AES.GCM.seal(data, using: key, nonce: nonce)
            return box.ciphertext + box.tag
        }
        guard data.count >= 16 else { throw ProxyFailure("Shadowsocks 密文无效。") }
        return try AES.GCM.open(AES.GCM.SealedBox(nonce: nonce, ciphertext: data.dropLast(16), tag: data.suffix(16)), using: key)
#else
        var result = [UInt8](repeating: 0, count: data.count + 16)
        let algorithm: Int32 = cipher == .chacha20Poly1305 ? 0 : cipher == .aes128GCM ? 1 : 2
        let count = data.withUnsafeBytes { d in key.withUnsafeBytes { k in nonce.withUnsafeBytes { n in
            proxy_aead(d.baseAddress, data.count, k.baseAddress, n.baseAddress, algorithm, encrypt ? 1 : 0, &result)
        } } }
        guard count >= 0 else { throw ProxyFailure("Shadowsocks 密文认证失败。") }
        return Data(result.prefix(Int(count)))
#endif
    }

    static func trojanHeader(password: String, command: UInt8, address: Data) -> Data {
        let hash = digest(Data(password.utf8), sha224: true).map { String(format: "%02x", $0) }.joined()
        return Data(hash.utf8) + Data([13, 10, command]) + address + Data([13, 10])
    }
}

private func incrementProxyNonce(_ nonce: inout Data) throws {
    for index in nonce.indices {
        nonce[index] &+= 1
        if nonce[index] != 0 { return }
    }
    throw ProxyFailure("Shadowsocks 会话计数已耗尽，请重新连接。")
}

final class ProxyShadowsocksEncoder {
    private let cipher: ProxyShadowsocksCipher
    private let key: Data
    private var salt: Data
    private var nonce = Data(repeating: 0, count: 12)
    init(settings: ProxyShadowsocksSettings, salt: Data? = nil) throws {
        cipher = settings.cipher
        self.salt = try salt ?? ProxyProtocolCrypto.random(cipher.keySize)
        guard self.salt.count == cipher.keySize else { throw ProxyFailure("Shadowsocks salt 长度无效。") }
        key = try ProxyProtocolCrypto.subkey(master: ProxyProtocolCrypto.masterKey(password: settings.password, size: cipher.keySize), salt: self.salt)
    }
    func encode(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var output = salt; salt.removeAll()
        var offset = 0
        while offset < data.count {
            let size = min(0x3fff, data.count - offset)
            let length = Data([UInt8(size >> 8), UInt8(size & 255)])
            output.append(try ProxyProtocolCrypto.crypt(length, key: key, nonce: nonce, cipher: cipher, encrypt: true))
            try incrementProxyNonce(&nonce)
            output.append(try ProxyProtocolCrypto.crypt(Data(data.dropFirst(offset).prefix(size)), key: key, nonce: nonce, cipher: cipher, encrypt: true))
            try incrementProxyNonce(&nonce); offset += size
        }
        return output
    }
}

final class ProxyShadowsocksDecoder {
    private let settings: ProxyShadowsocksSettings
    private let acceptSalt: (Data) -> Bool
    private var buffer = Data()
    private var key: Data?
    private var payloadLength: Int?
    private var nonce = Data(repeating: 0, count: 12)
    init(settings: ProxyShadowsocksSettings, acceptSalt: @escaping (Data) -> Bool) {
        self.settings = settings; self.acceptSalt = acceptSalt
    }
    func decode(_ data: Data) throws -> Data {
        guard buffer.count + data.count <= 131072 else { throw ProxyFailure("Shadowsocks 接收缓冲区超限。") }
        buffer.append(data)
        if key == nil {
            let size = settings.cipher.keySize
            guard buffer.count >= size else { return Data() }
            let salt = take(size)
            guard acceptSalt(salt) else { throw ProxyFailure("已拒绝重复的 Shadowsocks salt。") }
            key = try ProxyProtocolCrypto.subkey(master: ProxyProtocolCrypto.masterKey(password: settings.password, size: size), salt: salt)
        }
        var result = Data()
        while let key {
            if payloadLength == nil {
                guard buffer.count >= 18 else { break }
                let length = try ProxyProtocolCrypto.crypt(take(18), key: key, nonce: nonce, cipher: settings.cipher, encrypt: false)
                try incrementProxyNonce(&nonce)
                let size = Int(length[length.startIndex]) << 8 | Int(length[length.startIndex + 1])
                guard size <= 0x3fff else { throw ProxyFailure("Shadowsocks 数据帧长度无效。") }
                payloadLength = size
            }
            guard let size = payloadLength, buffer.count >= size + 16 else { break }
            result.append(try ProxyProtocolCrypto.crypt(take(size + 16), key: key, nonce: nonce, cipher: settings.cipher, encrypt: false))
            try incrementProxyNonce(&nonce); payloadLength = nil
        }
        return result
    }
    func finish() throws {
        guard buffer.isEmpty, payloadLength == nil else { throw ProxyFailure("Shadowsocks 数据流提前结束。") }
    }
    private func take(_ count: Int) -> Data {
        let result = Data(buffer.prefix(count)); buffer = Data(buffer.dropFirst(count)); return result
    }
}

enum ProxyShadowsocksDatagram {
    static func encode(_ data: Data, settings: ProxyShadowsocksSettings) throws -> Data {
        let salt = try ProxyProtocolCrypto.random(settings.cipher.keySize)
        let key = try ProxyProtocolCrypto.subkey(master: ProxyProtocolCrypto.masterKey(password: settings.password, size: settings.cipher.keySize), salt: salt)
        return salt + (try ProxyProtocolCrypto.crypt(data, key: key, nonce: Data(repeating: 0, count: 12), cipher: settings.cipher, encrypt: true))
    }
    static func decode(_ data: Data, settings: ProxyShadowsocksSettings, acceptSalt: (Data) -> Bool) throws -> Data {
        let size = settings.cipher.keySize
        guard data.count >= size + 16 else { throw ProxyFailure("Shadowsocks UDP 数据报无效。") }
        let salt = Data(data.prefix(size))
        let key = try ProxyProtocolCrypto.subkey(master: ProxyProtocolCrypto.masterKey(password: settings.password, size: size), salt: salt)
        let result = try ProxyProtocolCrypto.crypt(Data(data.dropFirst(size)), key: key, nonce: Data(repeating: 0, count: 12), cipher: settings.cipher, encrypt: false)
        guard acceptSalt(salt) else { throw ProxyFailure("已拒绝重复的 Shadowsocks UDP 数据报。") }
        return result
    }
}
