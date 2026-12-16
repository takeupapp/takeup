// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Whole imports to a real file system on a disk image standing in for a drive, made in
/// `TAKEUP_TEST_DRIVES` so `Tools/test-destinations.sh drives` can find any left behind.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(6)), .enabled(if: RealDestinations.value("TAKEUP_TEST_DRIVES") != nil))
struct DriveImportTests {
    let images: URL

    init() throws {
        images = try RealDestinations.folder("TAKEUP_TEST_DRIVES")
    }

    func drive(_ fileSystem: String = "ExFAT", size: String = "256m") async throws -> TestDrive {
        try await TestDrive(fileSystem, size: size, in: images)
    }

    func importing(to drive: TestDrive, erasing: Bool) async throws -> (RealImport, URL) {
        let photos = try drive.folder("Photos")
        let destination = Destination(kind: .folder, folder: try FolderPlace(choosing: photos, card: nil, storage: asDrive))
        let run = try RealImport(try await RealCard.make(), to: destination) { FolderStore(place: $0.folder!, storage: asDrive) }
        try await run.run(erasing: erasing)
        return (run, photos)
    }

    func arrived(_ photos: URL) -> () async throws -> [ArrivedFile] {
        { try ArrivedFile.all(in: photos) }
    }

    @Test(arguments: [("ExFAT", false), ("ExFAT", true), ("APFS", true)])
    func `every file arrives whole`(fileSystem: String, erasing: Bool) async throws {
        let drive = try await drive(fileSystem)
        let (run, photos) = try await importing(to: drive, erasing: erasing)
        try await run.untilDone(arrived: arrived(photos))
        let arrived = try ArrivedFile.all(in: photos)
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(erasing ? run.card.isErased : run.card.isIntact)
        await run.retire()
        try await drive.unplug()
    }

    @Test func `a full drive stops with the card intact`() async throws {
        let drive = try await drive(size: "40m")
        let (run, photos) = try await importing(to: drive, erasing: true)
        let problem = try await run.untilStopped()
        #expect(problem.needsUser, "\(problem)")
        let arrived = try ArrivedFile.all(in: photos)
        expectArrived(arrived, of: run.card, all: false)
        #expect(!arrived.contains { $0.name == RealCard.bigClip })
        expectNoPartials(arrived)
        #expect(run.card.isIntact)
        await run.retire()
        try await drive.unplug()
    }

    @Test func `a read-only drive stops with nothing written until it's writable`() async throws {
        let drive = try await drive()
        let photos = try drive.folder("Photos")
        try await drive.unplug()
        try await drive.plugIn(readOnly: true)
        let destination = Destination(kind: .folder, folder: try FolderPlace(choosing: photos, card: nil, storage: asDrive))
        let run = try RealImport(try await RealCard.make(), to: destination) { FolderStore(place: $0.folder!, storage: asDrive) }
        try await run.run(erasing: true)
        let problem = try await run.untilStopped()
        #expect(problem.needsUser, "\(problem)")
        #expect(try ArrivedFile.all(in: photos).isEmpty)
        #expect(run.card.isIntact)

        try await drive.unplug()
        try await drive.plugIn()
        try await run.untilDone(retrying: true, arrived: arrived(photos))
        expectArrived(try ArrivedFile.all(in: photos), of: run.card, all: true)
        #expect(run.card.isErased)
        await run.retire()
        try await drive.unplug()
    }

    @Test func `a drive unplugged partway is picked up again once it's back`() async throws {
        let drive = try await drive()
        let photos = try drive.folder("Photos")
        let destination = Destination(kind: .folder, folder: try FolderPlace(choosing: photos, card: nil, storage: asDrive))
        // Only the clip is that big.
        let held = HeldUpload(base: FolderStore(place: try #require(destination.folder), storage: asDrive), at: 20_000_000)
        let run = try RealImport(try await RealCard.make(), to: destination) { _ in held }
        try await run.run(erasing: true)
        await held.isHeld.waitUntilSet()
        try await drive.unplug()
        held.released.set(true)
        let problem = try await run.untilStopped()
        #expect(!problem.needsUser, "\(problem)")
        #expect(run.card.isIntact)

        try await drive.plugIn()
        let stopped = try ArrivedFile.all(in: photos)
        expectArrived(stopped, of: run.card, all: false)
        #expect(!stopped.contains { $0.name == RealCard.bigClip })
        try await run.untilDone(retrying: true, arrived: arrived(photos))
        let arrived = try ArrivedFile.all(in: photos)
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(run.card.isErased)
        await run.retire()
        try await drive.unplug()
    }
}

/// The drive's own store, but the first file to reach `bytes` is held there, open and half written,
/// until `released`: a copy to a disk image is otherwise over before the drive can be unplugged.
nonisolated final class HeldUpload: ForwardingNAS {
    let base: FolderStore
    let bytes: Int64
    let isHeld = Flag()
    let released = Flag()

    init(base: FolderStore, at bytes: Int64) {
        self.base = base
        self.bytes = bytes
    }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let sent = Mutex<Int64>(0)
        try await base.upload(file, to: path, hash: hash) { [self] delta in
            progress(delta)
            guard sent.withLock({ $0 += delta; return $0 }) >= bytes, !released.isSet else { return }
            isHeld.set(true)
            while !released.isSet { usleep(10_000) }
        }
    }

    var copiesStayHere: Bool { base.copiesStayHere }
    var canReadBack: Bool { base.canReadBack }
    var datesFolders: Bool { base.datesFolders }
    var probed: String? { base.probed }
    var folder: FolderStore? { base.folder }
}
#endif
