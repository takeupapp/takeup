// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import Foundation
import Testing
@testable import Takeup

extension ImporterEraseTests {
    /// The summary stays on screen when its card is pulled, and cameras give every card one name.
    @Test func aPlanIsNotCarriedOutOnAnotherCardInItsPlace() async throws {
        let first = try await TestDrive("ExFAT", name: "SANDCARD9")
        func fill(_ drive: TestDrive, from seed: UInt8) throws {
            let folder = try drive.folder("DCIM/100_FUJI")
            for n in 1...3 { try Bench.bytes(seed + UInt8(n)).write(to: folder.appending(path: "DSCF000\(n).JPG")) }
        }
        try fill(first, from: 0)
        let card = first.mountPoint
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        rejects.set(session.items.filter { $0.stem == "DSCF0003" }, rejected: true)
        let plan = ImportPlan(session: session)
        try #require(plan.rejectedShots == 1)

        try await first.unplug()
        let second = try await TestDrive("ExFAT", name: "SANDCARD9")
        try fill(second, from: 10)
        try await second.unplug()
        try await second.plugIn(at: card)

        let importer = importer()
        importer.start(plan, eraseMode: .now)
        try await until("the import ends") { importer.step != .copying }
        guard case .failed = importer.step else { Issue.record("Expected a refusal, got \(importer.step)"); return }
        importer.finish(.eraseNow)
        try await until("the card is done with") { importer.step != .cleaning }
        // Never shown to anyone, let alone rejected.
        #expect(card.appending(path: "DCIM/100_FUJI/DSCF0003.JPG").fileExists)
        importer.dismiss()

        // The first, put back, is the one it was made for.
        try await second.unplug()
        try await first.plugIn(at: card)
        importer.start(plan, eraseMode: .never)
        try await until("the import ends") { importer.step != .copying }
        #expect(importer.step == .choosing)
    }
}

struct CardVisitTests {
    /// Some have none on the iPad.
    @Test func aCardWithNoIDHasToStayOpen() throws {
        // The one place on a Mac with none.
        let card = URL(filePath: "/dev", directoryHint: .isDirectory)
        try #require(CardErase.volumeID(of: card) == nil)
        let visit = CardVisit(volume: nil)
        #expect(visit.isCard(at: card))
        visit.end()
        #expect(!visit.isCard(at: card))

        let other = URL.testFolder
        try #require(CardErase.volumeID(of: other) != nil)
        #expect(!CardVisit(volume: nil).isCard(at: other))
        #expect(!CardVisit(volume: "another").isCard(at: other))
        let known = CardVisit(volume: CardErase.volumeID(of: other))
        known.end()
        #expect(known.isCard(at: other))
        #expect(!known.isCard(at: other.appending(path: "gone")))
    }
}
#endif
