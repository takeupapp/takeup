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
    private static let renewedKey = "renewedFolderBookmarks"

    /// The folder, wherever it is now. `FolderPlace.isAt(_:)` says whether it's certainly the one.
    static func open(_ place: FolderPlace) -> URL? {
        held.withLock { held in
            if let url = held[place.bookmark] {
                if place.isAt(url) { return url }
                url.stopAccessingSecurityScopedResource()
                held[place.bookmark] = nil
            }
            let name = place.bookmark.base64EncodedString()
            let renewed = (Sandbox.defaults.dictionary(forKey: renewedKey) as? [String: Data])?[name]
            for bookmark in [renewed, place.bookmark].compactMap(\.self) {
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
                // Folders in the app's own container, as in tests, have no scope to hold.
                let scoped = url.startAccessingSecurityScopedResource()
                guard place.isAt(url) else {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    continue
                }
                if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    var all = Sandbox.defaults.dictionary(forKey: renewedKey) as? [String: Data] ?? [:]
                    all[name] = fresh
                    Sandbox.defaults.set(all, forKey: renewedKey)
                }
                if scoped { held[place.bookmark] = url }
                return url
            }
            return nil
        }
    }

    /// The folder picked in Files, which can only be looked at while its scope is held.
    static func choose(_ url: URL, card: URL?) throws -> FolderPlace {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try FolderPlace(choosing: url, card: card)
    }
}
