// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Lets the app into folders chosen for imports. iPadOS only allows that while a folder's security
/// scope is held, and a bookmark gets it back after a relaunch or once its drive is plugged in
/// again. Held from first use for as long as the folder is there: the destination in use, and any
/// other an import is still headed to.
nonisolated enum FolderAccess {
    /// By bookmark rather than `FolderPlace.key`, which a folder copied to another drive, mark and
    /// all, shares with the one it was copied from.
    private static let held = Mutex<[Data: URL]>([:])

    /// The folder, wherever it is now. `FolderPlace.isAt(_:)` says whether it's certainly the one.
    /// The lock is never held while a drive is asked anything: one that's stopped answering would
    /// keep every other folder waiting.
    static func open(_ place: FolderPlace) -> URL? {
        if let url = held.withLock({ $0[place.bookmark] }) {
            if place.isAt(url) { return url }
            let letGo = held.withLock { held in
                guard held[place.bookmark] == url else { return false }
                held[place.bookmark] = nil
                return true
            }
            if letGo { url.stopAccessingSecurityScopedResource() }
        }
        for bookmark in [Bookmark.renewed(for: place.bookmark), place.bookmark].compactMap(\.self) {
            guard let (url, isStale) = Bookmark.resolve(bookmark) else { continue }
            // Folders in the app's own container, as in tests, have no scope to hold.
            let scoped = url.startAccessingSecurityScopedResource()
            guard place.isAt(url) else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                continue
            }
            if isStale { Bookmark.renew(place.bookmark, at: url) }
            guard scoped else { return url }
            let kept = held.withLock { held in
                if let first = held[place.bookmark] { return first }
                held[place.bookmark] = url
                return url
            }
            // Opened from another thread meanwhile, whose scope is the one held.
            if kept != url { url.stopAccessingSecurityScopedResource() }
            return kept
        }
        return nil
    }

    /// The folder picked in Files, which can only be looked at while its scope is held.
    static func choose(_ url: URL, card: URL?) throws -> FolderPlace {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try FolderPlace(choosing: url, card: card)
    }
}
