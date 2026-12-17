// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The distances between things, so that sheets, panels and tiles line up with one another.
enum Space {
    /// Between a title and the line under it.
    static let line: CGFloat = 3
    /// Between an icon and its words.
    static let icon: CGFloat = 10
    /// Around what's in a tile, and between rows in one.
    static let tile: CGFloat = 14
    /// Between the groups of a sheet.
    static let group: CGFloat = 20
    /// From a sheet's edge to what's in it.
    static let sheet: CGFloat = 24
}

enum Radius {
    static let tile: CGFloat = 12
    /// Of a box within a tile.
    static let inner: CGFloat = 8
}

extension Font {
    static let sheetTitle = Font.title2.weight(.semibold)
    static let rowTitle = Font.body.weight(.medium)
}

/// The symbols that mean one thing wherever they're shown.
nonisolated enum Symbol {
    static let keepIn = "hand.raised.fill"
    static let done = "checkmark.circle.fill"
    static let trouble = "exclamationmark.triangle.fill"
    static let waiting = "clock"
    static let upload = "arrow.up.circle.fill"
    static let toCome = "circle"
}

nonisolated extension Double {
    /// Rounded down, so that it never says 100 before everything is done.
    var wholePercent: Int { self >= 1 ? 100 : max(0, Int(self * 100)) }
}

extension View {
    /// A group of rows on a sheet, set off from its background.
    func sheetTile() -> some View {
        padding(Space.tile)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.surface, in: .rect(cornerRadius: Radius.tile))
    }
}
