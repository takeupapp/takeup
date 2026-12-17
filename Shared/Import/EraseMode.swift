// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What Takeup does with a card once its shots are imported: "After importing a card" in
/// Settings, onboarding and the import sheet. Off unless the user turns it on, as erasing deletes
/// what may be the only other copy of a shot.
nonisolated enum EraseMode: String, Codable, CaseIterable, Identifiable, Sendable {
    // In the order offered: the default, then the recommended way to erase, then the riskier one.

    /// Leaves every shot on the card.
    case never
    /// Erases each shot once all its files are verified on the destination, if the card is still
    /// in the reader then.
    case afterUpload
    /// Erases once everything is copied to this device and checked, before the upload.
    case now

    static let key = "eraseMode"
    static let `default` = EraseMode.never

    var id: Self { self }

    static func saved(in defaults: UserDefaults = Sandbox.defaults) -> EraseMode {
        defaults.string(forKey: key).flatMap(EraseMode.init(rawValue:)) ?? .default
    }

    func save(to defaults: UserDefaults = Sandbox.defaults) {
        defaults.set(rawValue, forKey: Self.key)
    }

    var title: String {
        switch self {
        case .never: "Don't Erase"
        case .afterUpload: "Erase After Upload"
        case .now: "Erase After Copying"
        }
    }
}

/// Whether the Mac ejects a card once Takeup is done with it: copied and checked, or erased with
/// nothing left on it. On unless turned off, so the card can go back in the camera without a wait.
nonisolated enum EjectOption {
    static let key = "ejectsCard"
    static let `default` = true

    static func isOn(in defaults: UserDefaults = Sandbox.defaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? `default`
    }
}
