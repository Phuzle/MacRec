import Foundation
import Security

/// Generic-password items in the login Keychain.
enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            let m = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "Keychain: \(m)"
        }
    }

    private static func base(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func get(service: String, account: String) throws -> Data? {
        var q = base(service, account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess else { throw Failure(status: st) }
        return out as? Data
    }

    static func set(_ data: Data, service: String, account: String) throws {
        let q = base(service, account)
        let st = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if st == errSecSuccess { return }
        guard st == errSecItemNotFound else { throw Failure(status: st) }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "MacRec upload credentials"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let st2 = SecItemAdd(add as CFDictionary, nil)
        guard st2 == errSecSuccess else { throw Failure(status: st2) }
    }

    static func delete(service: String, account: String) throws {
        let st = SecItemDelete(base(service, account) as CFDictionary)
        guard st == errSecSuccess || st == errSecItemNotFound else { throw Failure(status: st) }
    }
}
