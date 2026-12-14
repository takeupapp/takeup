// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Where things currently sit in the window (`LayoutTracker.space`). Written by the grid as it lays
/// out and read when a keyboard move needs to know whether its destination is visible.
/// Deliberately not observable: updating it must not trigger another layout pass.
final class LayoutTracker {
    var viewport: CGRect = .zero
    nonisolated static let content = "grid-content"
    /// Full screen's filmstrip, in the window's coordinates.
    var filmstrip: CGRect = .zero
    /// How tall full screen's controls under the photo last were, which the photo is fitted above.
    var fullScreenControls: CGFloat = 0
    /// Where the grid is scrolled to.
    var scroll = ScrollGeometry(contentOffset: .zero, contentSize: .zero, contentInsets: EdgeInsets(), containerSize: .zero)
    var tiles: [MediaItem.ID: CGRect] = [:] {
        didSet {
            guard let followed, let frame = tiles[followed.id], frame != followed.frame else { return }
            self.followed?.frame = frame
            followed.moved(frame)
        }
    }
    /// The tile told about as it moves, while the full-screen photo flies back into it.
    private var followed: (id: MediaItem.ID, frame: CGRect?, moved: (CGRect) -> Void)?
    /// Frame of the grid's rows, while there are any.
    var grid: CGRect?
    /// The same, in the grid's scrolling content (`LayoutTracker.content`), which scrolling doesn't move.
    var gridInContent: CGRect?
    /// Where `space` starts in the window, for placing touches UIKit reports in window
    /// coordinates.
    var windowOrigin: CGPoint = .zero

    /// Whether a tile is clear of the bars over the grid, with `margin` to spare, so the grid has
    /// no need to scroll to it. Worked out in the content, as `scrollDelta` does: on the iPhone the
    /// grid's frame already stops at the bars while its insets count them too.
    func isClear(_ tile: CGRect, margin: CGFloat) -> Bool {
        guard let grid, let gridInContent, viewport.minX <= tile.minX, tile.maxX <= viewport.maxX else { return false }
        let top = tile.minY - grid.minY + gridInContent.minY
        let bottom = tile.maxY - grid.minY + gridInContent.minY
        let insets = scroll.contentInsets
        return top - margin >= scroll.visibleRect.minY + insets.top && bottom + margin <= scroll.visibleRect.maxY - insets.bottom
    }

    /// How far the grid has to scroll, down or up, to show `frame`, a tile's frame among the
    /// grid's rows, with `margin` around it clear of the bars: only as far as it must, and to the
    /// very top for the first row, which brings what's above it back into view too. Nil before
    /// the grid has been laid out.
    func scrollDelta(toShow frame: CGRect, margin: CGFloat) -> CGFloat? {
        guard let grid = gridInContent else { return nil }
        // In the content's coordinates, in which the scroll view reports what it shows. The
        // insets cover the toolbar and the bars below.
        let offset = scroll.contentOffset.y
        let insets = scroll.contentInsets
        let top = grid.minY + frame.minY - margin
        let bottom = grid.minY + frame.maxY + margin
        let visibleTop = scroll.visibleRect.minY + insets.top
        let visibleBottom = scroll.visibleRect.maxY - insets.bottom
        let delta = if frame.minY == 0 {
            -insets.top - offset
        } else if top < visibleTop {
            top - visibleTop
        } else if bottom > visibleBottom {
            // A row taller than the space shows its top.
            min(bottom - visibleBottom, top - visibleTop)
        } else {
            0.0
        }
        // The scroll view goes no further than its content does.
        let lowest = max(-insets.top, scroll.contentSize.height - scroll.containerSize.height + insets.bottom)
        let scrolled = min(max(offset + delta, -insets.top), lowest) - offset
        // The scroll view rounds where it rests to the pixel, which leaves a shot just scrolled to
        // a fraction of a point off; scrolling by that much still lays out a large card's rows
        // again, just as full screen starts to close.
        return abs(scrolled) < 1 ? 0 : scrolled
    }

    /// Where a tile whose frame among the grid's rows is `frame` will be in `space` once the grid
    /// has scrolled down by `delta`.
    func tileFrame(_ frame: CGRect, scrolledBy delta: CGFloat) -> CGRect? {
        grid.map { frame.offsetBy(dx: $0.minX, dy: $0.minY - delta) }
    }

    /// Calls `moved` whenever the tile of `id` is laid out somewhere else, until told to stop
    /// with nil.
    func follow(_ id: MediaItem.ID?, moved: @escaping (CGRect) -> Void = { _ in }) {
        followed = id.map { ($0, tiles[$0], moved) }
    }

    /// A point in the window, in `space`.
    func point(fromWindow point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - windowOrigin.x, y: point.y - windowOrigin.y)
    }

    nonisolated static let space = "window"
}
