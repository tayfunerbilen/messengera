import Foundation
import Security

/// Small values that must survive restarts and never leave this device.
enum Keychain {
    struct Failure: Error { let status: OSStatus }

    private static func query(_ account: String, group: String?) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "era", kSecAttrAccount: account,
                                  kSecUseDataProtectionKeychain: true]
        if let group { q[kSecAttrAccessGroup] = group }
        return q
    }

    static func set(_ data: Data, for account: String, group: String? = nil) throws {
        let q = query(account, group: group)
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// Nil when there is no such item. Throws when it cannot be read, as between a restart of the iPhone and its first unlock.
    static func read(_ account: String, group: String? = nil) throws -> Data? {
        var q = query(account, group: group)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return out as? Data
    }

    static func get(_ account: String, group: String? = nil) -> Data? { try? read(account, group: group) }

    static func delete(_ account: String, group: String? = nil) {
        SecItemDelete(query(account, group: group) as CFDictionary)
    }
}
