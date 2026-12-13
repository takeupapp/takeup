// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

extension NASPasswords {
    /// Kept in memory alone.
    static func forTesting(shared: String? = nil) -> NASPasswords {
        final class Kept: Sendable { let passwords = Mutex<[String: String]>([:]) }
        let kept = Kept()
        if let shared { kept.passwords.withLock { $0[NASPasswords.shared] = shared } }
        return NASPasswords(
            read: { account in kept.passwords.withLock { $0[account] } },
            write: { password, account in kept.passwords.withLock { $0[account] = password } },
            accounts: { kept.passwords.withLock { Array($0.keys) } }
        )
    }
}

@MainActor
struct NASPasswordsTests {
    private func nas(_ address: String, user: String = "anna", away: String = "") -> Destination {
        var settings = NASSettings()
        settings.homeAddress = address
        settings.awayAddress = away
        settings.user = user
        settings.share = "Photos"
        return Destination(smb: settings)
    }

    private func destinations(_ destination: Destination, _ passwords: NASPasswords, unfinished: [Destination] = []) throws -> Destinations {
        let live = LiveDestination(destination, testMode: false) { _ in UnsetNAS() }
        return Destinations(live: live, defaults: try .forTesting(), passwords: passwords, unfinished: { unfinished })
    }

    private struct Passes: ConnectionCheck.Probe {
        func run(_ step: ConnectionCheck.Step) async throws -> String { "" }
        func finish() async {}
    }

    /// An import can still be headed to the first.
    @Test func eachNASKeepsItsOwnPassword() async throws {
        let passwords = NASPasswords.forTesting(shared: "firsts")
        let destinations = try destinations(nas("first.local"), passwords)
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in Passes() }
        editor.draft = nas("second.local")
        editor.password = "seconds"
        #expect(await editor.connect())

        #expect(destinations.current.smb.homeAddress == "second.local")
        #expect(passwords.password(for: nas("first.local").smb) == "firsts")
        #expect(passwords.password(for: nas("second.local").smb) == "seconds")
        #if os(iOS)
        let stores = ["first.local", "second.local"].map { NAS.makeStore(for: nas($0), testMode: false, passwords: passwords) as? SMBNAS }
        #expect(stores.map { $0?.savedPassword() } == ["firsts", "seconds"])
        #endif
    }

    /// The password saved before each NAS had its own is the one in use's, and no other's.
    @Test func thePasswordSavedBeforeIsKeptForTheNASInUse() throws {
        let passwords = NASPasswords.forTesting(shared: "secret")
        #expect(passwords.password(for: nas("nas.local").smb) == "secret")
        _ = try destinations(nas("nas.local"), passwords)
        #expect(passwords.password(for: nas("NAS.local").smb) == "secret")
        #expect(passwords.password(for: nas("earlier.local").smb) == nil)
        #expect(passwords.password(for: nas("nas.local", user: "ben").smb) == nil)
    }

    @Test func beforeSetupTheSavedPasswordIsLeftAlone() throws {
        let passwords = NASPasswords.forTesting(shared: "secret")
        _ = try destinations(Destination(), passwords)
        #expect(passwords.read(NASPasswords.shared) == "secret")
    }

    /// The same NAS at a new address, with the password field left as it is.
    @Test func aNewAddressKeepsThePassword() async throws {
        let passwords = NASPasswords.forTesting(shared: "secret")
        let destinations = try destinations(nas("nas.local"), passwords)
        let moved = nas("192.168.1.20")
        #expect(passwords.password(for: moved.smb, replacing: destinations.current.smb) == "secret")
        try destinations.apply(moved)
        #expect(passwords.password(for: moved.smb) == "secret")
        // With imports still headed to the old address.
        #expect(passwords.password(for: nas("nas.local").smb) == "secret")
    }

    @Test func theAwayAddressIsOnlyAnotherWayToTheSameNAS() throws {
        let passwords = NASPasswords.forTesting(shared: "secret")
        let destinations = try destinations(nas("nas.local"), passwords)
        try destinations.apply(nas("nas.local", away: "100.1.2.3"))
        #expect(passwords.own(destinations.current.smb) == "secret")
    }

    /// The NAS was given a new address before each had its own password.
    @Test func unfinishedImportsKeepTheSavedPassword() throws {
        let passwords = NASPasswords.forTesting(shared: "secret")
        _ = try destinations(nas("192.168.1.20"), passwords, unfinished: [nas("nas.local"), nas("other.local", user: "ben")])
        #expect(passwords.password(for: nas("nas.local").smb) == "secret")
        #expect(passwords.password(for: nas("other.local", user: "ben").smb) == nil)
    }

    @Test func aReplacedPasswordIsReplacedAtTheNASsEarlierAddresses() async throws {
        let passwords = NASPasswords.forTesting(shared: "secret")
        let destinations = try destinations(nas("nas.local"), passwords)
        try destinations.apply(nas("192.168.1.20"))
        passwords.save("secret", for: nas("nas.local", user: "ben").smb)
        passwords.save("secret", for: nas("nas.local", user: "anna@work").smb)
        passwords.save("another", for: nas("other.local").smb)

        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in Passes() }
        editor.password = "changed"
        #expect(await editor.connect())

        #expect(passwords.own(nas("192.168.1.20").smb) == "changed")
        #expect(passwords.own(nas("nas.local").smb) == "changed")
        #expect(passwords.own(nas("nas.local", user: "ben").smb) == "secret")
        #expect(passwords.own(nas("nas.local", user: "anna@work").smb) == "secret")
        #expect(passwords.own(nas("other.local").smb) == "another")
    }

    @Test func aPasswordIsPutBackWhenItsNASIsNotUsed() async throws {
        let passwords = NASPasswords.forTesting()
        let destinations = try destinations(nas("nas.local"), passwords)
        passwords.save("secret", for: destinations.current.smb)
        // An import begins during the check.
        var isImporting = false
        destinations.isImporting = { isImporting }
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in
            isImporting = true
            return Passes()
        }
        editor.draft.smb.importFolder = "Other"
        editor.password = "typo"
        #expect(await !editor.connect())
        #expect(passwords.own(destinations.current.smb) == "secret")
    }
}
