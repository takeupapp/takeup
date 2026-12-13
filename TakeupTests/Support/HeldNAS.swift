// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A folder standing in for the NAS, which can be slow to answer: what's asked of it while a flag
/// is set is read at once, but handed over only after `release()`.
nonisolated final class HeldNAS: ForwardingNAS {
    let root: URL
    let holdsListings = Flag()
    let holdsFingerprints = Flag()
    let isHeld = Flag()
    private let released = Flag()
    var base: MountedNAS { MountedNAS(root: root) }

    init() throws {
        root = URL.testFolder.appending(path: "held-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func release() { released.set(true) }

    private func hold(_ flag: Flag) async {
        guard flag.isSet else { return }
        isHeld.set(true)
        await released.waitUntilSet()
    }

    /// As a destination of its own, so nothing remembered of another test's is used.
    var live: LiveDestination {
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = root.lastPathComponent
        settings.importFolder = ""
        return LiveDestination(Destination(smb: settings), testMode: false) { _ in self }
    }

    func connect() async throws {}
    func contents(of folder: String) async throws -> [NASItem] {
        let contents = try await base.contents(of: folder)
        await hold(holdsListings)
        return contents
    }
    func fingerprint(of path: String) async throws -> String {
        let fingerprint = try await base.fingerprint(of: path)
        await hold(holdsFingerprints)
        return fingerprint
    }
}

extension ImporterEraseTests {
    /// For an import of the card to `nas`, which has its first shot already. The import is held at
    /// confirming that, so it's still copying once everything is copied, until `nas` is released.
    func planHeld(at nas: HeldNAS) async throws -> (plan: ImportPlan, target: NAS.Target) {
        try Bench.bytes(1).write(to: nas.root.appending(path: "DSCF0001.JPG"))
        let live = nas.live
        let library = NASIndex(live: live, cacheURL: card.deletingLastPathComponent().appending(path: "held-index.json"))
        await library.refresh()
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        let plan = ImportPlan(session: session, target: live.current)
        try #require(plan.filesToConfirm.map(\.file.url.lastPathComponent) == ["DSCF0001.JPG"])
        nas.holdsListings.set(true)
        return (plan, live.current)
    }
}
