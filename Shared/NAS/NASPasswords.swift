// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// NAS passwords where Takeup keeps them itself, which is on the iPad. Each server and user has its
/// own, as an import can still be headed to an earlier NAS.
nonisolated struct NASPasswords: Sendable {
    var read: @Sendable (_ account: String) -> String?
    /// Nil removes it.
    var write: @Sendable (_ password: String?, _ account: String) -> Void
    var accounts: @Sendable () -> [String]

    #if os(iOS)
    static let areKept = true
    static var device: NASPasswords {
        if SampleShots.isOn { return none }
        #if TEST_MODE
        // Only throwaway servers are signed in to from the sandbox, and tests mustn't use the Keychain.
        if NAS.usesSandboxFolder {
            return NASPasswords(read: { Sandbox.defaults.string(forKey: $0) }, write: { Sandbox.defaults.set($0, forKey: $1) },
                                accounts: { Array(Sandbox.defaults.dictionaryRepresentation().keys) })
        }
        #endif
        return NASPasswords(read: Keychain.read, write: Keychain.write, accounts: Keychain.accounts)
    }
    #else
    static let areKept = false
    static var device: NASPasswords { none }
    #endif

    static let none = NASPasswords(read: { _ in nil }, write: { _, _ in }, accounts: { [] })

    /// The one password kept for whatever NAS was in use, before each had its own.
    static let shared = "nas-password"

    static func account(_ settings: NASSettings) -> String {
        let settings = settings.trimmed
        return "\(shared):\(settings.user)@\(settings.server.lowercased())"
    }

    func own(_ settings: NASSettings) -> String? { read(Self.account(settings)) }

    func password(for settings: NASSettings) -> String? { own(settings) ?? read(Self.shared) }

    /// The one to try `settings` with in place of `current`, whose password stands unless another is
    /// entered: the NAS may only have a new address.
    func password(for settings: NASSettings, replacing current: NASSettings) -> String? { own(settings) ?? password(for: current) }

    func save(_ password: String?, for settings: NASSettings) { write(password, Self.account(settings)) }

    func removeAll() {
        for account in accounts() where account == Self.shared || account.hasPrefix("\(Self.shared):") { write(nil, account) }
    }

    func keep(for settings: NASSettings, replacing current: NASSettings) {
        guard own(settings) == nil, let password = password(for: current) else { return }
        save(password, for: settings)
    }

    /// Once the password of `settings` has been replaced, replaces it wherever else its user had the same
    /// one: the NAS's earlier addresses, which imports can still be headed to.
    func replace(_ old: String?, with new: String, like settings: NASSettings) {
        guard let old, old != new else { return }
        let user = "\(Self.shared):\(settings.trimmed.user)@"
        for account in accounts() where account.hasPrefix(user) && !account.dropFirst(user.count).contains("@") && read(account) == old {
            write(new, account)
        }
    }

    /// Makes the one shared password that of `settings`, the NAS in use, so no other is tried with it.
    /// `unfinished` imports have been using it too; one with the same user may be headed to that NAS's
    /// earlier address.
    func giveShared(to settings: NASSettings, unfinished: () -> [NASSettings]) {
        guard let password = read(Self.shared) else { return }
        for other in unfinished() where other.trimmed.user == settings.trimmed.user && own(other) == nil { save(password, for: other) }
        if own(settings) == nil { save(password, for: settings) }
        if own(settings) != nil { write(nil, Self.shared) }
    }
}
