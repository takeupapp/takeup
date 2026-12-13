// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// A NAS from another device, being looked at before this one uses it.
@Observable
final class SharedNASReview: Identifiable {
    struct Change: Identifiable, Equatable {
        enum Kind: String { case server, folder, user, layout }

        let kind: Kind
        let old: String
        let new: String

        var id: Kind { kind }

        var title: String {
            switch kind {
            case .server: "Server"
            case .folder: "Folder"
            case .user: "User"
            case .layout: "Folder layout"
            }
        }
    }

    let sync: NASSync
    let shared: SharedNAS
    let changes: [Change]
    /// Whether this device had the same NAS until now, rather than one it never shared.
    let isUpdate: Bool
    /// Typed here, when no other device knows it or it wasn't accepted.
    var password = "" {
        didSet { if password != oldValue { check.reset() } }
    }
    let check = ConnectionCheck()
    private(set) var refusal: String?
    /// Kept once true, as typing another password clears the check.
    private var wasRefused = false
    private var isUsed = false
    private let seenBefore: UUID?
    /// It was used, or another window settled it.
    var isOver: Bool { isUsed || sync.seen != seenBefore }

    @ObservationIgnored private let passwordsAreKept: Bool
    @ObservationIgnored private let makeProbe: (Destination, String?) -> any ConnectionCheck.Probe

    init(_ shared: SharedNAS, sync: NASSync, passwordsAreKept: Bool = NASPasswords.areKept,
         makeProbe: @escaping (Destination, String?) -> any ConnectionCheck.Probe = { DestinationProbe($0, password: $1) }) {
        self.shared = shared
        self.sync = sync
        self.passwordsAreKept = passwordsAreKept
        self.makeProbe = makeProbe
        seenBefore = sync.seen
        isUpdate = sync.isOn && sync.seen != nil
        changes = shared.nas.map { Self.changes(from: sync.destinations.current, to: $0) } ?? []
    }

    static func changes(from old: Destination, to new: Destination) -> [Change] {
        return [
            Change(kind: .server, old: old.smb.server, new: new.smb.server),
            Change(kind: .folder, old: old.shareable.place, new: new.place),
            Change(kind: .user, old: old.smb.user, new: new.smb.user),
            Change(kind: .layout, old: old.layout.title, new: new.layout.title),
        ].filter { $0.old != $0.new && !($0.kind == .user && ($0.old.isEmpty || $0.new.isEmpty)) }
    }

    /// What this device's NAS would become.
    var nas: Destination? { shared.nas.map(sync.destinations.current.adopting) }

    /// No other device knows the password, and this one's is for another server or user.
    var needsPassword: Bool {
        guard passwordsAreKept, let nas else { return false }
        return wasRefused || shared.password == nil && !sync.destinations.current.signsInLike(nas)
    }

    var canUse: Bool { !check.isRunning && (!needsPassword || !password.isEmpty) }

    /// Checks the NAS from here and uses it if that passes; nothing changes otherwise. Filing
    /// shots another way needs no check. True when used.
    @discardableResult
    func use() async -> Bool {
        refusal = nil
        guard let draft = nas else { return false }
        let current = sync.destinations.current
        let password = password.isEmpty ? shared.password : password
        if draft.needsCheck(replacing: current, testMode: false) {
            let passed = await check.run(makeProbe(draft, password), for: .smb)
            if check.failedToSignIn { wasRefused = true }
            guard passed, !isOver else { return false }
        }
        do {
            try sync.take(shared, password: password)
            isUsed = true
            return true
        } catch {
            refusal = error.localizedDescription
            return false
        }
    }
}
