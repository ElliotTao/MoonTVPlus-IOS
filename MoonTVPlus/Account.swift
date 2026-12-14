import Foundation
import Security

struct Account: Codable {
    let server: URL
    let username: String
    var token: String
    var proxyToken: String
}

enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "MoonTVPlus",
         kSecAttrAccount as String: "current-account"]
    }

    static func load() -> Account? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    static func save(_ account: Account?) throws {
        var status: OSStatus
        if let account {
            let attributes: [String: Any] = [
                kSecValueData as String: try JSONEncoder().encode(account),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            }
        } else {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else {
            throw AppError.message("无法更新钥匙串（\(status)），请检查应用签名。")
        }
    }
}
