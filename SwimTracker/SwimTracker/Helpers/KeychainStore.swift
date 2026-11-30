import Foundation
import Security

/// Minimal generic-password Keychain wrapper.
struct KeychainStore {
    let service: String

    init(service: String = "com.vikramgjava.swimtracker") {
        self.service = service
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func string(for account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func set(_ value: String, for account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query = baseQuery(account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var add = query
            add.merge(attributes) { $1 }
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    func remove(_ account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Where the Anthropic API key lives. Moved from UserDefaults to the Keychain.
enum APIKeyStore {
    static let legacyDefaultsKey = "anthropicAPIKey"
    static let account = "anthropicAPIKey"

    static var keychain = KeychainStore()

    static var apiKey: String {
        get { keychain.string(for: account) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                keychain.remove(account)
            } else {
                keychain.set(trimmed, for: account)
            }
        }
    }

    static var hasKey: Bool { !apiKey.isEmpty }

    /// One-time move of a key saved by older versions in UserDefaults. The UserDefaults copy is removed only
    /// after the Keychain write succeeds. Returns true if a key was migrated.
    @discardableResult
    static func migrateFromUserDefaults(_ defaults: UserDefaults = .standard, keychain: KeychainStore = APIKeyStore.keychain) -> Bool {
        guard let legacy = defaults.string(forKey: legacyDefaultsKey) else { return false }
        let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            defaults.removeObject(forKey: legacyDefaultsKey)
            return false
        }
        if keychain.string(for: account)?.isEmpty == false {
            // Keychain already has a key; the old copy is stale.
            defaults.removeObject(forKey: legacyDefaultsKey)
            return false
        }
        guard keychain.set(trimmed, for: account) else { return false }
        defaults.removeObject(forKey: legacyDefaultsKey)
        return true
    }
}
