import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
import CryptoKit
import Security
#elseif canImport(FRPOpenSSL)
// Only the Linux interoperability test harness supplies this module.
import FRPOpenSSL
#endif

enum FRPCrypto {
    static func authKey(_ secret: String, timestamp: Int64) -> String {
        let data = Data((secret + String(timestamp)).utf8)
        // FRP's wire authentication fields require the MD5 digest.
#if canImport(CommonCrypto)
        let digest = Array(Insecure.MD5.hash(data: data))
#elseif canImport(FRPOpenSSL)
        var digest = [UInt8](repeating: 0, count: 16)
        data.withUnsafeBytes { _ = frp_md5($0.baseAddress, data.count, &digest) }
#else
        let digest = [UInt8](repeating: 0, count: 16)
#endif
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    static func key(_ token: String) throws -> Data {
        let password = Array(token.utf8)
        let salt = Array("frp".utf8)
        var result = [UInt8](repeating: 0, count: 16)
#if canImport(CommonCrypto)
        let status = password.withUnsafeBytes { p in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 64, &result, 16)
        }
        guard status == kCCSuccess else { throw FRPFailure("FRP 控制密钥派生失败。") }
#elseif canImport(FRPOpenSSL)
        let status = password.withUnsafeBytes { frp_pbkdf2($0.baseAddress, password.count, &result) }
        guard status == 1 else { throw FRPFailure("FRP 控制密钥派生失败。") }
#else
        throw FRPFailure("此平台缺少 FRP 加密实现。")
#endif
        return Data(result)
    }
    static func randomIV() throws -> Data {
        var iv = [UInt8](repeating: 0, count: 16)
#if canImport(CommonCrypto)
        guard SecRandomCopyBytes(kSecRandomDefault, iv.count, &iv) == errSecSuccess else { throw FRPFailure("随机数生成失败。") }
#elseif canImport(FRPOpenSSL)
        guard frp_random(&iv, iv.count) == 1 else { throw FRPFailure("随机数生成失败。") }
#else
        throw FRPFailure("此平台缺少安全随机数。")
#endif
        return Data(iv)
    }
}

// Stateful AES-128-CFB128, no padding. Each direction carries its own random 16-byte IV once.
// Confined to the control channel actor; never reused across connections.
final class FRPCFB {
#if canImport(CommonCrypto)
    private var cryptor: CCCryptorRef?
#elseif canImport(FRPOpenSSL)
    private var cryptor: OpaquePointer?
#endif
    init(key: Data, iv: Data, encrypt: Bool) throws {
        guard key.count == 16, iv.count == 16 else { throw FRPFailure("FRP AES 参数无效。") }
#if canImport(CommonCrypto)
        let status = key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
            CCCryptorCreateWithMode(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCMode(kCCModeCFB), CCAlgorithm(kCCAlgorithmAES),
                CCPadding(ccNoPadding), v.baseAddress, k.baseAddress, key.count, nil, 0, 0, CCModeOptions(0), &cryptor)
        } }
        guard status == kCCSuccess else { throw FRPFailure("FRP AES 初始化失败。") }
#elseif canImport(FRPOpenSSL)
        cryptor = key.withUnsafeBytes { k in iv.withUnsafeBytes { frp_cfb_create(k.baseAddress, $0.baseAddress, encrypt ? 1 : 0) } }
        guard cryptor != nil else { throw FRPFailure("FRP AES 初始化失败。") }
#else
        throw FRPFailure("此平台缺少 FRP AES 实现。")
#endif
    }
    deinit {
#if canImport(CommonCrypto)
        if let cryptor { CCCryptorRelease(cryptor) }
#elseif canImport(FRPOpenSSL)
        frp_cfb_free(cryptor)
#endif
    }
    func update(_ data: Data) throws -> Data {
        var result = [UInt8](repeating: 0, count: data.count + 16)
        var written = 0
#if canImport(CommonCrypto)
        let capacity = result.count
        let status = data.withUnsafeBytes { CCCryptorUpdate(cryptor, $0.baseAddress, data.count, &result, capacity, &written) }
        guard status == kCCSuccess, written == data.count else { throw FRPFailure("FRP AES 流处理失败。") }
#elseif canImport(FRPOpenSSL)
        let count = data.withUnsafeBytes { frp_cfb_update(cryptor, $0.baseAddress, data.count, &result) }
        guard count == data.count else { throw FRPFailure("FRP AES 流处理失败。") }
        written = Int(count)
#else
        throw FRPFailure("此平台缺少 FRP AES 实现。")
#endif
        return Data(result.prefix(written))
    }
}
