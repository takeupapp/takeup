// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One undo history per card for as long as the app runs, so switching to another card and back
/// leaves ⌘Z where it was. What the Edit menu shows is copied out of the open card's
/// `UndoManager`, which isn't observable.
@Observable
final class UndoHistory {
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var undoTitle = "Undo"
    private(set) var redoTitle = "Redo"

    @ObservationIgnored private var managers: [String: UndoManager] = [:]
    @ObservationIgnored private var current: UndoManager?

    /// Switches to the history of the card known by `key`, or to none.
    func select(_ key: String?) {
        guard let key else {
            current = nil
            return
        }
        if managers[key] == nil {
            let manager = UndoManager()
            // Each move is grouped explicitly, so Undo is ready the moment it returns rather
            // than at the end of the event, which is when the Edit menu would check.
            manager.groupsByEvent = false
            managers[key] = manager
        }
        current = managers[key]
    }

    /// Records how to undo what was just done, under `actionName` ("Undo Reject").
    func register(_ actionName: String, undo: @escaping () -> Void) {
        guard let current else { return }
        // While undoing or redoing, the manager is already collecting the opposite action.
        let grouped = !current.isUndoing && !current.isRedoing
        if grouped { current.beginUndoGrouping() }
        current.registerUndo(withTarget: self) { _ in undo() }
        current.setActionName(actionName)
        if grouped { current.endUndoGrouping() }
    }

    func undo() { current?.undo() }
    func redo() { current?.redo() }

    /// Copies the open history's state for the Edit menu; nothing can be undone unless `enabled`.
    func refresh(enabled: Bool) {
        canUndo = enabled && current?.canUndo == true
        canRedo = enabled && current?.canRedo == true
        undoTitle = current?.undoMenuItemTitle ?? "Undo"
        redoTitle = current?.redoMenuItemTitle ?? "Redo"
    }
}
