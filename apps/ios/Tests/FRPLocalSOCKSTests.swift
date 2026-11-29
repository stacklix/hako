import Foundation

@main struct FRPLocalSOCKSTests {
    static func main() async throws {
        for mode in ["none", "password", "wrong", "method-denied", "cancel"] {
            var configuration = FRPConfiguration()
            if mode != "none" { configuration.socksUsername = "host-user"; configuration.socksPassword = "host-secret" }
            let config = configuration
            let (client, server) = FRPDuplexStream.pair()
            let timing = FRPConnectionTimings(multiplexed: true, observer: { _ in })
            let accept = Task { try await FRPSOCKS.acceptLocal(server, configuration: config, timing: timing) }
            if mode == "cancel" {
                accept.cancel()
                do { try await accept.value; preconditionFailure() } catch {}
            } else {
                let method: UInt8 = mode == "none" || mode == "method-denied" ? 0 : 2
                try await client.write(Data([5,1,method]))
                let selection = try await client.readExactly(2)
                if mode == "method-denied" {
                    precondition(selection == Data([5,255]))
                    do { try await accept.value; preconditionFailure() } catch {}
                } else {
                    precondition(selection == Data([5,method]))
                    if method == 2 {
                        let username = Data(config.socksUsername.utf8)
                        let password = Data((mode == "wrong" ? "wrong-secret" : config.socksPassword).utf8)
                        // Fragment every byte to verify length parsing, not packet boundaries.
                        for byte in Data([1, UInt8(username.count)]) + username + Data([UInt8(password.count)]) + password {
                            try await client.write(Data([byte]))
                        }
                        let response = try await client.readExactly(2)
                        precondition(response == Data([1,mode == "wrong" ? 1 : 0]))
                    }
                    if mode == "wrong" { do { try await accept.value; preconditionFailure() } catch {} }
                    else { try await accept.value }
                }
            }
            server.cancel(); client.cancel()
        }
        print("PASS: local SOCKS5 no-auth/password, fragmented RFC1929, wrong credentials/method rejection, cancellation; no target dispatched by handshake")
    }
}
