// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Takeup

/// Real mouse events on the Mac's grid, in a window of its own: SwiftUI decides for itself which
/// parts of a scroll view get clicks.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
final class GridClickTests {
    private let session: CardSession
    private let window: NSWindow
    private static let size = CGSize(width: 900, height: 600)

    private struct Grid: View {
        let session: CardSession
        var body: some View {
            CardWorkspace(session: session) { EmptyView() }
                .coordinateSpace(.named(LayoutTracker.space))
        }
    }

    /// 40 shots, the 20 oldest of them rejected, so the grid is several windows tall.
    init() async throws {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        let folder = root.appending(path: "DCIM/100_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 10..<50 {
            let url = folder.appending(path: "DSCF00\(n).JPG")
            try Data(count: 100 + n).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(n) * 60)], ofItemAtPath: url.path)
        }
        session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")))
        await session.open(root)
        session.mark(session.displayOrder.suffix(20).map(\.id), rejected: true)
        window = try .showing(Grid(session: session).frame(width: Self.size.width, height: Self.size.height), size: Self.size)
        try await settle()
    }

    isolated deinit { window.close() }

    /// For what has no outcome to wait for: the grid laying out, or nothing happening at all.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }

    private func waitFor(_ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ outcome: () -> Bool) async throws {
        try await until(what, timeout: .seconds(5), sourceLocation: sourceLocation, outcome)
    }

    /// `point` is in `LayoutTracker.space`, from the top left.
    private func send(_ type: NSEvent.EventType, _ point: CGPoint) async throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: CGPoint(x: point.x, y: Self.size.height - point.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        // Queued rather than sent to the window, so it's AppKit's current event, as a tile's press asks for.
        NSApp.postEvent(event, atStart: false)
        try await Task.sleep(for: .milliseconds(20))
    }

    private func click(_ point: CGPoint) async throws {
        try await send(.leftMouseDown, point)
        try await send(.leftMouseUp, point)
    }

    private func drag(from start: CGPoint, to end: CGPoint) async throws {
        try await send(.leftMouseDown, start)
        for step in 1...8 {
            let part = CGFloat(step) / 8
            try await send(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
        }
        try await send(.leftMouseUp, end)
    }

    /// A little at a time, down only, as one long jump throws off SwiftUI's estimate of the height of
    /// rows it hasn't built yet.
    private func scroll(to y: CGFloat) async throws {
        func scrollView(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first
        }
        let found = try #require(scrollView(in: window.contentView!))
        while true {
            let now = found.contentView.bounds.minY
            let end = (found.documentView?.frame.height ?? 0) - found.contentView.bounds.height
            let next = min(now + 200, y, end)
            guard next > now + 0.5 else { break }
            found.contentView.scroll(to: CGPoint(x: 0, y: next))
            found.reflectScrolledClipView(found.contentView)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await settle()
    }

    private func scrollToEnd() async throws { try await scroll(to: .infinity) }

    /// Beside the shots, in the grid's margin.
    private static let margin: CGFloat = 10

    private func expectClicksClear(_ points: [CGPoint]) async throws {
        for point in points {
            // One in view, as the grid scrolls to a shot that isn't.
            let middle = session.layout.viewport.midY
            session.highlightOnly(try #require([0, 40, -40].lazy.compactMap { self.session.tile(at: CGPoint(x: 100, y: middle + $0)) }.first))
            try await settle()
            try await click(point)
            try await waitFor("A click at \(point) should clear the highlight") { session.highlighted.isEmpty }
        }
    }

    @Test func clickingAnywhereButAShotClearsTheHighlight() async throws {
        let margins = [10, 30, 50, 300].map { CGPoint(x: Self.margin, y: $0) }
        // The hint above the first row.
        try await expectClicksClear([CGPoint(x: 300, y: 20)] + margins)
        try await scroll(to: 1500)
        try await expectClicksClear([110, 300, 560].map { CGPoint(x: Self.margin, y: $0) })
    }

    @Test func clickingAroundTheEndOfTheGridClearsTheHighlight() async throws {
        try await scrollToEnd()
        let end = try #require(session.layout.grid).maxY
        try await expectClicksClear([110, 300, 560, 590].map { CGPoint(x: Self.margin, y: $0) })
        // Below the last row. SwiftUI ignores taps in the outermost 5 points of any view.
        try await expectClicksClear([CGPoint(x: 300, y: end + 10), CGPoint(x: 300, y: 594)])
    }

    /// A shot cut off by the window's bottom edge, clicked just above it. SwiftUI ignores
    /// clicks in the window's outermost 5 points.
    @Test func aShotIsPickedRightUpToTheGridsEdge() async throws {
        let point = CGPoint(x: 100, y: 590)
        var y: CGFloat = 1500
        while session.tile(at: point) == nil || session.tile(at: point) != session.tile(at: CGPoint(x: 100, y: 610)) {
            y += 40
            try #require(y < 4000, "No shot runs past the window's edge")
            try await scroll(to: y)
        }
        let id = try #require(session.tile(at: point))
        session.clearHighlight()
        try await click(point)
        try await waitFor("the shot is picked") { session.highlighted == [id] }
    }

    @Test func draggingSelectsFromAnywhereButAShot() async throws {
        // From the hint above the first row.
        session.clearHighlight()
        try await drag(from: CGPoint(x: 300, y: 10), to: CGPoint(x: 320, y: 200))
        try await waitFor("the drag picks shots") { !session.highlighted.isEmpty }

        // Not from a shot.
        session.clearHighlight()
        let shot = try #require(session.layout.tiles[session.displayOrder[0].id])
        try await drag(from: CGPoint(x: shot.midX, y: shot.midY), to: CGPoint(x: shot.midX + 30, y: shot.midY + 200))
        try await settle()
        #expect(session.highlighted == [session.displayOrder[0].id])

        // From below the last row, up, over selected shots and rejects alike.
        try await scrollToEnd()
        session.clearHighlight()
        try await drag(from: CGPoint(x: 300, y: 594), to: CGPoint(x: 320, y: 100))
        try await waitFor("the drag picks rejects too") {
            session.displayOrder.contains { session.highlighted.contains($0.id) && session.bucket(of: $0) == .rejected }
        }
    }

    @Test func theGridEndsAsFarFromTheBottomAsFromTheSides() async throws {
        try await scrollToEnd()
        let grid = try #require(session.layout.grid)
        #expect(abs(Self.size.height - grid.maxY - CardGridView.inset) < 1)
        #expect(abs(grid.minX - CardGridView.inset) < 1)
    }

    /// The ✕ in a tile's top right corner, shown on the cursor's shots.
    private func rejectButton(of id: MediaItem.ID) throws -> CGPoint {
        let tile = try #require(session.layout.tiles[id])
        return CGPoint(x: tile.maxX - 6 - TileRejectButton.size / 2, y: tile.minY + 6 + TileRejectButton.size / 2)
    }

    @Test func clickingAShotsRejectButtonRejectsItWithoutOpeningIt() async throws {
        let shown = session.displayOrder.prefix(2).map(\.id)
        session.highlightOnly(shown[0])
        try await settle()
        try await click(try rejectButton(of: shown[0]))
        try await settle()
        #expect(session.bucket(of: try #require(session.item(shown[0]))) == .rejected)
        #expect(session.highlighted == [shown[0]])
        #expect(session.fullScreenID == nil)
        try await click(try rejectButton(of: shown[0]))
        let first = try #require(session.item(shown[0]))
        try await waitFor("the shot is kept again") { session.bucket(of: first) == .selected }
    }

    @Test func clickingTheRejectButtonOnAPickedOutShotRejectsThemAll() async throws {
        let shown = session.displayOrder.prefix(3).map(\.id)
        session.highlightOnly(shown[0])
        session.click(shown[2], modifiers: .command)
        try await settle()
        try await click(try rejectButton(of: shown[2]))
        try await settle()
        let rejected = shown.filter { session.bucket(of: session.item($0)!) == .rejected }
        #expect(rejected == [shown[0], shown[2]])
        #expect(session.highlighted == [shown[0], shown[2]])
    }

    /// The grid may scroll to keep the next shot's ring in view, but nothing moves within it.
    @Test func rejectingLeavesEveryTileWhereItWas() async throws {
        let shown = session.displayOrder.prefix(4).map(\.id)
        func frames() throws -> [CGRect] {
            let tiles = try shown.map { try #require(session.layout.tiles[$0]) }
            return tiles.map { $0.offsetBy(dx: 0, dy: -tiles[0].minY) }
        }
        let before = try frames()
        session.highlightOnly(shown[1])
        _ = session.perform("x", command: false)
        try await settle()
        #expect(session.bucket(of: try #require(session.item(shown[1]))) == .rejected)
        #expect(try frames() == before)
        #expect(session.focusedID == shown[2])
    }
}
#endif
