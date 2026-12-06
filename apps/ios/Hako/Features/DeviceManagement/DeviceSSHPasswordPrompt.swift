import Foundation

struct DeviceSSHPasswordPrompt: Identifiable, Equatable {
    enum Kind: Equatable { case sudo, ssh, unspecified }
    var id = UUID()
    var kind: Kind
    var username: String?
    var host: String?
    var line: String

    func target(connection: DeviceSSHConnection) -> DeviceSSHPasswordTarget? {
        let credentials = connection.credentials
        guard let username else { return nil }
        // A prompt for another host does not establish its port or host key.
        // Let the user explicitly choose that credential instead of guessing.
        if let host, host.lowercased() != credentials.host.lowercased() { return nil }
        return DeviceSSHPasswordTarget(connectionID: connection.id, host: credentials.host,
            port: credentials.port, username: username, fingerprint: credentials.fingerprint)
    }
}

// Work on a bounded byte tail so split UTF-8 and ANSI sequences are completed
// before matching. Only the current unfinished terminal line is a prompt.
struct DeviceSSHPasswordDetector {
    private var tail = Data()
    mutating func reset() { tail.removeAll(keepingCapacity: true) }

    mutating func append(_ bytes: Data) -> DeviceSSHPasswordPrompt? {
        tail.append(bytes)
        if tail.count > 16_384 { tail.removeFirst(tail.count - 16_384) }
        let text = String(decoding: tail, as: UTF8.self)
            .replacingOccurrences(of: #"\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        var line = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 10, 13: line.removeAll(keepingCapacity: true)
            case 8, 127: if !line.isEmpty { line.removeLast() }
            default: line.unicodeScalars.append(scalar)
            }
            if line.utf8.count > 4096 { line = String(line.suffix(1024)) }
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.lowercased().contains(where: { $0 == "\u{1b}" }),
              trimmed.range(of: #"(?i)(?:new|retype|confirm|passphrase|verification|one.time|otp|新密码|确认密码|验证码|密钥口令)"#,
                            options: .regularExpression) == nil else { return nil }
        if let user = capture(#"(?i)^\[sudo\]\s*password\s+for\s+([^:\r\n]{1,256})\s*:\s*$"#, trimmed) {
            return .init(kind: .sudo, username: user, host: nil, line: trimmed)
        }
        if let user = capture(#"^([^@\s:'"]{1,256})@[^'\s]+'s\s+[Pp]assword:\s*$"#, trimmed),
           let host = capture(#"^[^@\s]+@([^'\s]+)'s\s+[Pp]assword:\s*$"#, trimmed) {
            return .init(kind: .ssh, username: user, host: host, line: trimmed)
        }
        if let user = capture(#"^(.{1,256})的密码[：:]\s*$"#, trimmed) {
            return .init(kind: .sudo, username: user, host: nil, line: trimmed)
        }
        if trimmed.range(of: #"(?i)^(?:password|密码)[：:]\s*$"#, options: .regularExpression) != nil {
            return .init(kind: .unspecified, username: nil, host: nil, line: trimmed)
        }
        return nil
    }

    private func capture(_ pattern: String, _ text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let value = String(text[range]).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return value
    }
}

extension DeviceSSHConfiguration {
    func passwordTargets(connection: DeviceSSHConnection, fingerprint: String,
                         prompt: DeviceSSHPasswordPrompt) -> [DeviceSSHPasswordTarget] {
        let credentials = connection.credentials
        guard prompt.host == nil || prompt.host?.lowercased() == credentials.host.lowercased() else { return [] }
        var targets = accountPasswords.map(\.target)
        if credentials.authentication == .password, DeviceSSHAccountPassword.validPassword(credentials.password),
           credentials.fingerprint == fingerprint {
            targets.append(.init(connectionID: connection.id, host: credentials.host, port: credentials.port,
                                 username: credentials.username, fingerprint: fingerprint))
        }
        return targets.reduce(into: []) { result, target in
            guard target.connectionID == connection.id, target.host == credentials.host, target.port == credentials.port,
                  target.fingerprint == fingerprint, prompt.username == nil || target.username == prompt.username,
                  !result.contains(target) else { return }
            result.append(target)
        }
    }
}
