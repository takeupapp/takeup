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
        case .never: "Leave It"
        case .afterUpload: "Erase After Upload"
        case .now: "Erase Now"
        }
    }
}
