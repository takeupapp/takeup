// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The NAS a person's devices share, as one of them last changed it. Only the NAS is here: what
/// happens to a card, folder destinations and rejects stay on each device (see `NASSync`).
nonisolated struct SharedNAS: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    /// New with every change, so a device can tell one it has already dealt with.
    var id = UUID()
    /// `Device.name` of the device that made the change.
    var changedOn = Device.name
    /// As `Destination.shareable`; nil once sharing has been stopped on every device.
    var nas: Destination?
    /// Nil when no device that knows it has shared it: the Mac leaves asking for it to macOS.
    var password: String?

    /// The password other devices know for signing in as `settings` do.
    static func password(for settings: NASSettings) -> String? {
        guard let shared = try? SharedNASStores.current?.read(), shared.nas?.signsInLike(Destination(smb: settings)) == true else { return nil }
        return shared.password
    }

    func hasSameContents(as other: SharedNAS) -> Bool { nas == other.nas && password == other.password }

    /// e.g. "your iPad". Another device of this one's kind can't be told from this one before
    /// Takeup was deleted from it.
    var source: String { changedOn == Device.name ? "another device" : "your \(changedOn)" }
}

nonisolated extension Destination {
    /// What other devices are given of it.
    var shareable: Destination {
        var copy = trimmed
        copy.folder = nil
        copy.smb.testShare = ""
        #if TEST_MODE
        copy.smb.prefersTestFolder = false
        copy.testsVisibly = false
        #endif
        return copy
    }

    /// This with `shared` as its NAS, keeping what's this device's own.
    func adopting(_ shared: Destination) -> Destination {
        var copy = shared
        copy.folder = folder
        copy.smb.testShare = smb.testShare
        #if TEST_MODE
        copy.smb.prefersTestFolder = smb.prefersTestFolder
        copy.testsVisibly = testsVisibly
        #endif
        // The Mac shares a NAS without one, which the iPad can't do without.
        if copy.smb.user.isEmpty, NASPasswords.areKept || copy.isSameServer(as: self) { copy.smb.user = smb.user }
        return copy
    }

    /// Whether becoming `shared` would change where imports land, how they're filed or who signs
    /// in, which a device asks about first. The Mac can do without a user name, so none matches any.
    func landsElsewhere(than shared: Destination) -> Bool {
        var same = shared
        if smb.user.isEmpty || shared.smb.user.isEmpty { same.smb.user = smb.user }
        return same.needsCheck(replacing: self, testMode: false) || shared.layout != layout
    }

    /// Whether `other`'s password is this one's too.
    func signsInLike(_ other: Destination) -> Bool {
        smb.user == other.smb.user && isSameServer(as: other)
    }

    func isSameServer(as other: Destination) -> Bool {
        smb.homeAddress.lowercased() == other.smb.homeAddress.lowercased()
            && (!smb.homeAddress.isEmpty || smb.awayAddress.lowercased() == other.smb.awayAddress.lowercased())
    }
}
