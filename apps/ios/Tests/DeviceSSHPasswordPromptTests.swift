import Foundation

@main struct DeviceSSHPasswordPromptTests {
    static func main() throws {
        let pin = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        let credentials = DeviceSSHCredentials(host: "pc.example.com", port: 2222, username: "alice", password: "secret", fingerprint: pin)
        let connection = DeviceSSHConnection(name: "本机 SSH", credentials: credentials)
        var detector = DeviceSSHPasswordDetector()
        precondition(detector.append(Data("\u{1b}[33m[sudo] pass".utf8)) == nil)
        let prompt = detector.append(Data("word for alice: \u{1b}[0m".utf8))!
        precondition(prompt.username == "alice" && prompt.kind == .sudo)
        let target = prompt.target(connection: connection)!
        precondition(target.connectionID == connection.id && target.host == credentials.host && target.port == 2222 && target.fingerprint == pin)
        precondition(detector.append(Data("\r\nuser@pc:~$ ".utf8)) == nil, "A completed password line must not remain actionable")
        for sample in ["New password:", "Retype new password:", "Verification code:", "OTP:", "新密码：", "验证码：", "Enter passphrase for key '/tmp/id':", "echo 'Password:'", "[sudo] password for bob:\n"] {
            detector.reset(); precondition(detector.append(Data(sample.utf8)) == nil, "Unexpected password match")
        }
        detector.reset()
        let generic = detector.append(Data("Password:".utf8))!
        precondition(generic.username == nil && generic.target(connection: connection) == nil,
                     "An ambiguous password prompt must not choose a saved account")
        let root = DeviceSSHPasswordTarget(connectionID: connection.id, host: credentials.host, port: credentials.port,
                                           username: "root", fingerprint: pin)
        var otherServer = root; otherServer.host = "other.example.com"
        var otherPort = root; otherPort.port = 22
        var otherKey = root; otherKey.fingerprint = "SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA"
        let accounts = DeviceSSHConfiguration(connections: [connection], accountPasswords: [
            .init(target: root, password: "saved-root"),
            .init(target: otherServer, password: "other-server"),
            .init(target: otherPort, password: "other-port"),
            .init(target: otherKey, password: "other-key"),
        ])
        let choices = accounts.passwordTargets(connection: connection, fingerprint: pin, prompt: generic)
        precondition(choices.contains(root) && choices.count == 2,
                     "Account picker must show only this server, port and host key, including root and the login account")
        precondition(accounts.passwordTargets(connection: connection, fingerprint: pin, prompt: prompt).map(\.username) == ["alice"])
        precondition(accounts.passwordTargets(connection: connection, fingerprint: "changed-key", prompt: generic).isEmpty,
                     "Saved passwords must not be offered after a host key change")
        var differentPort = connection; differentPort.credentials.port = 22; differentPort.credentials.authentication = .privateKey
        precondition(accounts.passwordTargets(connection: differentPort, fingerprint: pin, prompt: generic) == [otherPort],
                     "Switching ports must offer only credentials saved for that port")
        var differentConnection = connection; differentConnection.id = UUID(); differentConnection.credentials.authentication = .privateKey
        precondition(accounts.passwordTargets(connection: differentConnection, fingerprint: pin, prompt: generic).isEmpty,
                     "Saved root passwords must remain scoped to their configured connection")
        detector.reset()
        let other = detector.append(Data("backup@other.example.com's password:".utf8))!
        precondition(other.username == "backup" && other.host == "other.example.com" && other.target(connection: connection) == nil,
                     "A different host must not receive this connection's password")
        precondition(accounts.passwordTargets(connection: connection, fingerprint: pin, prompt: other).isEmpty)
        detector.reset()
        var chinese: DeviceSSHPasswordPrompt?
        for byte in Data("alice的密码：".utf8) { chinese = detector.append(Data([byte])) }
        precondition(chinese?.username == "alice", "Split UTF-8 must remain matchable")
        detector.reset()
        precondition(detector.append(Data("\u{1b}]0;Window title\u{7}[sudo] password for alice:".utf8))?.username == "alice")
        for bad in ["", "value\rwhoami", "value\nwhoami", "value\0"] {
            precondition(!DeviceSSHAccountPassword.validPassword(bad))
        }
        precondition(DeviceSSHAccountPassword.validPassword("spaces and Unicode密码"))
        var configuration = DeviceSSHConfiguration(connections: [connection], defaultID: connection.id)
        precondition(configuration.isValid)
        configuration.connections.append(connection)
        precondition(!configuration.isValid, "Connection IDs must be unique")
        let restored = try JSONDecoder().decode(DeviceSSHConfiguration.self,
            from: JSONEncoder().encode(DeviceSSHConfiguration(connections: [connection], defaultID: connection.id)))
        precondition(restored.connections.first?.credentials == credentials)
        print("PASS: split terminal password prompts, account/host matching, manual-only prompts, safe input and connection persistence")
    }
}
