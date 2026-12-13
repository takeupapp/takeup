// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

@MainActor
struct NASIndexRefreshTests {
    @Test func aRefreshAskedForDuringAnotherGoesRoundAgain() async throws {
        let nas = try HeldNAS()
        try Data(count: 10).write(to: nas.root.appending(path: "A.JPG"))
        let library = NASIndex(live: nas.live, cacheURL: nas.root.appending(path: ".index.json"))
        nas.holdsListings.set(true)
        let first = Task { await library.refresh() }
        try await until("the first refresh is held", timeout: .seconds(10)) { nas.isHeld.isSet }

        try Data(count: 20).write(to: nas.root.appending(path: "B.JPG"))
        await library.refresh()
        nas.holdsListings.set(false)
        nas.release()
        await first.value
        #expect(library.hasFile(at: "A.JPG"))
        #expect(library.hasFile(at: "B.JPG"))
        #expect(library.status == .ready)
    }

    @Test func aRequestThatTimesOutDoesNotPassForANASThatHasGone() async throws {
        let nas = try HeldNAS()
        try Data(count: 10).write(to: nas.root.appending(path: "A.JPG"))
        let store = DroppingNAS(base: MountedNAS(root: nas.root))
        let library = NASIndex(live: LiveDestination(nas.live.current.destination, testMode: false) { _ in store }, cacheURL: nas.root.appending(path: ".index.json"))
        await library.refresh()
        try #require(library.status == .ready)

        store.timesOut.set(true)
        await library.refresh()
        #expect(store.timeouts.withLock { $0 } == 1)
        #expect(library.status == .ready)
        #expect(library.hasFile(at: "A.JPG"))

        store.isAway.set(true)
        await library.refresh()
        #expect(library.status == .notConnected)
        #expect(library.hasFile(at: "A.JPG"))
    }

    /// Drops its connection with a request that times out, as `SMBNAS` does, until it's asked to connect again.
    nonisolated private final class DroppingNAS: ForwardingNAS {
        let base: MountedNAS
        let timesOut = Flag()
        let isAway = Flag()
        let timeouts = Mutex(0)
        private let isDisconnected = Flag()
        init(base: MountedNAS) { self.base = base }

        var isConnected: Bool { !isAway.isSet && !isDisconnected.isSet }
        func connect() async throws { await connectForReading() }
        func connectForReading() async { isDisconnected.set(false) }
        func item(at path: String) async throws -> NASItem? {
            guard timesOut.isSet else { return try await base.item(at: path) }
            timeouts.withLock { $0 += 1 }
            isDisconnected.set(true)
            throw POSIXError(.ETIMEDOUT)
        }
    }

    @Test func aFolderThatCannotBeLookedAtKeepsItsListing() async throws {
        let nas = try HeldNAS()
        let year = nas.root.appending(path: "2026", directoryHint: .isDirectory)
        for folder in ["11", "12"] {
            try FileManager.default.createDirectory(at: year.appending(path: folder), withIntermediateDirectories: true)
            try Data(count: 10).write(to: year.appending(path: "\(folder)/A.JPG"))
        }
        let (known, _) = await NASIndex.update([:], from: "", in: nas)
        #expect(known["2026/11"]?.files == ["A.JPG": 10])

        chmod(year.path(percentEncoded: false), 0)
        let (kept, listed) = await NASIndex.update(known, from: "", in: nas)
        chmod(year.path(percentEncoded: false), 0o755)
        #expect(listed == 0)
        #expect(Set(kept.keys) == Set(known.keys))

        try FileManager.default.removeItem(at: year.appending(path: "11"))
        let (left, _) = await NASIndex.update(kept, from: "", in: nas)
        #expect(Set(left.keys) == ["", "2026", "2026/12"])
    }
}
