// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension CardSession {
    // MARK: Undo

    var canUndo: Bool { undoHistory.canUndo }
    var canRedo: Bool { undoHistory.canRedo }
    var undoTitle: String { undoHistory.undoTitle }
    var redoTitle: String { undoHistory.redoTitle }

    func refreshUndoState() {
        undoHistory.refresh(enabled: !isScanning)
    }

    func undo() {
        guard canUndo else { return }
        undoHistory.undo()
        refreshUndoState()
    }

    func redo() {
        guard canRedo else { return }
        undoHistory.redo()
        refreshUndoState()
    }

    /// A card is known by its volume, which keeps its identity when renamed; a folder opened
    /// from elsewhere, by its path.
    static func cardKey(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey])
        if let volume = values?.volume, volume.standardizedFileURL == url.standardizedFileURL,
           let uuid = values?.volumeUUIDString {
            return uuid
        }
        return url.standardizedFileURL.path(percentEncoded: false)
    }

    func registerUndo(_ ids: [MediaItem.ID], from source: Bucket, to destination: Bucket) {
        undoHistory.register(destination == .rejected ? "Reject" : "Keep") { [weak self] in
            self?.restore(ids, to: source, from: destination)
        }
        refreshUndoState()
    }

    /// Undoes or redoes a reject. Unlike X, it picks the shots out and scrolls to them if they're
    /// out of sight, so the user can see what changed back.
    private func restore(_ ids: [MediaItem.ID], to bucket: Bucket, from other: Bucket) {
        let items = ids.compactMap(item)
        rejects.set(items, rejected: bucket == .rejected)
        if viewedID == nil {
            highlighted = Set(displayOrder.map(\.id)).intersection(tiles(of: ids))
            focusedID = displayOrder.first { highlighted.contains($0.id) }?.id
            anchorID = focusedID
            scrollRequest += 1
        }
        announceMove(of: items, to: bucket)
        // Registered while undoing, this becomes the redo, which sends the shots back to `other`.
        registerUndo(ids, from: other, to: bucket)
    }
}
