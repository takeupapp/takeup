// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Rejected shots an import set aside on this device, one folder per import, named for when it
/// started and the card (`2026-11-19 14.05 TESTCARD`). Kept `keepDays` in case the user changes
/// their mind; until then they can be recovered and uploaded like any import.
nonisolated enum RejectedBin {
    static var root: URL { AppPaths.support.appending(path: "Rejected", directoryHint: .isDirectory) }
    static let keepDays = 30

    /// A new import's folder, e.g. `2026-11-19 14.05 TESTCARD`.
    static func newFolderName(card: URL) -> String {
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)", timeZone: .current, calendar: .filing))
        let name = CardScanner.name(of: card)
        // Another import in the same minute has its own, as each is emptied in its own time.
        var folder = "\(stamp) \(name)"
        var n = 2
        while root.appending(path: folder).fileExists {
            folder = "\(stamp) (\(n)) \(name)"
            n += 1
        }
        return folder
    }

    /// Folders holding rejects from cards of this name, leaving out any about to be emptied, and any no
    /// saved import opens, as after one failed or was removed: what they hold can't be recovered.
    static func folders(cardName: String) -> [URL] {
        let folders = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(" \(cardName)") && !isExpired($0) }
        guard !folders.isEmpty else { return [] }
        let opened = ImportRecord.rejectFolders(among: Set(folders.map(\.lastPathComponent)), cardName: cardName)
        return folders.filter { opened.contains($0.lastPathComponent) }
    }

    /// The import's rejects, while they're still in the bin. Imports from before the folder was
    /// recorded are matched by card name and the minute they started.
    static func folder(of job: ImportRecord) -> URL? {
        if let name = job.rejectFolder {
            let url = root.appending(path: name, directoryHint: .isDirectory)
            return url.fileExists ? url : nil
        }
        guard job.recoveredFrom == nil, job.rejectedShots > 0 else { return nil }
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return folders
            .filter { $0.lastPathComponent.hasSuffix(" \(job.cardName)") }
            .compactMap { folder in
                (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate).map { (folder, abs($0.timeIntervalSince(job.started))) }
            }
            .filter { $0.1 < 30 * 60 }
            .min { $0.1 < $1.1 }?.0
    }

    /// Whether removing `job` would leave rejects that can't be recovered.
    static func holdsRejects(of job: ImportRecord) -> Bool {
        folder(of: job).map { !fileKeys(in: [$0]).isEmpty } ?? false
    }

    /// When the bin empties `folder`.
    static func expiry(of folder: URL) -> Date? {
        guard let created = try? folder.freshValues(forKeys: [.creationDateKey]).creationDate else { return nil }
        let reliedOn = try? folder.appending(path: reliedOnName).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return Calendar.current.date(byAdding: .day, value: keepDays, to: max(created, reliedOn ?? created))
    }

    private static func isExpired(_ folder: URL) -> Bool { expiry(of: folder).map { $0 <= .now } ?? false }

    /// A hidden file in a folder, modified when a later import or erase last relied on it.
    private static let reliedOnName = ".relied-on"

    /// Keeps `folder` another `keepDays` from now, as before relying on what it holds. False if it
    /// has expired or can't be kept, when nothing in it may be relied on.
    static func keep(_ folder: URL) -> Bool {
        guard !isExpired(folder) else { return false }
        do {
            try Data().write(to: folder.appending(path: reliedOnName), options: .atomic)
            return true
        } catch {
            ActivityLog.problem("import", "Couldn't keep \(folder.lastPathComponent) in the Rejected bin for longer: \(error)")
            return false
        }
    }

    /// Whether one of `bins` holds a file of `file`'s size at its place on `card`: the card was
    /// left as it was after an earlier import, so the same reject came round again.
    static func holdsCopy(of file: CardFile, from card: URL, in bins: [URL]) -> Bool {
        let path = file.url.path(within: card)
        return bins.contains { bin in
            bin.appending(path: path).fileSize == file.size
        }
    }

    /// The folder among `bins` already holding every file of `shot`, matched as `holdsCopy` does,
    /// then confirmed by comparing samples of the two, as copies on the NAS are. A shot is kept
    /// whole in one folder: a sidecar apart from its shot couldn't be recovered.
    @concurrent
    static func folder(holding shot: [CardFile], from card: URL, in bins: [URL]) async throws -> URL? {
        for bin in bins {
            if try holds(shot, from: card, in: bin), keep(bin) { return bin }
        }
        return nil
    }

    /// Whether `bin` has every file of `shot` at its place in `folder` (a card or another bin folder).
    static func holds(_ shot: [CardFile], from folder: URL, in bin: URL) throws -> Bool {
        guard shot.allSatisfy({ holdsCopy(of: $0, from: folder, in: [bin]) }) else { return false }
        return try shot.allSatisfy { file in
            try FileTransfer.sample(of: bin.appending(path: file.url.path(within: folder))) == FileTransfer.sample(of: file.url)
        }
    }

    /// A file by where it sits in `folder` (a card or a bin folder) and its size, so a card's
    /// file can be looked up among `fileKeys(in:)`.
    static func fileKey(_ file: CardFile, in folder: URL) -> String {
        "\(file.url.path(within: folder))|\(file.size)"
    }

    /// Every media file in `bins`, as `fileKey`s.
    static func fileKeys(in bins: [URL]) -> Set<String> {
        Set(bins.flatMap { bin in
            CardScanner.list(roots: [bin], relativeTo: bin).groups.values.joined().map { fileKey($0, in: bin) }
        })
    }

    /// What tells each file in `bin` from any other.
    static func stamps(in bin: URL) -> [FileStamp] {
        let files = FileManager.default.enumerator(at: bin, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.compactMap { FileStamp(of: $0) }
    }

    /// Deletes rejects set aside, or last relied on, more than `keepDays` ago.
    static func emptyOld() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where isExpired(folder) {
            ActivityLog.note("import", "Emptying \(folder.lastPathComponent) from the Rejected bin after \(keepDays) days")
            try? manager.removeItem(at: folder)
        }
    }
}
