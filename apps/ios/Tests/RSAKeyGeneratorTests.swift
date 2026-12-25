import Foundation
import Security

@main
struct RSAKeyGeneratorTests {
    static func main() throws {
        precondition(RSAKeyGenerator.lengths == [2048, 3072, 4096])
        precondition((try? RSAKeyGenerator.generate(bits: 0)) == nil)
        for length in RSAKeyGenerator.lengths {
            let result = try RSAKeyGenerator.generate(bits: length)
            guard let privateKey = result.privateKey else { preconditionFailure("Missing private key") }
            precondition(result.bits == length)
            for format in RSAKeyFormat.allCases {
                let text = RSAKeyEncoding.text(privateKey, privateKey: true, format: format)
                let publicText = RSAKeyEncoding.text(result.publicKey, privateKey: false, format: format)
                let key = try RSAKeyEncoding.privatePKCS1(text)
                let pkcs1 = RSAKeyEncoding.text(key, privateKey: true, format: format)
                    .replacingOccurrences(of: " PRIVATE KEY-----", with: " RSA PRIVATE KEY-----")
                for value in [text, pkcs1] {
                    let derived = try RSAKeyGenerator.derive(from: value)
                    precondition(derived.publicKey == result.publicKey && derived.privateKey == nil)
                    precondition(derived.bits == length)
                }
                precondition((try? RSAKeyGenerator.derive(from: publicText)) == nil)
            }
            let invalid = RSAKeyEncoding.pkcs8(Data([0x30, 0x00]))
            precondition((try? RSAKeyGenerator.derive(from: invalid.base64EncodedString())) == nil)
        }
    }
}
