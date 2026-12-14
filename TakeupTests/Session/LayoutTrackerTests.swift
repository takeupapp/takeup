// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import Testing
@testable import Takeup

/// Where the grid scrolls to show a tile, and where that leaves the tile, which closing full screen
/// works out before the grid has moved.
@MainActor
struct LayoutTrackerTests {
    /// As the iPhone's grid measures: its frame stops at the bars, which its insets count too.
    private func phoneGrid() -> LayoutTracker {
        let layout = LayoutTracker()
        layout.viewport = CGRect(x: 0, y: 116, width: 402, height: 675)
        layout.scroll = ScrollGeometry(contentOffset: CGPoint(x: 0, y: -116), contentSize: CGSize(width: 402, height: 3000),
                                       contentInsets: EdgeInsets(top: 116, leading: 0, bottom: 83, trailing: 0),
                                       containerSize: CGSize(width: 402, height: 675))
        layout.gridInContent = CGRect(x: 0, y: 56, width: 402, height: 2900)
        layout.grid = CGRect(x: 0, y: 172, width: 402, height: 2900)
        return layout
    }

    private func scroll(_ layout: LayoutTracker, by delta: CGFloat) {
        layout.scroll.contentOffset.y += delta
        layout.grid?.origin.y -= delta
    }

    @Test func aTileScrolledToIsClearOfTheBarsWhereItWasWorkedOutToBe() throws {
        let layout = phoneGrid()
        for row in [0, 1, 4, 9, 20] {
            let frame = CGRect(x: 134.7, y: CGFloat(row) * 134.7, width: 132.7, height: 132.7)
            let delta = try #require(layout.scrollDelta(toShow: frame, margin: CardSession.ringMargin))
            let expected = try #require(layout.tileFrame(frame, scrolledBy: delta))
            scroll(layout, by: delta)
            #expect(layout.tileFrame(frame, scrolledBy: 0) == expected, "row \(row)")
            #expect(layout.isClear(expected, margin: CardSession.ringMargin), "row \(row)")
            #expect(layout.scrollDelta(toShow: frame, margin: CardSession.ringMargin) == 0, "row \(row)")
        }
    }

    @Test func aTileUnderABarIsntClear() throws {
        let layout = phoneGrid()
        // Partly under the bottom bar, though inside the grid's frame.
        let visibleBottom = layout.scroll.visibleRect.maxY - layout.scroll.contentInsets.bottom - layout.gridInContent!.minY
        let under = CGRect(x: 0, y: visibleBottom - 40, width: 132.7, height: 132.7)
        let tile = try #require(layout.tileFrame(under, scrolledBy: 0))
        #expect(layout.viewport.contains(tile))
        #expect(!layout.isClear(tile, margin: 0))
        let delta = try #require(layout.scrollDelta(toShow: under, margin: 0))
        #expect(delta > 0)
        scroll(layout, by: delta)
        #expect(layout.isClear(try #require(layout.tileFrame(under, scrolledBy: 0)), margin: 0))
    }

    @Test func theGridScrollsNoFurtherThanItsContent() throws {
        let layout = phoneGrid()
        layout.scroll.contentSize.height = 700
        let last = CGRect(x: 0, y: 560, width: 132.7, height: 132.7)
        let delta = try #require(layout.scrollDelta(toShow: last, margin: CardSession.ringMargin))
        #expect(abs(layout.scroll.contentOffset.y + delta - (700 - 675 + 83)) < 0.001)
    }
}
