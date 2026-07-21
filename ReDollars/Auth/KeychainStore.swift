import Foundation
import Security

/// 极简 Keychain 读写。只服务于 rymk-auth 的 JWT —— 别的东西不要往这里塞。
///
/// ⚠️ `kSecAttrAccessibleAfterFirstUnlock`：JWT 需要在**后台**可读
///（推送注册、后台刷新都可能在锁屏状态下发起）。
/// 用默认的 `WhenUnlocked` 会让锁屏期间的读取直接失败。
enum KeychainStore {

    private static let service = "mk.ry.redollars"

    static func save(_ value: String, account: String) {
        guard let data = value.data(using: .utf8) else { return }

        // 先删后写 —— `SecItemAdd` 遇到同 key 会返回 errSecDuplicateItem，
        // 用 update 分支要多写一段，删了重加更短且等价。
        delete(account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }

        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
