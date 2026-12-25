import Foundation

enum RSAKeyFormat: String, CaseIterable {
    case pem = "PEM"
    case base64 = "单行 Base64"
}

enum RSAKeyError: LocalizedError {
    case invalidPrivateKey, encrypted, generation, export

    var errorDescription: String? {
        switch self {
        case .invalidPrivateKey: "无法读取私钥，请检查是否为完整的 RSA 私钥（PKCS#8 或 PKCS#1）。"
        case .encrypted: "不支持加密私钥，请使用未加密的 RSA 私钥。"
        case .generation: "密钥生成失败，请重试。"
        case .export: "无法导出 RSA 密钥，请重试。"
        }
    }
}

/// Security exchanges PKCS#1. The text formats share one DER value per key.
enum RSAKeyEncoding {
    static let inputLimit = 32_768
    private static let version = Data([0x02, 0x01, 0x00])
    // rsaEncryption (1.2.840.113549.1.1.1) with NULL parameters.
    private static let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86,
                                         0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])

    static func pkcs8(_ pkcs1: Data) -> Data {
        field(0x30, version + algorithm + field(0x04, pkcs1))
    }

    static func spki(_ pkcs1: Data) -> Data {
        field(0x30, algorithm + field(0x03, Data([0]) + pkcs1))
    }

    static func text(_ der: Data, privateKey: Bool, format: RSAKeyFormat) -> String {
        if format == .base64 { return der.base64EncodedString() }
        let label = privateKey ? "PRIVATE KEY" : "PUBLIC KEY"
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----"
    }

    static func privatePKCS1(_ input: String) throws -> Data {
        guard input.utf8.count <= inputLimit else { throw RSAKeyError.invalidPrivateKey }
        var body = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("-----BEGIN ENCRYPTED PRIVATE KEY-----") || body.contains("Proc-Type:") {
            throw RSAKeyError.encrypted
        }
        var wrapped: Bool?
        for label in ["PRIVATE KEY", "RSA PRIVATE KEY"] {
            let begin = "-----BEGIN \(label)-----", end = "-----END \(label)-----"
            if body.hasPrefix(begin) {
                guard body.hasSuffix(end) else { throw RSAKeyError.invalidPrivateKey }
                body = String(body.dropFirst(begin.count).dropLast(end.count))
                wrapped = label == "PRIVATE KEY"
                break
            }
        }
        let base64 = body.filter { !$0.isWhitespace }
        guard let der = Data(base64Encoded: base64), der.base64EncodedString() == base64 else {
            throw RSAKeyError.invalidPrivateKey
        }
        var outer = der
        var fields = try take(0x30, from: &outer)
        guard outer.isEmpty, fields.starts(with: version) else { throw RSAKeyError.invalidPrivateKey }
        fields = fields.dropFirst(version.count)
        if fields.first == 0x02 {
            guard wrapped != true else { throw RSAKeyError.invalidPrivateKey }
            return der
        }
        guard wrapped != false, fields.starts(with: algorithm) else { throw RSAKeyError.invalidPrivateKey }
        fields = fields.dropFirst(algorithm.count)
        let key = try take(0x04, from: &fields)
        // Optional PKCS#8 attributes do not participate in key import.
        if fields.first == 0xa0 { _ = try take(0xa0, from: &fields) }
        guard fields.isEmpty, key.first == 0x30 else { throw RSAKeyError.invalidPrivateKey }
        return Data(key)
    }

    private static func field(_ tag: UInt8, _ content: Data) -> Data {
        var length = content.count
        var bytes = [UInt8]()
        repeat {
            bytes.append(UInt8(truncatingIfNeeded: length))
            length >>= 8
        } while length > 0
        if content.count >= 128 { bytes.append(0x80 | UInt8(bytes.count)) }
        return Data([tag] + bytes.reversed()) + content
    }

    // Only definite, minimally encoded lengths within the bounded input are accepted.
    private static func take(_ tag: UInt8, from data: inout Data) throws -> Data {
        guard data.count >= 2, data.removeFirst() == tag else { throw RSAKeyError.invalidPrivateKey }
        let first = data.removeFirst()
        var length = Int(first)
        if first >= 0x80 {
            let count = Int(first & 0x7f)
            guard (1...2).contains(count), data.count >= count, data.first != 0 else {
                throw RSAKeyError.invalidPrivateKey
            }
            length = data.prefix(count).reduce(0) { $0 * 256 + Int($1) }
            guard length >= 128 else { throw RSAKeyError.invalidPrivateKey }
            data = data.dropFirst(count)
        }
        guard length <= data.count else { throw RSAKeyError.invalidPrivateKey }
        let content = data.prefix(length)
        data = data.dropFirst(length)
        return content
    }
}
