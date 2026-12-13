// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Finds again what a saved bookmark leads to.
nonisolated enum Bookmark {
    /// What `bookmark` leads to now, and whether the system wants a fresh one made of it.
    static func resolve(_ bookmark: Data, options: URL.BookmarkResolutionOptions = []) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        return (url, isStale)
    }

    // MARK: Renewed folder bookmarks

    /// A folder's bookmark is part of what names it (`FolderPlace.bookmark`), so a fresh one is
    /// kept beside it rather than in its place.
    private static let renewedKey = "renewedFolderBookmarks"
    private static let renewing = Mutex(())

    static func renewed(for original: Data) -> Data? {
        (Sandbox.defaults.dictionary(forKey: renewedKey) as? [String: Data])?[original.base64EncodedString()]
    }

    /// Keeps a fresh bookmark to `url` for the next time `original` is resolved.
    static func renew(_ original: Data, at url: URL) {
        guard let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        renewing.withLock { _ in
            var all = Sandbox.defaults.dictionary(forKey: renewedKey) as? [String: Data] ?? [:]
            all[original.base64EncodedString()] = fresh
            Sandbox.defaults.set(all, forKey: renewedKey)
        }
    }
}
