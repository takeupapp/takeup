// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One folder on the share as last listed.
nonisolated struct FolderListing: Codable, Sendable {
    /// The folder's own modification date, which changes whenever a file or folder directly in it
    /// is added, removed or renamed.
    let modified: Date
    /// Media files directly in it, by name, with their sizes.
    let files: [String: Int64]
    let subfolders: [String]
}

/// Where on the NAS each card file might already be: every media file in the destination's import
/// folder by name and size. Cached on disk, for the destination in use, so a card can be sorted at
/// once and while away from home; `NASCheck` confirms candidates against the files themselves.
///
/// Copies elsewhere on the share don't count. The iCloud exports leave out anything already in
/// the import folder, so a shot that reached the NAS through iCloud is uploaded again to sit with
/// its RAW file, and the export's nightly cleanup removes the iCloud copy.
@Observable
final class NASIndex {
    enum Status: Equatable {
        case idle
        case refreshing
        case ready
        case notConnected
    }

    /// Paths relative to the share, keyed by `CardFile.matchKey`.
    private(set) var paths: [String: [String]] = [:]
    private(set) var updatedAt: Date?
    /// The destination in use, for views to name.
    private(set) var destination: Destination
    private(set) var status: Status = .idle
    @ObservationIgnored private var folders: [String: FolderListing] = [:]
    /// Asked to refresh while doing so, which can have listed a folder before what's new was in it.
    @ObservationIgnored private var refreshesAgain = false
    /// Moves on when the destination changes, so a refresh of the old one started before is dropped.
    @ObservationIgnored private var generation = 0

    nonisolated private struct Snapshot: Codable {
        /// Nil in an index saved before destinations existed.
        let destination: String?
        let folders: [String: FolderListing]
        let updatedAt: Date
        /// The kinds of file it lists. Nil in an index saved before this was recorded.
        var listed: Set<String>?
    }

    @ObservationIgnored private let live: LiveDestination
    private let cacheURL: URL

    /// `live` is kept, as `NAS.live` changes with sample shots.
    init(live: LiveDestination = NAS.live, cacheURL: URL = AppPaths.support.appending(path: "nas-index.json")) {
        self.live = live
        self.cacheURL = cacheURL
        destination = live.current.destination
        for old in ["library-assets.json", "share-files.json", "library-index.json"] {
            try? FileManager.default.removeItem(at: AppPaths.support.appending(path: old))
        }
        let current = live.current
        guard let snapshot = JSONFile.read(Snapshot.self, from: cacheURL) else { return }
        switch snapshot.destination {
        case current.key:
            folders = snapshot.folders
        case nil:
            // Listed from the share's top, of the destination saved then, which is the one in use
            // unless Settings were changed without relaunching. Only candidates come from it.
            folders = snapshot.folders.filter { Self.isWithin(current.destination.importFolder, $0.key) }
        default:
            return
        }
        // A folder unchanged since then may hold files of kinds that weren't listed.
        if snapshot.listed != CardScanner.mediaExtensions {
            folders = folders.mapValues { FolderListing(modified: .distantPast, files: $0.files, subfolders: $0.subfolders) }
        }
        paths = Self.byKey(folders)
        updatedAt = snapshot.updatedAt
    }

    /// Takes up a change to the destination that leaves imports landing in the same place.
    func follow(_ destination: Destination) { self.destination = destination }

    /// Forgets the listings, as the destination has changed. Refresh to list the new one.
    func reset() {
        generation += 1
        refreshesAgain = false
        folders = [:]
        paths = [:]
        updatedAt = nil
        status = .idle
    }

    /// NAS files with the same name and size as `file`, relative to the share.
    func candidates(for file: CardFile) -> [String] { paths[file.matchKey] ?? [] }

    /// Whether the share held a media file at `path` when last listed.
    func hasFile(at path: String) -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        return folders[folder]?.files[(path as NSString).lastPathComponent] != nil
    }

    /// Brings the index up to date. Only folders whose modification date has changed are listed
    /// again, so after the first time this costs one quick look at each folder. Asked for during
    /// another, it's left to that one, which goes round again.
    func refresh() async {
        guard status != .refreshing else {
            refreshesAgain = true
            return
        }
        repeat { await refreshOnce() } while refreshesAgain && status != .refreshing
    }

    private func refreshOnce() async {
        let target = live.current
        let generation = generation
        await target.store.connectForReading()
        let isConnected = await target.store.checkConnected()
        guard generation == self.generation, status != .refreshing else { return }
        refreshesAgain = false
        guard isConnected else {
            status = .notConnected
            return
        }
        status = .refreshing
        let started = ContinuousClock.now
        let (fresh, listed) = await Self.update(folders, from: target.destination.importFolder, in: target.store)
        // The iPad drops its connection to a NAS with each request that times out.
        await target.store.connectForReading()
        let isStillConnected = await target.store.checkConnected()
        guard generation == self.generation else { return }
        // Folders listed after it went away would look as if they'd been deleted.
        guard isStillConnected else {
            status = .notConnected
            return
        }
        let now = Date.now
        let byKey = await Self.save(fresh, of: target.key, updatedAt: now, to: cacheURL)
        guard generation == self.generation else { return }
        folders = fresh
        paths = byKey
        updatedAt = now
        status = .ready
        ActivityLog.note("library", "Updated the NAS index: \(fresh.count) folders, \(listed) listed again, \(self.paths.values.reduce(0) { $0 + $1.count }) media files (in \((ContinuousClock.now - started).formattedSeconds))")
    }

    /// Saves the listings for next launch and returns them by match key, away from the main
    /// actor: the user's share has held 17,000 media files, saved as about 440 KB.
    @concurrent
    private static func save(_ folders: [String: FolderListing], of destination: String, updatedAt: Date, to url: URL) async -> [String: [String]] {
        try? JSONFile.write(Snapshot(destination: destination, folders: folders, updatedAt: updatedAt, listed: CardScanner.mediaExtensions), to: url)
        return byKey(folders)
    }

    /// Walks `importFolder` and the folders in it a level at a time, reusing each folder's old
    /// listing if its modification date hasn't changed, or if it can't be looked at now: that doesn't
    /// mean its files have gone. Returns the new listings, by path from the share's top, and how many
    /// folders had to be listed.
    @concurrent
    static func update(_ old: [String: FolderListing], from importFolder: String, in store: any NASStore) async -> ([String: FolderListing], Int) {
        var fresh: [String: FolderListing] = [:]
        var listed = 0
        var level = [importFolder]
        let datesFolders = (try? await Concurrently.asking { _ in store.datesFolders }) ?? false
        // Each call given up on leaves a thread behind, so nothing more is asked after the first.
        let hasStalled = Flag()
        while !level.isEmpty {
            let results = await Concurrently.map(level) { path -> (String, FolderListing, Bool)? in
                // Read before listing, so a change made during the listing is caught next time.
                do {
                    if hasStalled.isSet { return old[path].map { (path, $0, false) } }
                    guard let modified = try await store.item(at: path)?.modified else { return nil }
                    if datesFolders, let known = old[path], known.modified == modified { return (path, known, false) }
                    return (path, try await list(path, modified: modified, in: store), true)
                } catch {
                    if error is Concurrently.Stalled { hasStalled.set(true) }
                    return old[path].map { (path, $0, false) }
                }
            }
            level = []
            for case let (path, listing, wasListed)? in results {
                fresh[path] = listing
                if wasListed { listed += 1 }
                level += listing.subfolders.map { NASPath.join(path, $0) }
            }
        }
        return (fresh, listed)
    }

    nonisolated private static func list(_ path: String, modified: Date, in store: any NASStore) async throws -> FolderListing {
        let contents = try await store.contents(of: path)
        var files: [String: Int64] = [:]
        var subfolders: [String] = []
        for item in contents {
            // NAS housekeeping such as `#recycle`, or Synology's `@eaDir`.
            if item.name.hasPrefix("#") || item.name.hasPrefix("@") { continue }
            // Windows', on any drive it has deleted from; macOS lists it.
            if item.name.caseInsensitiveCompare("$RECYCLE.BIN") == .orderedSame { continue }
            // What's there is deleted again, so a shot mustn't count as imported for being in it. Builds without Test
            // Mode have to know that too, as another device's may share the destination. Its own index starts below.
            if item.isDirectory, item.name.caseInsensitiveCompare(Destination.visibleTestFolder) == .orderedSame { continue }
            if item.isDirectory {
                subfolders.append(item.name)
            } else if CardScanner.mediaExtensions.contains((item.name as NSString).pathExtension.lowercased()) {
                files[item.name] = item.size
            }
        }
        return FolderListing(modified: modified, files: files, subfolders: subfolders)
    }

    /// Each file goes by its own name, and a shot's by the name it had before `Importer.nasNames` put
    /// `_1` after it. One whose plain name has a sidecar in the folder doesn't: `NASCheck` would take
    /// that for its own, as it looks for a sidecar in its shot's folder.
    nonisolated static func byKey(_ folders: [String: FolderListing]) -> [String: [String]] {
        var paths: [String: [String]] = [:]
        var renamed: [(key: String, path: String)] = []
        for (folder, listing) in folders {
            var edited: Set<String> = []
            for name in listing.files.keys where SidecarName.isSidecar(name) {
                // `DSCF0001.xmp`, or `DSCF0001.RAF.xmp`.
                let stem = (SidecarName.unnumbered(name) as NSString).deletingPathExtension.uppercased()
                edited.formUnion([stem, (stem as NSString).deletingPathExtension])
            }
            for (name, size) in listing.files {
                let path = NASPath.join(folder, name)
                for stem in Set([name, SidecarName.unnumbered(name)]).map({ ($0 as NSString).deletingPathExtension }) {
                    paths[MatchKey.make(stem: stem, size: size), default: []].append(path)
                }
                guard !SidecarName.isSidecar(name) else { continue }
                var stem = (name as NSString).deletingPathExtension[...]
                while let mark = stem.lastIndex(of: "_"), mark > stem.startIndex {
                    let number = stem[mark...].dropFirst()
                    guard let first = number.first, first != "0", number.allSatisfy({ ("0"..."9").contains($0) }) else { break }
                    stem = stem[..<mark]
                    guard !edited.contains(stem.uppercased()) else { continue }
                    renamed.append((MatchKey.make(stem: String(stem), size: size), path))
                }
            }
        }
        // After those with the name itself, which are tried first.
        for (key, path) in renamed { paths[key, default: []].append(path) }
        return paths
    }

    nonisolated private static func isWithin(_ importFolder: String, _ folder: String) -> Bool {
        importFolder.isEmpty || folder == importFolder || folder.hasPrefix("\(importFolder)/")
    }
}
