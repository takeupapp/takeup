// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Where imports go: what kind of place it is, how to reach it, and how shots are arranged there.
/// Saved in Settings, and with each import, so an import's uploads finish where they were headed
/// even if Settings change meanwhile.
nonisolated struct Destination: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A share on a NAS: mounted on the Mac, spoken to over SMB from the iPad.
        case smb
        /// A folder the user chose: on a drive, on this device, or kept by a cloud service's app.
        case folder
        /// This device's Photos library, which syncs it on with iCloud Photos if that's on. Each shot
        /// is added as one asset; Takeup may only add, so it never sees what's there.
        case photos
    }

    var kind = Kind.smb
    /// What the user calls it, e.g. "Synology"; empty for its own name.
    var name = ""
    /// The share and how to reach it, for `.smb`.
    var smb = NASSettings()
    /// The folder, for `.folder`.
    var folder: FolderPlace?
    var layout = ImportLayout.standard
    #if TEST_MODE
    /// Whether Test Mode's folder here has a name that isn't hidden, for a place that doesn't take hidden ones.
    var testsVisibly: Bool {
        get { showsTestFolder ?? false }
        set { showsTestFolder = newValue ? true : nil }
    }
    /// Saved only once it's on, so that nothing of Test Mode goes with a NAS shared between devices.
    private var showsTestFolder: Bool?
    #endif

    /// Test Mode's folder where it isn't hidden. Never indexed.
    static let visibleTestFolder = "Takeup Test"

    private static let key = "destination"

    init(kind: Kind = .smb, name: String = "", smb: NASSettings = NASSettings(), folder: FolderPlace? = nil, layout: ImportLayout = .standard) {
        self.kind = kind
        self.name = name
        self.smb = smb
        self.folder = folder
        self.layout = layout
    }

    /// Missing values keep their defaults, so a destination saved before a value existed still loads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .smb
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        smb = try container.decodeIfPresent(NASSettings.self, forKey: .smb) ?? NASSettings()
        folder = try container.decodeIfPresent(FolderPlace.self, forKey: .folder)
        layout = try container.decodeIfPresent(ImportLayout.self, forKey: .layout) ?? .standard
        #if TEST_MODE
        showsTestFolder = try container.decodeIfPresent(Bool.self, forKey: .showsTestFolder)
        #endif
    }

    /// Where imported shots go, relative to the store's root.
    var importFolder: String {
        switch kind {
        case .smb: smb.importFolder
        case .folder, .photos: ""
        }
    }

    /// e.g. `Camera/2026/11`.
    func importFolder(for date: Date, calendar: Calendar = .filing) -> String {
        let subfolder = layout.subfolder(for: date, calendar: calendar)
        return NASPath.join(importFolder, subfolder)
    }

    /// Names the place files land, however it's reached: the server, share and import folder,
    /// but not the away address, user or home Wi-Fi. The NAS index, the sample cache and each
    /// import's uploads go by it, so nothing found at one destination is taken for another's.
    func key(testMode: Bool) -> String {
        #if TEST_MODE
        if testMode { return "\(placeKey(testMode: true))/\(testFolder)" }
        #endif
        return placeKey(testMode: testMode)
    }

    private func placeKey(testMode: Bool) -> String {
        switch kind {
        case .smb:
            let settings = smb.trimmed
            return "smb://\(settings.server)/\(settings.share(testMode: testMode))/\(settings.importFolder)".lowercased()
        case .folder:
            return folder?.key ?? "folder://"
        case .photos:
            return "photos://"
        }
    }

    var trimmed: Destination {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.smb = smb.trimmed
        return copy
    }

    /// Where imports land, for a summary, e.g. `Photos/Imports`.
    var place: String {
        switch kind {
        case .smb: [smb.share, smb.importFolder].filter { !$0.isEmpty }.joined(separator: "/")
        case .folder: folder?.place ?? ""
        case .photos: ""
        }
    }

    /// Whether imports can go anywhere: false on a fresh install, until onboarding sets it up.
    var isConfigured: Bool { problem == nil }

    /// Whether becoming this from `other` changes where imports land or who signs in for them,
    /// which Settings only does once a connection check passes, so a typo can't become the
    /// destination. Other changes, such as the away address or the layout, apply as made.
    func needsCheck(replacing other: Destination, testMode: Bool) -> Bool {
        guard kind == other.kind, key(testMode: testMode) == other.key(testMode: testMode) else { return true }
        return switch kind {
        case .smb: smb.trimmed.user != other.smb.trimmed.user
        // The same folder chosen again, as when the way back to it was lost.
        case .folder: folder != other.folder
        // Only access to Photos is checked, which nothing here changes.
        case .photos: false
        }
    }

    /// What's missing for imports to go anywhere, or nil.
    var problem: String? {
        switch kind {
        case .smb:
            let settings = smb.trimmed
            if settings.homeAddress.isEmpty && settings.awayAddress.isEmpty { return "Enter the NAS's address." }
            if settings.share.isEmpty { return "Enter the name of the share on the NAS." }
            return nil
        case .folder:
            return folder == nil ? "Choose a folder." : nil
        case .photos:
            return nil
        }
    }

    /// Settings saved before destinations existed are NAS settings alone, under their own key.
    static func saved(in defaults: UserDefaults = Sandbox.defaults) -> Destination {
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode(Destination.self, from: data) {
            return saved
        }
        return Destination(smb: NASSettings.saved(in: defaults))
    }

    func save(to defaults: UserDefaults = Sandbox.defaults) {
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// Leaves none set up. What Test Mode uses is kept, as resetting Takeup isn't about that.
    static func reset(in defaults: UserDefaults = Sandbox.defaults) {
        var fresh = Destination()
        #if TEST_MODE
        let old = saved(in: defaults)
        fresh.smb.testShare = old.smb.testShare
        fresh.smb.prefersTestFolder = old.smb.prefersTestFolder
        fresh.testsVisibly = old.testsVisibly
        #endif
        defaults.removeObject(forKey: NASSettings.key)
        fresh.save(to: defaults)
    }
}

/// The destination in use, as Settings show and change it. A change takes effect at once: the
/// next index refresh, check and import use it. Imports already copied keep the destination they
/// were made for (`ImportRecord.destination`).
@Observable
final class Destinations {
    enum Refusal: LocalizedError, Equatable {
        /// A card is being copied or decided on, which relies on the destination it was planned for.
        case importInProgress
        case incomplete(String)
        /// Without a home address, the away address is what an import's destination goes by.
        case onlyAddress

        var errorDescription: String? {
            switch self {
            case .importInProgress: "You can change the destination when this import finishes."
            case .incomplete(let problem): problem
            case .onlyAddress: "This is the NAS's only address. To change it, enter the new one as the server in Destination."
            }
        }
    }

    private(set) var current: Destination

    /// Whether a card is being imported now, when the destination mustn't change.
    @ObservationIgnored var isImporting: () -> Bool = { false }
    /// The card open now, which the destination mustn't be on.
    @ObservationIgnored var openCard: () -> URL? = { nil }
    /// Called after the destination changes, or turns out to be reachable after all.
    @ObservationIgnored var onChange: (Destination) -> Void = { _ in }
    /// During `onChange`, whether the password kept here has just passed the check, which makes it the
    /// right one whatever other devices have.
    @ObservationIgnored private(set) var passwordIsChecked = false

    @ObservationIgnored private let live: LiveDestination
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let passwords: NASPasswords

    init(live: LiveDestination = NAS.live, defaults: UserDefaults = Sandbox.defaults, passwords: NASPasswords = .device,
         unfinished: () -> [Destination] = { ImportRecord.all().filter { $0.hasStaged || $0.pendingErase != nil }.compactMap(\.destination) }) {
        self.live = live
        self.defaults = defaults
        self.passwords = passwords
        current = live.current.destination
        // With a folder in use, this is the NAS that was before it.
        if Destination(smb: current.smb).isConfigured {
            passwords.giveShared(to: current.smb) { unfinished().filter { $0.kind == .smb }.map(\.smb) }
        }
    }

    /// Why the destination can't be changed now; nil when it can.
    var blockedReason: String? { isImporting() ? Refusal.importInProgress.errorDescription : nil }

    var isChangeBlocked: Bool { blockedReason != nil }

    /// Whether onboarding should show: nothing is set up, and this isn't the sandbox, whose
    /// folder stands in for any NAS.
    var needsSetup: Bool { !current.isConfigured && (!NAS.usesSandboxFolder || Sandbox.showsSetup && !SampleShots.isOn) }

    /// Makes `destination` the one in use and saves it, unless a card is being imported or it's
    /// incomplete. Applying the one in use does nothing. `checked` when it has passed the check.
    func apply(_ destination: Destination, checked: Bool = false) throws(Refusal) {
        let destination = destination.trimmed
        guard destination != current else { return }
        if isImporting() { throw .importInProgress }
        if let problem = destination.problem { throw .incomplete(problem) }
        // The one in use was looked at when it was chosen, and its drive may take a while to answer.
        if let place = destination.folder, destination.kind == .folder, place != current.folder || current.kind != .folder, let url = FolderAccess.open(place),
           let refusal = FolderPlace.refusal(for: url, card: openCard()) {
            throw .incomplete(refusal.localizedDescription)
        }
        if destination.kind == .smb { passwords.keep(for: destination.smb, replacing: current.smb) }
        destination.save(to: defaults)
        live.set(destination)
        current = destination
        ActivityLog.note("settings", "Imports now go to \(live.current.key)")
        announce(checked: checked)
    }

    /// Applies how the NAS in use is reached, which needs no check as it doesn't change where imports land.
    func applyNetwork(of settings: NASSettings) throws(Refusal) {
        var destination = current
        destination.smb.homeNetwork = settings.homeNetwork
        destination.smb.awayAddress = settings.awayAddress
        if destination.needsCheck(replacing: current, testMode: false) { throw .onlyAddress }
        try apply(destination)
    }

    /// Has the app try the destination in use again, after a check or a new password that left it as it was.
    func reconnect(checked: Bool = false) {
        live.current.store.disconnect()
        announce(checked: checked)
    }

    private func announce(checked: Bool) {
        passwordIsChecked = checked
        defer { passwordIsChecked = false }
        onChange(current)
    }
}
