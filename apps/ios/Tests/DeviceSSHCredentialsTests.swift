import Foundation

@main struct DeviceSSHCredentialsTests {
    static func main() throws {
        let fingerprint = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        var credentials = DeviceSSHCredentials(username: "windows-user", password: "password")
        precondition(credentials.isValid) // First connection needs no manually entered key.
        credentials.fingerprint = fingerprint
        let saved = try JSONEncoder().encode(credentials)
        let restored = try JSONDecoder().decode(DeviceSSHCredentials.self, from: saved)
        precondition(restored.isValid && restored.fingerprint == fingerprint)
        for invalid in ["SHA256:bad", fingerprint + "=", "MD5:abcd", " "] {
            credentials.fingerprint = invalid
            precondition(!credentials.isValid)
        }
        credentials.fingerprint = ""
        credentials.username = "user\nname"
        precondition(!credentials.isValid)
        credentials.username = "user"
        credentials.password = ""
        precondition(!credentials.isValid)
        credentials.authentication = .privateKey
        credentials.privateKeyPath = "~/.ssh/id_ed25519"
        precondition(credentials.isValid)
        credentials.host = "wsl.example.com"
        credentials.port = 2222
        precondition(credentials.isValid && credentials.address == "user@wsl.example.com:2222")
        credentials.port = 65536
        precondition(!credentials.isValid)
        credentials.port = 22
        credentials.host = "bad host"
        precondition(!credentials.isValid)

        let offer = #"{"type":"ssh_host_key","fingerprint":"\#(fingerprint)"}"#
        precondition(DeviceSSHCredentials.offeredFingerprint(offer) == fingerprint)
        for invalid in ["ssh_ready", "{}", "null",
                        #"{"type":"ssh_ready","fingerprint":"\#(fingerprint)"}"#,
                        #"{"type":"ssh_host_key","fingerprint":"SHA256:bad"}"#] {
            precondition(DeviceSSHCredentials.offeredFingerprint(invalid) == nil)
        }
        var input = DeviceSSHInputBuffer()
        let command = Data("caddy fmt --overwrite /etc/caddy/Caddyfile && \\\nrc-service caddy reload".utf8)
        for byte in command { precondition(input.append(Data([byte]))) }
        precondition(input.next() == command, "Character-at-a-time paste must coalesce without a 64-frame overflow")
        let paste = Data(String(repeating: "密码🧪\n", count: 8192).utf8)
        precondition(input.append(paste))
        var received = Data()
        while let chunk = input.next() { precondition(chunk.count <= 4096); received.append(chunk) }
        precondition(received == paste, "Large UTF-8 paste must preserve every byte and its order")
        let full = Data(repeating: 65, count: DeviceSSHInputBuffer.capacity)
        precondition(input.append(full))
        precondition(!input.append(command) && input.count == full.count, "Overflow must reject the whole input without a partial command")
        input.reset()
        precondition(input.next() == nil && input.append(command), "Disconnect must clear queued input")
        print("Device SSH credentials: first connection, saved pin and malformed offers passed")
    }
}
