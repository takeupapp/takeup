// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Things happening at the destination while it's being used.
extension ImporterEraseTests {
    /// Another device saves a different shot under the name just found free.
    @Test func aNameTakenRightAfterItWasFoundFreeIsNotTakenForTheUpload() async throws {
        try connectNAS()
        let nas = nas
        let taken = Mutex<String?>(nil)
        let lookups = Mutex(0)
        let other = Bench.bytes(77)
        let base = MountedNAS(root: nas, importFolder: NAS.importFolder)
        let store = BusyNAS(base: base, onItem: { path in
            guard path.hasSuffix("/DSCF0001.JPG") else { return }
            // The first chooses its shot's name, and the second comes right before the upload.
            guard lookups.withLock({ $0 += 1; return $0 }) == 2 else { return }
            taken.withLock { taken in
                guard taken == nil else { return }
                taken = path
                let url = nas.appending(path: path)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? other.write(to: url)
            }
        })
        let importer = Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { _, _ in })
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }

        let path = try #require(taken.withLock { $0 })
        #expect(try Data(contentsOf: nas.appending(path: path)) == other)
        let sent = try #require(importer.history.first?.entries.first { $0.originalName == "DSCF0001.JPG" })
        #expect(sent.nasName == "DSCF0001_1.JPG")
        #expect(try FileTransfer.hash(of: nas.appending(path: try #require(sent.nasPath))) == sent.hash)
        #expect(left == [])
    }

    @Test(arguments: [false, true])
    func matchesFoundAtADestinationNoLongerInUseAreDropped(switches: Bool) async throws {
        try connectNAS()
        try Bench.bytes(1).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0001.JPG"))
        let library = NASIndex()
        await library.refresh()
        let listing = Flag(), release = Flag()
        release.set(true)
        let store = BusyNAS(base: MountedNAS(root: nas, importFolder: NAS.importFolder), onList: {
            listing.set(true)
            await release.waitUntilSet()
        })
        let live = LiveDestination(NAS.destination, testMode: false) { _ in store }
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        #expect(session.nasCopies.count == 1)
        session.forgetNASCopies()

        listing.set(false)
        release.set(false)
        let check = Task { await session.checkAgainstNAS() }
        try await until("the check is under way") { listing.isSet }
        if switches {
            var other = NAS.destination
            other.smb.share = "Other"
            live.set(other)
        }
        release.set(true)
        await check.value
        #expect(session.nasCopies.count == (switches ? 0 : 1))
        #expect(session.isCheckingNAS == switches)
    }
}
