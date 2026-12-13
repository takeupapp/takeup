// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Security

/// Where the shared NAS is kept for a person's other devices.
nonisolated protocol SharedNASStore: Sendable {
    /// Nil when there is none. Throws when that can't be told, which mustn't pass for there being none.
    func read() throws -> SharedNAS?
    func write(_ shared: SharedNAS) throws
}

nonisolated enum SharedNASError: Error, Equatable {
    /// This build isn't signed to use iCloud Keychain.
    case unavailable
    case keychain(OSStatus)
    /// Written by a later version of Takeup.
    case newerVersion
}

nonisolated enum SharedNASStores {
    /// Nil where nothing may be shared: sample shots and Test Mode must never reach other devices.
    static var current: (any SharedNASStore)? {
        if SampleShots.isOn { return nil }
        #if TEST_MODE
        if let root = Sandbox.launchRoot {
            return Sandbox.launchedInTestMode ? nil : SharedNASFile(url: root.appending(path: "shared-nas.json"))
        }
        #endif
        return ICloudKeychainStore()
    }

    static func decode(_ data: Data) throws -> SharedNAS {
        struct Version: Decodable { var version: Int }
        guard try JSONDecoder().decode(Version.self, from: data).version <= SharedNAS.currentVersion else { throw SharedNASError.newerVersion }
        return try JSONDecoder().decode(SharedNAS.self, from: data)
    }
}

/// One item in iCloud Keychain, addresses and all, as it's end-to-end encrypted. With iCloud
/// Keychain off, the item stays on this device. Both apps keep it in the access group named after
/// their bundle ID, which the Mac app needs an entitlement for.
nonisolated struct ICloudKeychainStore: SharedNASStore {
    private var match: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "Takeup Shared NAS",
            kSecAttrAccount: "nas",
            kSecAttrSynchronizable: true,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    func read() throws -> SharedNAS? {
        var query = match
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { return nil }
        return try SharedNASStores.decode(data)
    }

    func write(_ shared: SharedNAS) throws {
        let value: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(shared)]
        let status = SecItemUpdate(match as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        var item = match.merging(value) { $1 }
        item[kSecAttrLabel] = "Takeup NAS"
        // Uploads carry on while the device is locked, as long as it was unlocked once since starting up.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    private func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecMissingEntitlement: throw SharedNASError.unavailable
        default: throw SharedNASError.keychain(status)
        }
    }
}

#if TEST_MODE
/// Stands in for iCloud Keychain in the sandbox, where editing the file stands in for another device.
nonisolated struct SharedNASFile: SharedNASStore {
    let url: URL

    func read() throws -> SharedNAS? {
        guard url.fileExists else { return nil }
        return try SharedNASStores.decode(Data(contentsOf: url))
    }

    func write(_ shared: SharedNAS) throws {
        try JSONEncoder().encode(shared).write(to: url, options: .atomic)
    }
}
#endif
