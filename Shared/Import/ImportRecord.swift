// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One import's progress, saved after every file so an upload interrupted by a quit, a crash or
/// a lost connection picks up where it stopped. Kept once finished, as history.
nonisolated struct ImportRecord: Codable, Identifiable, Sendable {
    enum CardOutcome: String, Codable, Sendable {
        case erased, left
        /// Erasing was chosen, but nothing was deleted: see `notErased` and `eraseReport`.
        case notErased
        /// Some files couldn't be deleted, or the card was removed partway.
        case partlyErased
        /// What a later version of Takeup recorded, which this one can't read. Something may have
        /// been deleted, and nothing more is: the card isn't asked about or erased for this import.
        case unknown

        init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    /// Why a card waiting to be erased wasn't.
    enum NotErased: String, Codable, Sendable {
        /// Taken out of the reader before the upload finished.
        case cardRemoved
        /// Closed in Takeup, which lets go of it, before the upload finished.
        case cardClosed
        /// Takeup quit, or was stopped, before the card was erased.
        case interrupted
        /// The user turned erasing off, or stopped this one, before the upload finished.
        case cancelled
        /// The rest of the import was sent somewhere else, so its copies are in two places.
        case sentElsewhere
        /// A reason a later version of Takeup recorded. The choice isn't offered again on its strength.
        case unknown

        init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }

        /// Whether it happened to the erase rather than being chosen, so the choice is offered again.
        var asksAgain: Bool {
            switch self {
            case .cardRemoved, .cardClosed, .interrupted: true
            case .cancelled, .sentElsewhere, .unknown: false
            }
        }
    }

    enum State: String, Codable, Sendable {
        /// Copied to this device and checked.
        case staged
        /// Copied to the NAS and checked.
        case uploaded

        /// Imports from before Takeup stopped waiting for Immich also say `inLibrary`, which
        /// came after `uploaded`.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = raw == "inLibrary" ? .uploaded : State(rawValue: raw) ?? .staged
        }
    }

    struct Entry: Codable, Sendable {
        /// Card files of one shot share this, so a renamed shot keeps its files paired. Imports from
        /// before sidecars were imported have a GoPro proxy under its own.
        let shot: String
        /// e.g. `Camera/2026/11`, relative to the Media share.
        var folder: String
        let originalName: String
        let size: Int64
        let hash: String
        /// The name it was saved under on the NAS, once uploaded.
        var nasName: String?
        var state: State
        /// Set once the uploaded copy was read back from the destination in full and matched
        /// `hash`. Nil in imports from before this was recorded, which erasing compares in full.
        var checkedWhole: Bool?
        /// Its name among the staged copies, when another shot of the import had `originalName` first:
        /// cameras number each folder from 1 again.
        var stagedName: String?
        /// The folder it's staged under, once its import has been sent somewhere it's filed differently.
        var stagedFolder: String?
        /// The day it was taken, as the camera had it. Nil in imports from before this was recorded.
        var day: DateComponents?
        /// Set on a file that had got to one of `ImportRecord.earlierDestinations` before the rest were
        /// sent elsewhere. `folder` and `nasName` are there.
        var sentTo: Int?
        /// A copy of its shot that was at the destination already, by path there. A sidecar goes beside
        /// it, whatever the rest of the shot does.
        var beside: String?
        /// `FileTransfer.sample(of:)` it, which tells whether a card file is this one where the copy
        /// can't be read, as in Photos. Nil in imports from before this was recorded.
        var sample: String?

        var stagedPath: String { NASPath.join(stagedFolder ?? folder, stagedName ?? originalName) }
        /// See `ImportRecord.fileKey(_:)`.
        var fileKey: String { "\(originalName)|\(size)" }
        /// Where it was on the card: every file of a shot is in one folder.
        var cardPath: String { "\((shot as NSString).deletingLastPathComponent)/\(originalName)" }
        var isSidecar: Bool { SidecarName.isSidecar(originalName) }
        /// An edit or a clip's extras, which alone aren't the shot.
        var isSideFile: Bool { CardScanner.isSideFile((originalName as NSString).pathExtension.lowercased()) }
        var nasPath: String? { nasName.map { NASPath.join(folder, $0) } }
    }

    struct RememberedReject: Codable, Sendable {
        /// `MediaItem.memoryKey`.
        let key: String
        /// The shot's files, relative to the card.
        let files: [String]
    }

    let id: UUID
    let started: Date
    let cardName: String
    var shots: Int
    /// Rejected shots this import set aside, leaving out any an earlier import already had.
    var rejectedShots: Int
    var entries: [Entry]
    /// Files left on the card as they couldn't be read, by path on it. Nil if there were none.
    var unread: [String]?
    var card: CardOutcome?
    /// Shots erasing left on the card because their NAS copies couldn't be confirmed.
    var keptOnCard: Int?
    /// The card to erase once every file is uploaded and checked: set by Erase When Uploaded,
    /// cleared once erasing is done or can't be.
    var pendingErase: CardErase?
    /// What erasing did, shot by shot; nil in imports from before it was recorded.
    var eraseReport: EraseReport?
    /// With `card` still nil, erasing was cut short rather than called off, and the card is asked
    /// about again when it's next open: see `NotErased.asksAgain`.
    var notErased: NotErased?
    /// Set before anything is deleted from its card. `card` stays nil if Erase Now is cut short, so that
    /// the card is asked about again, but the copies here may be the only ones.
    var eraseStarted: Bool?
    /// `CardErase.volumeID(of:)` its card, to tell it from another of the same name. Nil if it has none,
    /// or in imports from before this was recorded.
    var volume: String?
    /// When every file was on the NAS and checked. The staged copies are kept for a few days
    /// after; see `Importer.removeOldStaging()`.
    var finished: Date?
    /// The import's folder in the Rejected bin, e.g. `2026-11-19 14.05 TESTCARD`.
    var rejectFolder: String?
    /// The card's files that were no shot's, which stayed on it. Nil in imports from before they were counted.
    var otherFiles: OtherFiles?
    /// The rejects it set aside, to stop remembering them as rejected once they're erased from the
    /// card. Nil in imports from before this was recorded.
    var rememberedRejects: [RememberedReject]?
    /// Set on an upload of rejects recovered from that import's Rejected bin folder.
    var recoveredFrom: UUID?
    /// The recovered files, relative to the Rejected bin, removed from it once on the NAS.
    var recoveredFiles: [String]?
    /// Where its files go, whatever Settings say since. Nil in imports from before destinations
    /// were recorded, which go to the destination in use (see `Importer.startWorking()`).
    var destination: Destination?
    /// Where it was going before the rest of it was sent elsewhere, oldest first.
    var earlierDestinations: [Destination]?
    /// The card its files are uploaded from, when this device had no room to copy them first. Nothing
    /// is staged then, so the card has to stay in until they're all uploaded.
    var readsCard: URL?
    /// Shots to add to Photos once they're on the destination. Nil when none were marked.
    var photos: PhotosRequest?

    /// Whether anything may have been deleted from its card.
    var mayHaveErased: Bool { card == .erased || card == .partlyErased || card == .unknown || eraseStarted == true }
    var isFinished: Bool { finished != nil }
    /// Waiting to erase its card once it's uploaded.
    var erasesWhenUploaded: Bool { pendingErase != nil && card == nil }
    /// The card files it copied, as `fileKey`s.
    var fileKeys: Set<String> {
        Set(entries.map(\.fileKey))
    }

    /// A card file by its name and size, to look up among an import's `fileKeys`.
    static func fileKey(_ file: CardFile) -> String { "\(file.url.lastPathComponent)|\(file.size)" }

    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.size } }
    var uploadedBytes: Int64 { entries.filter { $0.state != .staged }.reduce(0) { $0 + $1.size } }
    var hasStaged: Bool { entries.contains { $0.state == .staged } }
    var stagedCount: Int { entries.count { $0.state == .staged } }
    /// Shots still to add to Photos, which keep it from finishing, as their copies here may be erased with it.
    var waitsForPhotos: Bool { photos?.waiting.isEmpty == false }
    /// The folders it went into at `destination`, e.g. `Camera/2026/11`.
    var folders: [String] { Array(Set(entries.filter { $0.sentTo == nil }.map(\.folder))).sorted() }

    /// Where `entry` goes, or went.
    func destination(of entry: Entry) -> Destination? {
        guard let index = entry.sentTo else { return destination }
        return earlierDestinations.flatMap { $0.indices.contains(index) ? $0[index] : nil }
    }

    /// `entry`'s folder without the import folder it's in, e.g. `2026/11`.
    func subfolder(of entry: Entry) -> String {
        let root = destination(of: entry)?.importFolder ?? ""
        if entry.folder == root { return "" }
        return !root.isEmpty && entry.folder.hasPrefix("\(root)/") ? String(entry.folder.dropFirst(root.count + 1)) : entry.folder
    }

    /// Sends what isn't at `old` yet to `new` instead. One record and its staged copies stay as they
    /// are, so saving it is all there is to it, and a crash leaves it going to one place or the other.
    mutating func redirect(from old: Destination, to new: Destination) {
        let earlier = (earlierDestinations ?? []) + [old]
        for index in entries.indices {
            if entries[index].state == .uploaded {
                entries[index].sentTo = entries[index].sentTo ?? earlier.count - 1
            } else {
                let subfolder = entries[index].day.map(new.layout.subfolder(for:)) ?? subfolder(of: entries[index])
                entries[index].stagedFolder = entries[index].stagedFolder ?? entries[index].folder
                entries[index].folder = NASPath.join(new.importFolder, subfolder)
                entries[index].beside = nil
            }
        }
        earlierDestinations = earlier
        destination = new
        // Erasing confirms an import's copies at one destination.
        if eraseStarted == true, card == nil {
            card = .partlyErased
        } else if pendingErase != nil, card == nil {
            card = .notErased
            notErased = .sentElsewhere
        } else if recoveredFrom == nil, card == nil {
            card = .left
        }
        pendingErase = nil
    }

    /// Counts the entry at `index` as arrived at `sent`, where the import was headed when it went, in
    /// `folder` there.
    mutating func markUploaded(_ index: Int, at sent: Destination?, in folder: String) {
        entries[index].state = .uploaded
        if destination != sent {
            // The rest was sent elsewhere meanwhile.
            entries[index].folder = folder
            entries[index].sentTo = earlierDestinations?.lastIndex { $0 == sent }
        }
    }

    var stagingFolder: URL { Self.stagingFolder(of: id) }
    static func stagingFolder(of id: UUID) -> URL { staging.appending(path: id.uuidString, directoryHint: .isDirectory) }

    private func isStaged(_ name: String, in folder: String) -> Bool {
        stagingFolder.appending(path: NASPath.join(folder, name)).fileExists
    }

    /// The suffix under which none of a shot's files is staged yet, so they stay paired here too.
    func stagedSuffix(for files: [(name: String, folder: String)], shot stem: String) -> String {
        var suffix = "", n = 0
        while files.contains(where: { isStaged(SidecarName.adding(suffix, to: $0.name, shot: stem), in: $0.folder) }) {
            n += 1
            suffix = "_\(n)"
        }
        return suffix
    }

    /// The name to stage a file under, its shot having taken `suffix`; nil when it's its own.
    func stagedName(for name: String, suffix: String = "", shot stem: String, in folder: String) -> String? {
        var staged = SidecarName.adding(suffix, to: name, shot: stem)
        // Two files of one shot can differ only in case, where the card's file system allows it.
        if isStaged(staged, in: folder) { staged = Importer.suffixed([staged]) { isStaged($0, in: folder) }[0] }
        return staged == name ? nil : staged
    }

    func stagedURL(of entry: Entry) -> URL { stagingFolder.appending(path: entry.stagedPath) }

    /// Where `entry` is uploaded from: its staged copy, or the card file itself.
    func sourceURL(of entry: Entry) -> URL {
        readsCard == nil ? stagedURL(of: entry) : URL(filePath: entry.cardPath)
    }

    /// Whether the card it reads from is in the reader, and open where that's needed to read it.
    var isCardPresent: Bool {
        guard let readsCard else { return true }
        return CardErase.isPresent(readsCard, volume: volume)
    }

    static var folder: URL { AppPaths.support.appending(path: "Imports", directoryHint: .isDirectory) }
    static var staging: URL { AppPaths.support.appending(path: "Staging", directoryHint: .isDirectory) }

    private var fileURL: URL { Self.fileURL(of: id) }
    private static func fileURL(of id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try JSONFile.write(self, to: fileURL)
    }

    /// Waits until the staged copies and the record are on the disk itself, as they may be all there
    /// is once the card is erased. Writing only hands them to the disk, which keeps the latest in
    /// memory for a while; after losing power then, the copies would look half made and be removed.
    @concurrent
    func settle() async throws {
        let file = try FileHandle(forReadingFrom: fileURL)
        defer { try? file.close() }
        guard fcntl(file.fileDescriptor, F_FULLFSYNC) != -1 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Marks the staged copies as incomplete until `finishStaging()`. Named like the partial files
    /// `FileTransfer` writes, so `isIncomplete(_:)` finds either.
    func beginStaging() throws {
        try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        try Data().write(to: copyingMarker)
    }

    /// Call before saving the record: from then on these may be the only copies.
    func finishStaging() throws {
        try FileManager.default.removeItem(at: onlyCopiesMarker.fileExists ? onlyCopiesMarker : copyingMarker)
    }

    /// Marks the staged copies as ones `CopyAhead` couldn't keep as well, so they outlast the import even
    /// if it's cut off. Renamed, as there may be no room for another file.
    func markOnlyCopies() {
        try? FileManager.default.moveItem(at: copyingMarker, to: onlyCopiesMarker)
    }

    private var copyingMarker: URL { stagingFolder.appending(path: ".copying.part") }
    private var onlyCopiesMarker: URL { Self.onlyCopiesMarker(in: stagingFolder) }
    private static func onlyCopiesMarker(in folder: URL) -> URL { folder.appending(path: ".only-copies") }

    /// Whether `folder` was certainly still being copied into when Takeup quit. Its card is then
    /// untouched, as a card is only erased once the copies are complete and recorded, but may not be
    /// readable any more.
    static func isIncomplete(_ folder: URL) -> Bool {
        guard UUID(uuidString: folder.lastPathComponent) != nil, !onlyCopiesMarker(in: folder).fileExists,
              let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        else { return false }
        for case let file as URL in files where file.lastPathComponent.hasPrefix(".") && file.pathExtension == "part" { return true }
        return false
    }

    /// Removes `folder`, which `isIncomplete`, if every copy in it is somewhere else as well. If not they all
    /// stay, as a shot's files belong together. Returns how many stay, or 1 if that can't be told.
    static func clearIncomplete(_ folder: URL, isElsewhere: (URL) -> Bool) -> Int {
        var isWhole = true
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], errorHandler: { _, _ in
            isWhole = false
            return true
        })?.allObjects as? [URL] else { return 1 }
        let copies = files.filter { !$0.lastPathComponent.hasPrefix(".") && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
        // The folder last, as it's only known to be incomplete by what's hidden in it.
        if isWhole, copies.allSatisfy(isElsewhere), copies.allSatisfy({ (try? FileManager.default.removeItem(at: $0)) != nil }) {
            try? FileManager.default.removeItem(at: folder)
            return 0
        }
        // So that it isn't taken for incomplete again.
        for file in files where file.lastPathComponent.hasPrefix(".") && file.pathExtension == "part" { try? FileManager.default.removeItem(at: file) }
        return max(copies.filter(\.fileExists).count, 1)
    }

    /// Removes the record and whatever is left of its staged copies.
    func discard() { Self.discard(id) }

    static func discard(_ id: UUID) {
        try? FileManager.default.removeItem(at: stagingFolder(of: id))
        try? FileManager.default.removeItem(at: fileURL(of: id))
    }

    /// Removes the record alone, leaving its staged copies to be exported.
    func removeRecord() { try? FileManager.default.removeItem(at: fileURL) }

    func removeStaging() {
        try? FileManager.default.removeItem(at: stagingFolder)
    }

    /// Every import, finished or not, oldest first.
    static func all() -> [ImportRecord] { saved().records }

    /// Which of `names`, folders in the Rejected bin, an import from `cardName` has as its own.
    /// Only records naming one are decoded, as the history is kept for good: decoding 200 imports of
    /// 1,000 files took 1.4 seconds, and searching them 0.03.
    static func rejectFolders(among names: Set<String>, cardName: String) -> Set<String> {
        let key = Data(#""rejectFolder":"#.utf8)
        // The file system can give an accented name back in another form than it was saved in.
        let values = names.flatMap { [$0, $0.precomposedStringWithCanonicalMapping, $0.decomposedStringWithCanonicalMapping] }
            .compactMap { try? JSONEncoder().encode($0) }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file), let value = data.range(of: key).map({ data[$0.upperBound...] }),
                  values.contains(where: { value.starts(with: $0) }),
                  let record = try? JSONDecoder().decode(ImportRecord.self, from: data), record.cardName == cardName
            else { return nil }
            return record.rejectFolder
        })
    }

    /// What the Imports folder holds.
    struct Saved {
        /// Oldest first.
        var records: [ImportRecord] = []
        /// Imports whose records can't be read or decoded, as after going back to an older version.
        var unreadable: Set<UUID> = []
        /// Every import with a record, whether or not it can be read; nil if the folder can't be listed.
        var known: Set<UUID>?
    }

    static func saved() -> Saved {
        var saved = Saved()
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            if (error as? CocoaError)?.code == .fileReadNoSuchFile {
                // Not there until the first import, so there are none.
                saved.known = []
            } else {
                ActivityLog.problem("import", "Couldn't list the import records: \(error)")
            }
            return saved
        }
        saved.known = Set(files.compactMap { UUID(uuidString: String($0.lastPathComponent.prefix { $0 != "." })) })
        for file in files where file.pathExtension == "json" {
            do {
                saved.records.append(try JSONDecoder().decode(ImportRecord.self, from: Data(contentsOf: file)))
            } catch {
                ActivityLog.problem("import", "Couldn't read the import record \(file.lastPathComponent), so it and its copies are kept as they are: \(error)")
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) { saved.unreadable.insert(id) }
            }
        }
        saved.records.sort { $0.started < $1.started }
        return saved
    }
}
