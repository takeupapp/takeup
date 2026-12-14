// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SwiftUI
import Testing
@testable import Takeup

/// Stands in for SwiftUI's animations in full screen's transitions: each change happens at once,
/// and its completion waits until the test says the animation has finished.
@MainActor
final class FullScreenAnimations {
    private(set) var pending: [() -> Void] = []

    init(_ session: CardSession) {
        session.animateFullScreen = { [self] _, change, completion, settled in
            change()
            pending.append {
                completion()
                settled()
            }
        }
    }

    /// Finishes the animations started so far, oldest first.
    func finish() {
        while !pending.isEmpty { pending.removeFirst()() }
    }

    /// Finishes only the oldest animation still running.
    func finishOldest() {
        pending.removeFirst()()
    }
}

extension CardSession {
    /// As full screen's view does once it has put the photo up over its tile.
    func placeFullScreenPhoto() {
        fullScreenPlaced(fullScreenPresentation)
    }

    /// Opens full screen with nothing left to animate, as if its photo had already landed.
    func openFullScreenAtOnce() {
        animateFullScreen = { _, change, completion, settled in
            change()
            completion()
            settled()
        }
        toggleFullScreen()
        placeFullScreenPhoto()
    }
}

/// Every gesture in every phase of full screen: `closed → opening → open → closing → closed`.
@MainActor
struct FullScreenPhaseTests {
    /// A card of five shots, DSCF0001 (oldest) to DSCF0005 (newest), shown newest first.
    private func makeSession() async throws -> (CardSession, [MediaItem.ID], FullScreenAnimations) {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        let folder = root.appending(path: "DCIM/100_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...5 {
            let url = folder.appending(path: "DSCF000\(n).JPG")
            try Data(count: 100 + n).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(n) * 60)], ofItemAtPath: url.path)
        }
        let session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")))
        await session.open(root)
        return (session, session.displayOrder.map(\.id), FullScreenAnimations(session))
    }

    private func open(_ id: MediaItem.ID, in session: CardSession, _ animations: FullScreenAnimations) {
        session.highlightOnly(id)
        session.openFullScreen()
        session.placeFullScreenPhoto()
        animations.finish()
    }

    @Test func thePhotoGrowsOnlyOnceTheViewHasPutItUp() async throws {
        let (session, order, animations) = try await makeSession()
        session.highlightOnly(order[1])
        session.openFullScreen()
        #expect(session.fullScreenPhase == .opening)
        #expect(session.fullScreenID == order[1])
        #expect(!session.fullScreenPresented)
        #expect(session.viewedID == order[1])
        // A view left over from an earlier time does nothing.
        session.fullScreenPlaced(session.fullScreenPresentation - 1)
        #expect(!session.fullScreenPresented)
        session.placeFullScreenPhoto()
        #expect(session.fullScreenPresented)
        #expect(session.fullScreenPhase == .opening)
        // Put up twice, it grows once.
        session.placeFullScreenPhoto()
        #expect(animations.pending.count == 1)
        animations.finish()
        #expect(session.fullScreenPhase == .open)
    }

    /// The grid and the window around it redraw for the cursor, which would hold up the photo.
    @Test func theGridCatchesUpOnceThePhotoHasLanded() async throws {
        let (session, order, animations) = try await makeSession()
        session.highlightOnly(order[0])
        session.openFullScreen(on: order[3])
        session.placeFullScreenPhoto()
        session.stepFullScreen(1, animated: true)
        #expect(session.focusedID == order[0])
        #expect(session.highlighted == [order[0]])
        animations.finish()
        #expect(session.focusedID == order[4])
        #expect(session.highlighted == [order[4]])
        session.stepFullScreen(-1, animated: true)
        #expect(session.focusedID == order[3])

        // Closed before it lands, it lands on the shot opened.
        session.closeFullScreen()
        animations.finish()
        session.highlightOnly(order[0])
        session.openFullScreen(on: order[2])
        session.placeFullScreenPhoto()
        session.closeFullScreen()
        #expect(session.focusedID == order[2])
        #expect(session.highlighted == [order[2]])
    }

    @Test func closingBeforeThePhotoIsUpEndsAtOnce() async throws {
        let (session, order, animations) = try await makeSession()
        session.highlightOnly(order[0])
        session.openFullScreen()
        session.closeFullScreen()
        #expect(session.fullScreenPhase == .closed)
        #expect(session.fullScreenID == nil)
        // The view coming up late starts nothing.
        session.fullScreenPlaced(session.fullScreenPresentation)
        #expect(!session.fullScreenPresented)
        #expect(animations.pending.isEmpty)
    }

    @Test func closingAsThePhotoGrowsTurnsItBack() async throws {
        let (session, order, animations) = try await makeSession()
        session.highlightOnly(order[0])
        session.openFullScreen()
        session.placeFullScreenPhoto()
        session.closeFullScreen()
        #expect(session.fullScreenPhase == .closing)
        #expect(!session.fullScreenPresented)
        #expect(session.viewedID == nil)
        // The growing finishing late doesn't open it.
        animations.finishOldest()
        #expect(session.fullScreenPhase == .closing)
        animations.finish()
        #expect(session.fullScreenPhase == .closed)
        #expect(session.fullScreenID == nil)
        #expect(session.focusedID == order[0])
    }

    @Test func openingTheSameShotAsItClosesTurnsItBack() async throws {
        let (session, order, animations) = try await makeSession()
        open(order[2], in: session, animations)
        let presentation = session.fullScreenPresentation
        session.closeFullScreen()
        session.toggleFullScreen()
        #expect(session.fullScreenPhase == .opening)
        #expect(session.fullScreenPresented)
        #expect(session.fullScreenPresentation == presentation)
        // The shrink it turned back from, finishing, closes nothing.
        animations.finishOldest()
        #expect(session.fullScreenID == order[2])
        animations.finish()
        #expect(session.fullScreenPhase == .open)

        session.closeFullScreen()
        session.highlightOnly(order[2])
        session.openFullScreen()
        #expect(session.fullScreenPhase == .opening)
        #expect(session.fullScreenPresentation == presentation)
    }

    @Test func aTapOnAnotherShotAsOneClosesOpensIt() async throws {
        let (session, order, animations) = try await makeSession()
        open(order[0], in: session, animations)
        let presentation = session.fullScreenPresentation
        session.closeFullScreen()
        session.highlightOnly(order[3])
        session.openFullScreen()
        #expect(session.fullScreenID == order[3])
        #expect(session.fullScreenPhase == .opening)
        #expect(session.fullScreenPresentation == presentation + 1)
        #expect(!session.fullScreenPresented)
        animations.finish()
        #expect(session.fullScreenPhase == .opening)
        #expect(session.fullScreenID == order[3])
        session.placeFullScreenPhoto()
        animations.finish()
        #expect(session.fullScreenPhase == .open)
        #expect(session.focusedID == order[3])
    }

    @Test func openingOrClosingTwiceIsOnce() async throws {
        let (session, order, animations) = try await makeSession()
        session.highlightOnly(order[1])
        session.openFullScreen()
        session.openFullScreen()
        let presentation = session.fullScreenPresentation
        session.placeFullScreenPhoto()
        animations.finish()
        session.openFullScreen()
        #expect(session.fullScreenPresentation == presentation)
        #expect(session.fullScreenPhase == .open)

        session.closeFullScreen()
        session.closeFullScreen()
        #expect(animations.pending.count == 1)
        animations.finish()
        #expect(session.fullScreenPhase == .closed)
        session.closeFullScreen()
        #expect(session.fullScreenPhase == .closed)
    }

    @Test func stepsAsThePhotoGrowsAreTakenOnceItLands() async throws {
        let (session, order, animations) = try await makeSession()
        session.highlightOnly(order[1])
        session.openFullScreen()
        session.stepFullScreen(1, animated: true)
        session.placeFullScreenPhoto()
        session.stepFullScreen(1, animated: true)
        session.stepFullScreen(1, animated: true)
        session.stepFullScreen(-1, animated: true)
        #expect(session.fullScreenID == order[1])
        animations.finish()
        #expect(session.fullScreenPhase == .open)
        #expect(session.fullScreenID == order[3])

        // Closed before it lands, they're dropped.
        session.closeFullScreen()
        animations.finish()
        session.openFullScreen(on: order[0])
        session.placeFullScreenPhoto()
        session.stepFullScreen(1, animated: true)
        session.closeFullScreen()
        session.openFullScreen(on: order[0])
        animations.finish()
        session.placeFullScreenPhoto()
        animations.finish()
        #expect(session.fullScreenID == order[0])
    }

    /// A swipe on the photo as it shrinks back moves nothing; the arrow keys act on the grid.
    @Test func stepsAsThePhotoShrinksBackLeaveFullScreenAlone() async throws {
        let (session, order, animations) = try await makeSession()
        open(order[1], in: session, animations)
        session.closeFullScreen()
        session.stepFullScreen(1, animated: true)
        session.showInFullScreen(order[3])
        #expect(session.fullScreenID == order[1])
        #expect(session.focusedID == order[1])
        session.moveFocus(.right)
        #expect(session.fullScreenID == order[1])
        #expect(session.focusedID == order[2])
        animations.finish()
        #expect(session.fullScreenPhase == .closed)
        #expect(session.focusedID == order[2])
    }

    @Test func aPulledCardEndsFullScreenFromAnyPhase() async throws {
        for phase in [CardSession.FullScreenPhase.opening, .open, .closing] {
            let (session, order, animations) = try await makeSession()
            session.highlightOnly(order[0])
            session.openFullScreen()
            session.placeFullScreenPhoto()
            if phase != .opening { animations.finishOldest() }
            if phase == .closing { session.closeFullScreen() }
            try #require(session.fullScreenPhase == phase)
            session.endInteraction()
            #expect(session.fullScreenPhase == .closed, "from \(phase)")
            #expect(session.fullScreenID == nil, "from \(phase)")
            #expect(!session.fullScreenPresented, "from \(phase)")
            #expect(session.fullScreenTile == nil, "from \(phase)")
            // Nothing that was under way comes back.
            animations.finish()
            #expect(session.fullScreenPhase == .closed, "from \(phase)")
            #expect(session.fullScreenID == nil, "from \(phase)")
        }
    }
}

/// The photo hands over to its tile only once it has all but reached it.
struct LandingTests {
    @Test func completesOnceWithinItsFraction() {
        let landing = Landing(duration: 0.3, within: 0.003)
        let spring = Spring(duration: 0.3, bounce: 0)
        #expect(landing.landed > 0.3 && landing.landed < 0.45)
        #expect(1 - spring.value(target: 1.0, time: landing.landed) <= 0.003)
        #expect(1 - spring.value(target: 1.0, time: landing.landed - 0.002) > 0.003)
    }
}
