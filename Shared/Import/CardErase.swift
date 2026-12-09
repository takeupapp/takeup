import Foundation

/// What erasing a card works from: every shot on it, each file with where its verified copy is.
/// Kept with the import while Erase When Uploaded waits for the upload, so it survives a quit.
///
/// Nothing is deleted on the strength of a sampled match. A card file goes only once a whole
/// copy of it is confirmed: read back in full from the destination, compared in full with the
/// card file there, or, when erasing now, copied to this device and checked.
nonisolated struct CardErase: Codable, Sendable {
    enum Basis: Codable, Hashable, Sendable {
        /// Copied by the import, as `ImportRecord.entries[entry]`.
        case imported(entry: Int)
        /// Already at `destination`, at this path, before the import.
        case atDestination(String)
        /// Set aside in the Rejected bin on this device.
        case rejected
        /// Has no copy anywhere, so its shot stays on the card.
        case nowhere
    }

    struct File: Codable, Hashable, Sendable {
        /// Relative to the card, e.g. `DCIM/100_FUJI/DSCF0412.RAF`.
        let path: String
        let size: Int64
        let basis: Basis
    }

    let card: URL
    /// The card's `volumeID`, as another card can take its place and its name. Nil if it has none,
    /// or in an erase saved before this was.
    let volume: String?
    let mode: EraseMode
    /// Where `atDestination` copies are; an import's uploads go to its own destination.
    let destination: Destination
    let shots: [[File]]
    /// Whether each imported card file is read in full again to make sure it's the one that was
    /// copied, as when the card may have left the reader since.
    private(set) var checksCardFiles: Bool

    init(card: URL, volume: String? = nil, mode: EraseMode, destination: Destination, shots: [[CardFile]], checksCardFiles: Bool, basis: (CardFile) -> Basis) {
        self.card = card
        self.volume = volume
        self.mode = mode
        self.destination = destination
        // Uploads can take long enough for the card to have been out and used again, and a card
        // without an ID can't be told from another, so only its files' contents count.
        self.checksCardFiles = checksCardFiles || mode == .afterUpload || volume == nil
        self.shots = shots.map { shot in
            shot.map { File(path: $0.url.path(within: card), size: $0.size, basis: basis($0)) }
        }
    }

    /// This erase, for a card seen to stay in the reader since its files were copied, so that a
    /// file still as it was then needn't be read again.
    func trustingStamps() -> CardErase {
        var erase = self
        erase.checksCardFiles = false
        return erase
    }

    /// Whether the card is there, and is the same one as far as its ID can tell.
    var isCardPresent: Bool { Self.isPresent(card, volume: volume) }

    static func isPresent(_ card: URL, volume: String?) -> Bool {
        card.fileExists && (volume == nil || volumeID(of: card) == volume)
    }

    /// Identifies the volume `card` is on, or is a folder of. Some cards have none on the iPad.
    static func volumeID(of card: URL) -> String? {
        var card = card
        card.removeAllCachedResourceValues()
        return try? card.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    var fileCount: Int { shots.reduce(0) { $0 + $1.count } }
    var reliesOnDestination: Bool {
        shots.joined().contains { if case .atDestination = $0.basis { true } else { false } }
    }
}

/// One opening of a card, to tell whether what's in its place later is still the card that was listed.
nonisolated struct CardVisit: Sendable {
    /// `CardErase.volumeID(of:)` the card as it was opened.
    let volume: String?
    private let ended = Flag()

    init(volume: String?) { self.volume = volume }

    /// The card was closed, or another opened.
    func end() { ended.set(true) }

    /// A card without an ID can't be told from another, so it has to have stayed open throughout.
    func isCard(at card: URL) -> Bool {
        card.fileExists && CardErase.volumeID(of: card) == volume && (volume != nil || !ended.isSet)
    }
}

/// What tells a file from another put in its place, or from itself once changed, without reading it.
nonisolated struct FileStamp: Hashable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    let size: off_t
    private let modified: [Int]
    private let created: [Int]

    /// Nil if there's no file at `url`.
    init?(of url: URL) {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        created = [info.st_birthtimespec.tv_sec, info.st_birthtimespec.tv_nsec]
    }
}

/// Why a shot stays on the card.
nonisolated enum KeepReason: String, Codable, Sendable {
    /// Neither imported, set aside nor found at the destination.
    case noCopy
    /// Erasing waits for the upload, which hasn't reached it.
    case notUploaded
    /// The copy it relies on couldn't be found or read: the destination was unreachable, say.
    case copyMissing
    /// The copy it relies on isn't the same, byte for byte.
    case copyDiffers
    /// The copy it relies on is online only, and wasn't downloaded to compare it.
    case copyOnlineOnly
    /// The card file isn't the one that was copied.
    case changedOnCard
    case unreadableOnCard
}

nonisolated struct KeptShot: Codable, Hashable, Sendable {
    /// The shot's path on the card without an extension, e.g. `DCIM/100_FUJI/DSCF0412`.
    let shot: String
    let reason: KeepReason
}

/// What erasing did to a card.
nonisolated struct EraseReport: Codable, Sendable {
    var erasedShots: Int
    var kept: [KeptShot]
    /// Card files that couldn't be deleted, relative to the card; their shots are partly erased.
    var failed: [String]
    /// The card was removed partway through.
    var interrupted: Bool

    var succeeded: Bool { failed.isEmpty && !interrupted }

    /// Erased only when nothing went wrong, and something was.
    var outcome: ImportRecord.CardOutcome {
        if !succeeded { return .partlyErased }
        return erasedShots == 0 && !kept.isEmpty ? .notErased : .erased
    }
}

/// Checks a card against the copies erasing relies on, then deletes what's safe to.
nonisolated enum CardEraser {
    struct Verdict: Sendable {
        /// The files to delete, a shot at a time; a shot is here only if every file of it is
        /// confirmed. Files already gone from the card are left out.
        var erasable: [[URL]] = []
        /// Each erasable file as it was before it was confirmed.
        var stamps: [URL: FileStamp] = [:]
        var kept: [KeptShot] = []
        /// The card wasn't there throughout, so nothing on it may be deleted.
        var cardMissing = false
        /// The destination went out of reach, so shots relying on it were kept without an answer.
        var lostDestination = false
        /// It stopped answering about one shot, though it may still have been connected.
        var wentUnanswered = false

        /// Leaves the rejects of `erase` on the card after all.
        mutating func keepRejects(of erase: CardErase) {
            let rejects = Set(erase.shots.joined().filter { $0.basis == .rejected }.map { erase.card.appending(path: $0.path) })
            let relying = erasable.filter { !rejects.isDisjoint(with: $0) }
            erasable.removeAll { !rejects.isDisjoint(with: $0) }
            kept += relying.compactMap(\.first).map { KeptShot(shot: ($0.path(within: erase.card) as NSString).deletingPathExtension, reason: .copyMissing) }
        }
    }

    /// Where the copies erasing relies on are.
    struct Copies: Sendable {
        /// The import's files, as `ImportRecord.entries`.
        let entries: [ImportRecord.Entry]
        /// Where the import's staged copies are.
        let staging: URL
        /// Reaches the import's destination, for `.imported` files.
        let uploads: any NASStore
        /// Reaches `CardErase.destination`, for `.atDestination` files.
        let destination: any NASStore
        /// Rejected bin folders that may hold the card's rejects.
        let bins: [URL]
        /// The card's imported files as they were before they were copied, by path on the card.
        /// One that isn't here or has changed is read in full again.
        var copied: [String: FileStamp] = [:]
        /// How long a store may take to say where a copy is.
        var stallLimit = NAS.stallLimit
    }

    /// With `keepsUnanswered`, a shot whose copy's destination doesn't answer about it, though connected,
    /// stays on the card while the rest go on.
    @concurrent
    static func check(_ erase: CardErase, against copies: Copies, keepsUnanswered: Bool = false, progress: @escaping @Sendable (_ checked: Int) -> Void = { _ in }) async -> Verdict {
        var verdict = Verdict()
        guard erase.mode != .never else { return verdict }
        guard erase.isCardPresent else {
            verdict.cardMissing = true
            return verdict
        }
        // A share opened as if it were a card could hold the very copies its files would be
        // confirmed against.
        guard (try? erase.card.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) != false else {
            verdict.kept = erase.shots.map { KeptShot(shot: shotName(of: $0), reason: .noCopy) }
            return verdict
        }
        var checked = 0
        var answers = Answers(copies)
        for shot in erase.shots {
            var present: [URL: FileStamp] = [:]
            var reason: KeepReason?
            var isPartUnseen = false
            answers.isMissing = false
            for file in shot {
                let url = erase.card.appending(path: file.path)
                // Gone already, as when an earlier erase was interrupted.
                guard url.fileExists else {
                    // But one with no copy was never erased: a failing card can stop showing a file it has.
                    if case .nowhere = file.basis { isPartUnseen = true }
                    continue
                }
                guard let stamp = FileStamp(of: url) else {
                    reason = .unreadableOnCard
                    break
                }
                reason = await confirm(file, at: url, stamp: stamp, in: erase, against: copies, answers: &answers)
                if reason != nil { break }
                present[url] = stamp
            }
            if reason == nil, isPartUnseen, !present.isEmpty { reason = .noCopy }
            if let reason {
                verdict.kept.append(KeptShot(shot: shotName(of: shot), reason: reason))
                var isLost = answers.isMissing && !keepsUnanswered
                if isLost { verdict.wentUnanswered = true }
                if reason == .copyMissing, !isLost { isLost = await !isReachable(shot, copies, reconnecting: answers.isMissing) }
                if isLost {
                    verdict.lostDestination = true
                    // All of it is checked again once the destination is back. Erasing now goes on, as staged
                    // shots don't need it.
                    if erase.mode == .afterUpload { break }
                }
            } else if !present.isEmpty {
                verdict.erasable.append(shot.map { erase.card.appending(path: $0.path) }.filter { present[$0] != nil })
                verdict.stamps.merge(present) { $1 }
            }
            checked += shot.count
            progress(checked)
        }
        // A card pulled partway looks like one whose files are gone.
        guard erase.isCardPresent else { return Verdict(cardMissing: true) }
        return verdict
    }

    /// How the stores have answered so far in a check.
    private struct Answers {
        let limit: Duration
        /// The shot in hand relies on a store that stopped answering, which is worth asking again later.
        var isMissing = false
        /// How many times each store timed out: in a row, and in all. After too many it's asked nothing more,
        /// as each question can take a minute and leave a thread behind. One bad copy mustn't be enough.
        private var timeouts: [String: (inARow: Int, total: Int)] = [:]
        private static let inARowAllowed = 3
        private static let totalAllowed = 10

        let uploads: Asked
        let destination: Asked

        /// Named once for the whole check. One place can be both the import's destination and the one its other
        /// shots were found at.
        struct Asked {
            let store: any NASStore
            let name: String
        }

        init(_ copies: Copies) {
            limit = copies.stallLimit
            uploads = Asked(store: copies.uploads, name: copies.uploads.probed ?? "uploads")
            destination = Asked(store: copies.destination, name: copies.destination.probed ?? "destination")
        }

        func hasGivenUp(on asked: Asked) -> Bool {
            guard let timeouts = timeouts[asked.name] else { return false }
            return timeouts.inARow >= Self.inARowAllowed || timeouts.total >= Self.totalAllowed
        }

        /// Errors that come at once cost nothing to run into again. One that isn't worth waiting for is an answer.
        mutating func note(_ error: any Error, from asked: Asked) {
            if error is Concurrently.Stalled || UploadProblem.posixCode(in: error as NSError) == .ETIMEDOUT {
                timeouts[asked.name, default: (0, 0)].inARow += 1
                timeouts[asked.name]?.total += 1
            } else if !isWorthWaitingFor(error) {
                noteSettled(by: asked)
            }
        }

        /// It said all that was asked about a copy. That it's there isn't enough when it's still to be read.
        mutating func noteSettled(by asked: Asked) { timeouts[asked.name]?.inARow = 0 }
    }

    /// Whether the stores `shot` relies on are still connected, or can be again with `reconnecting`: the iPad
    /// drops its connection to a NAS with each request that times out.
    private static func isReachable(_ shot: [CardErase.File], _ copies: Copies, reconnecting: Bool) async -> Bool {
        for file in shot {
            let store: any NASStore
            switch file.basis {
            case .imported: store = copies.uploads
            case .atDestination: store = copies.destination
            case .rejected, .nowhere: continue
            }
            if reconnecting { await store.connectForReading() }
            guard await store.checkConnected() else { return false }
        }
        return true
    }

    /// Nil when the card file at `url` has a confirmed copy; otherwise why not.
    private static func confirm(_ file: CardErase.File, at url: URL, stamp: FileStamp, in erase: CardErase, against copies: Copies, answers: inout Answers) async -> KeepReason? {
        guard let size = size(of: url) else { return .unreadableOnCard }
        guard size == file.size else { return .changedOnCard }
        switch file.basis {
        case .nowhere:
            return .noCopy

        case .imported(let index):
            guard copies.entries.indices.contains(index) else { return .noCopy }
            let entry = copies.entries[index]
            guard entry.size == file.size, entry.originalName == url.lastPathComponent else { return .noCopy }
            // An edit can change without its size changing, and takes no time to read.
            if erase.checksCardFiles || entry.isSidecar || copies.copied[file.path] != stamp {
                if entry.state == .uploaded, entry.sentTo == nil, let path = entry.nasPath,
                   let reason = await lookUp(path, of: url, size: entry.size, at: answers.uploads, answers: &answers) { return reason }
                guard let hash = try? FileTransfer.hash(of: url) else { return .unreadableOnCard }
                guard hash == entry.hash else { return .changedOnCard }
            }
            switch entry.state {
            case .staged:
                // The copy here counts only when that's what the user chose.
                guard erase.mode == .now else { return .notUploaded }
                return holdsStaged(entry, in: copies.staging, rereading: erase.checksCardFiles) ? nil : .copyMissing
            case .uploaded:
                // Somewhere `uploads` doesn't reach.
                guard entry.sentTo == nil else { return .copyMissing }
                // What was added to Photos can't be read back, so it counts only with the import's own copy
                // here, as when erasing now. That copy is what was added.
                if !copies.uploads.canReadBack { return holdsStaged(entry, in: copies.staging, rereading: erase.checksCardFiles) ? nil : .copyMissing }
                guard let path = entry.nasPath else { return .copyMissing }
                var readBack = entry.checkedWhole == true && !entry.isSidecar
                // A cloud service's app may have changed or replaced it since it was read back, and one
                // that doesn't say may be such a service's.
                if readBack { readBack = await !copiesStayHere(at: answers.uploads, answers: &answers) }
                return await compare(entry.hash, of: url, size: entry.size, with: path, at: answers.uploads, readBack: readBack, answers: &answers)
            }

        case .atDestination(let path):
            guard copies.destination.canReadBack else { return .copyMissing }
            if let reason = await lookUp(path, of: url, size: file.size, at: answers.destination, answers: &answers) { return reason }
            guard let hash = try? FileTransfer.hash(of: url) else { return .unreadableOnCard }
            return await compare(hash, of: url, size: file.size, with: path, at: answers.destination, readBack: false, answers: &answers)

        case .rejected:
            let found = copies.bins
                .filter { self.size(of: $0.appending(path: file.path)) == file.size && RejectedBin.keep($0) }
                .map { $0.appending(path: file.path) }
            guard !found.isEmpty else { return .copyMissing }
            guard let hash = try? FileTransfer.hash(of: url) else { return .unreadableOnCard }
            return found.contains { (try? FileTransfer.hash(of: $0)) == hash } ? nil : .copyDiffers
        }
    }

    /// Whether the import's own copy of `entry`, checked when it was staged, is still here.
    private static func holdsStaged(_ entry: ImportRecord.Entry, in staging: URL, rereading: Bool) -> Bool {
        let url = staging.appending(path: entry.stagedPath)
        guard size(of: url) == entry.size else { return false }
        return !rereading || (try? FileTransfer.hash(of: url)) == entry.hash
    }

    /// Nil if there's a copy at `path` to compare. Asked before reading the card file, which can take
    /// minutes, as well as after.
    private static func lookUp(_ path: String, of card: URL, size: Int64, at asked: Answers.Asked, answers: inout Answers) async -> KeepReason? {
        guard !answers.hasGivenUp(on: asked) else {
            answers.isMissing = true
            return .copyMissing
        }
        do {
            let isOnCard = try await Concurrently.asking(limit: answers.limit) { _ in
                guard let copy = asked.store.fileURL(of: path) else { return false }
                return isSameFile(copy, card) || Drive.areSame(copy, card)
            }
            if isOnCard { return .noCopy }
            let item = try await asked.store.item(at: path)
            if let item, !item.isDirectory, item.size == size, !item.isOnlineOnly { return nil }
            answers.noteSettled(by: asked)
            guard let item, !item.isDirectory else { return .copyMissing }
            return item.size == size ? .copyOnlineOnly : .copyDiffers
        } catch is FolderStore.OnlineOnly {
            return .copyOnlineOnly
        } catch {
            ActivityLog.problem("import", "Couldn't read \(path) to compare it with the card: \(error)")
            answers.note(error, from: asked)
            answers.isMissing = isWorthWaitingFor(error)
            return .copyMissing
        }
    }

    /// Nil if the copy at `path` is the file with `hash`: still there at its size if it was
    /// `readBack` in full when uploaded, and otherwise read whole now.
    private static func compare(_ hash: String, of card: URL, size: Int64, with path: String, at asked: Answers.Asked, readBack: Bool, answers: inout Answers) async -> KeepReason? {
        if let reason = await lookUp(path, of: card, size: size, at: asked, answers: &answers) { return reason }
        if readBack {
            answers.noteSettled(by: asked)
            return nil
        }
        do {
            let copy = try await asked.store.hash(of: path)
            answers.noteSettled(by: asked)
            return copy == hash ? nil : .copyDiffers
        } catch is FolderStore.OnlineOnly {
            return .copyOnlineOnly
        } catch {
            ActivityLog.problem("import", "Couldn't read \(path) to compare it with the card: \(error)")
            answers.note(error, from: asked)
            answers.isMissing = isWorthWaitingFor(error)
            return .copyMissing
        }
    }

    private static func copiesStayHere(at asked: Answers.Asked, answers: inout Answers) async -> Bool {
        guard !answers.hasGivenUp(on: asked) else { return true }
        do {
            return try await Concurrently.asking(limit: answers.limit) { _ in asked.store.copiesStayHere }
        } catch {
            answers.note(error, from: asked)
            return true
        }
    }

    /// Whether the destination couldn't be reached, rather than refused or failed to read one file.
    private static func isWorthWaitingFor(_ error: any Error) -> Bool { !UploadProblem.classify(error, at: Destination()).needsUser }

    /// Whether both name one file, which then has no second copy.
    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        func identity(_ url: URL) -> (any NSObjectProtocol)? { try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        guard let a = identity(a), let b = identity(b) else { return false }
        return a.isEqual(b)
    }

    private static func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    private static func shotName(of shot: [CardErase.File]) -> String {
        guard let path = shot.first?.path else { return "" }
        return (path as NSString).deletingPathExtension
    }

    struct Deletion: Sendable {
        var erasedShots = 0
        var deleted = 0
        /// Relative to the card.
        var failed: [String] = []
        /// Shots with a file that isn't as it was when it was confirmed.
        var kept: [KeptShot] = []
        var interrupted = false
    }

    /// Deletes what `verdict` found erasable from `card`, carrying on past a file that can't be
    /// deleted, but stopping if the card goes or another takes its place. `gone` is set when it's
    /// known to have gone, as a card back in the reader looks as if it had never left.
    @concurrent
    static func delete(_ verdict: Verdict, from card: URL, volume: String?, gone: Flag) async -> Deletion {
        var result = Deletion()
        func isUnchanged(_ file: URL) -> Bool {
            guard let stamp = verdict.stamps[file] else { return false }
            return FileStamp(of: file) == stamp
        }
        func cardHasGone() -> Bool {
            guard gone.isSet || !CardErase.isPresent(card, volume: volume) else { return false }
            ActivityLog.problem("import", "The card was removed while being erased, after \(public: result.deleted) files were deleted")
            result.interrupted = true
            return true
        }
        // As it is now: an edit may have been saved beside a shot since the import was planned, and
        // erases waiting from before sidecars were imported know nothing of them.
        let onCard = verdict.erasable.isEmpty ? [:] : CardScanner.list(volume: card).groups.values.reduce(into: [String: Set<String>]()) { shots, files in
            let paths = Set(files.map { $0.url.path(within: card) })
            for path in paths { shots[path] = paths }
        }
        for shot in verdict.erasable {
            if cardHasGone() { return result }
            let paths = Set(shot.map { $0.path(within: card) })
            guard paths.allSatisfy({ onCard[$0]?.isSubset(of: paths) == true }) else {
                if cardHasGone() { return result }
                let name = shot.first.map { ($0.path(within: card) as NSString).deletingPathExtension } ?? ""
                ActivityLog.problem("import", "Has a file on the card that wasn't confirmed, so it stays: \(name)")
                result.kept.append(KeptShot(shot: name, reason: .noCopy))
                continue
            }
            guard shot.allSatisfy(isUnchanged) else {
                if cardHasGone() { return result }
                let name = shot.first.map { ($0.path(within: card) as NSString).deletingPathExtension } ?? ""
                ActivityLog.problem("import", "Changed on the card since it was confirmed, so it stays: \(name)")
                result.kept.append(KeptShot(shot: name, reason: .changedOnCard))
                continue
            }
            var whole = true
            for file in shot {
                if cardHasGone() { return result }
                guard isUnchanged(file) else {
                    whole = false
                    result.failed.append(file.path(within: card))
                    ActivityLog.problem("import", "Changed on the card while its shot was being deleted, so it stays: \(file.path(within: card))")
                    continue
                }
                do {
                    try FileManager.default.removeItem(at: file)
                    result.deleted += 1
                    ActivityLog.note("import", "Deleted from the card: \(file.path(within: card))")
                } catch {
                    if cardHasGone() { return result }
                    whole = false
                    result.failed.append(file.path(within: card))
                    ActivityLog.problem("import", "Couldn't delete \(file.path(within: card)) from the card: \(error)")
                }
            }
            if whole { result.erasedShots += 1 }
        }
        return result
    }
}

nonisolated extension URL {
    /// Whether this and `other` are the same card's folder, however each was written.
    func isSameCard(as other: URL) -> Bool {
        func key(_ url: URL) -> URL { URL(filePath: url.path(percentEncoded: false), directoryHint: .isDirectory).standardizedFileURL }
        return key(self) == key(other)
    }

    func isOnVolume(_ volume: URL) -> Bool {
        let root = volume.standardizedFileURL.path(percentEncoded: false)
        return isSameCard(as: volume) || standardizedFileURL.path(percentEncoded: false).hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
}
