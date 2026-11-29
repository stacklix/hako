import Foundation
import Network

@main struct FRPTransportTests {
    static func main() throws {
        var config = FRPConfiguration()
        config.serverHost = "frps.example"; config.proxyName = "socks"
        config.token = "test-token"; config.secretKey = "test-secret"
        let encrypted = try FRPNetworkStream.parameters(for: config)
        precondition(encrypted.defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolTLS.Options })
        config.useTLS = false
        config.trustedCAPEM = "not a certificate"; config.tlsServerName = "unused invalid name"
        let plain = try FRPNetworkStream.parameters(for: config)
        precondition(!plain.defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolTLS.Options })
        config.useTLS = true; config.tlsServerName = "frps.example"
        config.verifyTLSCertificate = false
        let encryptionOnly = try FRPNetworkStream.parameters(for: config)
        precondition(encryptionOnly.defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolTLS.Options }, "turning verification off disabled TLS")
        config.verifyTLSCertificate = true
        do { _ = try FRPNetworkStream.parameters(for: config); preconditionFailure("Invalid CA accepted with TLS on") }
        catch is FRPFailure {}
        precondition(FRPNetworkStream.networkMessage(.posix(.ECONNREFUSED)).contains("拒绝"))
        precondition(FRPNetworkStream.networkMessage(.dns(-65554)).contains("DNS -65554"))
        precondition(FRPNetworkStream.securityMessage(-9813).contains("不受信任"))
        precondition(FRPNetworkStream.securityMessage(-9843).contains("名称"))
        precondition(FRPNetworkStream.securityMessage(-67655).contains("主题名称"))
        print("PASS: native Network.framework TLS default, explicit TCP and TLS trust configuration validation")
    }
}
