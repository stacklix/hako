import Foundation

enum MihomoPrivacy {
    static func text(_ text: String, secrets: [String]) -> String {
        var result = text
        for secret in secrets.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) { result = result.replacingOccurrences(of: secret, with: "[隐藏]") }
        // Kernel log payloads can contain credentialed subscription URLs.
        result = result.replacingOccurrences(of: #"(?i)https?://[^\s<>\"']+"#, with: "[URL 已隐藏]", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?i)(bearer\s+|(?:token|secret|password)\s*[=:]\s*)[^\s,;]+"#, with: "$1[隐藏]", options: .regularExpression)
        return String(result.prefix(8192))
    }
    static func frame(_ line: String) throws -> MihomoJSON? {
        if line.isEmpty || line.hasPrefix(":") || line.hasPrefix("event:") || line.hasPrefix("id:") { return nil }
        let value = line.hasPrefix("data:") ? String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) : line
        guard let data = value.data(using: .utf8), let parsed = try? JSONDecoder().decode(MihomoJSON.self, from: data) else {
            throw MihomoFailure(message: "实时接口返回了无法识别的数据。")
        }
        return parsed
    }
}
