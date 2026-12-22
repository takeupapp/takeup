// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SwiftUI
import Testing
@testable import Takeup

@MainActor
struct CardSessionTests {
    /// A card of five shots, DSCF0001 (oldest) to DSCF0005 (newest), shown newest first.
    private func makeSession() async throws -> (CardSession, [MediaItem.ID]) {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        let folder = root.appending(path: "DCIM/100_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...5 {
            let url = folder.appending(path: "DSCF000\(n).JPG")
            try Data(count: 100 + n).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(n) * 60)], ofItemAtPath: url.path)
        }
        let rejects = RejectMemory(fileURL: root.appending(path: "rejects.json"))
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(root)
        return (session, session.displayOrder.map(\.id))
    }

    @Test func kOnlyPlaysAClip() async throws {
        let (session, order) = try await makeSession()
        #expect(!session.perform("k", command: false))
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        #expect(!session.perform("k", command: false))
        #expect(session.playbackToggles == 0)
    }

    @Test func rejectingMovesOnTheWayTheUserWasGoing() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[4])
        session.moveFocus(.left)
        #expect(session.focusedID == order[3])
        _ = session.perform("x", command: false)
        #expect(session.focusedID == order[2])
        // Stepping back to the shot just rejected to look again carries on the way culling went.
        session.moveFocus(.right)
        _ = session.perform("x", command: false)
        #expect(session.focusedID == order[2])
        session.moveFocus(.right)
        session.moveFocus(.right)
        _ = session.perform("x", command: false)
        #expect(session.focusedID == order[4])
    }

    @Test func shiftClickPicksOutTheRange() async throws {
        let (session, order) = try await makeSession()
        session.click(order[1], modifiers: [])
        session.click(order[3], modifiers: .shift)
        #expect(session.highlighted == Set(order[1...3]))
    }

    @Test func commandClickTogglesOneShot() async throws {
        let (session, order) = try await makeSession()
        session.click(order[0], modifiers: [])
        session.click(order[2], modifiers: .command)
        #expect(session.highlighted == [order[0], order[2]])
        session.click(order[0], modifiers: .command)
        #expect(session.highlighted == [order[2]])
    }

    @Test func xOnAPastImportsRejectsOffersToUploadThem() async throws {
        let bin = URL.testFolder.appending(path: "bin-\(UUID().uuidString)/2026-11-20 11.22 CARD", directoryHint: .isDirectory)
        let folder = bin.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["DSCF0001.RAF", "DSCF0002.RAF"] {
            try Data(repeating: 1, count: 1000).write(to: folder.appending(path: name))
        }
        let job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 0, rejectedShots: 2, entries: [])
        let session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: bin.appending(path: "rejects.json")))
        var offered: [[String]] = []
        session.requestRecovery = { offered.append($0.map(\.stem).sorted()) }
        await session.open(past: job, bin: bin, recoveries: [], earlierBins: [])
        let order = session.displayOrder.map(\.id)

        session.highlightAll()
        session.toggleRejected()
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        session.toggleRejected()

        #expect(offered == [["DSCF0001", "DSCF0002"], [session.item(order[0])?.stem ?? ""]])
        #expect(session.allShots(in: .rejected).count == 2)
    }

    private func rejected(_ session: CardSession) -> Set<MediaItem.ID> {
        Set(session.allShots(in: .rejected).map(\.id))
    }

    @Test func xRejectsEverythingPickedOutWhereItIs() async throws {
        let (session, order) = try await makeSession()
        session.click(order[0], modifiers: [])
        session.click(order[2], modifiers: .shift)
        session.toggleRejected()
        #expect(rejected(session) == Set(order[0...2]))
        #expect(session.displayOrder.map(\.id) == order)
        // Several stay picked out, so the user can see what changed.
        #expect(session.highlighted == Set(order[0...2]))
    }

    @Test func xIgnoresAShotCommandClickedOutOfTheGroup() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[0])
        session.highlightAll()
        session.click(order[2], modifiers: .command)
        #expect(session.focusedID == order[2])
        session.toggleRejected()
        #expect(rejected(session) == Set(order).subtracting([order[2]]))
        #expect(session.allShots(in: .selected).map(\.id) == [order[2]])
    }

    @Test func xTogglesTheCursorsShotWhenNothingIsPickedOut() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[1])
        session.clearHighlight()
        session.toggleRejected()
        #expect(rejected(session) == [order[1]])
        session.highlightOnly(order[1])
        session.clearHighlight()
        session.toggleRejected()
        #expect(rejected(session).isEmpty)
    }

    /// Finder's and Lightroom's rule: any selected shot in the group rejects them all; a group of
    /// rejects only is selected again.
    @Test func xRejectsAMixedGroupAndSelectsAGroupOfRejects() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[1]], rejected: true)
        session.click(order[0], modifiers: [])
        session.click(order[2], modifiers: .shift)
        #expect(session.wouldReject(session.displayOrder.filter { session.highlighted.contains($0.id) }))
        session.toggleRejected()
        #expect(rejected(session) == Set(order[0...2]))
        session.toggleRejected()
        #expect(rejected(session).isEmpty)
    }

    @Test func xOnOneShotMovesTheCursorToTheNext() async throws {
        let (session, order) = try await makeSession()
        session.click(order[1], modifiers: [])
        session.toggleRejected()
        #expect(session.highlighted == [order[2]])
        #expect(session.focusedID == order[2])
        // And on past a reject, which it treats like any other shot.
        session.highlightOnly(order[0])
        session.toggleRejected()
        #expect(session.focusedID == order[1])
        session.toggleRejected()
        #expect(rejected(session) == [order[0]])
        #expect(session.focusedID == order[2])
    }

    @Test func xOnTheLastShotKeepsTheCursorThere() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[4])
        session.toggleRejected()
        #expect(rejected(session) == [order[4]])
        #expect(session.highlighted == [order[4]])
    }

    @Test func xAdvancesInTheOrderShown() async throws {
        let (session, order) = try await makeSession()
        session.shotOrder = ShotOrder(key: .captureDate, ascending: true)
        let oldestFirst = Array(order.reversed())
        #expect(session.displayOrder.map(\.id) == oldestFirst)
        session.highlightOnly(oldestFirst[0])
        session.toggleRejected()
        #expect(session.focusedID == oldestFirst[1])
    }

    @Test func undoPutsRejectsBackPickedOutAndRedoRejectsThemAgain() async throws {
        let (session, order) = try await makeSession()
        session.click(order[1], modifiers: [])
        session.click(order[2], modifiers: .shift)
        session.toggleRejected()
        #expect(rejected(session) == [order[1], order[2]])
        session.highlightOnly(order[4])
        let before = session.scrollRequest

        session.undo()
        #expect(rejected(session).isEmpty)
        #expect(session.displayOrder.map(\.id) == order)
        #expect(session.highlighted == [order[1], order[2]])
        #expect(session.focusedID == order[1])
        #expect(session.scrollRequest == before + 1)

        session.redo()
        #expect(rejected(session) == [order[1], order[2]])
        #expect(session.undoTitle == "Undo Reject")
    }

    /// Two shots `RejectMemory` can't tell apart: alike in folder name, name, size and date.
    @Test func undoingADecisionOnShotsRememberedAlikeIsSafe() async throws {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        for top in ["DCIM", "PRIVATE"] {
            let folder = root.appending(path: "\(top)/100MSDCF")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "DSC00001.ARW")
            try Data(count: 100).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 60)], ofItemAtPath: url.path)
        }
        let session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")))
        await session.open(root)
        let shots = session.items
        #expect(shots.count == 2)
        #expect(shots[0].memoryKey == shots[1].memoryKey)

        session.send(shots.map(\.id), to: .nowhere)
        #expect(rejected(session).count == 2)
        session.undo()
        #expect(rejected(session).isEmpty)
    }


    @Test func fullScreenClosesEvenIfTheFilmstripIsTouchedOnTheWay() async throws {
        let (session, order) = try await makeSession()
        let animations = FullScreenAnimations(session)
        session.highlightOnly(order[0])
        session.toggleFullScreen()
        session.placeFullScreenPhoto()
        animations.finish()
        #expect(session.fullScreenPresented)
        session.toggleFullScreen()
        session.showInFullScreen(order[2])
        animations.finish()
        session.showInFullScreen(order[3])
        #expect(session.fullScreenID == nil)
        #expect(!session.fullScreenPresented)
    }

    @Test func fullScreenKeepsItsPlaceWhenAShotIsRejected() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(false, saving: false)
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        session.moveFocus(.right)
        session.toggleRejected()
        #expect(session.fullScreenID == order[1])
        session.moveFocus(.right)
        #expect(session.fullScreenID == order[2])
    }

    @Test func fullScreensButtonsDecideAndAutoAdvanceMovesOn() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(true, saving: false)
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        session.decide(.nowhere)
        #expect(rejected(session) == [order[0]])
        #expect(session.fullScreenID == order[1])
        // Deciding what a shot already is still moves on.
        session.decide(.destination)
        #expect(rejected(session) == [order[0]])
        #expect(session.fullScreenID == order[2])
        session.moveFocus(.left)
        session.moveFocus(.left)
        session.decide(.destination)
        #expect(rejected(session).isEmpty)
        // Going backwards from the first shot, which has nothing before it, turns around.
        #expect(session.fullScreenID == order[1])
        session.decide(.destination)
        #expect(session.fullScreenID == order[2])
    }

    @Test func pickingAShotInTheFilmstripSetsWhichWayCullingMovesOn() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(true, saving: false)
        session.highlightOnly(order[2])
        session.openFullScreenAtOnce()
        session.moveFocus(.left)
        session.pickInFullScreen(order[3])
        session.decide(.destination)
        #expect(session.fullScreenID == order[4])
        session.pickInFullScreen(order[2])
        session.decide(.destination)
        #expect(session.fullScreenID == order[1])
    }

    /// Looking ahead and coming back to decide carries on the way the decisions were going.
    @Test func lookingAtTheNextShotAndComingBackDoesntTurnCullingRound() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(true, saving: false)
        session.highlightOnly(order[1])
        session.openFullScreenAtOnce()
        session.decide(.destination)
        #expect(session.fullScreenID == order[2])
        session.moveFocus(.right)
        session.moveFocus(.left)
        session.decide(.nowhere)
        #expect(session.fullScreenID == order[3])
        // Changing the mind about the shot just decided carries on too.
        session.moveFocus(.left)
        session.decide(.destination)
        #expect(session.fullScreenID == order[3])
        // Going back past it and deciding there turns round.
        session.moveFocus(.left)
        session.moveFocus(.left)
        session.decide(.destination)
        #expect(session.fullScreenID == order[0])
    }

    /// In the grid too, X on the first shot after coming back to it moves on to the second.
    @Test func cullingBackToTheFirstShotTurnsAround() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[1])
        session.moveFocus(.left)
        #expect(session.focusedID == order[0])
        _ = session.perform("x", command: false)
        #expect(session.focusedID == order[1])
        _ = session.perform("x", command: false)
        #expect(session.focusedID == order[2])
    }

    @Test func withAutoAdvanceOffDecidingStaysOnTheShot() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(false, saving: false)
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        session.decide(.nowhere)
        #expect(rejected(session) == [order[0]])
        #expect(session.fullScreenID == order[0])
        session.decide(.destination)
        #expect(rejected(session).isEmpty)
        #expect(session.fullScreenID == order[0])
    }

    /// X and C do as the Reject and Keep buttons: each sets the shot, never flips it, and moves on.
    @Test func theKeysDecideAsTheButtonsDo() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(true, saving: false)
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        #expect(session.perform("x", command: false))
        #expect(session.fullScreenID == order[1])
        session.moveFocus(.left)
        #expect(session.perform("x", command: false))
        #expect(rejected(session) == [order[0]])
        #expect(session.fullScreenID == order[1])
        session.moveFocus(.left)
        #expect(session.perform("c", command: false))
        #expect(rejected(session).isEmpty)
        #expect(session.fullScreenID == order[1])
        // Photos isn't offered here.
        #expect(!session.perform("v", command: false))
    }

    @Test func inTheGridTheKeysDecideAndMoveTheCursorOn() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[0])
        _ = session.perform("x", command: false)
        #expect(rejected(session) == [order[0]])
        #expect(session.focusedID == order[1])
        session.highlightOnly(order[0])
        _ = session.perform("x", command: false)
        #expect(rejected(session) == [order[0]])
        session.highlightOnly(order[0])
        _ = session.perform("c", command: false)
        #expect(rejected(session).isEmpty)
        #expect(session.focusedID == order[1])
    }

    /// The verdict shows over the shot it was given to before auto-advance moves on.
    @Test func aVerdictShowsOverItsShotBeforeMovingOn() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(true, saving: false)
        session.verdictPause = .seconds(60)
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        session.decide(.nowhere)
        #expect(session.fullScreenID == order[0])
        #expect(session.verdictShown?.shot == order[0])
        #expect(session.verdictShown?.route == .nowhere)
        // Deciding again doesn't wait: it lands on the next shot, not twice on this one.
        session.decide(.nowhere)
        #expect(rejected(session) == [order[0], order[1]])
        #expect(session.fullScreenID == order[1])
        #expect(session.verdictShown?.shot == order[1])
        // Stepping away in the meantime isn't followed by moving on again.
        session.moveFocus(.right)
        session.finishAdvancing()
        #expect(session.fullScreenID == order[2])
        #expect(session.verdictShown == nil)

        session.verdictPause = .milliseconds(10)
        session.decide(.destination)
        #expect(session.fullScreenID == order[2])
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.fullScreenID == order[3])
        #expect(session.verdictShown == nil)
    }

    /// The photo takes a moment to shrink back into its tile.
    @Test func keysActOnTheGridAsSoonAsFullScreenIsClosed() async throws {
        func closeOnAReject() async throws -> (CardSession, [MediaItem.ID]) {
            let (session, order) = try await makeSession()
            let animations = FullScreenAnimations(session)
            session.setAutoAdvances(false, saving: false)
            session.highlightOnly(order[0])
            session.toggleFullScreen()
            session.placeFullScreenPhoto()
            animations.finish()
            try #require(session.fullScreenPhase == .open)
            session.toggleRejected()
            #expect(session.fullScreenID == order[0])
            session.toggleFullScreen()
            // The shot stays where it was, so closing returns to it.
            try #require(session.fullScreenID == order[0] && session.focusedID == order[0])
            #expect(!session.fullScreenClosesInPlace)
            return (session, order)
        }
        let (session, order) = try await closeOnAReject()
        session.toggleRejected()
        #expect(session.allShots(in: .rejected).isEmpty)
        #expect(session.highlighted == [order[1]])
        session.undo()
        #expect(session.highlighted == [order[0]])
        #expect(session.allShots(in: .rejected).map(\.id) == [order[0]])

        let (other, shots) = try await closeOnAReject()
        other.moveFocus(.right)
        #expect(other.highlighted == [shots[1]])
    }

    @Test func fullScreenBrowsesOnlyWhatIsPickedOut() async throws {
        let (session, order) = try await makeSession()
        session.click(order[1], modifiers: [])
        session.click(order[3], modifiers: .command)
        session.openFullScreenAtOnce()
        #expect(session.fullScreenID == order[1])
        session.moveFocus(.right)
        #expect(session.fullScreenID == order[3])
        session.moveFocus(.right)
        #expect(session.fullScreenID == order[3])
    }

    /// The filmstrip and VoiceOver ask for these on every step, and a card can hold thousands.
    @Test func steppingInFullScreenKeepsItsListOfShots() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        let shots = session.fullScreenShots
        #expect(shots.map(\.id) == order)
        session.moveFocus(.right)
        session.moveFocus(.right)
        #expect(session.fullScreenIndex(of: session.fullScreenID) == 2)
        #expect(session.fullScreenShots.withUnsafeBufferPointer { $0.baseAddress } == shots.withUnsafeBufferPointer { $0.baseAddress })
    }

    @Test func closingFullScreenOnARejectReturnsToItsRow() async throws {
        let (session, order) = try await makeSession()
        session.setAutoAdvances(false, saving: false)
        session.highlightOnly(order[0])
        session.openFullScreenAtOnce()
        try await Task.sleep(for: .milliseconds(100))
        session.moveFocus(.right)
        session.toggleRejected()
        session.toggleFullScreen()
        #expect(session.focusedID == order[1])
        #expect(session.rowKey(for: session.focusedID) == 0)
    }

    @Test func eachCardKeepsItsOwnUndoHistory() async throws {
        let (session, order) = try await makeSession()
        let card = try #require(session.source)
        session.highlightOnly(order[0])
        session.toggleRejected()
        #expect(session.canUndo)

        let (other, _) = try await makeSession()
        await session.open(try #require(other.source))
        #expect(!session.canUndo)

        await session.open(card)
        #expect(session.canUndo)
        #expect(session.undoTitle == "Undo Reject")
        session.undo()
        #expect(session.allShots(in: .rejected).isEmpty)
    }

    @Test func pickingOutSpansRejectsAndSelectedShots() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[2]], rejected: true)
        session.click(order[0], modifiers: [])
        session.click(order[2], modifiers: .command)
        #expect(session.highlighted == [order[0], order[2]])
        session.click(order[3], modifiers: .shift)
        #expect(session.highlighted == [order[2], order[3]])
    }

    @Test func shiftArrowCarriesOnPastRejects() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[2]], rejected: true)
        session.highlightOnly(order[1])
        for _ in 0..<2 { session.moveFocus(.right, extend: true) }
        #expect(session.highlighted == Set(order[1...3]))
        #expect(session.focusedID == order[3])
    }

    @Test func aSweepCarriesOnPastRejects() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[2]], rejected: true)
        session.isPicking = true
        session.clearHighlight()
        session.beginSweep(on: order[1])
        session.sweep(to: order[3])
        session.endSweep()
        #expect(session.highlighted == Set(order[1...3]))
    }

    @Test func aRejectLeavesEveryShotWhereItWas() async throws {
        let (session, order) = try await makeSession()
        session.gridWidth = 600
        let before = order.map { session.rows.frame(of: $0) }
        let shot = try #require(session.item(order[1]))
        withAnimation {
            session.rejects.set(shot, rejected: true)
            #expect(session.bucket(of: shot) == .rejected)
        }
        #expect(session.displayOrder.map(\.id) == order)
        #expect(order.map { session.rows.frame(of: $0) } == before)
        session.mark([order[0], order[3]], rejected: true)
        #expect(order.map { session.rows.frame(of: $0) } == before)
    }

    @Test func theWidthRelaysTheGrid() async throws {
        let (session, _) = try await makeSession()
        let wide = session.rows.rows.count
        session.gridWidth = 300
        #expect(session.rows.rows.count > wide)
    }

    @Test func rejectingSeveralShotsRemembersThemAll() async throws {
        let (session, order) = try await makeSession()
        session.mark(Array(order[0...2]), rejected: true)
        let file = try #require(session.source).appending(path: "rejects.json")
        let reread = RejectMemory(fileURL: file)
        #expect(reread.keys == session.rejects.keys)
        #expect(reread.keys.count == 3)
    }

    // MARK: Tabs

    @Test func eachTabShowsItsOwnShotsAndCountsIgnoreTheTab() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[1], order[3]], rejected: true)
        session.tab = .selected
        #expect(session.displayOrder.map(\.id) == [order[0], order[2], order[4]])
        session.tab = .rejected
        #expect(session.displayOrder.map(\.id) == [order[1], order[3]])
        session.tab = .onNAS
        #expect(session.displayOrder.isEmpty)
        for tab in CardSession.Tab.allCases {
            session.tab = tab
            #expect(session.count(of: .all) == 5)
            #expect(session.count(of: .selected) == 3)
            #expect(session.count(of: .rejected) == 2)
            #expect(session.count(of: .onNAS) == 0)
        }
    }

    /// As the buttons say, whatever the destination.
    @Test func tabsAreNamedForWhatWasDecided() async throws {
        let (session, _) = try await makeSession()
        #expect(CardSession.Tab.allCases.map(session.title(of:)) == ["All", "Keepers", "Photos", "Rejects", "Imported"])
    }

    /// So the grid doesn't reflow while the user culls in it.
    @Test func aShotCulledInATabStaysThereUntilItIsShownAgain() async throws {
        let (session, order) = try await makeSession()
        session.tab = .selected
        session.highlightOnly(order[1])
        session.toggleRejected()
        #expect(session.displayOrder.map(\.id) == order)
        #expect(session.bucket(of: try #require(session.item(order[1]))) == .rejected)
        #expect(session.changedInTab == 1)
        #expect(session.focusedID == order[2])

        session.tab = .rejected
        #expect(session.displayOrder.map(\.id) == [order[1]])
        // Selected again there, it stays too.
        session.highlightOnly(order[1])
        session.toggleRejected()
        #expect(session.displayOrder.map(\.id) == [order[1]])
        #expect(session.changedInTab == 1)

        session.tab = .selected
        #expect(session.displayOrder.map(\.id) == order)
        #expect(session.changedInTab == 0)
    }

    @Test func refreshingATabShowsItsShotsAsTheyStandNow() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[0], order[1]], rejected: true)
        session.tab = .selected
        #expect(session.displayOrder.map(\.id) == Array(order[2...]))
        // Undo brings back shots the tab didn't show; it says so rather than showing them.
        session.undo()
        #expect(session.displayOrder.map(\.id) == Array(order[2...]))
        #expect(session.highlighted.isEmpty)
        #expect(session.changedInTab == 2)
        session.refreshTab()
        #expect(session.displayOrder.map(\.id) == order)
        #expect(session.changedInTab == 0)
    }

    /// The count is kept from one redraw to the next, so it has to follow every change.
    @Test func theChangedCountFollowsEachCullAndUndo() async throws {
        let (session, order) = try await makeSession()
        session.tab = .selected
        #expect(session.changedInTab == 0)
        session.mark([order[0]], rejected: true)
        #expect(session.changedInTab == 1)
        session.mark([order[1]], rejected: true)
        #expect(session.changedInTab == 2)
        session.undo()
        #expect(session.changedInTab == 1)
        session.tab = .rejected
        #expect(session.changedInTab == 0)
    }

    @Test func nothingIsDoneToAShotTheTabHides() async throws {
        let (session, order) = try await makeSession()
        session.highlightOnly(order[1])
        session.tab = .rejected
        #expect(session.highlighted.isEmpty)
        #expect(session.focusedID == nil)
        session.toggleRejected()
        #expect(session.allShots(in: .rejected).isEmpty)
        session.toggleFullScreen()
        #expect(session.fullScreenID == nil)
    }

    @Test func aTabKeepsWhatItStillShowsPickedOut() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[4]], rejected: true)
        session.highlightAll()
        session.tab = .rejected
        #expect(session.highlighted == [order[4]])
        #expect(session.focusedID == order[4])
        session.tab = .all
        #expect(session.highlighted == [order[4]])
    }

    /// Where the user picks shots out themselves, or has picked none, nothing is picked out for them.
    @Test func aTabPicksNothingOutByItself() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[3]], rejected: true)
        session.highlightOnly(order[0])
        session.clearHighlight()
        session.tab = .rejected
        #expect(session.highlighted.isEmpty)

        session.tab = .all
        session.isPicking = true
        session.highlightOnly(order[0])
        session.tab = .rejected
        #expect(session.highlighted.isEmpty)
    }

    @Test func aTabMovesTheCursorToTheNearestShotItShows() async throws {
        let (session, order) = try await makeSession()
        session.mark([order[0], order[3]], rejected: true)
        session.highlightOnly(order[1])
        session.tab = .rejected
        #expect(session.highlighted == [order[3]])
    }

    @Test func aCardOpensInAll() async throws {
        let (session, order) = try await makeSession()
        let card = try #require(session.source)
        session.mark([order[0]], rejected: true)
        session.tab = .rejected
        await session.open(card)
        #expect(session.tab == .all)
        #expect(session.displayOrder.map(\.id) == order)
        #expect(session.focusedID == order[0])
    }

    @Test func closingFullScreenLandsOnAShotTheTabShows() async throws {
        let (session, order) = try await makeSession()
        _ = FullScreenAnimations(session)
        session.mark([order[3]], rejected: true)
        session.highlightOnly(order[0])
        session.toggleFullScreen()
        session.placeFullScreenPhoto()
        session.tab = .rejected
        #expect(session.fullScreenID == order[0])
        session.toggleFullScreen()
        #expect(session.focusedID == order[3])
        #expect(session.highlighted == [order[3]])
        #expect(session.fullScreenClosesInPlace)
    }

    // MARK: Sorting

    /// Three photos, then two clips, newest last.
    private func makeMixedSession() async throws -> (CardSession, photos: [MediaItem.ID], clips: [MediaItem.ID]) {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        let folder = root.appending(path: "DCIM/100CANON")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (n, name) in ["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0003.JPG", "MVI_0004.MP4", "MVI_0005.MP4"].enumerated() {
            let url = folder.appending(path: name)
            try Data(count: 100 + n).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(n) * 60)], ofItemAtPath: url.path)
        }
        let session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")))
        await session.open(root)
        let shots = session.displayOrder
        return (session, shots.filter { $0.kind == .photo }.map(\.id), shots.filter { $0.kind == .video }.map(\.id))
    }

    @Test func theSortOrdersTheGridAndCullingNeverDoes() async throws {
        let (session, photos, clips) = try await makeMixedSession()
        #expect(session.displayOrder.map(\.id) == clips + photos)
        session.shotOrder = ShotOrder(key: .fileType, ascending: true)
        let byType = session.displayOrder.map(\.id)
        #expect(byType == photos.reversed() + clips.reversed())
        session.highlightOnly(byType[0])
        session.toggleRejected()
        session.highlightOnly(byType[3])
        session.toggleRejected()
        #expect(session.displayOrder.map(\.id) == byType)
        session.shotOrder = ShotOrder(key: .fileType, ascending: false)
        #expect(session.displayOrder.map(\.id) == byType.reversed())
        // Keeping the cursor where it was.
        #expect(session.focusedID == byType[4])
    }

    @Test func selectModeEndsWithWhatItWasStartedOn() async throws {
        let (session, order) = try await makeSession()
        let card = try #require(session.source)
        func start() {
            session.isPicking = true
            session.beginMarquee(additive: false)
            session.updateMarquee(CGRect(x: 0, y: 0, width: 10, height: 10))
            session.beginSweep(on: order[1])
        }
        func expectEnded(_ what: Comment) {
            #expect(!session.isPicking, what)
            #expect(session.marquee == nil, what)
            #expect(!session.isSweeping, what)
        }
        start()
        session.close()
        expectEnded("closed")
        await session.open(card)
        start()
        await session.open(card)
        expectEnded("opened again")
        start()
        let job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 0, rejectedShots: 0, entries: [])
        await session.open(past: job, bin: nil, recoveries: [], earlierBins: [])
        expectEnded("a past import opened")
    }

    /// By the context menu or X; the toolbar's buttons end Select mode.
    @Test func cullingInSelectModePicksOutNoOthers() async throws {
        let (session, order) = try await makeSession()
        session.clearHighlight()
        session.isPicking = true
        session.togglePicked(order[0])
        session.togglePicked(order[1])
        session.mark([order[0], order[1]], rejected: true)
        #expect(session.highlighted == [order[0], order[1]])

        // One shot not picked out moves the cursor on, but picks nothing out.
        session.mark([order[2]], rejected: true)
        #expect(session.highlighted == [order[0], order[1]])
        #expect(session.focusedID == order[3])
    }

    @Test func aCardPulledDuringFullScreenLeavesNothingOfIt() async throws {
        let (session, _) = try await makeSession()
        let animations = FullScreenAnimations(session)
        let card = try #require(session.source)
        session.toggleFullScreen()
        session.placeFullScreenPhoto()
        #expect(session.fullScreenPresented)
        session.close()
        #expect(session.fullScreenID == nil)
        #expect(!session.fullScreenPresented)
        animations.finish()
        #expect(session.fullScreenPhase == .closed)

        // Pulled before the photo has begun to grow.
        await session.open(card)
        session.toggleFullScreen()
        session.close()
        session.placeFullScreenPhoto()
        #expect(!session.fullScreenPresented)
        #expect(session.fullScreenPhase == .closed)
    }
}
