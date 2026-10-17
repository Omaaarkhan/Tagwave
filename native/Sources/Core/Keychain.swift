import Foundation
import Security

/// Stores small secrets (the Discogs token) as generic passwords in the login Keychain.
enum Keychain {
    static let discogsService = "\(appName) Discogs token"
    static let discogsAccount = "discogs"

    static func read(service: String = discogsService, account: String = discogsAccount) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String, service: String = discogsService, account: String = discogsAccount) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if value.isEmpty {
            return SecItemDelete(base as CFDictionary) == errSecSuccess
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}

/// UserDefaults keys and defaults shared by the model and the Settings window.
enum Prefs {
    static let recursive = "recursive"
    static let renamePattern = "renamePattern"
    static let filenamePattern = "filenamePattern"
    static let tagToTagFormat = "tagToTagFormat"
    static let organizePattern = "organizePattern"

    static let defaultRenamePattern = "$num(%track%,2) %title%"
    static let defaultFilenamePattern = "%artist% - %title%"
    static let defaultTagToTagFormat = "%artist% - %album%"

    static func string(_ key: String, default value: String) -> String {
        let stored = UserDefaults.standard.string(forKey: key) ?? ""
        return stored.isEmpty ? value : stored
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            recursive: true,
            renamePattern: defaultRenamePattern,
            filenamePattern: defaultFilenamePattern,
            tagToTagFormat: defaultTagToTagFormat
        ])
    }
}
