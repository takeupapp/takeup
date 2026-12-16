// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import Takeup

/// A whole import to the Photos library of a simulator cloned for it, which
/// `Tools/test-destinations.sh photos` deletes afterwards. The library's own files, in
/// `TAKEUP_TEST_PHOTOS_MEDIA`, show what arrived.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(6)), .enabled(if: RealDestinations.value("TAKEUP_TEST_PHOTOS") != nil))
struct SimulatorPhotosTests {
    @Test func `every shot is added to the library`() async throws {
        try #require(PhotosLibrary.addsToThrowawaySimulator, "Not the simulator cloned for this")
        let clone = try #require(RealDestinations.value("TAKEUP_TEST_PHOTOS"))
        let path = try #require(RealDestinations.value("TAKEUP_TEST_PHOTOS_MEDIA"))
        try #require(path.hasSuffix("/CoreSimulator/Devices/\(clone)/data/Media"), "Not the clone's library: \(path)")
        let media = URL(filePath: path, directoryHint: .isDirectory).appending(path: "DCIM", directoryHint: .isDirectory)
        let before = Set((try? ArrivedFile.all(in: media))?.map(\.path) ?? [])
        let card = try await RealCard.make(onlyMedia: true)
        let run = try RealImport(card, to: Destination(kind: .photos)) { _ in PhotosStore() }
        try await run.run(erasing: false)
        try await run.untilDone()

        let job = try #require(run.job)
        #expect(job.entries.allSatisfy { $0.state == .uploaded }, "\(run.states)")
        #expect(job.photos?.added.count == Set(job.entries.map(\.shot)).count)
        #expect(job.photos?.failed.isEmpty != false)
        try await until("the library has the files", timeout: .seconds(60), every: .milliseconds(500)) {
            let added = ((try? ArrivedFile.all(in: media)) ?? []).filter { !before.contains($0.path) }
            return Set(added.map(\.hash)).isSuperset(of: card.hashes)
        }
        #expect(card.isIntact)
        await run.retire()
    }
}
#endif
