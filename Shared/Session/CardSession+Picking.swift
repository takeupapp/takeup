// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension CardSession {
    // MARK: Picking out shots

    /// The grid's tiles, in order: every shot the tab shows, but a stacked burst's first.
    var displayOrder: [MediaItem] { ordered.tiles }

    /// Every shot the tab shows, in the grid's order, stacked bursts' frames included.
    var tabShots: [MediaItem] { ordered.shown }

    /// Whether a shot can be picked out with others. Not one already at the destination, which can't
    /// be decided, except in its own tab.
    func canPick(_ id: MediaItem.ID) -> Bool {
        tab == .onNAS || item(id).map { !isAlreadyThere($0) } ?? false
    }

    func highlightOnly(_ id: MediaItem.ID) {
        highlighted = [id]
        focusedID = id
        anchorID = id
    }

    /// Starts the keys' cursor on a shot as a card opens, showing it only when there are keys to
    /// move it: on a touch screen alone, a ring on the first shot reads as picking it out.
    func placeCursor(on id: MediaItem.ID) {
        if Keyboard.isAttached {
            highlightOnly(id)
        } else {
            focusedID = id
            anchorID = id
        }
    }

    /// Takes what the grid no longer shows out of what's picked out, and moves the cursor on from
    /// it, so nothing is done to a shot the user can't see.
    func keepToWhatIsShown() {
        let shown = Set(displayOrder.map(\.id))
        let picked = highlighted
        let pickable = picked.count > 1 || isPicking && !picked.isEmpty ? shown.filter(canPick) : shown
        if !picked.isSubset(of: pickable) { highlighted = picked.intersection(pickable) }
        if let anchorID, !shown.contains(anchorID) { self.anchorID = nil }
        guard let focusedID, !pickable.contains(focusedID) else { return }
        if highlighted.isEmpty, !picked.isEmpty, !isPicking,
           let next = nearestShown(to: focusedID) ?? displayOrder.first?.id {
            highlightOnly(next)
        } else {
            self.focusedID = displayOrder.first { highlighted.contains($0.id) }?.id
            anchorID = self.focusedID
        }
    }

    /// The first shot shown after `id` in the grid's order, or failing that the last one before it.
    private func nearestShown(to id: MediaItem.ID) -> MediaItem.ID? {
        let (all, _, shown) = ordered
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        let ids = Set(shown.map(\.id))
        let isShown = { (item: MediaItem) in ids.contains(item.id) }
        return (all[(index + 1)...].first(where: isShown) ?? all[..<index].last(where: isShown))?.id
    }

    /// Finder conventions: ⇧ picks the range from the last clicked shot, ⌘ adds or removes one.
    func click(_ id: MediaItem.ID, modifiers: PickModifiers) {
        if modifiers.contains(.shift), let anchor = anchorID ?? focusedID {
            highlighted = range(from: anchor, to: id)
            focusedID = id
        } else if modifiers.contains(.command) {
            guard canPick(id) else { return }
            highlighted = highlighted.filter(canPick)
            if highlighted.contains(id) { highlighted.remove(id) } else { highlighted.insert(id) }
            focusedID = id
            anchorID = id
        } else {
            highlightOnly(id)
        }
    }

    func clearHighlight() { highlighted = [] }

    /// A tap in Select mode: adds the shot or takes it out, as ⌘-click does.
    func togglePicked(_ id: MediaItem.ID) {
        guard canPick(id) else { return }
        click(id, modifiers: highlighted.isEmpty ? [] : .command)
    }

    /// In the iPad's Select mode, a finger dragged across shots, as in Photos: it picks out the
    /// run from the shot it started on to the one under the finger, or takes that run out if the
    /// first shot was already picked.
    func beginSweep(on id: MediaItem.ID) {
        guard let start = item(id), bucket(of: start) != .onNAS else { return }
        sweepStart = id
        sweepAdds = !highlighted.contains(id)
        sweepBase = highlighted
        sweep(to: id)
    }

    func sweep(to id: MediaItem.ID) {
        guard let sweepStart else { return }
        let run = range(from: sweepStart, to: id)
        let picked = sweepAdds ? sweepBase.union(run) : sweepBase.subtracting(run)
        if picked != highlighted { highlighted = picked }
        focusedID = id
        anchorID = sweepStart
    }

    func endSweep() { sweepStart = nil }

    var isSweeping: Bool { sweepStart != nil }

    func collapseHighlightToFocus() {
        if let focusedID { highlightOnly(focusedID) }
    }

    /// ⌘A picks out every shot the tab shows that can be.
    func highlightAll() {
        let shown = displayOrder.filter { canPick($0.id) }
        highlighted = Set(shown.map(\.id))
        anchorID = shown.first?.id
    }

    func range(from start: MediaItem.ID, to end: MediaItem.ID) -> Set<MediaItem.ID> {
        let order = displayOrder.map(\.id)
        guard let a = order.firstIndex(of: start), let b = order.firstIndex(of: end) else { return [end] }
        return Set(order[min(a, b)...max(a, b)].filter(canPick))
    }

    /// ⇧ or ⌘ keeps what is already picked out and adds to it.
    func beginMarquee(additive: Bool) {
        marqueeBase = additive ? highlighted : []
    }

    func updateMarquee(_ rect: CGRect) {
        marquee = rect
        // Not those scrolled out of sight, which the rectangle can be drawn over.
        let seen = rect.intersection(layout.viewport)
        let touched = Set(tileFrames().filter { $0.frame.intersects(seen) }.map(\.id))
        let hits = displayOrder.filter { touched.contains($0.id) && canPick($0.id) }
        // Every visible tile redraws when these change, so they're only set when they do.
        let picked = marqueeBase.union(hits.map(\.id))
        if picked != highlighted { highlighted = picked }
        if let first = hits.first, let last = hits.last {
            anchorID = first.id
            if focusedID != last.id { focusedID = last.id }
        }
    }

    func endMarquee() { marquee = nil }

    /// The shot whose tile is under `point`, in `LayoutTracker.space`.
    func tile(at point: CGPoint) -> MediaItem.ID? {
        tileFrames().first { $0.frame.contains(point) }?.id
    }

    /// The shot whose tile is under `point`, in the grid's scrolling content (`LayoutTracker.content`).
    func tile(atContent point: CGPoint) -> MediaItem.ID? {
        guard let grid = layout.gridInContent else { return nil }
        let local = CGPoint(x: point.x - grid.minX, y: point.y - grid.minY)
        for row in rows.rows {
            if let hit = zip(row.items, row.frames).first(where: { $0.1.contains(local) }) { return hit.0.id }
        }
        return nil
    }

    /// The shot nearest `point` in the grid's scrolling content (`LayoutTracker.content`), which
    /// holds still while the grid scrolls: the row level with it, or the nearest, then the shot in
    /// that row nearest sideways. So the gaps between shots and the margins carry a sweep on
    /// rather than stopping it.
    func sweepTile(atContent point: CGPoint) -> MediaItem.ID? {
        guard sweepStart != nil, let grid = layout.gridInContent else { return nil }
        let local = CGPoint(x: point.x - grid.minX, y: point.y - grid.minY)
        let rows = rows.rows.filter { !$0.frames.isEmpty }
        func distance(_ row: JustifiedLayout.Row) -> CGFloat {
            let top = row.frames[0].minY, bottom = row.frames[0].maxY
            return local.y < top ? top - local.y : local.y > bottom ? local.y - bottom : 0
        }
        guard let row = rows.min(by: { distance($0) < distance($1) }) else { return nil }
        return zip(row.items, row.frames).min { abs($0.1.midX - local.x) < abs($1.1.midX - local.x) }?.0.id
    }

    /// Where every tile sits right now, worked out from the row layout and the grid's current
    /// position rather than from frames the tiles reported, which go stale once a tile scrolls
    /// away or is redrawn elsewhere.
    private func tileFrames() -> [(id: MediaItem.ID, frame: CGRect)] {
        guard let grid = layout.grid else { return [] }
        return rows.rows.flatMap { row in
            zip(row.items, row.frames).map { ($0.id, $1.offsetBy(dx: grid.minX, dy: grid.minY)) }
        }
    }
}
