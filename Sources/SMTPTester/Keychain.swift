import Foundation
import Security

/// Stores SMTP account passwords as generic-password items in the user's
/// macOS Keychain, one item per server, keyed by the server's UUID.
nonisolated enum Keychain {

    private static let service = "SMTPTester"

    static func setPassword(_ password: String, for serverID: UUID) {
        guard !password.isEmpty else {
            deletePassword(for: serverID)
            return
        }
        let passwordData = Data(password.utf8)
        let query = baseQuery(for: serverID)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: passwordData] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData] = passwordData
            attributes[kSecAttrLabel] = "SMTP Tester password"
            SecItemAdd(attributes as CFDictionary, nil)
        }
    }

    static func password(for serverID: UUID) -> String? {
        var query = baseQuery(for: serverID)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func deletePassword(for serverID: UUID) {
        SecItemDelete(baseQuery(for: serverID) as CFDictionary)
    }

    private static func baseQuery(for serverID: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: serverID.uuidString,
        ]
    }
}
