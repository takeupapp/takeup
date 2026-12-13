// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// The destination as being edited in Settings. Where imports land and who signs in change only
/// through `connect`, which runs the connection check first and changes nothing if it fails;
/// the name and layout apply as soon as they change.
@Observable
final class DestinationEditor {
    let destinations: Destinations
    private let sync: NASSync?
    var draft: Destination {
        didSet { if !isConnecting, draft.trimmed != oldValue.trimmed { check.reset() } }
    }
    /// A password typed on the iPad, kept only once `connect` succeeds.
    var password = "" {
        didSet { if !isConnecting, password != oldValue { check.reset() } }
    }
    let check = ConnectionCheck()
    /// Why the last `connect` didn't apply, beyond what the checklist shows.
    private(set) var refusal: String?

    /// While `connect` tidies up the draft and the password, which the check just passed still describes.
    @ObservationIgnored private var isConnecting = false
    /// The other devices' NAS that the draft was filled in from, coming back from a folder.
    @ObservationIgnored private var offered: NASSettings?
    @ObservationIgnored private let testMode: Bool
    @ObservationIgnored private let makeProbe: (Destination, String?) -> any ConnectionCheck.Probe

    init(destinations: Destinations, sync: NASSync? = nil, testMode: Bool = Sandbox.isTestMode,
         makeProbe: @escaping (Destination, String?) -> any ConnectionCheck.Probe = { DestinationProbe($0, password: $1) }) {
        self.destinations = destinations
        self.sync = sync
        self.testMode = testMode
        self.makeProbe = makeProbe
        draft = destinations.current
    }

    /// What Connect would apply: the draft, with what's edited elsewhere (the network and Test
    /// Mode's share) as it is now rather than when the draft was begun.
    private var candidate: Destination { withCurrentNetwork(draft) }

    private func withCurrentNetwork(_ draft: Destination) -> Destination {
        var candidate = draft
        #if TEST_MODE
        candidate.testsVisibly = destinations.current.testsVisibly
        #endif
        if draft.kind != .smb {
            // Kept for switching back, less anything half typed.
            candidate.smb = destinations.current.smb
            if draft.kind == .photos { candidate.folder = destinations.current.folder }
            return candidate.trimmed
        }
        candidate.folder = destinations.current.folder
        let current = destinations.current.smb
        var network = current
        if destinations.current.kind != .smb, let offered, draft.trimmed.isSameServer(as: Destination(smb: offered)) { network = offered }
        candidate.smb.homeNetwork = network.homeNetwork
        candidate.smb.awayAddress = network.awayAddress
        candidate.smb.testShare = current.testShare
        #if TEST_MODE
        candidate.smb.prefersTestFolder = current.prefersTestFolder
        #endif
        return candidate.trimmed
    }

    /// Whether the edits wait on Connect.
    var needsConnect: Bool {
        candidate.needsCheck(replacing: destinations.current, testMode: testMode) || !typedPassword.isEmpty
    }

    private var typedPassword: String { draft.kind == .smb ? password : "" }

    /// Switches between a NAS, a folder and Photos, each called by its own name.
    func choose(_ kind: Destination.Kind) {
        guard kind != draft.kind else { return }
        offered = nil
        draft.kind = kind
        draft.name = kind == destinations.current.kind ? destinations.current.name : ""
        // Coming back from a folder or Photos, this device's own NAS may have been left behind by the others'.
        guard kind == .smb, destinations.current.kind != .smb, let sync, sync.isOn, let shared = sync.shared, let nas = shared.nas else { return }
        let own = draft
        draft = draft.adopting(nas)
        // This device may know how to reach it where the others don't.
        if nas.isSameServer(as: own) {
            if draft.smb.awayAddress.isEmpty { draft.smb.awayAddress = own.smb.awayAddress }
            if draft.smb.homeNetwork.isEmpty { draft.smb.homeNetwork = own.smb.homeNetwork }
        }
        offered = draft.smb
        #if os(iOS)
        password = shared.password ?? ""
        #endif
    }

    /// What's missing before Connect can try.
    var problem: String? { candidate.problem }

    /// Starts again from a destination changed elsewhere, such as by onboarding, unless edits to
    /// the old one are waiting. A name still being typed stays.
    func follow(_ new: Destination, replacing old: Destination) {
        // These apply without Connect, so the old ones mustn't wait with the edits to be put back.
        if draft.kind == old.kind, old.kind == new.kind {
            if draft.name == old.name { draft.name = new.name }
            if draft.layout == old.layout { draft.layout = new.layout }
        }
        guard !check.isRunning, password.isEmpty, !draft.needsCheck(replacing: old, testMode: testMode) else { return }
        let isRenaming = draft.trimmed.name != old.name && !new.needsCheck(replacing: old, testMode: testMode)
        let name = isRenaming ? draft.name : new.name
        draft = new
        draft.name = name
    }

    /// Drops edits that were never connected. A check under way finishes, and applies if it passes.
    func discard() {
        guard !check.isRunning else { return }
        draft = destinations.current
        password = ""
        refusal = nil
        check.reset()
    }

    /// Checks the draft and, if every step passes, makes it the destination and keeps the
    /// password. True when applied.
    @discardableResult
    func connect() async -> Bool {
        refusal = nil
        let draft = candidate
        if let reason = destinations.blockedReason {
            refusal = reason
            return false
        }
        if let problem = draft.problem {
            refusal = problem
            return false
        }
        isConnecting = true
        defer { isConnecting = false }
        let typed = typedPassword
        guard await check.run(makeProbe(draft, typed), for: draft.kind) else { return false }
        let checked = withCurrentNetwork(draft), passwords = destinations.passwords
        let previous = passwords.own(checked.smb)
        if !typed.isEmpty { passwords.save(typed, for: checked.smb) }
        let previousDestination = destinations.current
        do {
            try destinations.apply(checked, checked: true)
        } catch {
            if !typed.isEmpty { passwords.save(previous, for: checked.smb) }
            refusal = error.localizedDescription
            return false
        }
        if !typed.isEmpty { passwords.replace(previous, with: typed, like: checked.smb) }
        #if os(iOS)
        if !typed.isEmpty {
            // The store in use may be signed in with the old password.
            NAS.store.disconnect()
            password = ""
        }
        #endif
        if destinations.current == previousDestination { destinations.reconnect(checked: true) }
        self.draft = destinations.current
        return true
    }

    /// Applies a change that doesn't need checking, such as the name or the layout, to the
    /// destination in use and to the draft alike.
    func applyAtOnce(_ change: (inout Destination) -> Void) {
        var applied = destinations.current
        change(&applied)
        change(&draft)
        // Connect applies it with the rest when there's nothing to apply it to yet.
        guard destinations.current.isConfigured, draft.kind == destinations.current.kind else { return }
        do {
            try destinations.apply(applied)
            refusal = nil
        } catch {
            refusal = error.localizedDescription
        }
    }
}
