// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Finds folders chosen for imports. The Mac app isn't sandboxed, so a bookmark is only needed to
/// follow a folder that's moved, or whose drive is mounted elsewhere.
nonisolated enum FolderAccess {
    /// The folder, wherever it is now. `FolderPlace.isAt(_:)` says whether it's certainly the one:
    /// a bookmark to a folder on one drive can lead to the same path on another.
    static func open(_ place: FolderPlace) -> URL? {
        let options: URL.BookmarkResolutionOptions = [.withoutMounting, .withoutUI]
        // A bookmark the system called stale has a fresh one kept beside it, which is only gone by
        // while it leads to the folder.
        if let renewed = Bookmark.renewed(for: place.bookmark), let (url, isStale) = Bookmark.resolve(renewed, options: options), place.isAt(url) {
            if isStale { Bookmark.renew(place.bookmark, at: url) }
            return url
        }
        guard let (url, isStale) = Bookmark.resolve(place.bookmark, options: options) else { return nil }
        if isStale, place.isAt(url) { Bookmark.renew(place.bookmark, at: url) }
        return url
    }

    static func choose(_ url: URL, card: URL?) throws -> FolderPlace {
        try FolderPlace(choosing: url, card: card)
    }
}
