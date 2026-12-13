// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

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
            kept += relying.filter { !$0.isEmpty }.map { KeptShot(shot: CardEraser.shotName(of: $0, on: erase.card), reason: .copyMissing) }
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
        guard let size = url.fileSize else { return .unreadableOnCard }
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
                .filter { $0.appending(path: file.path).fileSize == file.size && RejectedBin.keep($0) }
                .map { $0.appending(path: file.path) }
            guard !found.isEmpty else { return .copyMissing }
            guard let hash = try? FileTransfer.hash(of: url) else { return .unreadableOnCard }
            return found.contains { (try? FileTransfer.hash(of: $0)) == hash } ? nil : .copyDiffers
        }
    }

    /// Whether the import's own copy of `entry`, checked when it was staged, is still here.
    private static func holdsStaged(_ entry: ImportRecord.Entry, in staging: URL, rereading: Bool) -> Bool {
        let url = staging.appending(path: entry.stagedPath)
        guard url.fileSize == entry.size else { return false }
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
        } catch {
            return reason(for: error, reading: path, at: asked, answers: &answers)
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
        } catch {
            return reason(for: error, reading: path, at: asked, answers: &answers)
        }
    }

    /// Why a shot stays when the copy of its file at `path` couldn't be read.
    private static func reason(for error: any Error, reading path: String, at asked: Answers.Asked, answers: inout Answers) -> KeepReason {
        if error is FolderStore.OnlineOnly { return .copyOnlineOnly }
        ActivityLog.problem("import", "Couldn't read \(path) to compare it with the card: \(error)")
        answers.note(error, from: asked)
        answers.isMissing = isWorthWaitingFor(error)
        return .copyMissing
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

    private static func shotName(of shot: [CardErase.File]) -> String {
        guard let path = shot.first?.path else { return "" }
        return (path as NSString).deletingPathExtension
    }

    /// The same for a shot's files on `card`.
    private static func shotName(of shot: [URL], on card: URL) -> String {
        shot.first.map { ($0.path(within: card) as NSString).deletingPathExtension } ?? ""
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
                let name = shotName(of: shot, on: card)
                ActivityLog.problem("import", "Has a file on the card that wasn't confirmed, so it stays: \(name)")
                result.kept.append(KeptShot(shot: name, reason: .noCopy))
                continue
            }
            guard shot.allSatisfy(isUnchanged) else {
                if cardHasGone() { return result }
                let name = shotName(of: shot, on: card)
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
