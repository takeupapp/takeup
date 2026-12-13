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
    /// Where the grid is scrolled to.
    var scroll = ScrollGeometry(contentOffset: .zero, contentSize: .zero, contentInsets: EdgeInsets(), containerSize: .zero)
    var tiles: [MediaItem.ID: CGRect] = [:]
    /// Frame of the grid's rows, while there are any.
    var grid: CGRect?
    /// The same, in the grid's scrolling content (`LayoutTracker.content`), which scrolling doesn't move.
    var gridInContent: CGRect?
    /// Where `space` starts in the window, for placing touches UIKit reports in window
    /// coordinates.
    var windowOrigin: CGPoint = .zero

    /// Whether a tile is clear of the bars over the grid, with `margin` to spare, so the grid has
    /// no need to scroll to it.
    func isClear(_ tile: CGRect, margin: CGFloat) -> Bool {
        let insets = scroll.contentInsets
        let clear = CGRect(x: viewport.minX, y: viewport.minY + insets.top,
                           width: viewport.width, height: viewport.height - insets.top - insets.bottom)
        return clear.insetBy(dx: 0, dy: margin).contains(tile)
    }

    /// A point in the window, in `space`.
    func point(fromWindow point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - windowOrigin.x, y: point.y - windowOrigin.y)
    }

    nonisolated static let space = "window"
}
