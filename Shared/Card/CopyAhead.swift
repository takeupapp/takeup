import CryptoKit
import Foundation
import Synchronization

/// Copies the open card's files to this device while the user sorts it, so Import only has to link
/// them into place. Selected and rejected shots alike are copied, as Import keeps both: which
/// section a shot ends up in only matters once Import takes its copies, so sorting never
/// disturbs the copying. Shots already on the NAS aren't copied.
@Observable
final class CopyAhead {
    static let shared = CopyAhead()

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
            await copy(into: store, stopping: stopping, wanted: wanted)
            await Self.save(store)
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

    private func copy(into store: CardCopies, stopping: Flag, wanted: () -> [CardFile]) async {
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
                state = .done
                Self.note("All \(count) files of \(CardScanner.name(of: store.card)) are copied to this \(Device.name) (\(copiedNow) copied this time, in \(started.duration(to: .now).formatted(.units(allowed: [.minutes, .seconds]))))")
                return
            }
            guard Self.hasRoom(for: next.size, above: floor) else {
                state = .outOfRoom
                Self.note("Stopped copying \(CardScanner.name(of: store.card)) ahead, to keep \(floor.formatted(.byteCount(style: .file))) free on this \(Device.name)")
                return
            }
            do {
                try await ActivityLog.timed("copy ahead", "Copying \(next.url.lastPathComponent) ahead", expected: .seconds(30)) {
                    try await copier(next, store, stopping)
                }
                Self.available.withLock { $0[next.url] = store.url(of: next) }
                copiedBytes += next.size
                copiedNow += 1
            } catch is CancellationError {
                return
            } catch {
                guard next.url.fileExists else {
                    // The card was removed.
                    state = .idle
                    return
                }
                Self.note("Couldn't copy \(next.url.lastPathComponent) ahead; Import will copy it instead: \(error)")
                failed.insert(next.url)
            }
        }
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
        let sizes = CardCopies.files(in: folder).compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        guard !sizes.isEmpty else { return nil }
        id = folder.lastPathComponent
        self.folder = folder
        cardName = mark.card
        date = mark.date
        files = sizes.count
        bytes = sizes.reduce(0) { $0 + Int64($1) }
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
    var isEmpty: Bool { entries.withLock(\.isEmpty) }
    private let entries: Mutex<[String: Entry]>
    /// Those of `entries` whose file on the card isn't the one that was copied, as cameras can number from
    /// 1 again. They may be all that's left of the earlier ones, so they stay until replaced.
    private let outdated = Mutex<Set<String>>([])
    /// Whether the manifest on disk is behind `entries`.
    private let hasChanged = Mutex(false)
    private let lastSaved = Mutex<ContinuousClock.Instant?>(nil)
    /// An earlier import of the card failed or was cut off, and its copies haven't all been taken since.
    private let isKeptFromEarlier: Mutex<Bool>
    /// The manifest lists the whole card. One copied but not listed when Takeup quits is copied again.
    private static let saveInterval: Duration = .seconds(5)

    init(card: URL, key: String, root: URL) {
        self.card = card
        self.key = key
        folder = root.appending(path: Self.folderName(card: card, key: key), directoryHint: .isDirectory)
        isKeptFromEarlier = Mutex(Self.isKept(folder))
        let manifest = folder.appending(path: Self.manifestName)
        // Set aside, as the next save would replace it.
        if manifest.fileExists, JSONFile.read([String: Entry].self, from: manifest) == nil {
            try? FileManager.default.moveItem(at: manifest, to: folder.appending(path: ".unreadable-\(UUID().uuidString)"))
        }
        entries = Mutex(Dictionary(uniqueKeysWithValues: Self.listed(in: folder).values.map { ($0.path, $0.entry) }))
    }

    /// What the manifest in `folder` lists, by where each copy is. One may have been about to be
    /// replaced, or never have got there.
    static func listed(in folder: URL) -> [URL: (path: String, entry: Entry)] {
        var listed: [URL: (path: String, entry: Entry)] = [:]
        for (path, entry) in manifest(in: folder) {
            let url = folder.appending(path: path)
            guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) == entry.size else { continue }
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
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(CardScanner.name(of: card)) \(digest)"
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
            isKeptFromEarlier.withLock { $0 = true }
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
        let found = entries.withLock { $0 }.filter { path, entry in
            var file = card.appending(path: path)
            file.removeAllCachedResourceValues()
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return values?.fileSize.map(Int64.init) != entry.size || values?.contentModificationDate != entry.modified
        }
        outdated.withLock { $0 = Set(found.keys) }
    }

    func has(_ file: CardFile) -> Bool {
        let path = relativePath(of: file)
        return !outdated.withLock { $0.contains(path) } && entries.withLock { $0[path]?.size == file.size }
    }

    func available() -> [URL: URL] {
        let outdated = outdated.withLock { $0 }
        let paths = entries.withLock { $0.keys.filter { !outdated.contains($0) } }
        return Dictionary(uniqueKeysWithValues: paths.map { (card.appending(path: $0), folder.appending(path: $0)) })
    }

    /// Notes that the copy of `file` is still of use, if there is one, and returns `has(_:)`. Doesn't count
    /// as a change to be saved: with no room to, it's as well listed as before.
    @discardableResult
    func renew(_ file: CardFile) -> Bool {
        let path = relativePath(of: file)
        entries.withLock { $0[path]?.used = .now }
        return has(file)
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
        let listed = entries.withLock { $0[path] }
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
            if place.fileExists, listed?.hash != hash, isKeptFromEarlier.withLock({ $0 }) { try setAside(place, at: path) }
            let link = folder.appending(path: ".\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: link) }
            try FileManager.default.linkItem(at: copy, to: link)
            guard rename(link.path(percentEncoded: false), place.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        change { $0[path] = Entry(size: stamp.size, modified: modified, hash: hash, used: .now) }
        outdated.withLock { _ = $0.remove(path) }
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
        guard entries.withLock({ $0[path] }) != nil, let stamp = FileStamp(of: copy) else { return false }
        return FileStamp(of: folder.appending(path: path)) == stamp
    }

    private func change(_ body: (inout [String: Entry]) -> Void) {
        entries.withLock { body(&$0) }
        hasChanged.withLock { $0 = true }
    }

    /// Links to the copy from `destination` if the card's file still has the size and modification date
    /// it was copied with, and returns its hash. It stays here as well until `discard(_:)`, so an import
    /// that fails, or is cut off at any point, costs nothing.
    func take(_ file: CardFile, to destination: URL) -> String? {
        guard file.url.path(percentEncoded: false).hasPrefix(card.path(percentEncoded: false)) else { return nil }
        let path = relativePath(of: file)
        guard let entry = entries.withLock({ $0[path] }), entry.size == file.size else { return nil }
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
            if !isKeptFromEarlier.withLock({ $0 }) { try? FileManager.default.removeItem(at: folder.appending(path: Self.markName)) }
        }
        return entries.withLock(\.count)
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

    /// Read fresh each time: a `URL` keeps the values it has read, so the same one would miss a change.
    static func modificationDate(of url: URL) throws -> Date? {
        var url = url
        url.removeAllCachedResourceValues()
        return try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Even if nothing has changed, as which were used may have.
    func save() throws {
        lastSaved.withLock { $0 = .now }
        hasChanged.withLock { $0 = false }
        let snapshot = entries.withLock { $0 }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONFile.write(snapshot, to: folder.appending(path: Self.manifestName))
        } catch {
            hasChanged.withLock { $0 = true }
            throw error
        }
    }

    func saveIfChanged() throws {
        if hasChanged.withLock(\.self) { try save() }
    }

    /// Now and then while copying; call `save()` after the last.
    func saveIfDue() {
        let isDue = lastSaved.withLock { last in last.map { $0.duration(to: .now) >= Self.saveInterval } ?? true }
        if isDue { try? save() }
    }

    private func relativePath(of file: CardFile) -> String {
        file.url.path(within: card)
    }
}

/// Counts the previews reading the card right now, which copying ahead gives way to.
nonisolated final class CardReads: Sendable {
    static let shared = CardReads()

    private struct State {
        var reading = 0
        var lastFinished = ContinuousClock.now
    }

    private let state = Mutex(State())
    /// Previews come in quick succession while the user steps through shots; waiting this long
    /// after one keeps the copy from starting a read just before the next.
    private static let quietTime: Duration = .milliseconds(250)

    func reading<T>(_ body: () async throws -> T) async rethrows -> T {
        state.withLock { $0.reading += 1 }
        defer { state.withLock { $0.reading -= 1; $0.lastFinished = .now } }
        return try await body()
    }

    /// Blocks until no preview has read the card for `quietTime`; throws if `flag` is set.
    func waitUntilQuiet(unless flag: Flag) throws {
        while true {
            if flag.isSet { throw CancellationError() }
            let wait: Duration = state.withLock { state in
                if state.reading > 0 { return Self.quietTime }
                let quiet = state.lastFinished.duration(to: .now)
                return quiet >= Self.quietTime ? .zero : Self.quietTime - quiet
            }
            if wait == .zero { return }
            Thread.sleep(forTimeInterval: wait.seconds)
        }
    }
}

nonisolated final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set(_ newValue: Bool) { value.withLock { $0 = newValue } }
}
