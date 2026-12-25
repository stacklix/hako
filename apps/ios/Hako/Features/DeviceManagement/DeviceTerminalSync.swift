import Foundation

// This is Sora Web's terminal backup payload (version 1), not another sync store.
struct DeviceTerminalBackupPayload: Codable {
    var version = 1
    var connections: [Connection]
    var defaultID: UUID?
    var accountPasswords: [DeviceSSHAccountPassword]?

    private enum CodingKeys: String, CodingKey { case version, connections, defaultID, accountPasswords }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(connections, forKey: .connections)
        // Web IDs are case-sensitive strings created by crypto.randomUUID().
        try container.encode(defaultID?.uuidString.lowercased(), forKey: .defaultID)
        try container.encodeIfPresent(accountPasswords, forKey: .accountPasswords)
    }

    struct Connection: Codable {
        var id: UUID
        var name: String
        var shell: DeviceSSHConnection.Shell?
        var host: String?
        var port: Int?
        var username: String?
        var authentication: DeviceSSHAuthentication?
        var password: String?
        var fingerprint: String?
        var remember: Bool?
        var privateKeyPath: String?
        var privateKeyPassphrase: String?

        private enum CodingKeys: String, CodingKey {
            case id, name, shell, host, port, username, authentication, password, fingerprint, remember, privateKeyPath, privateKeyPassphrase
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id.uuidString.lowercased(), forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(shell, forKey: .shell)
            try c.encodeIfPresent(host, forKey: .host)
            try c.encodeIfPresent(port, forKey: .port)
            try c.encodeIfPresent(username, forKey: .username)
            try c.encodeIfPresent(authentication, forKey: .authentication)
            try c.encodeIfPresent(password, forKey: .password)
            try c.encodeIfPresent(fingerprint, forKey: .fingerprint)
            try c.encodeIfPresent(remember, forKey: .remember)
            try c.encodeIfPresent(privateKeyPath, forKey: .privateKeyPath)
            try c.encodeIfPresent(privateKeyPassphrase, forKey: .privateKeyPassphrase)
        }

        init(_ connection: DeviceSSHConnection) {
            id = connection.id; name = connection.name; shell = connection.shell
            if !connection.isPowerShell {
                let c = connection.credentials
                host = c.host; port = c.port; username = c.username; authentication = c.authentication
                password = c.password; fingerprint = c.fingerprint; remember = !c.password.isEmpty
                if c.authentication == .privateKey { privateKeyPath = c.privateKeyPath; privateKeyPassphrase = c.privateKeyPassphrase }
            }
        }
        func connection() throws -> DeviceSSHConnection {
            var value = DeviceSSHConnection(id: id, name: name, shell: shell)
            if shell == nil {
                guard let host, let port, let username, let authentication, let password, let fingerprint, let remember else {
                    throw CocoaError(.coderReadCorrupt)
                }
                value.credentials = .init(host: host, port: port, username: username,
                    password: remember ? password : "", fingerprint: fingerprint, authentication: authentication,
                    privateKeyPath: privateKeyPath ?? "~/.ssh/id_ed25519", privateKeyPassphrase: privateKeyPassphrase ?? "")
            }
            guard value.isValid else { throw CocoaError(.coderReadCorrupt) }
            return value
        }
    }

    init(_ configuration: DeviceSSHConfiguration) {
        connections = configuration.connections.map(Connection.init)
        defaultID = configuration.defaultID; accountPasswords = configuration.accountPasswords
    }
    func importing(into local: DeviceSSHConfiguration) throws -> DeviceSSHConfiguration {
        guard version == 1, connections.count <= 32, Set(connections.map(\.id)).count == connections.count,
              defaultID == nil || connections.contains(where: { $0.id == defaultID }) else { throw CocoaError(.coderReadCorrupt) }
        let incoming = try connections.map { try $0.connection() }
        var result = local
        for item in incoming {
            if let index = result.connections.firstIndex(where: { $0.id == item.id }) { result.connections[index] = item }
            else { result.connections.append(item) }
        }
        result.defaultID = defaultID ?? result.defaultID ?? incoming.first?.id
        // Account-password entries are an optional extension retained by both clients.
        for item in accountPasswords ?? [] {
            if let index = result.accountPasswords.firstIndex(where: { $0.id == item.id }) { result.accountPasswords[index] = item }
            else { result.accountPasswords.append(item) }
        }
        guard result.isValid else { throw CocoaError(.coderReadCorrupt) }
        return result
    }
}
