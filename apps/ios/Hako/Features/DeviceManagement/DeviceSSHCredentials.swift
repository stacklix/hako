import Foundation

enum DeviceSSHAuthentication: String, Codable, CaseIterable {
    case password, privateKey
    var title: String { self == .password ? "密码" : "设备上的 SSH 私钥" }
}

struct DeviceSSHCredentials: Codable, Equatable {
    var host = "127.0.0.1"
    var port = 22
    var username = ""
    var password = ""
    var fingerprint = ""
    var authentication = DeviceSSHAuthentication.password
    var privateKeyPath = "~/.ssh/id_ed25519"
    var privateKeyPassphrase = ""

    var isValid: Bool { valid(allowMissingPassword: false) }
    var isValidForSaving: Bool { valid(allowMissingPassword: true) }
    private func valid(allowMissingPassword: Bool) -> Bool {
        Self.validHost(host) && (1...65535).contains(port) &&
        (1...256).contains(username.utf8.count) &&
        !username.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        password.utf8.count <= 4096 && privateKeyPassphrase.utf8.count <= 4096 &&
        (authentication == .password ? (allowMissingPassword || !password.isEmpty) :
            (1...2048).contains(privateKeyPath.utf8.count) &&
            !privateKeyPath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)) &&
        (fingerprint.isEmpty || Self.validFingerprint(fingerprint))
    }

    var address: String { username + "@" + host + ":" + String(port) }
    static func validHost(_ value: String) -> Bool {
        (1...253).contains(value.utf8.count) && !value.contains(where: { $0.isWhitespace }) &&
        !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        !value.contains(where: { "/\\?#@".contains($0) })
    }

    static func validFingerprint(_ value: String) -> Bool {
        guard value.hasPrefix("SHA256:"),
              let hash = Data(base64Encoded: String(value.dropFirst(7)) + "="), hash.count == 32 else { return false }
        return value == "SHA256:" + hash.base64EncodedString().dropLast()
    }

    static func offeredFingerprint(_ message: String) -> String? {
        struct HostKey: Decodable { let type: String; let fingerprint: String }
        guard let offer = try? JSONDecoder().decode(HostKey.self, from: Data(message.utf8)),
              offer.type == "ssh_host_key", validFingerprint(offer.fingerprint) else { return nil }
        return offer.fingerprint
    }
}

struct DeviceSSHConnection: Codable, Equatable, Identifiable {
    enum Shell: String, Codable { case powershell }
    var id = UUID()
    var name = ""
    var credentials = DeviceSSHCredentials()
    var shell: Shell?
    var isPowerShell: Bool { shell == .powershell }
    var address: String { isPowerShell ? "本机 PowerShell" : credentials.address }
    var isValid: Bool { (1...80).contains(name.utf8.count) &&
        !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        (isPowerShell ? credentials == DeviceSSHCredentials() : credentials.isValidForSaving) }
    var canConnect: Bool { isValid && (isPowerShell || credentials.isValid) }
}

struct DeviceSSHPasswordTarget: Codable, Equatable, Hashable {
    let connectionID: UUID
    var host: String
    var port: Int
    var username: String
    var fingerprint: String
    var address: String { username + "@" + host + ":" + String(port) }
    var isValid: Bool { DeviceSSHCredentials.validHost(host) && (1...65535).contains(port) &&
        (1...256).contains(username.utf8.count) &&
        !username.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
}

struct DeviceSSHAccountPassword: Codable, Equatable, Identifiable {
    var id = UUID()
    var target: DeviceSSHPasswordTarget
    var password: String
    static func validPassword(_ value: String) -> Bool {
        (1...4096).contains(value.utf8.count) && !value.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
    }
}

// Coalesce character-at-a-time paste callbacks and bound queued bytes rather
// than keystroke count. Admission is atomic so a rejected paste sends no prefix.
struct DeviceSSHInputBuffer {
    static let capacity = 262_144
    private var bytes = Data()
    var count: Int { bytes.count }
    mutating func append(_ value: Data) -> Bool {
        guard value.count <= Self.capacity - bytes.count else { return false }
        bytes.append(value)
        return true
    }
    mutating func next() -> Data? {
        guard !bytes.isEmpty else { return nil }
        let chunk = Data(bytes.prefix(4096))
        bytes.removeFirst(chunk.count)
        return chunk
    }
    mutating func reset() { bytes.removeAll(keepingCapacity: false) }
}


struct DeviceSSHConfiguration: Codable, Equatable {
    var connections: [DeviceSSHConnection] = []
    var defaultID: UUID?
    var accountPasswords: [DeviceSSHAccountPassword] = []

    var isValid: Bool {
        connections.count <= 32 && Set(connections.map(\.id)).count == connections.count &&
        connections.allSatisfy(\.isValid) &&
        (defaultID == nil || connections.contains { $0.id == defaultID }) &&
        accountPasswords.count <= 128 && Set(accountPasswords.map(\.id)).count == accountPasswords.count && accountPasswords.allSatisfy {
            $0.target.isValid && DeviceSSHAccountPassword.validPassword($0.password)
        }
    }
}
