// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation

/// Past imports in states that are hard to come by, added to Test Mode's history. Each always has the same
/// identity, so that adding them again replaces them, and nothing else is ever taken away.
nonisolated enum TestExamples: Int, CaseIterable {
    case finished = 1, unreadable, partlyErased, halfUploaded, expiringRejects
    /// Has no record, as its import failed.
    case failed

    var id: UUID { UUID(uuidString: "7E57E7A3-0000-4000-8000-00000000000\(rawValue)")! }

    /// Not one of the names test cards have, or a card's own rejects would be looked for among these.
    var cardName: String {
        switch self {
        case .finished: "EXAMPLE FINISHED"
        case .unreadable: "EXAMPLE UNREAD"
        case .partlyErased: "EXAMPLE PARTLY"
        case .halfUploaded: "EXAMPLE SENDING"
        case .expiringRejects: "EXAMPLE REJECTS"
        case .failed: "EXAMPLE FAILED"
        }
    }

    /// `RejectedBin.keepDays` after this, they're deleted.
    private static let rejectedDaysAgo = RejectedBin.keepDays - 2

    private var rejectFolder: String? { self == .expiringRejects ? "Example \(cardName)" : nil }

    /// Files as `CopyAhead` keeps them for a card.
    private static let keptKey = "Test Mode example"
    private static var keptCard: URL { FileManager.default.temporaryDirectory.appending(path: Self.failed.cardName, directoryHint: .isDirectory) }
    private static var keptName: String { CardCopies.folderName(card: keptCard, key: keptKey) }

    /// Makes them all, and returns the imports' records. `destination` is the one in use.
    @concurrent
    static func make(for destination: Destination) async throws -> [ImportRecord] {
        let card = keptCard
        try? FileManager.default.removeItem(at: card)
        defer { try? FileManager.default.removeItem(at: card) }
        try await TestCardContents.repeated.fill(card)
        let shots = CardScanner.items(in: CardScanner.list(volume: card))
        var records: [ImportRecord] = []
        for example in allCases {
            if example == .failed {
                try keep(shots.prefix(7), from: card)
            } else {
                records.append(try example.record(of: shots, from: card, for: destination))
            }
        }
        return records
    }

    private func record(of shots: [MediaItem], from card: URL, for current: Destination) throws -> ImportRecord {
        let hour: TimeInterval = 3600
        let started = Date.now.addingTimeInterval(self == .expiringRejects ? -24 * hour * Double(Self.rejectedDaysAgo) : -hour * Double(rawValue))
        let destination = self == .halfUploaded ? Destination(kind: .folder, folder: try Self.missingDrive(), layout: current.layout) : current
        let imported = shots.prefix(8)
        var record = ImportRecord(id: id, started: started, cardName: cardName, shots: imported.count, rejectedShots: 0, entries: [])
        record.destination = destination
        for (index, shot) in imported.enumerated() {
            let folder = destination.importFolder(for: shot.captureDate)
            for file in shot.files {
                let isSent = self != .halfUploaded || index < imported.count / 2
                var entry = ImportRecord.Entry(shot: file.url.deletingPathExtension().path(within: card), folder: folder, originalName: file.url.lastPathComponent,
                                               size: file.size, hash: try FileTransfer.hash(of: file.url), state: isSent ? .uploaded : .staged)
                entry.day = ImportLayout.day(of: shot.captureDate)
                // The second folder's names are the first's again.
                let name = SidecarName.adding(record.stagedSuffix(for: [(entry.originalName, folder)], shot: shot.stem), to: entry.originalName, shot: shot.stem)
                if name != entry.originalName { entry.stagedName = name }
                if isSent {
                    entry.nasName = name
                    entry.checkedWhole = true
                }
                try Self.copy(file.url, to: record.stagedURL(of: entry))
                record.entries.append(entry)
            }
        }
        if self != .halfUploaded { record.finished = started.addingTimeInterval(hour / 10) }
        let names = imported.map { $0.files[0].url.deletingPathExtension().path(within: card) }
        switch self {
        case .finished:
            record.card = .erased
            record.eraseReport = EraseReport(erasedShots: imported.count, kept: [], failed: [], interrupted: false)
        case .unreadable:
            record.card = .left
            record.unread = ["DCIM/102TAKUP/TST_0007.JPG", "DCIM/102TAKUP/TST_0008.JPG"]
        case .partlyErased:
            record.card = .partlyErased
            record.eraseStarted = true
            record.keptOnCard = 2
            record.eraseReport = EraseReport(erasedShots: 5, kept: [KeptShot(shot: names[0], reason: .copyDiffers), KeptShot(shot: names[1], reason: .changedOnCard)],
                                             failed: ["\(names[2]).JPG"], interrupted: false)
        case .halfUploaded: record.card = .left
        case .expiringRejects:
            record.card = .left
            let rejected = shots.suffix(4)
            record.rejectedShots = rejected.count
            record.rejectFolder = rejectFolder
            let bin = RejectedBin.root.appending(path: rejectFolder ?? "", directoryHint: .isDirectory)
            for file in rejected.flatMap(\.files) { try Self.copy(file.url, to: bin.appending(path: file.url.path(within: card))) }
            try FileManager.default.setAttributes([.creationDate: started], ofItemAtPath: bin.path(percentEncoded: false))
        case .failed: break
        }
        try record.save()
        return record
    }

    private static func keep(_ shots: some Sequence<MediaItem>, from card: URL) throws {
        let copies = CardCopies(card: card, key: keptKey, root: CopyAhead.folder)
        try copies.markKept()
        for file in shots.flatMap(\.files) {
            try copies.add(file.url, of: file, modified: file.modified, hash: FileTransfer.hash(of: file.url))
        }
        try copies.save()
    }

    private static func copy(_ file: URL, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: url)
    }

    /// A drive that will never be plugged in.
    private static func missingDrive() throws -> FolderPlace {
        let drive = """
            {"bookmark": "", "path": "Photos", "volume": "7E57E7A3-0000-4000-8000-000000000000", "storage": "drive", "name": "Example Drive", "named": "drive", "place": "Example Drive/Photos"}
            """
        return try JSONDecoder().decode(FolderPlace.self, from: Data(drive.utf8))
    }

    // MARK: Taking them away

    @MainActor
    static func areThere(in importer: Importer) -> Bool {
        let ids = Set(allCases.map(\.id))
        return importer.jobs.contains { ids.contains($0.id) } || importer.keptCopies.contains { $0.id == keptName }
    }

    /// False if one is in use.
    @MainActor
    static func remove(from importer: Importer) async -> Bool {
        var isDone = true
        for example in allCases {
            if let job = importer.job(example.id) {
                if importer.canRemove(job) { importer.remove(job.id) } else if importer.canForget(job) { importer.forget(job) } else {
                    isDone = false
                    continue
                }
            }
            // As left by making them being cut off.
            ImportRecord.discard(example.id)
            if let folder = example.rejectFolder {
                try? FileManager.default.removeItem(at: RejectedBin.root.appending(path: folder, directoryHint: .isDirectory))
            }
        }
        await importer.refreshKeptCopies()
        if let kept = importer.keptCopies.first(where: { $0.id == keptName }) { await importer.remove(kept) }
        return isDone && !areThere(in: importer)
    }

    @MainActor
    static func add(to importer: Importer, for destination: Destination) async throws {
        guard await remove(from: importer) else { throw InUse() }
        do {
            importer.add(try await make(for: destination))
        } catch {
            _ = await remove(from: importer)
            throw error
        }
        await importer.refreshKeptCopies()
    }

    struct InUse: LocalizedError {
        var errorDescription: String? { "One of the examples is in use. Try again in a moment." }
    }
}

#endif
