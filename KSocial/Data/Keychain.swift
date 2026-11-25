import Foundation
import Security

/**
 * The sign-in cookies of each account, in the keychain: readable only by
 * KSocial, only on this iPhone, and not included in backups.
 */
final class KeychainSecretStore: SecretStore {
    private let service = "app.ksocial.ios.sessions"

    private func baseQuery(_ account: String? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    func cookies(for accountID: String) -> [String: String]? {
        var q = baseQuery(accountID)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    func setCookies(_ cookies: [String: String], for accountID: String) {
        guard let data = try? JSONEncoder().encode(cookies) else { return }
        let q = baseQuery(accountID)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func deleteCookies(for accountID: String) {
        SecItemDelete(baseQuery(accountID) as CFDictionary)
    }

    func deleteAll() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
