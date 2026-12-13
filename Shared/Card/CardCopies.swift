// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import Synchronization

/// What an import that failed or was cut off had copied from its card, which may never be read again.
nonisolated struct KeptCopies: Identifiable, Equatable, Sendable {
    /// The name of its folder.
    let id: String
    let folder: URL
    let cardName: String
    /// When the import began.
    let date: Date
    let files: Int
    let bytes: Int64

    var note: String {
        "\(files == 1 ? "The file" : "The \(files) files") already copied \(files == 1 ? "is" : "are") kept in Imports."
    }

    /// Nil unless `folder` is marked as kept and holds any.
    init?(in folder: URL) {
        guard let mark = CardCopies.mark(in: folder) else { return nil }
        let sizes = CardCopies.files(in: folder).compactMap(\.fileSize)
        guard !sizes.isEmpty else { return nil }
        id = folder.lastPathComponent
        self.folder = folder
        cardName = mark.card
        date = mark.date
        files = sizes.count
        bytes = sizes.reduce(0, +)
    }
}

/// One card's copies and what they were copied from, kept in a manifest beside them.
nonisolated final class CardCopies: Sendable {
    struct Entry: Codable {
        let size: Int64
        let modified: Date?
        let hash: String
        /// When it was last copied, taken or wanted. Nil in manifests from before this was recorded, where
        /// it's as of when they were saved.
        var used: Date?
    }

    static let manifestName = "manifest.json"

    /// Says in the folder that the copies stay until an import takes them or the user removes them. Hidden,
    /// as it isn't one.
    struct Mark: Codable {
        let card: String
        let date: Date
    }
    private static let markName = ".kept.json"
    /// Where the copy of a file goes when one of another file, with its place on the card, is made.
    static let replacedName = "Earlier Versions"

    let card: URL
    let key: String
    let folder: URL
    var isEmpty: Bool { state.withLock(\.entries.isEmpty) }

    private struct State {
        var entries: [String: Entry]
        /// Those of `entries` whose file on the card isn't the one that was copied, as cameras can number from
        /// 1 again. They may be all that's left of the earlier ones, so they stay until replaced.
        var outdated: Set<String> = []
        /// Whether the manifest on disk is behind `entries`.
        var hasChanged = false
        var lastSaved: ContinuousClock.Instant?
        /// An earlier import of the card failed or was cut off, and its copies haven't all been taken since.
        var isKeptFromEarlier: Bool

        func has(_ path: String, size: Int64) -> Bool { !outdated.contains(path) && entries[path]?.size == size }
    }

    private let state: Mutex<State>
    /// The manifest lists the whole card. One copied but not listed when Takeup quits is copied again.
    private static let saveInterval: Duration = .seconds(5)

    init(card: URL, key: String, root: URL) {
        self.card = card
        self.key = key
        folder = root.appending(path: Self.folderName(card: card, key: key), directoryHint: .isDirectory)
        let isKept = Self.isKept(folder)
        let manifest = folder.appending(path: Self.manifestName)
        // Set aside, as the next save would replace it.
        if manifest.fileExists, JSONFile.read([String: Entry].self, from: manifest) == nil {
            try? FileManager.default.moveItem(at: manifest, to: folder.appending(path: ".unreadable-\(UUID().uuidString)"))
        }
        let entries = Dictionary(uniqueKeysWithValues: Self.listed(in: folder).values.map { ($0.path, $0.entry) })
        state = Mutex(State(entries: entries, isKeptFromEarlier: isKept))
    }

    /// What the manifest in `folder` lists, by where each copy is. One may have been about to be
    /// replaced, or never have got there.
    static func listed(in folder: URL) -> [URL: (path: String, entry: Entry)] {
        var listed: [URL: (path: String, entry: Entry)] = [:]
        for (path, entry) in manifest(in: folder) {
            let url = folder.appending(path: path)
            guard url.fileSize == entry.size else { continue }
            listed[url] = (path, entry)
        }
        return listed
    }

    private static func manifest(in folder: URL) -> [String: Entry] {
        let url = folder.appending(path: manifestName)
        guard let saved = try? modificationDate(of: url), let entries = JSONFile.read([String: Entry].self, from: url) else { return [:] }
        return entries.mapValues { entry in
            var entry = entry
            entry.used = entry.used ?? saved
            return entry
        }
    }

    /// Removes the copies in `folder` not used since `cutoff`, and the folder if that leaves none. Returns
    /// how many went.
    static func removeUnused(in folder: URL, since cutoff: Date) -> Int {
        var entries = manifest(in: folder)
        var removed = 0
        for (path, entry) in entries {
            guard let used = entry.used, used < cutoff else { continue }
            let url = folder.appending(path: path)
            guard !url.fileExists || (try? FileManager.default.removeItem(at: url)) != nil else { continue }
            entries[path] = nil
            removed += 1
        }
        guard removed > 0 else { return 0 }
        if entries.isEmpty, !holdsFiles(folder) {
            try? FileManager.default.removeItem(at: folder)
        } else {
            // What has gone isn't counted even if this fails.
            try? JSONFile.write(entries, to: folder.appending(path: manifestName))
        }
        return removed
    }

    static func folderName(card: URL, key: String) -> String {
        "\(CardScanner.name(of: card)) \(FileTransfer.hex(SHA256.hash(data: Data(key.utf8)).prefix(6)))"
    }

    static func mark(in folder: URL) -> Mark? {
        let url = folder.appending(path: markName)
        guard url.fileExists else { return nil }
        // One that can't be read is as good a reason not to delete anything.
        return JSONFile.read(Mark.self, from: url) ?? Mark(card: folder.lastPathComponent, date: (try? modificationDate(of: url)) ?? .now)
    }

    static func isKept(_ folder: URL) -> Bool { folder.appending(path: markName).fileExists }

    /// As its import begins, for if that's cut off. `discard(_:)` takes it back.
    func markKept() throws {
        guard !Self.isKept(folder) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONFile.write(Mark(card: CardScanner.name(of: card), date: .now), to: folder.appending(path: Self.markName))
    }

    /// Once its import has failed.
    func keepUntilRemoved() {
        if Self.holdsFiles(folder) {
            state.withLock { $0.isKeptFromEarlier = true }
            try? markKept()
        } else {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Every copy in `folder`, listed or not.
    static func files(in folder: URL) -> [URL] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
        return files.filter { $0.path(within: folder) != manifestName && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    func url(of file: CardFile) -> URL { folder.appending(path: relativePath(of: file)) }

    /// Looks for files on the card that aren't those that were copied, which `has(_:)` and `available()`
    /// then leave out.
    func compareWithCard() {
        let found = state.withLock(\.entries).filter { path, entry in
            let values = try? card.appending(path: path).freshValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return values?.fileSize.map(Int64.init) != entry.size || values?.contentModificationDate != entry.modified
        }
        state.withLock { $0.outdated = Set(found.keys) }
    }

    func has(_ file: CardFile) -> Bool {
        let path = relativePath(of: file)
        return state.withLock { $0.has(path, size: file.size) }
    }

    func available() -> [URL: URL] {
        let paths = state.withLock { state in state.entries.keys.filter { !state.outdated.contains($0) } }
        return Dictionary(uniqueKeysWithValues: paths.map { (card.appending(path: $0), folder.appending(path: $0)) })
    }

    /// Notes that the copy of `file` is still of use, if there is one, and returns `has(_:)`. Doesn't count
    /// as a change to be saved: with no room to, it's as well listed as before.
    @discardableResult
    func renew(_ file: CardFile) -> Bool {
        let path = relativePath(of: file)
        return state.withLock { state in
            state.entries[path]?.used = .now
            return state.has(path, size: file.size)
        }
    }

    /// Lists `copy`, a verified copy of `file` elsewhere on this volume, and links to it from here: it's
    /// one file with two names, and lasts until both are gone. Replaces an earlier copy, which is of the
    /// file as it was. The manifest isn't saved.
    func add(_ copy: URL, of file: CardFile, modified: Date?, hash: String) throws {
        let path = relativePath(of: file)
        // `path(within:)` gives a file that isn't on the card its name alone.
        guard path != file.url.lastPathComponent || file.url.deletingLastPathComponent().isSameCard(as: card),
              let stamp = FileStamp(of: copy)
        else { throw CocoaError(.fileNoSuchFile) }
        let place = folder.appending(path: path)
        let listed = state.withLock { $0.entries[path] }
        if FileStamp(of: place) == stamp, let listed, listed.hash == hash, listed.modified == modified {
            renew(file)
            return
        }
        if FileStamp(of: place) != stamp {
            // Another file of the card, where its file system tells case apart and this one doesn't.
            if listed == nil, let there = try? place.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath, !there.hasSuffix("/\(path)") {
                throw FileTransfer.Failure.alreadyExists(place.lastPathComponent)
            }
            // Or a crash now would leave the new copy listed as the old one.
            if let listed {
                change { $0[path] = nil }
                do { try save() } catch {
                    change { $0[path] = listed }
                    throw error
                }
            }
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if place.fileExists, listed?.hash != hash, state.withLock(\.isKeptFromEarlier) { try setAside(place, at: path) }
            let link = folder.appending(path: ".\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: link) }
            try FileManager.default.linkItem(at: copy, to: link)
            guard rename(link.path(percentEncoded: false), place.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        state.withLock { state in
            state.entries[path] = Entry(size: stamp.size, modified: modified, hash: hash, used: .now)
            state.hasChanged = true
            state.outdated.remove(path)
        }
    }

    /// It may be the only copy of an earlier file, as cameras can number from 1 again.
    private func setAside(_ copy: URL, at path: String) throws {
        let place = folder.appending(path: "\(Self.replacedName)/\(UUID().uuidString)/\(path)")
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: copy, to: place)
    }

    /// Whether `copy` can be removed: the file it names is listed here under its own name.
    func holds(_ copy: URL, as file: CardFile) -> Bool {
        let path = relativePath(of: file)
        guard state.withLock({ $0.entries[path] }) != nil, let stamp = FileStamp(of: copy) else { return false }
        return FileStamp(of: folder.appending(path: path)) == stamp
    }

    private func change(_ body: (inout [String: Entry]) -> Void) {
        state.withLock { state in
            body(&state.entries)
            state.hasChanged = true
        }
    }

    /// Links to the copy from `destination` if the card's file still has the size and modification date
    /// it was copied with, and returns its hash. It stays here as well until `discard(_:)`, so an import
    /// that fails, or is cut off at any point, costs nothing.
    func take(_ file: CardFile, to destination: URL) -> String? {
        guard file.url.path(percentEncoded: false).hasPrefix(card.path(percentEncoded: false)) else { return nil }
        let path = relativePath(of: file)
        guard let entry = state.withLock({ $0.entries[path] }), entry.size == file.size else { return nil }
        guard (try? Self.modificationDate(of: file.url)) == entry.modified else { return nil }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: folder.appending(path: path), to: destination)
        } catch {
            return nil
        }
        renew(file)
        return entry.hash
    }

    /// Removes the copies that `taken` has as well, each certain to be the same file, and the folder if
    /// that leaves none in it. Returns how many are still listed.
    @discardableResult
    func discard(_ taken: [(file: CardFile, url: URL)]) -> Int {
        guard folder.fileExists else { return 0 }
        for (file, url) in taken where holds(url, as: file) {
            let path = relativePath(of: file)
            guard (try? FileManager.default.removeItem(at: folder.appending(path: path))) != nil else { continue }
            change { $0[path] = nil }
        }
        if isEmpty, !Self.holdsFiles(folder) {
            try? FileManager.default.removeItem(at: folder)
        } else {
            // What has gone isn't counted even if this fails.
            try? save()
            // The rest was only copied ahead.
            if !state.withLock(\.isKeptFromEarlier) { try? FileManager.default.removeItem(at: folder.appending(path: Self.markName)) }
        }
        return state.withLock(\.entries.count)
    }

    /// Whether there's any copy in `folder`, listed or not, or it can't all be seen. Hidden files are
    /// copies never finished.
    private static func holdsFiles(_ folder: URL) -> Bool {
        var isWhole = true
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles], errorHandler: { _, _ in
            isWhole = false
            return true
        }) else { return true }
        for case let file as URL in files where file.lastPathComponent != manifestName {
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true { return true }
        }
        return !isWhole
    }

    static func modificationDate(of url: URL) throws -> Date? {
        try url.freshValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Even if nothing has changed, as which were used may have.
    func save() throws {
        let snapshot = state.withLock { state in
            state.lastSaved = .now
            state.hasChanged = false
            return state.entries
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONFile.write(snapshot, to: folder.appending(path: Self.manifestName))
        } catch {
            state.withLock { $0.hasChanged = true }
            throw error
        }
    }

    func saveIfChanged() throws {
        if state.withLock(\.hasChanged) { try save() }
    }

    /// Now and then while copying; call `save()` after the last.
    func saveIfDue() {
        let isDue = state.withLock { $0.lastSaved.map { $0.duration(to: .now) >= Self.saveInterval } ?? true }
        if isDue { try? save() }
    }

    private func relativePath(of file: CardFile) -> String {
        file.url.path(within: card)
    }
}
