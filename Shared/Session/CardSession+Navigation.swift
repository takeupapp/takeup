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

    /// The big image switches instantly; only the filmstrip animates (see `lastStepAnimated`). A
    /// step while the photo is still growing waits for it to land: a new photo can't take over
    /// the growing from the one under way, and would appear at full size.
    func stepFullScreen(_ step: Int, animated: Bool) {
        if fullScreenPhase == .opening {
            fullScreenStepsWaiting += step
            return
        }
        guard let viewedID, let index = fullScreenOrder.firstIndex(of: viewedID) else { return }
        guard fullScreenOrder.indices.contains(index + step) else {
            // Past either end of a burst, on to the shots around its stack.
            if openBurst != nil { leaveBurstView(step: step) }
            return
        }
        stepDirection = step
        showInFullScreen(fullScreenOrder[index + step], animated: animated)
    }

    /// Steps on after a decision, to the next shot that can be decided.
    func advanceFullScreen(_ step: Int) {
        guard fullScreenPhase != .opening, let viewedID else { return stepFullScreen(step, animated: true) }
        if let next = nextToCull(from: viewedID, step: step, in: fullScreenOrder) {
            stepDirection = step
            showInFullScreen(next)
        } else if openBurst != nil {
            leaveBurstView(step: step, afterDeciding: true)
        }
    }

    /// The user picking a shot in the filmstrip: culling carries on the way they jumped.
    func pickInFullScreen(_ id: MediaItem.ID, animated: Bool = true) {
        if let from = fullScreenIndex(of: fullScreenID), let to = fullScreenIndex(of: id), from != to {
            stepDirection = to > from ? 1 : -1
        }
        showInFullScreen(id, animated: animated)
    }

    /// Shows a shot in full screen, leaving which way culling moves on as it was.
    func showInFullScreen(_ id: MediaItem.ID, animated: Bool = true) {
        // Not while closing: the filmstrip can still land a tap or a scroll then.
        guard viewedID != nil, fullScreenOrder.contains(id) else { return }
        // Nor once the photo is growing, which another shot would cut short.
        guard fullScreenPhase != .opening || !fullScreenPresented else { return }
        lastStepAnimated = animated
        fullScreenID = id
        // Until the photo has landed, the grid catches up later (see `catchUpGrid`).
        if fullScreenPhase == .open { catchUpGrid() }
        prefetchNeighbors()
    }

    /// Puts the grid's cursor on the shot full screen is on, as it will be when full screen
    /// closes. Browsing a picked-out set keeps it intact; otherwise the grid's highlight follows
    /// along. Left until the photo has landed and covers the grid, as the grid and the window
    /// around it redraw for it, which held up the photo growing.
    private func catchUpGrid() {
        guard let id = fullScreenID else { return }
        if focusedID != id { focusedID = id }
        if highlighted.count <= 1, highlighted != [id] { highlighted = [id] }
        if anchorID != id, highlighted.count <= 1 { anchorID = id }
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
    /// row always does, identified by its index.
    func rowKey(for id: MediaItem.ID?) -> Int? {
        rows.position(of: id)?.row
    }

    /// Room kept around a focused shot's row for its focus ring, when the grid scrolls to it.
    static let ringMargin: CGFloat = 10

    /// Opens full screen on the cursor's shot, or closes it, as Space does. While full screen is
    /// closing, opens it again: on the same shot, the photo turns back from where it is.
    func toggleFullScreen() {
        switch fullScreenPhase {
        case .opening, .open: closeFullScreen()
        case .closed, .closing: openFullScreen()
        }
    }

    /// Opens full screen on a tile's shot, as a tap on it does: nothing if full screen is open or
    /// opening already.
    func openFullScreen(on id: MediaItem.ID) {
        guard fullScreenPhase == .closed || fullScreenPhase == .closing else { return }
        // Several picked out would step through those; this is only the one.
        if highlighted.count > 1 { highlightOnly(id) }
        present(displayOrder.map(\.id), at: id)
    }

    /// Opens full screen on the cursor's shot unless it's already open or opening, as Space does.
    ///
    /// With several shots picked out, full screen opens on the first and steps through only
    /// those, as Quick Look does in Finder.
    func openFullScreen() {
        guard fullScreenPhase == .closed || fullScreenPhase == .closing else { return }
        let order = displayOrder.map(\.id)
        let picked = order.filter(highlighted.contains)
        if picked.count > 1 {
            present(picked, at: picked[0])
        } else if let focusedID {
            present(order, at: focusedID)
        }
    }

    /// Opens full screen stepping through `order`, on `start`. The photo is put up over its tile,
    /// and grows once it's on screen there (see `fullScreenPlaced`). Done already if it's open or
    /// opening; while it's closing, the same shot turns back and another takes over from it.
    func present(_ order: [MediaItem.ID], at start: MediaItem.ID) {
        switch fullScreenPhase {
        case .opening, .open:
            return
        case .closing where fullScreenID == start:
            fullScreenOrder = order
            fullScreenClosesInPlace = false
            fullScreenPhase = .opening
            layout.follow(nil)
            prefetchNeighbors()
            grow()
            return
        case .closing, .closed:
            break
        }
        let handingOver = fullScreenPhase == .closing
        fullScreenGeneration += 1
        fullScreenOrder = order
        let change = { [self] in
            fullScreenID = start
            fullScreenPresentation += 1
        }
        if handingOver {
            // The photo on its way back fades where it is, under the new one, rather than
            // vanishing; the new one grows out of its own tile all the same.
            withAnimation(.easeOut(duration: 0.2), change)
        } else {
            change()
        }
        fullScreenTile = layout.tiles[start].flatMap { layout.viewport.intersects($0) ? $0 : nil }
        fullScreenClosesInPlace = false
        fullScreenPresented = false
        fullScreenStepsWaiting = 0
        fullScreenPhase = .opening
        layout.follow(nil)
        prefetchNeighbors()
    }

    /// Full screen's view has put the photo over its tile, for it to grow from, however long the
    /// view took to make.
    func fullScreenPlaced(_ presentation: Int) {
        guard presentation == fullScreenPresentation, fullScreenPhase == .opening, !fullScreenPresented else { return }
        grow()
    }

    private func grow() {
        fullScreenGeneration += 1
        let generation = fullScreenGeneration
        animateFullScreen(Self.opening, { [self] in fullScreenPresented = true }, { [weak self] in
            guard let self, generation == fullScreenGeneration, fullScreenPhase == .opening else { return }
            fullScreenPhase = .open
            catchUpGrid()
            let steps = fullScreenStepsWaiting
            fullScreenStepsWaiting = 0
            for _ in 0..<abs(steps) { stepFullScreen(steps.signum(), animated: true) }
        }, { [weak self] in
            guard let self, generation == fullScreenGeneration, fullScreenPhase == .open else { return }
            fullScreenSettled = true
        })
    }

    /// Closes full screen, as its Close button, Esc and pulling the photo down do: the grid scrolls
    /// to the last shot viewed, at once and out of sight, and the photo shrinks back into its
    /// tile there. While the photo is still growing it turns back from where it is. In the burst
    /// view, goes back out to the stack instead.
    func closeFullScreen() {
        guard fullScreenPhase == .opening || fullScreenPhase == .open else { return }
        if openBurst != nil {
            closeBurstView()
            return
        }
        fullScreenGeneration += 1
        fullScreenPhase = .closing
        fullScreenStepsWaiting = 0
        lookAhead?.cancel()
        catchUpGrid()
        let last = focusedID
        keepToWhatIsShown()
        fullScreenClosesInPlace = focusedID != last
        if !fullScreenClosesInPlace, highlighted.count <= 1, let focusedID {
            highlightOnly(focusedID)
        }
        guard fullScreenPresented else {
            // Not yet grown, the photo is still just over its tile.
            finishClosing()
            return
        }
        fullScreenTile = fullScreenClosesInPlace ? nil : tileAfterScrolling(to: focusedID)
        scrollRequest += 1
        if let shot = focusedID, !fullScreenClosesInPlace {
            layout.follow(shot) { [weak self] frame in self?.fullScreenTileMoved(to: frame) }
        }
        shrink(Self.closing) { $0.fullScreenPresented = false }
    }

    /// Where `id`'s tile will be once the grid has scrolled to it, as `scrollRequest` asks the
    /// grid to: worked out from the layout, so the photo can start back at once rather than wait
    /// for the grid to say where the tile went.
    private func tileAfterScrolling(to id: MediaItem.ID?) -> CGRect? {
        let rows = rows
        guard let id, let frame = rows.frame(of: id) else { return nil }
        guard let delta = layout.scrollDelta(toShow: frame, margin: Self.ringMargin) else {
            return layout.tiles[id]
        }
        return layout.tileFrame(frame, scrolledBy: delta)
    }

    /// The tile moved from where the photo is headed, as when a bar comes or goes, or the grid
    /// scrolled differently than worked out: the photo heads there instead, from where it is.
    private func fullScreenTileMoved(to frame: CGRect) {
        guard fullScreenPhase == .closing, !fullScreenClosesInPlace else { return }
        if let tile = fullScreenTile,
           abs(tile.minX - frame.minX) + abs(tile.minY - frame.minY) + abs(tile.width - frame.width) + abs(tile.height - frame.height) <= 1 { return }
        shrink(Self.closing) { $0.fullScreenTile = frame }
    }

    private func shrink(_ animation: Animation, _ change: @escaping (CardSession) -> Void) {
        fullScreenGeneration += 1
        let generation = fullScreenGeneration
        animateFullScreen(animation, { [self] in change(self) }, { [weak self] in
            guard let self, generation == fullScreenGeneration, fullScreenPhase == .closing else { return }
            withAnimation(.easeOut(duration: 0.2)) { finishClosing() }
        }, {})
    }

    /// The photo is back in its tile: it goes, the tile under it shows again, and full screen's
    /// view fades off it.
    private func finishClosing() {
        fullScreenGeneration += 1
        layout.follow(nil)
        fullScreenID = nil
        fullScreenPhase = .closed
    }

    /// What the user was in the middle of goes with the shots it was about, as when the card is
    /// pulled: full screen, from whatever phase it's in, Select mode, and a drag-select or sweep,
    /// whose gesture may never end.
    func endInteraction() {
        lookAhead?.cancel()
        fullScreenGeneration += 1
        layout.follow(nil)
        fullScreenID = nil
        fullScreenPhase = .closed
        fullScreenPresented = false
        fullScreenTile = nil
        fullScreenClosesInPlace = false
        fullScreenStepsWaiting = 0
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
