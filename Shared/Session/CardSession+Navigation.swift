// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension CardSession {
    // MARK: Keyboard navigation

    enum Direction { case left, right, up, down }

    /// `animated` is false for key repeats, so holding an arrow flies through shots instead of
    /// starting a slide that never gets to finish. `extend` (⇧) grows the highlighted range.
    func moveFocus(_ direction: Direction, animated: Bool = true, extend: Bool = false) {
        if viewedID != nil {
            stepFullScreen(direction == .left || direction == .up ? -1 : 1, animated: animated)
            return
        }
        let shots = displayOrder
        guard !shots.isEmpty else { return }
        guard let index = shots.firstIndex(where: { $0.id == focusedID }) else {
            highlightOnly(shots[0].id)
            return
        }
        let start = focusedID
        stepDirection = direction == .left || direction == .up ? -1 : 1
        switch direction {
        case .left:
            if index > 0 { focusedID = shots[index - 1].id }
        case .right:
            if index < shots.count - 1 { focusedID = shots[index + 1].id }
        case .up, .down:
            focusedID = verticalNeighbor(going: direction == .down ? 1 : -1)?.id ?? focusedID
        }
        guard let focusedID else { return }
        if extend {
            anchorID = anchorID ?? start
            highlighted = range(from: anchorID ?? focusedID, to: focusedID)
        } else {
            highlightOnly(focusedID)
        }
    }

    /// The shot in the row above or below whose centre is closest to the focused shot's.
    private func verticalNeighbor(going step: Int) -> MediaItem? {
        let rows = rows
        guard let focusedID, let (row, _) = rows.position(of: focusedID), let x = rows.frame(of: focusedID)?.midX else { return nil }
        return rows.nearest(toX: x, inRow: row + step)
    }

    /// The big image switches instantly; only the filmstrip animates (see `lastStepAnimated`).
    func stepFullScreen(_ step: Int, animated: Bool) {
        guard let index = fullScreenOrder.firstIndex(of: fullScreenID ?? "") else { return }
        guard fullScreenOrder.indices.contains(index + step) else {
            // Past either end of a burst, on to the shots around its stack.
            if openBurst != nil { leaveBurstView(step: step) }
            return
        }
        stepDirection = step
        showInFullScreen(fullScreenOrder[index + step], animated: animated)
    }

    /// Jumps full screen to a shot, e.g. one clicked in the filmstrip.
    func showInFullScreen(_ id: MediaItem.ID, animated: Bool = true) {
        // Not while closing: the filmstrip can still land a tap or a scroll then.
        guard viewedID != nil, fullScreenOrder.contains(id) else { return }
        lastStepAnimated = animated
        fullScreenID = id
        focusedID = id
        // Browsing a picked-out set keeps it intact; otherwise the grid follows along.
        if highlighted.count <= 1 { highlighted = [id] }
        prefetchNeighbors()
    }

    /// The shots full screen steps through, in order, for the filmstrip. Kept from step to step,
    /// as several views ask on every one and a card can hold thousands.
    var fullScreenShots: [MediaItem] { fullScreenList.shots }

    /// Where a shot is in `fullScreenShots`.
    func fullScreenIndex(of id: MediaItem.ID?) -> Int? { id.flatMap { fullScreenList.index[$0] } }

    private var fullScreenList: (shots: [MediaItem], index: [MediaItem.ID: Int]) {
        // Read either way, so views asking are told when they change. Unchanged, each is the same
        // array as before, which compares at once.
        let order = fullScreenOrder
        let items = items
        if let cache = fullScreenCache, cache.order == order, cache.items == items { return (cache.shots, cache.index) }
        let shots = order.compactMap(item)
        let index = Dictionary(shots.enumerated().map { ($1.id, $0) }) { first, _ in first }
        fullScreenCache = (order, items, shots, index)
        return (shots, index)
    }

    /// The grid builds rows lazily, so a shot far off screen has no view to scroll to yet; its
    /// row always does.
    func rowKey(for id: MediaItem.ID?) -> String? {
        rows.position(of: id).map { Self.rowKey($0.row) }
    }

    static func rowKey(_ row: Int) -> String { "row#\(row)" }

    /// Opening puts the full-screen image over its tile first and grows it on the next frame;
    /// closing shrinks it back before removing it, so the photo appears to lift off the grid.
    ///
    /// With several shots picked out, full screen opens on the first and steps through only
    /// those, as Quick Look does in Finder. On close, the grid scrolls to the last shot viewed
    /// before it shrinks back into its tile.
    func toggleFullScreen() {
        if fullScreenID == nil {
            let order = displayOrder.map(\.id)
            let picked = order.filter(highlighted.contains)
            if picked.count > 1 {
                present(picked, at: picked[0])
            } else if let focusedID {
                present(order, at: focusedID)
            }
        } else if openBurst != nil, !fullScreenIsClosing {
            closeBurstView()
        } else if fullScreenPresented, !fullScreenIsClosing {
            fullScreenIsClosing = true
            fullScreenPhase = .closing
            lookAhead?.cancel()
            let last = focusedID
            keepToWhatIsShown()
            fullScreenClosesInPlace = focusedID != last
            if !fullScreenClosesInPlace, highlighted.count <= 1, let focusedID {
                highlightOnly(focusedID)
            }
            // Where the grid scrolls to the tile, even one only under a bar, the image waits to
            // shrink into it until it's where it will stay.
            let onScreen = focusedID.flatMap { layout.tiles[$0] }.map { layout.isClear($0, margin: 10) } ?? false
            scrollRequest += 1
            let close = { [self] in
                withAnimation(Self.closing) {
                    fullScreenPresented = false
                }
                // Timed rather than in the animation's completion, which on the iPhone's square
                // grid didn't arrive until the window closed. Whatever changed meanwhile, unless
                // full screen opened again: left in place, unseen, it took every touch.
                Task { [self] in
                    try? await Task.sleep(for: Self.closingTime)
                    if fullScreenIsClosing, !fullScreenPresented {
                        withAnimation(.easeOut(duration: 0.2)) { fullScreenID = nil }
                        fullScreenPhase = .closed
                    }
                }
            }
            if onScreen {
                close()
            } else {
                // Let the scroll land so the shot has a tile on screen to shrink into. It isn't
                // animated, so that's usually the next frame or two; the photo hangs till then.
                let shot = focusedID
                Task {
                    for _ in 0..<8 {
                        try? await Task.sleep(for: .milliseconds(8))
                        if let tile = shot.flatMap({ layout.tiles[$0] }), layout.isClear(tile, margin: 0) { break }
                    }
                    close()
                }
            }
        }
    }

    /// Opens full screen stepping through `order`, on `start`.
    func present(_ order: [MediaItem.ID], at start: MediaItem.ID) {
        fullScreenOrder = order
        focusedID = start
        fullScreenID = start
        fullScreenIsClosing = false
        fullScreenPhase = .opening
        prefetchNeighbors()
        Task {
            try? await Task.sleep(for: .milliseconds(16))
            guard fullScreenID != nil else { return }
            withAnimation(.snappy(duration: 0.32)) { fullScreenPresented = true }
            try? await Task.sleep(for: .milliseconds(400))
            if fullScreenPhase == .opening, fullScreenPresented { fullScreenPhase = .open }
        }
    }

    /// What the user was in the middle of goes with the shots it was about, as when the card is
    /// pulled: full screen, Select mode, and a drag-select or sweep, whose gesture may never end.
    func endInteraction() {
        lookAhead?.cancel()
        fullScreenID = nil
        fullScreenPresented = false
        fullScreenPhase = .closed
        fullScreenClosesInPlace = false
        openBurst = nil
        burstReturn = nil
        isPicking = false
        marquee = nil
        marqueeBase = []
        endSweep()
    }

    /// Full-size images for the shots the user is likely to step to next: up to 8 ahead and 3
    /// behind in the direction they're moving, nearest first. Restarted on every step so the
    /// loader always works on what's closest.
    func prefetchNeighbors() {
        guard let id = fullScreenID else { return }
        lookAhead?.cancel()
        // Decoding the neighbours' HEIF photos shares the hardware HEVC decoder with the clip, so
        // they wait for its first frame (see `clipReady`).
        guard item(id)?.kind != .video || readyClip == id else { return }
        let flat = fullScreenShots
        guard let index = fullScreenIndex(of: fullScreenID) else { return }
        let ahead = (1...8).map { index + $0 * stepDirection }
        let behind = (1...3).map { index - $0 * stepDirection }
        var order: [Int] = []
        for i in 0..<8 {
            order.append(ahead[i])
            if i % 2 == 1, i / 2 < behind.count { order.append(behind[i / 2]) }
        }
        // The player draws clips at full size itself.
        let neighbors = order.filter(flat.indices.contains).map { flat[$0] }.filter { $0.kind == .photo }
        lookAhead = Task { await Thumbnails.shared.prefetch(neighbors, maxPixelSize: Thumbnails.fullSize) }
    }

    /// Plays or pauses the clip open in full screen; false if no clip is.
    func togglePlayback() -> Bool {
        guard item(fullScreenID)?.kind == .video else { return false }
        playbackToggles += 1
        return true
    }

    /// The full-screen clip has its first frame on screen.
    func clipReady(_ id: MediaItem.ID) {
        readyClip = id
        if id == fullScreenID { prefetchNeighbors() }
    }
}
