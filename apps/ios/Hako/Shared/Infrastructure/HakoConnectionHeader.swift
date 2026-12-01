import Foundation

struct HakoConnectionHeaderSelection: Identifiable {
    let header: HakoConnectionHeader
    let local: Bool
    var id: String { (local ? "local:" : "public:") + header.id }
}

/// Editable presentation of an existing connection header; storage remains child-owned.
struct HakoConnectionHeader: Identifiable, Equatable {
    var id = UUID().uuidString
    var name = ""
    var value = ""

    static let authenticationNames: Set<String> = ["x-app-id", "x-app-token"]
    var normalizedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    static func authenticationValue(_ name: String, in headers: [Self]) -> String {
        headers.first { $0.normalizedName == name.lowercased() }?.value ?? ""
    }

    static func settingAuthentication(_ name: String, value: String, in headers: [Self]) -> [Self] {
        let key = name.lowercased()
        guard authenticationNames.contains(key), authenticationValue(name, in: headers) != value else { return headers }
        let previous = headers.first { $0.normalizedName == key }
        var result = headers.filter { $0.normalizedName != key }
        if !value.isEmpty {
            result.append(Self(id: previous?.id ?? UUID().uuidString, name: name, value: value))
        }
        return result
    }

    func validated(among headers: [Self], reservedNames: Set<String>) throws -> Self {
        var result = self
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        guard !result.name.isEmpty, result.name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ValidationFailure(message: "请输入有效的 Header 名称。")
        }
        guard !reservedNames.contains(result.normalizedName) else {
            throw ValidationFailure(message: "此名称由连接设置管理，请使用对应字段，不能添加为自定义请求头。")
        }
        guard !headers.contains(where: { $0.id != id && $0.normalizedName == result.normalizedName }) else {
            throw ValidationFailure(message: "此 Header 名称已存在，请编辑已有请求头。")
        }
        guard !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw ValidationFailure(message: "Header 值不能包含换行或控制字符。")
        }
        return result
    }

    private struct ValidationFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
