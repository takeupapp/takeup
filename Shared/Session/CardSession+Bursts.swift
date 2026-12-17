// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension CardSession {
    // MARK: Bursts

    /// Worked out from every shot up for culling, whichever tab is open, so a frame's place in its
    /// burst doesn't change with the tab.
    var burstIndex: BurstIndex {
        _ = (items, nasCopies, past)
        if let burstCache, burstCache.revision == sortingRevision { return burstCache.index }
        let index = past == nil ? BurstIndex(Bursts.group(items.filter { !isAlreadyThere($0) })) : BurstIndex()
        burstCache = (sortingRevision, index)
        return index
    }

    /// Whether the grid shows bursts, and offers what's done to them. Only in capture-date
    /// order, the only one that keeps a burst's frames side by side.
    var showingBursts: Bool { shotOrder.key == .captureDate && past == nil }

    /// A shot's place in its burst, while bursts are shown.
    func burst(of id: MediaItem.ID?) -> BurstIndex.Place? {
        showingBursts ? burstIndex.place(of: id) : nil
    }

    /// The frames of the bursts `ids` are in that the tab shows, in the grid's order.
    func burstFrames(of ids: [MediaItem.ID]) -> [MediaItem] {
        let bursts = Set(ids.compactMap { burst(of: $0)?.id })
        guard !bursts.isEmpty else { return [] }
        return tabShots.filter { burst(of: $0.id).map { bursts.contains($0.id) } ?? false }
    }

    /// B: keeps what a key acts on and rejects the other frames of its burst, then moves on past
    /// the burst, so one key settles a burst. Whether there was a burst to do it to.
    @discardableResult
    func keepOnlyThis() -> Bool {
        if openBurst != nil {
            guard let id = viewedID, keepOnly([id]) else { return false }
            leaveBurstView(step: burstReturn?.direction, afterDeciding: true)
            return true
        }
        let targets = targets
        // A stack keeps the frame on top of it.
        let ids = targets.map { openBurst == nil ? stack(of: $0.id)?.cover.id ?? $0.id : $0.id }
        return keepOnly(ids, movingOn: targets.count == 1)
    }

    /// Keeps `ids` and rejects every other frame of their bursts the tab shows; shots in no burst
    /// are left alone. Undone as one step.
    @discardableResult
    func keepOnly(_ ids: [MediaItem.ID], movingOn: Bool = false) -> Bool {
        guard past == nil else { return false }
        let chosen = Set(ids.filter { burst(of: $0) != nil })
        let frames = burstFrames(of: Array(chosen))
        guard !frames.isEmpty else { return false }
        var verdicts: [MediaItem.ID: Bool] = [:]
        for frame in frames where bucket(of: frame) != .onNAS {
            let rejected = !chosen.contains(frame.id)
            if (bucket(of: frame) == .rejected) != rejected { verdicts[frame.id] = rejected }
        }
        if !verdicts.isEmpty {
            setVerdicts(verdicts)
            announce(verdicts)
            registerUndo(of: verdicts, as: chosen.count == 1 ? "Keep Only This" : "Keep Only These")
        }
        if movingOn { moveOn(past: frames.map(\.id)) }
        return true
    }

    /// ⇧B: picks out every frame of the bursts of what's picked out, or of the cursor's shot, to
    /// be rejected or viewed together. Not in full screen, which steps through what it opened with.
    @discardableResult
    func highlightBurst() -> Bool {
        guard viewedID == nil else { return false }
        return highlightBurst(of: targets.map(\.id))
    }

    @discardableResult
    func highlightBurst(of ids: [MediaItem.ID]) -> Bool {
        // A stacked burst is picked out as its tile, which stands for every frame.
        let tiles = Set(displayOrder.map(\.id))
        let frames = burstFrames(of: ids).map(\.id).filter(tiles.contains)
        guard !frames.isEmpty else { return false }
        #if os(iOS)
        // Picking out shots on the iPad happens in Select mode.
        isPicking = true
        #endif
        highlighted.formUnion(frames)
        if focusedID.map({ !highlighted.contains($0) }) ?? true { focusedID = frames[0] }
        anchorID = frames[0]
        return true
    }

    // MARK: Stacks

    /// Whether bursts are stacked in the grid, each one tile.
    var stackingBursts: Bool { showingBursts && stacksBursts }

    /// A burst stacked in the grid, as its tile shows it.
    struct Stack: Equatable {
        /// The burst's first frame.
        let id: MediaItem.ID
        /// Those the tab shows, in the grid's order.
        let frames: [MediaItem]
        /// The frame on top: its first keeper, or its first frame if it has none.
        let cover: MediaItem
        let kept: Int
    }

    /// The stacked burst a tile stands for, if it stands for one.
    func stack(of id: MediaItem.ID?) -> Stack? {
        _ = ordered
        guard let id, let frames = stackCache?.frames[id], let burst = burstIndex.place(of: id)?.id else { return nil }
        let kept = frames.filter { bucket(of: $0) == .selected }
        return Stack(id: burst, frames: frames, cover: kept.first ?? frames[0], kept: kept.count)
    }

    /// Where a tile's shots go: a stack's frames all rejected, or kept, to Photos as well if every
    /// keeper goes there.
    func tileRoute(of item: MediaItem) -> Route? { tileRoute(of: item, forPhotos: isForPhotos) }

    /// `tileRoute(of:)` for many tiles, given `forPhotos` to read Settings once for them all.
    func tileRoute(of item: MediaItem, forPhotos: (MediaItem) -> Bool) -> Route? {
        guard let stack = stack(of: item.id) else { return route(of: item, forPhotos: forPhotos) }
        let kept = stack.frames.filter { bucket(of: $0) == .selected }
        if kept.isEmpty { return stack.frames.contains { route(of: $0, forPhotos: forPhotos) != nil } ? .nowhere : nil }
        return kept.allSatisfy(forPhotos) ? .destinationAndPhotos : .destination
    }

    /// The frames that acting on `ids` changes, as a stack stands for its burst outside the burst
    /// view: every one of them when rejecting, and when keeping, its keepers, or failing those
    /// the ones it had before it was rejected whole, or failing those every one.
    func frames(of ids: [MediaItem.ID], keeping: Bool) -> [MediaItem.ID] {
        var seen: Set<MediaItem.ID> = []
        return ids.flatMap { id -> [MediaItem.ID] in
            guard openBurst == nil, let stack = stack(of: id) else { return [id] }
            let all = stack.frames.map(\.id)
            guard keeping else { return all }
            let kept = stack.frames.filter { bucket(of: $0) == .selected }.map(\.id)
            if !kept.isEmpty { return kept }
            let before = stackKeepers[stack.id].map { keepers in all.filter(keepers.contains) } ?? []
            return before.isEmpty ? all : before
        }
        .filter { seen.insert($0).inserted }
    }

    /// Remembers which frames the stacks among `ids` keep, before they're rejected whole.
    func rememberKeepers(of ids: [MediaItem.ID]) {
        guard openBurst == nil else { return }
        for id in ids {
            guard let stack = stack(of: id), stack.kept > 0 else { continue }
            let kept = stack.frames.filter { bucket(of: $0) == .selected }.map(\.id)
            stackKeepers[stack.id] = kept.count < stack.frames.count ? Set(kept) : nil
        }
    }

    /// The tiles `ids` are shown in: a stacked frame's stack, or the shot's own.
    func tiles(of ids: some Sequence<MediaItem.ID>) -> Set<MediaItem.ID> {
        _ = ordered
        var tileOf: [MediaItem.ID: MediaItem.ID] = [:]
        for (tile, frames) in stackCache?.frames ?? [:] { for frame in frames { tileOf[frame.id] = tile } }
        return Set(ids.map { tileOf[$0] ?? $0 })
    }

    // MARK: Burst view

    /// Goes into a stack from full screen, or from the grid by way of full screen, to step
    /// through its frames, which the keys and swipes then act on one at a time. A burst that was
    /// settled before opens on its first keeper.
    func openBurstView(_ tile: MediaItem.ID) {
        guard past == nil, openBurst == nil, let stack = stack(of: tile) else { return }
        if viewedID == nil {
            highlightOnly(tile)
            present(displayOrder.map(\.id), at: tile)
        }
        let start = stack.frames.first { bucket(of: $0) == .selected }?.id ?? stack.frames[0].id
        openBurst = stack.id
        burstReturn = (fullScreenOrder, tile, stepDirection)
        fullScreenOrder = stack.frames.map(\.id)
        // Its frames are stepped through from the first.
        stepDirection = 1
        showInFullScreen(start, animated: false)
    }

    /// The frames of the burst open in the burst view.
    var burstViewFrames: [MediaItem] { openBurst == nil ? [] : fullScreenShots }

    /// Z: zooms the burst view in on the middle of the frame, or back out.
    func toggleBurstZoom() -> Bool {
        guard openBurst != nil else { return false }
        burstZoomToggles += 1
        return true
    }

    /// Back out to the stack in full screen.
    func closeBurstView() {
        leaveBurstView(step: nil)
    }

    /// Back to full screen at the stack, then on `step` from it, if there's a shot that way.
    func leaveBurstView(step: Int?, afterDeciding: Bool = false) {
        guard let burst = openBurst, let back = burstReturn else { return }
        openBurst = nil
        burstReturn = nil
        // Keepers chosen inside replace any the stack had before it was rejected whole.
        if stack(of: back.tile).map({ $0.kept > 0 }) ?? false { stackKeepers[burst] = nil }
        fullScreenOrder = back.order
        showInFullScreen(back.tile, animated: false)
        stepDirection = back.direction
        guard let step else { return }
        if afterDeciding { advanceFullScreen(step) } else { stepFullScreen(step, animated: true) }
    }

    /// To the first shot beyond `frames` the way the user was going, in full screen or the grid.
    private func moveOn(past frames: [MediaItem.ID]) {
        let order = viewedID == nil ? displayOrder.map(\.id) : fullScreenOrder
        let indices = frames.compactMap(order.firstIndex(of:))
        guard let first = indices.min(), let last = indices.max() else { return }
        let step = onwardStep(from: order[first], in: order)
        guard let next = nextToCull(from: order[step < 0 ? first : last], step: step, in: order) else { return }
        if viewedID != nil {
            showInFullScreen(next)
        } else {
            moveCursor(to: next)
        }
    }

    private func setVerdicts(_ verdicts: [MediaItem.ID: Bool]) {
        let rejecting = verdicts.filter(\.value).keys.compactMap(item)
        let keeping = verdicts.filter { !$0.value }.keys.compactMap(item)
        if !rejecting.isEmpty { rejects.set(rejecting, rejected: true) }
        if !keeping.isEmpty { rejects.set(keeping, rejected: false) }
    }

    /// e.g. "DSCF0412 kept, 7 shots rejected".
    private func announce(_ verdicts: [MediaItem.ID: Bool]) {
        func what(_ ids: [MediaItem.ID]) -> String {
            ids.count == 1 ? item(ids[0])?.stem ?? "1 shot" : "\(ids.count) shots"
        }
        let kept = verdicts.filter { !$0.value }.keys.sorted()
        let rejected = verdicts.filter(\.value).keys.sorted()
        let parts = [kept.isEmpty ? nil : "\(what(kept)) kept", rejected.isEmpty ? nil : "\(what(rejected)) rejected"]
        Announcer.say(parts.compactMap(\.self).joined(separator: ", "), .important)
        sortingChanges += 1
    }

    /// Undoing puts every shot back as it was, picked out and scrolled to as `restore` does.
    private func registerUndo(of verdicts: [MediaItem.ID: Bool], as name: String) {
        let before = verdicts.mapValues { !$0 }
        undoHistory.register(name) { [weak self] in
            guard let self else { return }
            setVerdicts(before)
            if viewedID == nil {
                highlighted = Set(displayOrder.map(\.id)).intersection(tiles(of: before.keys))
                focusedID = displayOrder.first { highlighted.contains($0.id) }?.id
                anchorID = focusedID
                scrollRequest += 1
            }
            announce(before)
            registerUndo(of: before, as: name)
        }
        refreshUndoState()
    }
}
