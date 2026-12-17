// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Cards and past imports opened, pulled and swapped while something is still being read.
@Suite(.timeLimit(.minutes(2)))
@MainActor
struct CardSwitchTests {
    private let root = URL.testFolder.appending(path: "switch-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var card: URL { root.appending(path: "EOS_DIGITAL", directoryHint: .isDirectory) }
    private var rejects: RejectMemory { RejectMemory(fileURL: root.appending(path: "rejects.json")) }

    /// Shots IMG_0001 (oldest) on, `seed` telling one card's from another's.
    private func fill(_ folder: URL, _ numbers: ClosedRange<Int>, seed: Int) throws {
        let shots = folder.appending(path: "DCIM/100CANON", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        for n in numbers {
            let url = shots.appending(path: "IMG_000\(n).CR3")
            try Data(repeating: UInt8(seed), count: seed * 100 + n).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(n) * 60)], ofItemAtPath: url.path(percentEncoded: false))
        }
    }

    /// The card's shots `numbers` copied to the NAS, and the index listing them.
    private func upload(_ numbers: ClosedRange<Int>, to nas: HeldNAS) async throws -> (NASIndex, LiveDestination) {
        for n in numbers {
            let name = "IMG_000\(n).CR3"
            try FileManager.default.copyItem(at: card.appending(path: "DCIM/100CANON/\(name)"), to: nas.root.appending(path: name))
        }
        let live = nas.live
        let library = NASIndex(live: live, cacheURL: root.appending(path: "index-\(UUID().uuidString).json"))
        await library.refresh()
        return (library, live)
    }

    @Test(arguments: [true, false])
    func aCheckIsNotAppliedToAnotherCardOfTheSameName(againstTheIndexAgain: Bool) async throws {
        try fill(card, 1...3, seed: 1)
        let nas = try HeldNAS()
        let (library, live) = try await upload(1...3, to: nas)
        let session = CardSession(library: library, rejects: rejects, checkPatience: .milliseconds(100), target: { live.current })

        nas.holdsFingerprints.set(true)
        if againstTheIndexAgain {
            await session.open(card)
            Task { await session.checkAgainstNAS() }
            try await Task.sleep(for: .milliseconds(50))
        } else {
            await session.open(card)
        }
        try await until("the first card's check is held up") { nas.isHeld.isSet }
        #expect(session.isCheckingNAS)

        session.close()
        try FileManager.default.removeItem(at: card)
        try fill(card, 1...3, seed: 2)
        nas.holdsFingerprints.set(false)
        await session.open(card)
        #expect(session.allShots(in: .selected).count == 3)

        nas.release()
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.allShots(in: .selected).count == 3)
        #expect(session.allShots(in: .onNAS).isEmpty)
    }

    /// Put back, or opened again, while the NAS is slow: what was copying the card the first time
    /// mustn't go on with shots the NAS may hold.
    @Test func aCardOpenedAgainIsNotCopiedAheadBeforeItIsChecked() async throws {
        try fill(card, 1...3, seed: 1)
        let nas = try HeldNAS()
        let (library, live) = try await upload(1...3, to: nas)
        let copied = Mutex<[String]>([]), holds = Flag(), released = Flag()
        let root = root
        let copier = CopyAhead(root: { root.appending(path: "Copied Ahead") }, floor: 0, isAllowed: { _ in true }) { file, _, _ in
            copied.withLock { $0.append(file.url.lastPathComponent) }
            while holds.isSet, !released.isSet { try await Task.sleep(for: .milliseconds(5)) }
        }
        // Only this one isn't on the NAS, so it's all that's to be copied.
        try fill(card, 4...4, seed: 1)
        let session = CardSession(library: library, rejects: rejects, checkPatience: .milliseconds(100), copier: copier, target: { live.current })
        holds.set(true)
        await session.open(card)
        try await until("the card is being copied") { copied.withLock { $0 } == ["IMG_0004.CR3"] }

        nas.holdsListings.set(true)
        await session.open(card)
        #expect(session.isCheckingNAS)
        released.set(true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(copied.withLock { $0 } == ["IMG_0004.CR3"])

        nas.release()
        try await until("the check is done") { !session.isCheckingNAS }
        try await until("copying is done") { copier.state == .done }
        #expect(Set(copied.withLock { $0 }) == ["IMG_0004.CR3"])
    }

    @Test func anOlderListingDoesNotReplaceALaterOne() async throws {
        try fill(card, 1...4, seed: 1)
        let nas = try HeldNAS()
        let (library, live) = try await upload(1...1, to: nas)
        let session = CardSession(library: library, rejects: rejects, checkPatience: .seconds(30), target: { live.current })

        nas.holdsFingerprints.set(true)
        let first = Task { await session.open(card) }
        try await until("the first opening is held up") { nas.isHeld.isSet }
        for n in 3...4 { try FileManager.default.removeItem(at: card.appending(path: "DCIM/100CANON/IMG_000\(n).CR3")) }
        nas.holdsFingerprints.set(false)
        await session.open(card)
        #expect(session.items.map(\.stem) == ["IMG_0001", "IMG_0002"])

        nas.release()
        await first.value
        #expect(session.items.map(\.stem) == ["IMG_0001", "IMG_0002"])
        #expect(session.loading == nil)
    }

    private func past(_ name: String, seed: Int) throws -> (ImportRecord, bin: URL) {
        let bin = root.appending(path: "2026-11-2\(seed) 11.22 \(name)", directoryHint: .isDirectory)
        try fill(bin, 1...2, seed: seed)
        return (ImportRecord(id: UUID(), started: .now, cardName: name, shots: 0, rejectedShots: 2, entries: []), bin)
    }

    /// Opens `job`, returning while it loads.
    private func startOpening(_ job: ImportRecord, bin: URL?, in session: CardSession) async throws -> Task<Void, Never> {
        let before = session.source
        let opening = Task { await session.open(past: job, bin: bin, recoveries: [], earlierBins: []) }
        try await until("the past import begins to open", every: .zero) { session.source != before }
        return opening
    }

    @Test func aSecondPastImportOpenedWhileTheFirstLoadsStillGoesBackToTheCard() async throws {
        try fill(card, 1...3, seed: 1)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        let (first, firstBin) = try past("ONE", seed: 2), (second, secondBin) = try past("TWO", seed: 3)

        let opening = try await startOpening(first, bin: firstBin, in: session)
        #expect(session.past == nil)
        await session.open(past: second, bin: secondBin, recoveries: [], earlierBins: [])
        await opening.value
        #expect(session.past?.job == second.id)
        await session.closePast()
        #expect(session.source == card)
        #expect(session.items.count == 3)
    }

    /// The card it would go back to is the one opened since, not the one before.
    @Test func aPastImportOpenedAfterOneWasAbandonedGoesBackToTheCardOpenedSince() async throws {
        try fill(card, 1...3, seed: 1)
        let other = root.appending(path: "OTHER", directoryHint: .isDirectory)
        try fill(other, 1...1, seed: 4)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        let (first, firstBin) = try past("ONE", seed: 2)

        let opening = try await startOpening(first, bin: firstBin, in: session)
        await session.open(other)
        await session.open(past: first, bin: firstBin, recoveries: [], earlierBins: [])
        await opening.value
        #expect(session.past?.job == first.id)
        await session.closePast()
        #expect(session.source == other)
    }

    @Test func escapeLeavesAPastImportOnceNothingIsPickedOut() async throws {
        try fill(card, 1...3, seed: 1)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        let (job, bin) = try past("ONE", seed: 2)
        await session.open(past: job, bin: bin, recoveries: [], earlierBins: [])
        session.highlightAll()
        try #require(session.highlighted.count > 1)

        #expect(session.perform(.escape, command: false))
        #expect(session.highlighted.count <= 1)
        #expect(session.past != nil)
        #expect(session.perform(.escape, command: false))
        try await until("the past import closes", every: .zero) { session.past == nil }
        #expect(session.source == card)
    }

    @Test func onlyACardCanBeMissing() async throws {
        try fill(card, 1...3, seed: 1)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        #expect(!session.isCardMissing)
        await session.open(card)
        #expect(!session.isCardMissing)

        // Nothing was set aside, so it has no folder to find.
        let job = ImportRecord(id: UUID(), started: .now, cardName: "ONE", shots: 0, rejectedShots: 0, entries: [])
        let opening = try await startOpening(job, bin: nil, in: session)
        #expect(session.past == nil)
        #expect(!session.isCardMissing)
        await opening.value
        #expect(session.past != nil)
        #expect(!session.isCardMissing)

        await session.closePast()
        try FileManager.default.removeItem(at: card)
        #expect(session.isCardMissing)
    }

    @Test func aLateCheckTakesWhatItFindsOutOfWhatIsPickedOut() async throws {
        try fill(card, 1...5, seed: 1)
        let nas = try HeldNAS()
        let live = nas.live
        let library = NASIndex(live: live, cacheURL: root.appending(path: "index.json"))
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        let order = session.displayOrder.map(\.id)
        session.highlightOnly(order[1])
        session.click(order[2], modifiers: .shift)

        // The third shown, where the cursor is, and the oldest.
        for n in [3, 1] { try FileManager.default.copyItem(at: card.appending(path: "DCIM/100CANON/IMG_000\(n).CR3"), to: nas.root.appending(path: "IMG_000\(n).CR3")) }
        await library.refresh()
        await session.checkAgainstNAS()
        #expect(session.allShots(in: .onNAS).count == 2)
        #expect(session.highlighted == [order[1]])
        #expect(session.focusedID == order[1])

        // The cursor's own shot stays where it is, marked, as the grid doesn't move.
        try FileManager.default.copyItem(at: card.appending(path: "DCIM/100CANON/IMG_0004.CR3"), to: nas.root.appending(path: "IMG_0004.CR3"))
        await library.refresh()
        await session.checkAgainstNAS()
        #expect(session.displayOrder.map(\.id) == order)
        #expect(session.focusedID == order[1])
    }

    @Test func shotsAlreadyOnTheNASShowInAllAndCantBeCulled() async throws {
        try fill(card, 1...4, seed: 1)
        let nas = try HeldNAS()
        let (library, live) = try await upload(1...2, to: nas)
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        let there = Set(session.allShots(in: .onNAS).map(\.id))
        #expect(there.count == 2)
        #expect(session.displayOrder.count == 4)
        #expect(session.count(of: .all) == 4)
        session.highlightAll()
        #expect(session.highlighted.count == 2)
        #expect(session.highlighted.isDisjoint(with: there))
        session.tab = .selected
        #expect(Set(session.displayOrder.map(\.id)).isDisjoint(with: there))
        session.tab = .onNAS
        #expect(Set(session.displayOrder.map(\.id)) == there)
        session.highlightAll()
        session.toggleRejected()
        session.highlightOnly(try #require(session.displayOrder.first).id)
        session.toggleRejected()
        #expect(session.allShots(in: .rejected).isEmpty)
        #expect(session.allShots(in: .onNAS).count == 2)
    }

    @Test func cullingPassesOverShotsAlreadyOnTheNAS() async throws {
        try fill(card, 1...5, seed: 1)
        let nas = try HeldNAS()
        // All but the oldest, the third and the newest; the newest is culled first.
        for n in [2, 4] { try FileManager.default.copyItem(at: card.appending(path: "DCIM/100CANON/IMG_000\(n).CR3"), to: nas.root.appending(path: "IMG_000\(n).CR3")) }
        let live = nas.live
        let library = NASIndex(live: live, cacheURL: root.appending(path: "index.json"))
        await library.refresh()
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        session.verdictPause = .zero
        await session.open(card)
        let order = session.displayOrder.map(\.id)
        #expect(session.allShots(in: .onNAS).map(\.id) == [order[1], order[3]])

        session.highlightOnly(order[0])
        _ = session.perform("x", command: false)
        #expect(session.focusedID == order[2])

        session.setAutoAdvances(true, saving: false)
        session.openFullScreenAtOnce()
        _ = session.perform("x", command: false)
        #expect(session.fullScreenID == order[4])
        // The arrows still go through every shot.
        session.moveFocus(.left)
        #expect(session.fullScreenID == order[3])
    }

    @Test func aCardOpensOnTheFirstShotToCull() async throws {
        try fill(card, 1...4, seed: 1)
        let nas = try HeldNAS()
        let (library, live) = try await upload(3...4, to: nas)
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        #expect(session.focusedID == session.displayOrder[2].id)
    }

    /// Where the Imported tab is being looked through, the cursor stays in it.
    @Test func aLateCheckLeavesACursorInTheNASTabAlone() async throws {
        try fill(card, 1...4, seed: 1)
        let nas = try HeldNAS()
        let (library, live) = try await upload(1...2, to: nas)
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        session.tab = .onNAS
        let docked = try #require(session.allShots(in: .onNAS).first).id
        session.highlightOnly(docked)
        try FileManager.default.copyItem(at: card.appending(path: "DCIM/100CANON/IMG_0003.CR3"), to: nas.root.appending(path: "IMG_0003.CR3"))
        await library.refresh()
        await session.checkAgainstNAS()
        #expect(session.allShots(in: .onNAS).count == 3)
        #expect(session.focusedID == docked)
        #expect(session.highlighted == [docked])
    }
}
