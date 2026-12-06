import Foundation
import Security

/// The App Group is also a keychain access group. Credentials stay in Keychain;
/// screenshots and receipt files never contain tokens or authentication headers.
enum HakoShareKeychain {
    private static let service = "me.stackli.hako.share"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrAccessGroup as String: HakoShareInbox.group,
         kSecAttrSynchronizable as String: false]
    }

    static func load<Value: Decodable>(_ type: Value.Type, account: String) throws -> Value? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw HakoShareError("无法读取分享凭据（\(status)），请解锁手机后重试。")
        }
        return try JSONDecoder().decode(type, from: data)
    }

    static func save<Value: Encodable>(_ value: Value, account: String) throws {
        let data = try JSONEncoder().encode(value)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw HakoShareError("无法保存分享凭据（\(status)）。") }
    }

    static func remove(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HakoShareError("无法清除分享凭据（\(status)）。") }
    }
}
