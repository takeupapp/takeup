// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Copies the open card's files to this device while the user sorts it, so Import only has to link
/// them into place. Selected and rejected shots alike are copied, as Import keeps both: which
/// section a shot ends up in only matters once Import takes its copies, so sorting never
/// disturbs the copying. Shots already on the NAS aren't copied.
@Observable
final class CopyAhead {
    /// Replaced only by tests.
    static var shared = CopyAhead()

    enum State: Equatable {
        case idle
        case copying
        case done
        /// Stopped to leave `freeSpaceFloor` free on this device.
        case outOfRoom
    }

    private(set) var state: State = .idle
    private(set) var copiedBytes: Int64 = 0
    private(set) var totalBytes: Int64 = 0
    var progress: Double { totalBytes > 0 ? min(1, Double(copiedBytes) / Double(totalBytes)) : 1 }

    nonisolated static var folder: URL { AppPaths.support.appending(path: "Copied Ahead", directoryHint: .isDirectory) }
    #if os(macOS)
    static let freeSpaceFloor: Int64 = 50_000_000_000
    #else
    /// Lower than the Mac's, as an iPad has far less storage to begin with.
    static let freeSpaceFloor: Int64 = 20_000_000_000
    #endif
    /// A copy is deleted this long after it was last copied, taken or wanted.
    private static let keepDays = 3

    /// Copying under way, with a flag of its own so that stopping it never stops what follows.
    private struct Run {
        let copies: CardCopies
        let stopping: Flag
        let task: Task<Void, Never>
    }

    /// A card about to be copied, once what's under way has stopped.
    private struct Opening {
        let id = UUID()
        let card: URL
    }

    /// The card being imported, whose copies are set apart: another card may be opened meanwhile.
    private struct Importing {
        let card: URL
        let key: String
        var copies: CardCopies?
        /// What the import is to take.
        let files: [CardFile]
        /// The import's own names for copies, all that may go from `copies` once it's complete.
        var taken: [(file: CardFile, url: URL)] = []
        /// Whether the card isn't the open one, or is no longer.
        var isClosed = false
        /// What to copy ahead if the import fails, when that was asked for meanwhile.
        var waiting: (() -> [CardFile])?
    }

    /// The open card's.
    @ObservationIgnored private var store: CardCopies?
    @ObservationIgnored private var run: Run?
    @ObservationIgnored private var opening: Opening?
    @ObservationIgnored private var importing: Importing?
    /// How many times kept copies have been removed, as a card being opened may have listed them by then.
    @ObservationIgnored private var removals = 0

    typealias Copier = @Sendable (_ file: CardFile, _ copies: CardCopies, _ stopping: Flag) async throws -> Void
    @ObservationIgnored private let root: () -> URL
    @ObservationIgnored private let floor: Int64
    @ObservationIgnored private let isAllowed: @MainActor (URL) -> Bool
    @ObservationIgnored private let copier: Copier

    /// All but the tests use the defaults.
    init(
        root: @escaping () -> URL = { CopyAhead.folder }, floor: Int64 = CopyAhead.freeSpaceFloor,
        isAllowed: @escaping @MainActor (URL) -> Bool = CopyAhead.isWorthCopying, copier: @escaping Copier = CopyAhead.copy
    ) {
        self.root = root
        self.floor = floor
        self.isAllowed = isAllowed
        self.copier = copier
    }

    private static func note(_ message: LogMessage) { ActivityLog.note("copy ahead", message) }

    /// Starts copying `card`'s files, in the order `wanted` lists them. `wanted` is asked again
    /// once anything it observes has changed, so shots found on the NAS meanwhile drop out.
    /// Does nothing if another is started meanwhile. A card being imported waits for that to fail.
    func start(card: URL, key: String, wanted: @escaping () -> [CardFile]) async {
        let opening = Opening(card: card)
        self.opening = opening
        await stopRuns()
        guard isAllowed(card) else { return }
        guard self.opening?.id == opening.id, !waitsForImport(of: card, key: key, wanted) else { return }
        var store: CardCopies, removalsBefore: Int
        repeat {
            removalsBefore = removals
            store = await Self.copies(of: card, key: key, in: root())
            guard self.opening?.id == opening.id, !waitsForImport(of: card, key: key, wanted) else { return }
        } while removals != removalsBefore
        self.opening = nil
        self.store = store
        Self.available.withLock { $0 = store.available() }
        let stopping = Flag()
        run = Run(copies: store, stopping: stopping, task: Task {
            let finished = await copy(into: store, stopping: stopping, wanted: wanted)
            await Self.save(store)
            // Done only once the manifest lists every copy, as an import goes by the manifest.
            if finished && !stopping.isSet { state = .done }
        })
    }

    /// A folder on this device has nothing to gain from a second copy.
    private static func isWorthCopying(_ card: URL) -> Bool {
        isExternal(card) && SampleShots.allows(card) && !ProcessInfo.isRunningTests
    }

    /// The Mac mounts cards under /Volumes. A card picked in Files on the iPad can be anywhere
    /// outside the app's own container.
    private static func isExternal(_ card: URL) -> Bool {
        let path = card.path(percentEncoded: false)
        #if os(macOS)
        return path.hasPrefix("/Volumes/")
        #else
        return !path.hasPrefix(URL.homeDirectory.path(percentEncoded: false))
        #endif
    }

    /// Stops copying and waits for the file being copied to be abandoned.
    func stop() async {
        opening = nil
        importing?.waiting = nil
        await stopRuns()
        // The card can be swapped unnoticed until it's opened again, for another with files at the same paths.
        if store != nil || importing != nil { Self.available.withLock { $0 = [:] } }
    }

    /// Only those of `copies`, if it's given. Others may wait for the same one, and start the next before
    /// this carries on.
    private func stopRuns(of copies: CardCopies? = nil) async {
        while let current = run, copies == nil || current.copies === copies {
            current.stopping.set(true)
            current.task.cancel()
            await current.task.value
            guard run?.task == current.task else { continue }
            run = nil
            if state == .copying { state = .idle }
        }
    }

    /// Stops copying `card` and forgets it, keeping what was copied for its next visit.
    func close(_ card: URL) async {
        if opening?.card == card { opening = nil }
        if importing?.card == card {
            importing?.isClosed = true
            importing?.waiting = nil
        }
        guard let closing = store, closing.card == card else { return }
        await stopRuns(of: closing)
        // It may have been opened again, or given way to another.
        guard store === closing else { return }
        store = nil
        state = .idle
        Self.available.withLock { $0 = [:] }
        Self.note("Stopped copying ahead from \(CardScanner.name(of: card))")
    }

    /// Lets go of whichever card it's copying, as `close(_:)`.
    func close() async {
        opening = nil
        importing?.waiting = nil
        if let card = store?.card { await close(card) }
    }

    // MARK: Importing

    /// Stops copying `card` until `endImport(succeeded:)`, for its copies of `files` to be taken. Saves
    /// which there are, and that they're to be kept if the import is cut off; false if it can't, when a quit
    /// would lose track of them.
    @discardableResult
    func beginImport(of card: URL, key: String, taking files: [CardFile] = []) async -> Bool {
        if opening?.card.isSameCard(as: card) == true { opening = nil }
        if let store, store.key == key, store.card.isSameCard(as: card) {
            importing = Importing(card: card, key: key, copies: store, files: files)
            self.store = nil
            await stopRuns(of: store)
        } else {
            // Its plan stays on screen when another card is opened.
            importing = Importing(card: card, key: key, files: files, isClosed: true)
            importing?.copies = await Self.copies(of: card, key: key, in: root())
        }
        guard let copies = importing?.copies else { return true }
        let isMarked = await Self.markKept(copies)
        guard !copies.isEmpty else { return isMarked }
        return await Self.save(copies, renewing: files) && isMarked
    }

    /// Whether `card` is being imported, in which case `wanted` is kept for if that fails.
    private func waitsForImport(of card: URL, key: String, _ wanted: @escaping () -> [CardFile]) -> Bool {
        guard let importing, importing.key == key, importing.card.isSameCard(as: card) else { return false }
        opening = nil
        self.importing?.isClosed = false
        self.importing?.waiting = wanted
        return true
    }

    /// Puts the copy of `file`, of the card being imported, at `destination` as well and returns its
    /// SHA-256, if the card's file is unchanged since it was copied.
    func take(_ file: CardFile, to destination: URL) -> String? {
        #if TEST_MODE
        // Otherwise the card isn't read, and nothing goes wrong.
        if TestFaults.now.card != nil { return nil }
        #endif
        guard let hash = importing?.copies?.take(file, to: destination) else { return nil }
        importing?.taken.append((file: file, url: destination))
        return hash
    }

    /// A verified copy in the folders of the import under way.
    nonisolated struct Taken: Sendable {
        let file: CardFile
        let url: URL
        /// The card file's modification date, from before it was copied.
        let modified: Date?
        let hash: String
    }

    /// Keeps `taken` among the card's copies as well, wherever each came from, so that losing the import
    /// doesn't lose them: a card that fails partway may never be read again. Returns those that
    /// couldn't be.
    func keep(_ taken: [Taken]) async -> [Taken] {
        guard let copies = importing?.copies else { return taken }
        importing?.taken += taken.map { (file: $0.file, url: $0.url) }
        return await Self.keep(taken, in: copies)
    }

    @concurrent
    private static func keep(_ taken: [Taken], in copies: CardCopies) async -> [Taken] {
        var left: [Taken] = []
        do {
            if !taken.isEmpty { try copies.markKept() }
        } catch {
            // They'd be deleted after some days.
            await note("Couldn't mark the copies of \(CardScanner.name(of: copies.card)) to be kept: \(error)")
            return taken
        }
        for copy in taken {
            do {
                try copies.add(copy.url, of: copy.file, modified: copy.modified, hash: copy.hash)
            } catch {
                await note("Couldn't keep \(copy.url.lastPathComponent) for another try: \(error)")
                left.append(copy)
            }
        }
        do {
            try copies.saveIfChanged()
        } catch {
            // Nothing could find them after a quit.
            await note("Couldn't save what was copied from \(CardScanner.name(of: copies.card)): \(error)")
            return taken
        }
        let lost = Set(left.map(\.url))
        return taken.filter { lost.contains($0.url) || !copies.holds($0.url, as: $0.file) }
    }

    /// Once the import is complete and on the disk, removes the copies it has under names of its own, or
    /// keeps them for another try if it failed. Any others stay either way: a failing card can list
    /// fewer files than it did, and what's at the destination or in the bin already was only sampled. Any of
    /// `unread`, which it couldn't read, are kept as a failed import's are.
    func endImport(succeeded: Bool, unread: Set<CardFile> = []) async {
        guard let importing else { return }
        if succeeded, store == nil { forget() }
        if let copies = importing.copies {
            if succeeded {
                await Self.discard(importing.taken, from: copies, unread: unread)
            } else {
                if !copies.isEmpty { await Self.save(copies, renewing: importing.files) }
                await Self.keepUntilRemoved(copies)
            }
        }
        // Not before, or the card could be opened again with copies about to be deleted.
        guard let ended = self.importing else { return }
        self.importing = nil
        guard !succeeded, store == nil else { return }
        if ended.isClosed { return forget() }
        store = ended.copies
        if opening == nil, let wanted = ended.waiting { await start(card: ended.card, key: ended.key, wanted: wanted) }
    }

    // MARK: Left by failed imports

    /// What's kept of imports that failed or were cut off, newest first, but for the card being imported.
    func kept() async -> [KeptCopies] {
        let found = await Self.kept(in: root())
        return found.filter { !isImported($0) }
    }

    @concurrent
    private static func kept(in root: URL) async -> [KeptCopies] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.compactMap(KeptCopies.init(in:)).sorted { $0.date > $1.date }
    }

    /// Asked by name, as the import may still be listing them.
    private func isImported(_ kept: KeptCopies) -> Bool {
        importing.map { CardCopies.folderName(card: $0.card, key: $0.key) == kept.id } ?? false
    }

    /// Deletes `kept` from this device; false if its card is being imported.
    func remove(_ kept: KeptCopies) async -> Bool {
        guard !isImported(kept) else { return false }
        // Its card is open, and goes on being read itself.
        if let open = store, open.folder.lastPathComponent == kept.id {
            await stopRuns(of: open)
            guard !isImported(kept) else { return false }
            if store === open {
                store = nil
                forget()
            }
        }
        // Moved away at once, so an import begun while they're being deleted has a folder of its own.
        let removed = kept.folder.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.moveItem(at: kept.folder, to: removed)
        } catch {
            Self.note("Couldn't remove the copies kept from \(kept.cardName): \(error)")
            return false
        }
        removals += 1
        Self.note("Removed \(kept.files) copies kept from \(kept.cardName), whose import didn't finish")
        await Self.delete(removed)
        return true
    }

    @concurrent
    private static func delete(_ folder: URL) async { try? FileManager.default.removeItem(at: folder) }

    @concurrent
    private static func markKept(_ copies: CardCopies) async -> Bool {
        do {
            try copies.markKept()
            return true
        } catch {
            await note("Couldn't mark the copies of \(CardScanner.name(of: copies.card)) to be kept: \(error)")
            return false
        }
    }

    @concurrent
    private static func keepUntilRemoved(_ copies: CardCopies) async { copies.keepUntilRemoved() }

    private func forget() {
        state = .idle
        Self.available.withLock { $0 = [:] }
    }

    // MARK: Asking

    /// The bytes of `files` already copied, which Import won't need more room for.
    func copiedBytes(of files: [CardFile]) -> Int64 {
        guard let store else { return 0 }
        return files.filter(store.has).reduce(0) { $0 + $1.size }
    }

    /// Every copy any card's manifest lists, but for those `removeStale` may be about to delete.
    func listed() -> Set<FileStamp> {
        let cutoff = Date.now.addingTimeInterval(-Double(Self.keepDays - 1) * 86_400)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root(), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.reduce(into: []) { stamps, folder in
            let isKept = CardCopies.isKept(folder)
            for (url, listed) in CardCopies.listed(in: folder) {
                guard let used = listed.entry.used, isKept || used > cutoff, let stamp = FileStamp(of: url) else { continue }
                stamps.insert(stamp)
            }
        }
    }

    /// Removes copies unused for `keepDays`, but for those a failed import left. Only while no card is open or being imported.
    static func removeStale(in root: URL = folder) {
        let manager = FileManager.default
        let cutoff = Date.now.addingTimeInterval(-Double(keepDays) * 86_400)
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // A hidden one was being removed.
        for folder in folders where !CardCopies.isKept(folder) || folder.lastPathComponent.hasPrefix(".") {
            let manifest = folder.appending(path: CardCopies.manifestName)
            let touched = (try? manifest.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let touched else { continue }
            guard touched < cutoff else {
                let removed = CardCopies.removeUnused(in: folder, since: cutoff)
                if removed > 0 { note("Deleted \(removed) copies from \(folder.lastPathComponent), unused for \(keepDays) days") }
                continue
            }
            note("Deleting copies of \(folder.lastPathComponent), unused for \(keepDays) days")
            try? manager.removeItem(at: folder)
        }
    }

    // MARK: Previews

    /// The open card's files copied so far, by their URL on the card, so previews can read them
    /// from this device's storage instead of the card.
    nonisolated private static let available = Mutex<[URL: URL]>([:])

    nonisolated static func localCopy(of url: URL) -> URL? {
        available.withLock { $0[url] }
    }

    // MARK: Copying

    private func copy(into store: CardCopies, stopping: Flag, wanted: () -> [CardFile]) async -> Bool {
        state = .copying
        var failed: Set<URL> = []
        let started = ContinuousClock.now
        var copiedNow = 0
        var count = 0
        // Going over every file takes long enough on a full card to hold up scrolling, so it isn't done for each.
        var left: ArraySlice<CardFile> = []
        let changed = Flag()
        changed.set(true)
        while !Task.isCancelled {
            if changed.isSet {
                changed.set(false)
                let files = withObservationTracking(wanted, onChange: { changed.set(true) })
                let missing = files.filter { !store.renew($0) }
                count = files.count
                totalBytes = files.reduce(0) { $0 + $1.size }
                copiedBytes = totalBytes - missing.reduce(0) { $0 + $1.size }
                left = missing.filter { !failed.contains($0.url) }[...]
            }
            guard let next = left.popFirst() else {
                Self.note("All \(count) files of \(CardScanner.name(of: store.card)) are copied to this \(Device.name) (\(copiedNow) copied this time, in \(started.duration(to: .now).formatted(.units(allowed: [.minutes, .seconds]))))")
                return true
            }
            guard Self.hasRoom(for: next.size, above: floor) else {
                state = .outOfRoom
                Self.note("Stopped copying \(CardScanner.name(of: store.card)) ahead, to keep \(floor.formatted(.byteCount(style: .file))) free on this \(Device.name)")
                return false
            }
            do {
                try await ActivityLog.timed("copy ahead", "Copying \(next.url.lastPathComponent) ahead", expected: .seconds(30)) {
                    try await copier(next, store, stopping)
                }
                Self.available.withLock { $0[next.url] = store.url(of: next) }
                copiedBytes += next.size
                copiedNow += 1
            } catch is CancellationError {
                return false
            } catch {
                guard next.url.fileExists else {
                    // The card was removed.
                    state = .idle
                    return false
                }
                Self.note("Couldn't copy \(next.url.lastPathComponent) ahead; Import will copy it instead: \(error)")
                failed.insert(next.url)
            }
        }
        return false
    }

    @concurrent
    static func copy(_ file: CardFile, into store: CardCopies, stopping: Flag) async throws {
        #if TEST_MODE
        if TestFaults.now.card != nil { throw FileTransfer.Unreadable(underlying: POSIXError(.EIO)) }
        if TestFaults.now.isSlow { try await Task.sleep(for: .milliseconds(400)) }
        #endif
        let modified = try CardCopies.modificationDate(of: file.url)
        // One may be there already that was never listed, as after a quit, and the card may not be
        // readable any more. So it's only replaced by a whole copy.
        let destination = store.folder.appending(path: ".\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }
        let hash = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            // A dispatch thread, as the copy blocks while previews are reading the card.
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try CardReads.shared.waitUntilQuiet(unless: stopping)
                    return try FileTransfer.copyVerified(file.url, to: destination, keepsDate: true, checkIn: {
                        try CardReads.shared.waitUntilQuiet(unless: stopping)
                    })
                })
            }
        }
        try store.add(destination, of: file, modified: modified, hash: hash)
        store.saveIfDue()
    }

    @discardableResult
    @concurrent
    private static func save(_ store: CardCopies, renewing files: [CardFile] = []) async -> Bool {
        for file in files { store.renew(file) }
        do {
            try store.save()
            return true
        } catch {
            await note("Couldn't save what was copied from \(CardScanner.name(of: store.card)): \(error)")
            return false
        }
    }

    @concurrent
    private static func discard(_ taken: [(file: CardFile, url: URL)], from store: CardCopies, unread: Set<CardFile>) async {
        if unread.contains(where: { store.url(of: $0).fileExists }) { store.keepUntilRemoved() }
        let left = store.discard(taken)
        if left > 0 { await note("Keeping \(left) copies of \(CardScanner.name(of: store.card)) that its import didn't take") }
    }

    /// Away from the main actor, as it looks at every copy and the file it's of.
    @concurrent
    private static func copies(of card: URL, key: String, in root: URL) async -> CardCopies {
        let copies = CardCopies(card: card, key: key, root: root)
        copies.compareWithCard()
        return copies
    }

    private static func hasRoom(for bytes: Int64, above floor: Int64) -> Bool {
        let values = try? folder.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
        return free - bytes >= floor
    }
}
