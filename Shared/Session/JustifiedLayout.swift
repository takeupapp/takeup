// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics

/// Rows of equal height in which every shot keeps its true aspect ratio and each full row is
/// scaled to fill the width exactly, as in Photos or Immich.
nonisolated struct JustifiedLayout: Sendable {
    struct Row: Sendable {
        let index: Int
        let items: [MediaItem]
        let frames: [CGRect]
    }

    let rows: [Row]
    let height: CGFloat
    /// Where each shot sits, so the grid's keyboard and drag handling needn't search the rows.
    private let positions: [MediaItem.ID: (row: Int, column: Int)]

    /// Panoramas and very tall crops are clamped so one shot can't take over a row.
    static let aspectRange: ClosedRange<Double> = 0.5...3

    init(items: [MediaItem], width: CGFloat, rowHeight: CGFloat, spacing: CGFloat) {
        var rows: [Row] = []
        var y: CGFloat = 0
        var pending: [MediaItem] = []

        func aspect(_ item: MediaItem) -> CGFloat {
            CGFloat(min(max(item.aspectRatio, Self.aspectRange.lowerBound), Self.aspectRange.upperBound))
        }
        func place(_ row: [MediaItem], height: CGFloat) {
            var x: CGFloat = 0
            let frames = row.map { item in
                let frame = CGRect(x: x, y: y, width: aspect(item) * height, height: height)
                x += frame.width + spacing
                return frame
            }
            rows.append(Row(index: rows.count, items: row, frames: frames))
            y += height + spacing
        }

        func fittedHeight(_ row: [MediaItem]) -> CGFloat {
            let gaps = spacing * CGFloat(row.count - 1)
            return rowHeight * (width - gaps) / row.reduce(0) { $0 + aspect($1) * rowHeight }
        }

        for item in items {
            pending.append(item)
            let height = fittedHeight(pending)
            guard height <= rowHeight else { continue }
            // The shot that overfills the row either joins it, shrinking it, or starts the next
            // one, leaving this one to grow; whichever keeps the row nearer the target height.
            let without = Array(pending.dropLast())
            if !without.isEmpty, fittedHeight(without) - rowHeight < rowHeight - height {
                place(without, height: fittedHeight(without))
                pending = [item]
            } else {
                place(pending, height: height)
                pending = []
            }
        }
        // The last, partly filled row keeps the target height rather than stretching.
        if !pending.isEmpty { place(pending, height: rowHeight) }

        self.init(rows: rows, height: max(y - spacing, 0))
    }

    /// Square tiles, as many to a row as fit at about `side` points, as in Photos: on a phone,
    /// a justified row can leave a shot too narrow for the buttons in its corners.
    init(squares items: [MediaItem], width: CGFloat, side: CGFloat, spacing: CGFloat) {
        let columns = max(Int((width + spacing) / (side + spacing)), 3)
        let fitted = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let rows = stride(from: 0, to: items.count, by: columns).enumerated().map { index, start in
            let row = Array(items[start..<min(start + columns, items.count)])
            let y = CGFloat(index) * (fitted + spacing)
            let frames = row.indices.map { CGRect(x: CGFloat($0) * (fitted + spacing), y: y, width: fitted, height: fitted) }
            return Row(index: index, items: row, frames: frames)
        }
        self.init(rows: rows, height: rows.last?.frames.first.map(\.maxY) ?? 0)
    }

    private init(rows: [Row], height: CGFloat) {
        self.rows = rows
        self.height = height
        var positions: [MediaItem.ID: (row: Int, column: Int)] = [:]
        for row in rows {
            for (column, item) in row.items.enumerated() where positions[item.id] == nil {
                positions[item.id] = (row.index, column)
            }
        }
        self.positions = positions
    }

    func frame(of id: MediaItem.ID) -> CGRect? {
        position(of: id).map { rows[$0.row].frames[$0.column] }
    }

    func position(of id: MediaItem.ID?) -> (row: Int, column: Int)? {
        id.flatMap { positions[$0] }
    }

    /// The shot in `row` whose centre is horizontally closest to `x`.
    func nearest(toX x: CGFloat, inRow row: Int) -> MediaItem? {
        guard rows.indices.contains(row) else { return nil }
        let candidates = zip(rows[row].items, rows[row].frames)
        return candidates.min { abs($0.1.midX - x) < abs($1.1.midX - x) }?.0
    }
}
