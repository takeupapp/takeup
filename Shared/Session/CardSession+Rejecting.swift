// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension CardSession {
    // MARK: Rejecting

    /// Flips what the keys act on, as VoiceOver's action does: in full screen the shot on screen;
    /// in the grid everything picked out, or the cursor's shot when nothing is: ⌘-clicking a shot
    /// out of the group leaves the cursor on it. In a past import, rejects can only be selected
    /// again by uploading them from the Rejected bin, so it offers that.
    func toggleRejected() {
        let targets = targets
        if let past {
            let rejects = targets.filter { bucket(of: $0) == .rejected }
            if past.bin != nil, !rejects.isEmpty { requestRecovery(rejects) }
            return
        }
        let rejecting = wouldReject(targets)
        toggleRejected(targets.map(\.id), movingOn: true)
        // Keeping a reject again stays to see it land.
        if rejecting { advanceAfterDeciding(showing: .nowhere) }
    }

    /// Rejects the shots, or keeps them again as they were: a stacked burst all its
    /// frames, and keeping it again, those it had kept.
    func toggleRejected(_ ids: [MediaItem.ID], movingOn: Bool = false) {
        let rejecting = wouldReject(ids.compactMap(item))
        if rejecting { rememberKeepers(of: ids) }
        mark(frames(of: ids, keeping: !rejecting), rejected: rejecting, movingOn: movingOn, from: ids)
    }

    /// What a key acts on: the shot in full screen; in the grid, everything picked out, or the
    /// cursor's shot when nothing is.
    var targets: [MediaItem] {
        let picked = viewedID == nil ? displayOrder.filter { highlighted.contains($0.id) } : []
        return picked.isEmpty ? item(viewedID ?? focusedID).map { [$0] } ?? [] : picked
    }

    /// ⇧X: rejects, never keeps, and moves on to the next shot, in full screen too, whether or not
    /// auto-advance is on. As Lightroom's ⇧X does.
    func rejectAndMoveOn() {
        guard past == nil else { return }
        finishAdvancing()
        let targets = targets.filter { bucket(of: $0) != .onNAS }
        let frames = frames(of: targets.map(\.id), keeping: false)
        let changes = frames.contains { item($0).map { bucket(of: $0) == .selected } ?? false }
        if changes {
            rememberKeepers(of: targets.map(\.id))
            mark(frames, rejected: true, from: targets.map(\.id))
        }
        if viewedID != nil {
            fullScreenDecisions += 1
            advanceAfterDeciding(showing: .nowhere, always: true)
        } else if !changes, targets.count == 1, let next = shot(from: targets[0].id, step: onwardStep(from: targets[0].id, in: displayOrder.map(\.id))) {
            moveCursor(to: next)
        }
    }

    /// What flipping `shots` together does, as in Finder's and Lightroom's toggles: if any is
    /// selected they're all rejected, and only if all are rejects are they selected again.
    func wouldReject(_ shots: [MediaItem]) -> Bool {
        frames(of: shots.map(\.id), keeping: false).contains { item($0).map { bucket(of: $0) == .selected } ?? false }
    }

    /// Rejects shots, or selects them again, where they are: nothing in the grid moves. One shot
    /// flipped in the grid moves the cursor on to the next, so a card can be culled with one key;
    /// several stay picked out, so the user can see what changed. Undo is how they get a mistake
    /// back.
    /// `tiles` are what the user acted on, when a stack's frames stand in for it.
    func mark(_ ids: [MediaItem.ID], rejected: Bool, movingOn: Bool = true, from tiles: [MediaItem.ID]? = nil) {
        guard past == nil else { return }
        let target: Bucket = rejected ? .rejected : .selected
        let changing = ids.compactMap(item).filter { bucket(of: $0) != .onNAS && bucket(of: $0) != target }
        guard !changing.isEmpty else { return }
        rejects.set(changing, rejected: rejected)
        #if os(iOS)
        if rejected { GridTip.culled() }
        #endif
        let tiles = tiles ?? ids
        if movingOn, viewedID == nil, tiles.count == 1, let next = shot(from: tiles[0], step: onwardStep(from: tiles[0], in: displayOrder.map(\.id))) {
            moveCursor(to: next)
        }
        announceMove(of: changing, to: target)
        registerUndo(changing.map(\.id), from: rejected ? .selected : .rejected, to: target)
    }

    /// Moves the grid's cursor on after culling.
    func moveCursor(to next: MediaItem.ID) {
        if isPicking {
            // Only what's tapped is picked out.
            focusedID = next
            anchorID = next
        } else {
            highlightOnly(next)
        }
    }

    /// The next shot shown going `step`, which is the way the user last moved, so culling backwards
    /// carries on backwards. Passes over those already at the destination.
    func shot(from id: MediaItem.ID, step: Int) -> MediaItem.ID? {
        nextToCull(from: id, step: step, in: displayOrder.map(\.id))
    }

    func nextToCull(from id: MediaItem.ID, step: Int, in order: [MediaItem.ID]) -> MediaItem.ID? {
        guard let index = order.firstIndex(of: id) else { return nil }
        let onward = step < 0 ? Array(order[..<index].reversed()) : Array(order[(index + 1)...])
        return onward.first { item($0).map { !isAlreadyThere($0) } ?? false }
    }

    func announceMove(of moved: [MediaItem], to bucket: Bucket) {
        let what = moved.count == 1 ? moved[0].stem : "\(moved.count) shots"
        Announcer.say(bucket == .rejected ? "\(what) rejected" : "\(what) kept", .important)
        sortingChanges += 1
    }
}
