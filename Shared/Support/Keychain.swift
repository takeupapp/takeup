// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Security

nonisolated enum Keychain {
    static let service = "Takeup"

    static func read(_ account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        let value = String(data: data, encoding: .utf8)
        return value?.isEmpty == false ? value : nil
    }

    static func accounts() -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return (result as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String }
    }

    /// Nil or empty removes it.
    static func write(_ value: String?, for account: String) {
        let match: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(match as CFDictionary)
            if status != errSecItemNotFound { check(status, "remove") }
            return
        }
        let new: [CFString: Any] = [
            kSecValueData: Data(value.utf8),
            // Uploads carry on while the iPad is locked, as long as it was unlocked once since starting up.
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
        ]
        // Not deleted first, or one that can't be saved would take the old one with it.
        let status = SecItemUpdate(match as CFDictionary, new as CFDictionary)
        guard status == errSecItemNotFound else { return check(status, "replace") }
        check(SecItemAdd(match.merging(new) { $1 } as CFDictionary, nil), "save")
    }

    private static func check(_ status: OSStatus, _ what: String) {
        guard status != errSecSuccess else { return }
        ActivityLog.problem("settings", "Couldn't \(public: what) a password in the Keychain (\(public: status))")
    }
}
