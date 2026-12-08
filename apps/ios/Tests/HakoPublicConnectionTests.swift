import Foundation

@main struct HakoPublicConnectionTests {
    static func rejects(_ body: () throws -> Void) {
        do { try body(); fatalError("Expected rejection") } catch { }
    }
    static func main() throws {
        precondition(HakoPublicConnection(name: "公网直连", address: "https://pod.example:8443/base").displayLabel == "公网直连 · pod.example:8443")
        precondition(HakoPublicConnection(name: "IPv6", address: "https://[2001:db8::1]:8443").displayLabel == "IPv6 · [2001:db8::1]:8443")
        precondition(HakoPublicConnection(name: "入口", address: "https://gateway.example").displayLabel == "入口 · gateway.example")
        let storage = RouteTokenMemoryStorage()
        HakoRouteTokens.configure(storage: storage)
        let vault = HakoRouteTokens.publicConnections
        rejects { _ = try HakoRouteTokens.publicURL() }
        precondition(storage.writes == 0)
        let primary = HakoPublicConnection(id: "primary", name: " Primary ", address: "HTTPS://Gateway.Example:443/edge///")
        try vault.save(primary)
        let normalized = try primary.normalized()
        precondition(normalized.name == "Primary" && normalized.address == "https://gateway.example/edge")
        precondition(try! vault.currentURL().absoluteString == normalized.address)
        precondition(try! HakoRouteTokens.publicConnection() == normalized)
        let secondary = HakoPublicConnection(id: "secondary", name: "Backup", address: "https://backup.example")
        try vault.save(secondary)
        precondition(try! vault.snapshot().selectedID == primary.id)
        try vault.select(secondary.id)
        precondition(try! HakoRouteTokens.publicURL().absoluteString == secondary.address)
        precondition(try! vault.current().name == "Backup")
        let writes = storage.writes
        try vault.select(secondary.id)
        precondition(storage.writes == writes, "Unchanged selection must not write or trigger reconnects")
        rejects { try vault.save(.init(name: "Duplicate", address: "https://BACKUP.example:443/")) }
        rejects { try vault.select("missing") }
        rejects { try vault.remove(secondary.id) }
        for address in ["", "http://gateway.example", "file:///tmp/a", "https://u:p@gateway.example", "https://gateway.example/?token=x", "https://gateway.example/#x", "https://gateway.example/a/../b", "https://gateway.example/a/%2e%2e/b", "https://gateway.example:0", "https://gateway.example:65536"] {
            rejects { try vault.save(.init(name: "Invalid", address: address)) }
        }
        precondition(storage.writes == writes)
        let reopened = HakoPublicConnectionVault(read: { try storage.read(account: "public-connections") },
            save: { try storage.save($0, account: "public-connections", accessibility: .afterFirstUnlock) })
        precondition(try! reopened.snapshot() == vault.snapshot())
        var updated = secondary; updated.address = "https://new-backup.example/base"
        try vault.save(updated)
        precondition(try! reopened.currentURL().absoluteString == updated.address)
        updated.name = "重新命名的备用入口"
        try vault.save(updated)
        precondition(try! HakoRouteTokens.publicConnection().name == updated.name && reopened.currentURL().absoluteString == updated.address)
        let publicState = try vault.snapshot()
        try RouteTokenFixture.rotate(["router": "new-caddy-token", "custom-service": "custom-caddy-token"])
        precondition(try! vault.snapshot() == publicState, "Caddy token commits must preserve public endpoints")
        let tokenBytes = storage.items["routes"]
        try vault.select(primary.id)
        precondition(storage.items["routes"] == tokenBytes, "Switching addresses must preserve token state")
        let beforeFailure = storage.items["public-connections"]
        storage.failSave = true
        rejects { try vault.select(secondary.id) }
        storage.failSave = false
        precondition(storage.items["public-connections"] == beforeFailure)
        storage.items["public-connections"] = Data("corrupt".utf8)
        rejects { _ = try vault.snapshot() }
        rejects { try vault.save(primary) }
        precondition(storage.items["public-connections"] == Data("corrupt".utf8))
        storage.items["public-connections"] = beforeFailure
        try vault.remove(secondary.id)
        try vault.remove(primary.id)
        precondition(try! vault.snapshot().addresses.isEmpty)
        rejects { _ = try vault.currentURL() }
        print("PASS: shared public endpoint selection, normalization, persistence, invalid-state protection and Caddy token isolation")
    }
}
