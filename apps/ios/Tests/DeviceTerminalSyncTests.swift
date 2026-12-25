import Foundation

@main struct DeviceTerminalSyncTests {
    static func main() throws {
        let a = DeviceSSHConnection(name: "SSH", credentials: .init(username: "fixture", password: "fixture-password"))
        let b = DeviceSSHConnection(name: "PowerShell", shell: .powershell)
        let configuration = DeviceSSHConfiguration(connections: [a,b], defaultID: b.id)
        let encoded = try JSONEncoder().encode(DeviceTerminalBackupPayload(configuration))
        let object = try JSONSerialization.jsonObject(with: encoded) as! [String:Any]
        precondition(object["version"] as? Int == 1)
        let items = object["connections"] as! [[String:Any]]
        precondition(items[0]["id"] as? String == a.id.uuidString.lowercased())
        precondition(object["defaultID"] as? String == b.id.uuidString.lowercased())
        precondition(items[0]["username"] as? String == "fixture" && items[0]["credentials"] == nil)
        precondition(items[1]["shell"] as? String == "powershell" && items[1]["password"] == nil)
        let decoded = try JSONDecoder().decode(DeviceTerminalBackupPayload.self, from: encoded)
        let restored = try decoded.importing(into: .init())
        precondition(restored == configuration)
        // Literal payload emitted by existing Sora Web, with no native-only fields.
        let web = Data(#"{"version":1,"connections":[{"id":"00000000-0000-4000-8000-000000000001","name":"Web connection","host":"example.invalid","port":22,"username":"user","authentication":"password","password":"not-remembered","fingerprint":"","remember":false}],"defaultID":"00000000-0000-4000-8000-000000000001"}"#.utf8)
        let imported = try JSONDecoder().decode(DeviceTerminalBackupPayload.self,from:web).importing(into: configuration)
        precondition(imported.connections.count == 3 && imported.connections.last?.credentials.password == "")
        precondition(imported.connections.last?.isValid == true && imported.connections.last?.canConnect == false)
        var key = a; key.credentials.authentication = .privateKey
        key.credentials.password = ""; key.credentials.privateKeyPassphrase = "fixture-key-passphrase"
        let keyConfiguration = DeviceSSHConfiguration(connections:[key],defaultID:key.id)
        let keyRoundtrip = try JSONDecoder().decode(DeviceTerminalBackupPayload.self,from:JSONEncoder().encode(DeviceTerminalBackupPayload(keyConfiguration)))
        let restoredKey = try keyRoundtrip.importing(into:.init())
        precondition(restoredKey == keyConfiguration)
        var bad = decoded; bad.connections.append(bad.connections[0])
        do { _ = try bad.importing(into: configuration); preconditionFailure("duplicate IDs accepted") } catch { }
        bad = decoded; bad.version = 99
        do { _ = try bad.importing(into: configuration); preconditionFailure("unknown backup version accepted") } catch { }
        print("PASS: Sora Web/native flat backup interchange, PowerShell, private keys, missing saved passwords and import boundaries")
    }
}
