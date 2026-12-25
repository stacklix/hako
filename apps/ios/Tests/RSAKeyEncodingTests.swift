import Foundation

@main
struct RSAKeyEncodingTests {
    static func main() throws {
        // Synthetic content for DER length boundaries. Never store private key fixtures.
        for count in [0, 100, 127, 128, 255, 256, 1192, 2349] {
            let payload = Data([0x30, 0x03, 0x02, 0x01, 0x00]) + Data(repeating: 0x42, count: count)
            let der = RSAKeyEncoding.pkcs8(payload)
            let pem = RSAKeyEncoding.text(der, privateKey: true, format: .pem)
            let lines = pem.components(separatedBy: "\n")
            precondition(lines.first == "-----BEGIN PRIVATE KEY-----" && lines.last == "-----END PRIVATE KEY-----")
            let body = lines.dropFirst().dropLast()
            precondition(body.dropLast().allSatisfy { $0.count == 64 })
            precondition((1...64).contains(body.last!.count))
            let single = RSAKeyEncoding.text(der, privateKey: true, format: .base64)
            precondition(single == body.joined())
            for input in [single, pem, pem.replacingOccurrences(of: "\n", with: "\r\n")] {
                let decoded = try RSAKeyEncoding.privatePKCS1(input)
                precondition(decoded == payload)
            }
            for broken in [der.dropLast(), der + Data([0]), Data(der.dropFirst())] {
                expectRejection(broken.base64EncodedString())
            }
        }
        let publicDER = RSAKeyEncoding.spki(Data([0x30, 0]))
        precondition(publicDER.base64EncodedString() == "MBQwDQYJKoZIhvcNAQEBBQADAwAwAA==")
        expectRejection(RSAKeyEncoding.text(publicDER, privateKey: false, format: .pem))
        expectRejection(publicDER.base64EncodedString())
        for text in ["", "bad!", "MIAAAA==", "MIIAAQ==", "MIIB", "MIH/", "MAA=",
                     "-----BEGIN PRIVATE KEY-----\nMAA=\n-----END RSA PRIVATE KEY-----",
                     String(repeating: "A", count: RSAKeyEncoding.inputLimit + 1)] {
            expectRejection(text)
        }
        do {
            _ = try RSAKeyEncoding.privatePKCS1("-----BEGIN ENCRYPTED PRIVATE KEY-----")
            preconditionFailure("Encrypted keys must not be accepted")
        } catch RSAKeyError.encrypted {}
    }

    static func expectRejection(_ value: String) {
        precondition((try? RSAKeyEncoding.privatePKCS1(value)) == nil)
    }
}
