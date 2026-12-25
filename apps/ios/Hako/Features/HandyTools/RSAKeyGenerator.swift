import Foundation
import Security

struct RSAKeyResult: Sendable {
    let bits: Int
    let publicKey: Data
    let privateKey: Data?
}

enum RSAKeyGenerator {
    static let lengths = [2048, 3072, 4096]

    static func generate(bits: Int) throws -> RSAKeyResult {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: bits
        ]
        guard lengths.contains(bits),
              let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else {
            throw RSAKeyError.generation
        }
        guard let privateData = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let publicKey = SecKeyCopyPublicKey(key) else { throw RSAKeyError.export }
        return try result(publicKey, privateData: RSAKeyEncoding.pkcs8(privateData))
    }

    static func derive(from text: String) throws -> RSAKeyResult {
        let data = try RSAKeyEncoding.privatePKCS1(text)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        guard let key = SecKeyCreateWithData(data as CFData, attributes as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(key) else { throw RSAKeyError.invalidPrivateKey }

        // Confirm that the imported private components match the public key.
        let message = Data(UUID().uuidString.utf8) as CFData
        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256
        guard let signature = SecKeyCreateSignature(key, algorithm, message, nil),
              SecKeyVerifySignature(publicKey, algorithm, message, signature, nil) else {
            throw RSAKeyError.invalidPrivateKey
        }
        return try result(publicKey, privateData: nil)
    }

    private static func result(_ key: SecKey, privateData: Data?) throws -> RSAKeyResult {
        guard let data = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              let bits = attributes[kSecAttrKeySizeInBits] as? Int else { throw RSAKeyError.export }
        return RSAKeyResult(bits: bits, publicKey: RSAKeyEncoding.spki(data), privateKey: privateData)
    }
}
