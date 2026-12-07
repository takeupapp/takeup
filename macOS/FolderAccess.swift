import Foundation

/// Finds folders chosen for imports. The Mac app isn't sandboxed, so a bookmark is only needed to
/// follow a folder that's moved, or whose drive is mounted elsewhere.
nonisolated enum FolderAccess {
    /// The folder, wherever it is now. `FolderPlace.isAt(_:)` says whether it's certainly the one:
    /// a bookmark to a folder on one drive can lead to the same path on another.
    static func open(_ place: FolderPlace) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: place.bookmark, options: [.withoutMounting, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    static func choose(_ url: URL, card: URL?) throws -> FolderPlace {
        try FolderPlace(choosing: url, card: card)
    }
}
