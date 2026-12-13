// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// Keeps this device's NAS the same as the person's other devices', as "Same on all my devices" in
/// Settings. Changes made here are shared. Of those made elsewhere, ones that leave imports landing
/// where they do are taken as they come; any other waits as `offer` until the user says so.
///
/// What isn't shared can't be changed from elsewhere, which is why erasing and rejects aren't: no
/// other device can cause a card to be erased.
@Observable
final class NASSync {
    let destinations: Destinations
    /// What the devices share now, whether or not this one goes by it.
    private(set) var shared: SharedNAS?
    /// False where this build can't share, when Settings leaves the switch out.
    private(set) var isAvailable = false
    /// Whether this device goes by the shared NAS.
    private(set) var isOn: Bool {
        didSet { defaults.set(isOn, forKey: Self.onKey) }
    }
    /// The last change this device took or made; nil until it first has the same NAS.
    private(set) var seen: UUID? {
        didSet { defaults.set(seen?.uuidString, forKey: Self.seenKey) }
    }
    /// The change put off with Not Now, until Takeup is next opened.
    private var putOff: UUID?

    private static let onKey = "sharesNAS"
    private static let seenKey = "sharedNASSeen"

    @ObservationIgnored private let store: (any SharedNASStore)?
    @ObservationIgnored private let defaults: UserDefaults
    /// The last problem logged, so one that lasts isn't logged at every refresh.
    @ObservationIgnored private var loggedProblem: String?
    /// Counts each time what's shared is read or written here, so what was read before then is known to be old.
    @ObservationIgnored private var exchanges = 0

    init(destinations: Destinations, store: (any SharedNASStore)? = SharedNASStores.current, defaults: UserDefaults = Sandbox.defaults) {
        self.destinations = destinations
        self.store = store
        self.defaults = defaults
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
        seen = defaults.string(forKey: Self.seenKey).flatMap(UUID.init(uuidString:))
    }

    /// Has this device start as a new one does, offered the shared NAS. What's shared stays.
    static func reset(in defaults: UserDefaults = Sandbox.defaults) {
        defaults.removeObject(forKey: onKey)
        defaults.removeObject(forKey: seenKey)
    }

    private var current: Destination { destinations.current }
    private var passwords: NASPasswords { destinations.passwords }
    private var usesNAS: Bool { current.kind == .smb && current.isConfigured }

    /// A change from another device that this one would have to ask about.
    var offer: SharedNAS? {
        guard isOn, usesNAS, let shared, shared.id != seen, let nas = shared.nas, current.landsElsewhere(than: nas) else { return nil }
        return shared
    }

    /// The offer to bring up now: not one put off, nor while a card is being imported.
    var prompt: SharedNAS? {
        guard let offer, offer.id != putOff, !destinations.isChangeBlocked else { return nil }
        return offer
    }

    // MARK: Keeping up

    /// Looks for changes every so often, as iCloud Keychain doesn't say when one arrives. Runs
    /// until cancelled.
    func watch(every interval: Duration = .seconds(30)) async {
        while !Task.isCancelled {
            if let store {
                let before = exchanges
                let found = await Self.read(store)
                if exchanges == before { refresh(with: found) }
            }
            try? await Task.sleep(for: interval)
        }
    }

    /// Off the main actor, as the Keychain is asked in another process.
    @concurrent
    private static func read(_ store: any SharedNASStore) async -> Result<SharedNAS?, any Error> {
        Result { try store.read() }
    }

    /// Takes in what changed elsewhere and shares what changed here. `edited` when the destination
    /// has just been changed here.
    func refresh(edited: Bool = false) {
        guard let store else { return }
        refresh(edited: edited, with: Result { try store.read() })
    }

    private func refresh(edited: Bool = false, with found: Result<SharedNAS?, any Error>) {
        guard take(found) else { return }
        // For a device with a NAS that isn't in use now, too. One set up since starts sharing afresh.
        if isOn, let shared, shared.nas == nil, shared.id != seen, seen != nil || !edited, Destination(smb: current.smb).isConfigured {
            isOn = false
            ActivityLog.note("settings", "Sharing the NAS was stopped on \(shared.source)")
        }
        // Coming back from a folder or Photos, this device compares its NAS afresh.
        if current.kind != .smb, seen != nil { seen = nil }
        guard isOn, usesNAS, !destinations.isChangeBlocked else { return }
        guard let shared else {
            // Once there was one, it's more likely that iCloud is signed out than that it's gone.
            if seen == nil || edited { share() }
            return
        }
        guard let nas = shared.nas else { return share() }
        if shared.id == seen {
            if !contents().hasSameContents(as: shared) { share() }
        } else if !current.landsElsewhere(than: nas) {
            takeQuietly(shared, nas)
        }
    }

    /// False when nothing can be told of it.
    private func take(_ found: Result<SharedNAS?, any Error>) -> Bool {
        exchanges += 1
        do {
            let found = try found.get()
            if found != shared { shared = found }
            if !isAvailable { isAvailable = true }
            loggedProblem = nil
            return true
        } catch {
            if error as? SharedNASError == .unavailable, isAvailable { isAvailable = false }
            log("Couldn't read the shared NAS: \(error)")
            return false
        }
    }

    private func log(_ problem: LogMessage) {
        guard problem.full != loggedProblem else { return }
        loggedProblem = problem.full
        ActivityLog.note("settings", problem)
    }

    /// This device's NAS as the others would get it, with a password only others know kept as long
    /// as it's for the same server and user.
    private func contents() -> SharedNAS {
        let nas = current.shareable
        let known = shared.flatMap { shared in shared.nas.flatMap { $0.signsInLike(nas) ? shared.password : nil } }
        return SharedNAS(nas: nas, password: passwords.password(for: current.smb) ?? known)
    }

    private func share() {
        write(contents())
        if let shared, shared.id == seen { ActivityLog.note("settings", "Shared the NAS with other devices: \(current.summary)") }
    }

    @discardableResult
    private func write(_ new: SharedNAS) -> Bool {
        do {
            try store?.write(new)
            exchanges += 1
            shared = new
            seen = new.id
            return true
        } catch {
            log("Couldn't share the NAS: \(error)")
            return false
        }
    }

    /// Takes a change that leaves imports landing where they do: the name, the away address, the
    /// home Wi-Fi or the password.
    private func takeQuietly(_ shared: SharedNAS, _ nas: Destination) {
        var nas = nas
        // The first time, this device may know what the others don't.
        if seen == nil {
            if nas.name.isEmpty { nas.name = current.name }
            if nas.smb.awayAddress.isEmpty { nas.smb.awayAddress = current.smb.awayAddress }
            if nas.smb.homeNetwork.isEmpty { nas.smb.homeNetwork = current.smb.homeNetwork }
        }
        let checked = destinations.passwordIsChecked ? passwords.own(current.smb) : nil
        try? take(shared, as: nas, password: checked ?? shared.password)
    }

    // MARK: The user's choices

    /// Makes `shared` this device's NAS, once checked, with `password` if it has one.
    func take(_ shared: SharedNAS, password: String?) throws(Destinations.Refusal) {
        guard let nas = shared.nas else { return }
        try take(shared, as: nas, password: password)
    }

    private func take(_ shared: SharedNAS, as nas: Destination, password: String?) throws(Destinations.Refusal) {
        let new = current.adopting(nas)
        let before = (isOn, seen, destination: current, password: passwords.own(new.smb))
        let newPassword = password.flatMap { $0.isEmpty || $0 == before.password ? nil : $0 }
        // Before applying, which has what's shared compared again.
        isOn = true
        seen = shared.id
        if let newPassword { passwords.save(newPassword, for: new.smb) }
        do {
            try destinations.apply(new)
        } catch {
            (isOn, seen) = (before.0, before.1)
            if newPassword != nil { passwords.save(before.password, for: new.smb) }
            throw error
        }
        if let newPassword { passwords.replace(before.password, with: newPassword, like: new.smb) }
        ActivityLog.note("settings", "Took the NAS settings changed on \(shared.source): \(current.summary)")
        if newPassword != nil {
            #if os(iOS)
            // The store in use may be signed in with the old password.
            NAS.store.disconnect()
            #endif
            if current == before.destination { destinations.reconnect() }
        }
    }

    /// Leaves this device's NAS as it is, from now on its own.
    func keepOwn() {
        guard isOn else { return }
        isOn = false
        ActivityLog.note("settings", "This \(Device.name) keeps a NAS of its own")
    }

    func notNow(_ shared: SharedNAS) { putOff = shared.id }

    /// Goes by the shared NAS again. When that's another than this device's, returns it and changes
    /// nothing, for the user to look at first.
    func turnOn() -> SharedNAS? {
        refresh()
        guard !isOn else { return nil }
        if usesNAS, let shared, let nas = shared.nas, current.landsElsewhere(than: nas) { return shared }
        isOn = true
        seen = nil
        refresh(edited: true)
        return nil
    }

    /// Removes the NAS and its password from iCloud Keychain. Every device keeps what it has, as its
    /// own. What's left says so to the others, which would otherwise share it again.
    func stopSharing() {
        guard write(SharedNAS()) else { return }
        isOn = false
        ActivityLog.note("settings", "Stopped sharing the NAS between devices")
    }
}
