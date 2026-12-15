// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Takeup

struct BurstGroupingTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// `precise` dates it to a fraction of a second, as most cameras do; otherwise `seconds` should be whole.
    private func shot(_ stem: String, _ seconds: Double, folder: String = "100MSDCF", kind: MediaKind = .photo, dated: Bool = true,
                      precise: Bool = true, drive: DriveMode? = nil) -> MediaItem {
        let file = CardFile(url: URL(filePath: "/card/DCIM/\(folder)/\(stem).\(kind == .photo ? "JPG" : "MP4")"), size: 1)
        return MediaItem(id: "/DCIM/\(folder)/\(stem)", stem: stem, files: [file], kind: kind, captureDate: start.addingTimeInterval(seconds),
                         displayFile: file, aspectRatio: 1.5, exifDate: dated ? "2023:11:14 22:13:20" : nil,
                         exifSubsecond: dated && precise ? "0" : nil, drive: drive)
    }

    private func stems(_ bursts: [[MediaItem]]) -> [[String]] { bursts.map { $0.map(\.stem) } }

    @Test func framesUnderHalfASecondApartMakeABurstAndALongerGapEndsIt() {
        let shots = [shot("A1", 0), shot("A2", 0.1), shot("A3", 0.2), shot("A4", 0.35), shot("B1", 2), shot("B2", 2.4), shot("B3", 2.8)]
        #expect(stems(Bursts.group(shots.shuffled())) == [["A1", "A2", "A3", "A4"], ["B1", "B2", "B3"]])
    }

    /// As at a portrait session, or a speech.
    @Test func pressingTheShutterForEachFrameIsNoBurst() {
        #expect(Bursts.group([shot("A1", 0), shot("A2", 0.7), shot("A3", 1.5), shot("A4", 2.2)]).isEmpty)
    }

    @Test func aBurstCarriesOnThroughAStallButNotALongerOne() {
        let shots = [shot("A1", 0), shot("A2", 0.1), shot("A3", 0.2), shot("A4", 1.1), shot("A5", 1.2), shot("S1", 2.4)]
        #expect(stems(Bursts.group(shots)) == [["A1", "A2", "A3", "A4", "A5"]])
        // Not before it has shown itself to be a burst.
        #expect(Bursts.group([shot("B1", 0), shot("B2", 0.1), shot("B3", 1), shot("B4", 1.9)]).isEmpty)
    }

    @Test func framesInWholeSecondsMakeABurstOnlyAtTwoASecondOrMore() {
        let burst = [shot("A1", 0, precise: false), shot("A2", 0, precise: false), shot("A3", 1, precise: false), shot("A4", 1, precise: false)]
        let singles = [shot("S1", 10, precise: false), shot("S2", 11, precise: false), shot("S3", 12, precise: false)]
        #expect(stems(Bursts.group(burst + singles)) == [["A1", "A2", "A3", "A4"]])
    }

    @Test func theCamerasDriveModeDecides() {
        let continuous = [shot("A1", 0, precise: false, drive: .continuous), shot("A2", 1, precise: false, drive: .continuous),
                          shot("A3", 2, precise: false, drive: .continuous)]
        let single = [shot("S1", 10, drive: .single), shot("S2", 10.1, drive: .single), shot("S3", 10.2, drive: .single)]
        #expect(stems(Bursts.group(continuous + single)) == [["A1", "A2", "A3"]])
    }

    @Test func anIPhonesBurstsGoByTheirNames() {
        let shots = [shot("A1", 0, drive: .burst("A")), shot("A2", 0.1, drive: .burst("A")), shot("A3", 0.9, drive: .burst("A")),
                     shot("B1", 1.0, drive: .burst("B")), shot("B2", 1.1, drive: .burst("B")), shot("B3", 1.2, drive: .burst("B"))]
        #expect(stems(Bursts.group(shots)) == [["A1", "A2", "A3"], ["B1", "B2", "B3"]])
    }

    @Test func twoFramesAreNotABurst() {
        #expect(Bursts.group([shot("A1", 0), shot("A2", 0.1), shot("B1", 10)]).isEmpty)
    }

    @Test func framesInTheSameSecondGoByTheirNumbers() {
        let shots = [shot("DSC00003", 0, precise: false), shot("DSC00001", 0, precise: false), shot("DSC00002", 0, precise: false)]
        #expect(stems(Bursts.group(shots)) == [["DSC00001", "DSC00002", "DSC00003"]])
    }

    /// Two cameras' folders, shooting at the same moments.
    @Test func aBurstStaysInItsFolder() {
        let shots = [shot("A1", 0), shot("B1", 0, folder: "101MSDCF"), shot("A2", 0.1), shot("B2", 0.1, folder: "101MSDCF"),
                     shot("A3", 0.2), shot("B3", 0.2, folder: "101MSDCF")]
        #expect(stems(Bursts.group(shots)) == [["A1", "A2", "A3"], ["B1", "B2", "B3"]])
    }

    @Test func onlyPhotosTheCameraDatedAreFrames() {
        let clip = [shot("A1", 0), shot("A2", 0.1), shot("A3", 0.2, kind: .video), shot("A4", 0.3), shot("A5", 0.4)]
        #expect(Bursts.group(clip).isEmpty)
        let undated = [shot("A1", 0), shot("A2", 0.1, dated: false), shot("A3", 0.2)]
        #expect(Bursts.group(undated).isEmpty)
    }

    @Test func eachFrameKnowsItsPlace() throws {
        let index = BurstIndex(Bursts.group([shot("A1", 0), shot("A2", 0.1), shot("A3", 0.2), shot("S1", 9)]))
        let place = try #require(index.place(of: "/DCIM/100MSDCF/A2"))
        #expect(place.position == 2)
        #expect(place.count == 3)
        #expect(place.id == "/DCIM/100MSDCF/A1")
        #expect(index.place(of: "/DCIM/100MSDCF/S1") == nil)
    }
}

/// A card of camera-dated photos: DSC00001–4 a burst, DSC00005 on its own, DSC00006–8 a burst.
/// Its bursts are spread out, each frame a tile, as `ids` lists them.
@MainActor
func makeBurstCard() async throws -> (CardSession, ids: [MediaItem.ID]) {
    let root = URL.testFolder.appending(path: "bursts-\(UUID().uuidString)")
    let folder = root.appending(path: "DCIM/100MSDCF")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let taken = [("12:00:00", "10"), ("12:00:00", "30"), ("12:00:00", "50"), ("12:00:00", "70"), ("12:00:10", "00"),
                 ("12:00:20", "00"), ("12:00:20", "25"), ("12:00:20", "50")]
    for (n, (time, subsecond)) in taken.enumerated() {
        try burstPhoto(taken: "2026:11:01 \(time)", subsecond: subsecond).write(to: folder.appending(path: "DSC0000\(n + 1).JPG"))
    }
    let session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")),
                              photos: PhotosPicks(fileURL: root.appending(path: "photos.json")))
    await session.open(root)
    session.shotOrder = ShotOrder(key: .captureDate, ascending: true)
    session.stacksBursts = false
    return (session, session.displayOrder.map(\.id))
}

private func burstPhoto(taken: String, subsecond: String) throws -> Data {
    let context = try #require(CGContext(data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    let exif = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken, kCGImagePropertyExifSubsecTimeOriginal: subsecond]] as CFDictionary
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), exif)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

@MainActor
struct BurstSessionTests {
    private func rejected(_ session: CardSession) -> Set<MediaItem.ID> {
        Set(session.allShots(in: .rejected).map(\.id))
    }

    @Test func burstsShowOnlyInCaptureDateOrderAndCanBeHidden() async throws {
        let (session, ids) = try await makeBurstCard()
        #expect(session.burst(of: ids[1])?.position == 2)
        #expect(session.burst(of: ids[1])?.count == 4)
        #expect(session.burst(of: ids[4]) == nil)
        #expect(session.burst(of: ids[7])?.position == 3)

        session.shotOrder = ShotOrder(key: .captureDate, ascending: false)
        #expect(session.burst(of: ids[1])?.position == 2)
        session.shotOrder = ShotOrder(key: .fileName, ascending: true)
        #expect(session.burst(of: ids[1]) == nil)
        #expect(!session.perform("b", command: false))

    }

    @Test func bKeepsTheShotRejectsTheRestOfItsBurstAndMovesOn() async throws {
        let (session, ids) = try await makeBurstCard()
        session.highlightOnly(ids[1])
        #expect(session.perform("b", command: false))
        #expect(rejected(session) == [ids[0], ids[2], ids[3]])
        // Past the burst, to the next shot to judge.
        #expect(session.focusedID == ids[4])
        #expect(session.highlighted == [ids[4]])
        #expect(session.displayOrder.map(\.id) == ids)
    }

    @Test func bMovesOnTheWayTheUserWasGoing() async throws {
        let (session, ids) = try await makeBurstCard()
        session.highlightOnly(ids[3])
        session.moveFocus(.left)
        #expect(session.perform("b", command: false))
        #expect(rejected(session) == [ids[0], ids[1], ids[3]])
        // Nothing is before the burst, so it turns around to the shot after it.
        #expect(session.focusedID == ids[4])

        session.highlightOnly(ids[7])
        session.moveFocus(.left)
        #expect(session.perform("b", command: false))
        #expect(session.focusedID == ids[4])
    }

    @Test func bKeepsAFrameThatWasRejected() async throws {
        let (session, ids) = try await makeBurstCard()
        session.mark([ids[5]], rejected: true)
        session.highlightOnly(ids[5])
        session.keepOnlyThis()
        #expect(rejected(session) == [ids[6], ids[7]])
    }

    @Test func keepingOnlySeveralKeepsThemAll() async throws {
        let (session, ids) = try await makeBurstCard()
        session.click(ids[1], modifiers: [])
        session.click(ids[2], modifiers: .command)
        session.click(ids[4], modifiers: .command)
        #expect(session.perform("b", command: false))
        #expect(rejected(session) == [ids[0], ids[3]])
        // Several stay picked out, as with X.
        #expect(session.highlighted == [ids[1], ids[2], ids[4]])
    }

    @Test func bOnAShotInNoBurstDoesNothing() async throws {
        let (session, ids) = try await makeBurstCard()
        session.highlightOnly(ids[4])
        #expect(!session.perform("b", command: false))
        #expect(rejected(session).isEmpty)
        #expect(session.focusedID == ids[4])
    }

    @Test func keepOnlyThisIsUndoneAndRedoneAsOneStep() async throws {
        let (session, ids) = try await makeBurstCard()
        session.mark([ids[1]], rejected: true)
        session.highlightOnly(ids[1])
        session.keepOnlyThis()
        #expect(session.undoTitle == "Undo Keep Only This")

        session.undo()
        #expect(rejected(session) == [ids[1]])
        #expect(session.highlighted == Set(ids[0...3]))
        #expect(session.undoTitle == "Undo Reject")

        session.redo()
        #expect(rejected(session) == [ids[0], ids[2], ids[3]])
        #expect(session.undoTitle == "Undo Keep Only This")
        session.undo()
        session.undo()
        #expect(rejected(session).isEmpty)
    }

    @Test func shiftBPicksOutTheBurstForXToReject() async throws {
        let (session, ids) = try await makeBurstCard()
        session.highlightOnly(ids[6])
        #expect(session.perform("B", command: false, shift: true))
        #expect(session.highlighted == Set(ids[5...7]))
        #expect(session.focusedID == ids[6])
        session.toggleRejected()
        #expect(rejected(session) == Set(ids[5...7]))
    }

    @Test func bInFullScreenMovesPastTheBurst() async throws {
        let (session, ids) = try await makeBurstCard()
        session.highlightOnly(ids[2])
        session.openFullScreenAtOnce()
        #expect(session.perform("b", command: false))
        #expect(session.fullScreenID == ids[4])
        #expect(rejected(session) == [ids[0], ids[1], ids[3]])
        // ⇧B picks out shots in the grid, not in full screen.
        session.showInFullScreen(ids[6])
        #expect(!session.perform("B", command: false, shift: true))
    }

    @Test func shiftXRejectsAndMovesOnEvenInFullScreen() async throws {
        let (session, ids) = try await makeBurstCard()
        session.highlightOnly(ids[0])
        session.openFullScreenAtOnce()
        #expect(session.perform("X", command: false, shift: true))
        #expect(rejected(session) == [ids[0]])
        #expect(session.fullScreenID == ids[1])
        // Plain X stays with auto-advance off.
        session.setAutoAdvances(false, saving: false)
        _ = session.perform("x", command: false)
        #expect(session.fullScreenID == ids[1])
        // ⇧X never keeps a reject.
        #expect(session.perform("X", command: false, shift: true))
        #expect(rejected(session) == [ids[0], ids[1]])
        #expect(session.fullScreenID == ids[2])
    }

    @Test func shiftXInTheGridMovesOnPastAReject() async throws {
        let (session, ids) = try await makeBurstCard()
        session.mark([ids[4]], rejected: true)
        session.highlightOnly(ids[4])
        #expect(session.perform("X", command: false, shift: true))
        #expect(rejected(session) == [ids[4]])
        #expect(session.focusedID == ids[5])
    }

    /// The Rejects tab shows DSC00001 and 3; DSC00002 and 4 are keepers it hides.
    @Test func nothingIsDoneToAFrameTheTabHides() async throws {
        let (session, ids) = try await makeBurstCard()
        session.mark([ids[0], ids[2]], rejected: true)
        session.tab = .rejected
        // A frame's place doesn't change with the tab.
        #expect(session.burst(of: ids[2])?.position == 3)
        #expect(session.burst(of: ids[2])?.count == 4)
        session.highlightOnly(ids[0])
        session.keepOnlyThis()
        #expect(rejected(session) == [ids[2]])
    }

    @Test func theLineJoinsFramesSideBySide() async throws {
        let (session, ids) = try await makeBurstCard()
        session.gridWidth = 10_000
        #expect(session.burstBand(of: ids[0]) == BurstBand(position: 1, count: 4, joinsLeading: false, joinsTrailing: true))
        #expect(session.burstBand(of: ids[1]) == BurstBand(position: 2, count: 4, joinsLeading: true, joinsTrailing: true))
        #expect(session.burstBand(of: ids[3]) == BurstBand(position: 4, count: 4, joinsLeading: true, joinsTrailing: false))
        #expect(session.burstBand(of: ids[4]) == nil)
        #expect(session.burstBand(of: ids[5])?.joinsLeading == false)
    }

    @Test func theLineCarriesOnAcrossARowBreak() async throws {
        let (session, ids) = try await makeBurstCard()
        // Narrow enough that the burst wraps, whether rows are justified or the iPhone's three squares.
        session.gridWidth = 1
        #expect(ids[1...3].contains { session.rows.position(of: $0)?.column == 0 })
        #expect(session.burstBand(of: ids[0]) == BurstBand(position: 1, count: 4, joinsLeading: false, joinsTrailing: true))
        #expect(session.burstBand(of: ids[1]) == BurstBand(position: 2, count: 4, joinsLeading: true, joinsTrailing: true))
        #expect(session.burstBand(of: ids[2]) == BurstBand(position: 3, count: 4, joinsLeading: true, joinsTrailing: true))
        #expect(session.burstBand(of: ids[3]) == BurstBand(position: 4, count: 4, joinsLeading: true, joinsTrailing: false))
    }
}

@MainActor @Suite(.serialized)
struct BurstAccessibilityTests {
    @Test func aFrameSaysItsPlaceAndCanBeKeptAlone() async throws {
        let (session, ids) = try await makeBurstCard()
        // The sort menu's setting, which the workspace passes on.
        Sandbox.defaults.set(false, forKey: Bursts.stackedKey)
        defer { Sandbox.defaults.removeObject(forKey: Bursts.stackedKey) }
        let window = try await AccessibleWindow(CardWorkspace(session: session) { EmptyView() }.coordinateSpace(.named(LayoutTracker.space)))
        defer { window.close() }
        let stem = try #require(session.item(ids[1])).stem
        #expect(try window.find(stem).value?.contains("Burst, 2 of 4") == true)
        #expect(try window.find(try #require(session.item(ids[4])).stem).value?.contains("Burst") == false)

        try await window.perform("Keep Only This in Burst", on: stem)
        #expect(Set(session.allShots(in: .rejected).map(\.id)) == [ids[0], ids[2], ids[3]])
        try await window.perform("Reject Burst", on: stem)
        #expect(Set(session.allShots(in: .rejected).map(\.id)) == Set(ids[0...3]))
        try await window.perform("Keep Burst", on: stem)
        #expect(session.allShots(in: .rejected).isEmpty)
        try await window.perform("Select Burst", on: stem)
        #expect(session.highlighted == Set(ids[0...3]))
    }
}

@MainActor
struct BurstStackTests {
    private func rejected(_ session: CardSession) -> Set<MediaItem.ID> {
        Set(session.allShots(in: .rejected).map(\.id))
    }

    /// The card with its bursts stacked: tiles DSC00001, DSC00005 and DSC00006.
    private func stackedCard() async throws -> (CardSession, ids: [MediaItem.ID]) {
        let (session, ids) = try await makeBurstCard()
        session.stacksBursts = true
        return (session, ids)
    }

    @Test func aBurstIsOneTileStandingForItsFrames() async throws {
        let (session, ids) = try await stackedCard()
        #expect(session.displayOrder.map(\.id) == [ids[0], ids[4], ids[5]])
        #expect(session.tabShots.map(\.id) == ids)
        let stack = try #require(session.stack(of: ids[0]))
        #expect(stack.frames.map(\.id) == Array(ids[0...3]))
        #expect(stack.kept == 4)
        #expect(session.stack(of: ids[4]) == nil)
        #expect(session.stack(of: ids[1]) == nil)
    }

    @Test func selectingAStackedBurstPicksOutItsTileWithoutSpreadingIt() async throws {
        let (session, ids) = try await stackedCard()
        session.highlightOnly(ids[0])
        #expect(session.highlightBurst())
        #expect(session.displayOrder.map(\.id) == [ids[0], ids[4], ids[5]])
        #expect(session.highlighted == [ids[0]])
    }

    @Test func xOnAStackRejectsTheBurstAndKeepsWhatItHadKeptAgain() async throws {
        let (session, ids) = try await stackedCard()
        session.keepOnly([ids[2]])
        #expect(rejected(session) == [ids[0], ids[1], ids[3]])
        // Its keeper is now on top.
        #expect(session.stack(of: ids[0])?.cover.id == ids[2])

        session.highlightOnly(ids[0])
        session.toggleRejected()
        #expect(rejected(session) == Set(ids[0...3]))
        #expect(session.tileRoute(of: try #require(session.item(ids[0]))) == .nowhere)
        session.highlightOnly(ids[0])
        session.toggleRejected()
        #expect(rejected(session) == [ids[0], ids[1], ids[3]])
    }

    /// Full screen on the shot between the stacks, then left onto the first.
    private func onFirstStack(_ session: CardSession, _ ids: [MediaItem.ID]) {
        session.highlightOnly(ids[4])
        session.openFullScreenAtOnce()
        session.moveFocus(.left)
    }

    @Test func spaceOpensAStackInFullScreenAndReturnGoesIntoItsFrames() async throws {
        let (session, ids) = try await stackedCard()
        session.highlightOnly(ids[0])
        #expect(session.perform(.space, command: false))
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[0])
        #expect(session.fullScreenShots.map(\.id) == [ids[0], ids[4], ids[5]])

        #expect(session.perform(.return, command: false))
        #expect(session.openBurst == ids[0])
        #expect(session.fullScreenShots.map(\.id) == Array(ids[0...3]))
        #expect(session.fullScreenID == ids[0])
        // Return does nothing more inside, nor on a shot that's no stack.
        #expect(!session.perform(.return, command: false))
    }

    @Test func returnInTheGridGoesIntoAStackByWayOfFullScreen() async throws {
        let (session, ids) = try await stackedCard()
        session.highlightOnly(ids[4])
        #expect(!session.perform(.return, command: false))
        session.highlightOnly(ids[5])
        #expect(session.perform(.return, command: false))
        #expect(session.openBurst == ids[5])
        #expect(session.fullScreenShots.map(\.id) == Array(ids[5...7]))
        // Out one level, to the stack among the grid's shots.
        #expect(session.perform(.escape, command: false))
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[5])
        #expect(session.fullScreenShots.map(\.id) == [ids[0], ids[4], ids[5]])
    }

    @Test func escapeAndSpaceEachGoOutOneLevel() async throws {
        let (session, ids) = try await stackedCard()
        onFirstStack(session, ids)
        session.openBurstView(ids[0])
        session.moveFocus(.right)
        #expect(session.perform(.space, command: false))
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[0])
        session.openBurstView(ids[0])
        #expect(session.perform(.escape, command: false))
        #expect(session.fullScreenID == ids[0])
        // Once it has grown out of its tile, which closing waits for.
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.perform(.escape, command: false))
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.fullScreenID == nil)
        #expect(session.focusedID == ids[0])
    }

    @Test func insideABurstXAndSwipesActOnEachFrameAtOnce() async throws {
        let (session, ids) = try await stackedCard()
        onFirstStack(session, ids)
        session.openBurstView(ids[0])
        #expect(session.perform("X", command: false, shift: true))
        #expect(rejected(session) == [ids[0]])
        #expect(session.fullScreenID == ids[1])
        session.decide(.destination)
        #expect(session.fullScreenID == ids[2])
        session.setAutoAdvances(false, saving: false)
        #expect(session.perform("x", command: false))
        #expect(rejected(session) == [ids[0], ids[2]])
        #expect(session.fullScreenID == ids[2])
        session.undo()
        #expect(rejected(session) == [ids[0]])
        // Leaving changes nothing.
        session.closeBurstView()
        #expect(rejected(session) == [ids[0]])
        #expect(session.stack(of: ids[0])?.kept == 3)
    }

    @Test func steppingPastEitherEndOfABurstCarriesOnInFullScreen() async throws {
        let (session, ids) = try await stackedCard()
        onFirstStack(session, ids)
        session.openBurstView(ids[0])
        for _ in 0..<3 { session.moveFocus(.right) }
        #expect(session.fullScreenID == ids[3])
        session.moveFocus(.right)
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[4])

        session.moveFocus(.left)
        session.openBurstView(ids[0])
        session.moveFocus(.left)
        // Nothing comes before the stack, so it stops on it.
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[0])
    }

    @Test func shiftXOnABurstsLastFrameMovesOnPastIt() async throws {
        let (session, ids) = try await stackedCard()
        onFirstStack(session, ids)
        session.openBurstView(ids[0])
        session.showInFullScreen(ids[3])
        #expect(session.perform("X", command: false, shift: true))
        #expect(rejected(session) == [ids[3]])
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[4])
    }

    @Test func bInsideABurstKeepsOnlyTheFrameAndMovesPastTheStack() async throws {
        let (session, ids) = try await stackedCard()
        session.highlightOnly(ids[0])
        session.openFullScreenAtOnce()
        session.openBurstView(ids[0])
        session.showInFullScreen(ids[2])
        #expect(session.perform("b", command: false))
        #expect(rejected(session) == [ids[0], ids[1], ids[3]])
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == ids[4])
        #expect(session.undoTitle == "Undo Keep Only This")

        // Going back, a settled burst opens on its keeper.
        session.moveFocus(.left)
        session.openBurstView(ids[0])
        #expect(session.fullScreenID == ids[2])
    }

    /// The burst opens on its first frame, which is the stack's own tile, so only the order
    /// changing can tell the filmstrip to show the frames.
    @Test func openingAStackFromFullScreenRedrawsTheFilmstrip() async throws {
        let (session, ids) = try await stackedCard()
        onFirstStack(session, ids)
        #expect(session.fullScreenID == ids[0])
        let changed = Flag()
        withObservationTracking { _ = session.fullScreenShots } onChange: { changed.set(true) }
        session.openBurstView(ids[0])
        #expect(session.fullScreenID == ids[0])
        #expect(changed.isSet)
    }

    @Test func settlingABurstCarriesOnTheWayTheUserWasGoing() async throws {
        let (session, ids) = try await stackedCard()
        // Backwards onto the first stack, with nothing before it to go on to.
        onFirstStack(session, ids)
        session.openBurstView(ids[0])
        #expect(session.perform("b", command: false))
        #expect(session.fullScreenID == ids[0])

        // Forwards onto the last, with nothing after it, though the last step inside was back.
        session.moveFocus(.right)
        session.moveFocus(.right)
        #expect(session.fullScreenID == ids[5])
        session.openBurstView(ids[5])
        session.moveFocus(.right)
        session.moveFocus(.left)
        #expect(session.perform("b", command: false))
        #expect(session.fullScreenID == ids[5])
        #expect(session.stepDirection == 1)
    }

    @Test func aStackInTheRejectsTabStandsForItsRejectedFrames() async throws {
        let (session, ids) = try await stackedCard()
        session.keepOnly([ids[1]])
        session.tab = .rejected
        #expect(session.displayOrder.map(\.id) == [ids[0]])
        let stack = try #require(session.stack(of: ids[0]))
        #expect(stack.frames.map(\.id) == [ids[0], ids[2], ids[3]])
        #expect(stack.kept == 0)
        session.highlightOnly(ids[0])
        session.openFullScreenAtOnce()
        session.openBurstView(ids[0])
        #expect(session.fullScreenShots.map(\.id) == [ids[0], ids[2], ids[3]])
        #expect(session.perform("c", command: false))
        #expect(rejected(session) == [ids[2], ids[3]])
    }

    @Test func pullingTheCardWhileInsideABurstEndsIt() async throws {
        let (session, ids) = try await stackedCard()
        onFirstStack(session, ids)
        session.openBurstView(ids[0])
        session.close()
        #expect(session.openBurst == nil)
        #expect(session.fullScreenID == nil)
        #expect(session.burstViewFrames.isEmpty)
    }

    @Test func bOnAStackKeepsTheFrameOnTop() async throws {
        let (session, ids) = try await stackedCard()
        session.highlightOnly(ids[0])
        #expect(session.perform("b", command: false))
        #expect(rejected(session) == Set(ids[1...3]))
        #expect(session.focusedID == ids[4])
    }
}

extension BurstAccessibilityTests {
    @Test func aStackSaysHowManyFramesItKeeps() async throws {
        let (session, ids) = try await makeBurstCard()
        let window = try await AccessibleWindow(CardWorkspace(session: session) { EmptyView() }.coordinateSpace(.named(LayoutTracker.space)))
        defer { window.close() }
        let tile = try #require(window.elements.first { $0.label?.contains("Burst of 4, all kept") == true })
        let stem = try #require(tile.label?.components(separatedBy: ",").first)
        try await window.perform("Reject", on: stem)
        #expect(Set(session.allShots(in: .rejected).map(\.id)) == Set(ids[0...3]))
    }
}

@MainActor @Suite(.serialized)
struct BurstPhotosTests {
    init() { Sandbox.defaults.set(true, forKey: PhotosOption.key) }

    @Test func pInsideABurstSendsTheFrameToPhotosAlone() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let (session, ids) = try await makeBurstCard()
        session.stacksBursts = true
        #expect(session.offersPhotos)
        session.highlightOnly(ids[0])
        session.openFullScreenAtOnce()
        session.openBurstView(ids[0])
        session.showInFullScreen(ids[1])
        #expect(session.perform("v", command: false))
        let frames = try ids[0...3].map { try #require(session.item($0)) }
        #expect(frames.map(session.isForPhotos) == [false, true, false, false])
        // Photos on a reject keeps it.
        session.setAutoAdvances(false, saving: false)
        session.showInFullScreen(ids[2])
        #expect(session.perform("x", command: false))
        #expect(session.perform("v", command: false))
        #expect(session.route(of: frames[2]) == .destinationAndPhotos)
    }

    @Test func aStackGoesToPhotosOnlyOnceEveryKeeperDoes() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let (session, ids) = try await makeBurstCard()
        session.stacksBursts = true
        let tile = try #require(session.item(ids[0]))
        session.keepOnly([ids[1], ids[2]])
        session.send([ids[1]], to: .destinationAndPhotos)
        #expect(session.tileRoute(of: tile) == .destination)
        session.send([ids[2]], to: .destinationAndPhotos)
        #expect(session.tileRoute(of: tile) == .destinationAndPhotos)
        // Photos on the stack acts on its keepers, not its rejects.
        session.togglePhotos([ids[0]])
        #expect(session.tileRoute(of: tile) == .destination)
        #expect(Set(session.allShots(in: .rejected).map(\.id)) == [ids[0], ids[3]])
    }

    /// The filmstrip and grid read Settings once for all their tiles, and must agree with each tile asked alone.
    @Test func routesWithSettingsReadOnceAreTheSame() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let (session, ids) = try await makeBurstCard()
        session.stacksBursts = true
        session.keepOnly([ids[1], ids[2]])
        session.send([ids[1]], to: .destinationAndPhotos)
        for shots in [ids, [ids[2]]] {
            session.send(shots, to: .destinationAndPhotos)
            let forPhotos = session.forPhotos
            for item in session.allShots(in: .selected) + session.allShots(in: .rejected) {
                #expect(session.tileRoute(of: item, forPhotos: forPhotos) == session.tileRoute(of: item))
                #expect(session.route(of: item, forPhotos: forPhotos) == session.route(of: item))
            }
            session.send([ids[0]], to: .nowhere)
        }
    }
}
