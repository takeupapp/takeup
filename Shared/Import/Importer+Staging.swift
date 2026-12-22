// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension Importer {
    // MARK: Copying to this Mac

    /// With `asks` off, Import was the go-ahead for `eraseMode`, so the card is erased or left as
    /// chosen once it's copied, unless some files couldn't be read; then it's asked about. One whose
    /// shots are uploaded from it waits to be told it's left in.
    func start(_ plan: ImportPlan, eraseMode: EraseMode, asks: Bool = true) {
        guard step == .idle, !isRetired, let card = plan.card, SampleShots.allows(card) else { return }
        if isRemovingTestFiles {
            step = .failed("Test files from the last import are still being removed. Import once that's done.")
            return
        }
        if let job = jobs.first(where: { deleting[$0.id]?.card.isSameCard(as: card) == true }) {
            step = .failed("\(job.cardName) is being erased after its last import. Import the rest once that's done.")
            return
        }
        guard plan.visit.isCard(at: card) else {
            let name = CardScanner.name(of: card)
            Self.problem("\(name) isn't the card its import was planned for any more, so nothing was imported")
            step = .failed("\(name) was removed before it could be imported. Nothing on it was changed. Put it back in and import again.")
            return
        }
        // The plan says so too, unless the folder came to be on the card after it was made.
        if let problem = plan.destinationProblem {
            step = .failed("\(problem) Nothing on the card was changed.")
            return
        }
        // Found now, as it can't be once the card is out.
        let copiesFolder = CardCopies.folderName(card: card, key: CardSession.cardKey(for: card))
        if export?.kept == copiesFolder {
            step = .failed("Copies from this card are being exported. Import it once that's done.")
            return
        }
        #if TEST_MODE
        testCleaner?.dismissReports()
        #endif
        couldNotSaveChoice = false
        doneCard = nil
        cardReceipt = nil
        uploadReceipt = nil
        pickedStatus = nil
        choice = CardChoice(card: card, volume: plan.visit.volume, shots: plan.cardShots, filesToConfirm: plan.filesToConfirm, destination: plan.destination)
        readsCard = plan.readsCard
        // Nothing is ever only on this device, so nothing can be erased before it's uploaded.
        self.eraseMode = readsCard && eraseMode == .now ? .afterUpload : eraseMode
        let fromCard = readsCard ? plan.importBytes : max(0, plan.importBytes + plan.rejectBytes - plan.copiedAheadBytes)
        copyShare = Double(fromCard) / Double(max(fromCard + plan.importBytes, 1))
        cardName = CardScanner.name(of: card)
        // Rejects stay on the card when there's no room to set them aside.
        shotsOnCard = plan.cardShots.count - (readsCard ? plan.rejected.count : 0)
        importedShots = plan.shots
        rejectedShots = readsCard ? 0 : plan.rejectedShots
        shotsForPhotos = plan.photosShots.count
        copiedBytes = 0
        copyTotal = plan.importBytes + (readsCard ? 0 : plan.rejectBytes)
        shotsStaying = 0
        step = .copying
        showsStatus = true
        updateKeepAwake()
        Self.note("Import from \(cardName) started: \(plan.shots) shots, \(plan.transfers.count) files (\(plan.importBytes.formatted(.byteCount(style: .file)))) to upload, \(plan.skipped.count) files already on the NAS, \(plan.rejectedShots) rejected shots (\(plan.rejectedFiles.count) files, \(plan.rejectBytes.formatted(.byteCount(style: .file)))) \(readsCard ? "left on the card" : "to the Rejected bin")")
        if readsCard {
            Self.note("Not enough room on this \(Device.name) to copy \(cardName) first (\((plan.macFreeBytes ?? 0).formatted(.byteCount(style: .file))) free of \(plan.macBytesRequired.formatted(.byteCount(style: .file))) needed), so it's uploaded straight from the card")
        }
        for request in plan.filesToConfirm {
            Self.note("Already on the NAS, not uploaded: \(request.file.url.path(within: card)) is \(request.candidates.joined(separator: ", "))")
        }
        // Reads the NAS while staging reads the card, so it costs no extra time.
        let precheck = Task { await NASCheck.run(plan.filesToConfirm, at: target(plan.destination)) }
        cardWork = Task {
            do {
                let record = try await ActivityLog.timed("import", readsCard ? "Reading \(cardName)" : "Copying \(cardName) to this \(Device.name)", expected: .seconds(120)) {
                    try await readsCard ? fingerprint(plan, from: card) : stage(plan, from: card)
                }
                let confirmed = await Concurrently.value(of: precheck, within: Self.checkPatience) ?? [:]
                // Nothing in Photos can be confirmed, and what an import to Photos leaves out has no copy.
                let leftOut = plan.leftOut.map { NASCheck.Request(file: $0, candidates: []) }
                shotsStaying = Self.staying(plan.cardShots, needing: plan.filesToConfirm + leftOut,
                                            confirmed: target(plan.destination).store.canReadBack ? confirmed : [:])
                choice?.basis = Self.basis(of: plan, on: card, imported: record)
                noteUnread(record.unread ?? [], of: plan, on: card)
                importedShots = record.shots
                Self.note("Everything from \(cardName) is \(readsCard ? "read and fingerprinted, to be uploaded from the card" : "copied to this \(Device.name) and verified") (import \(record.id)). Card relies on the NAS for \(plan.filesToConfirm.count) files; \(confirmed.count) confirmed there; \(shotsStaying) shots would stay on the card if erased")
                jobs.insert(record, at: 0)
                if choice?.isCardPresent == true {
                    currentJobID = record.id
                    step = .choosing
                    if !asks, record.unread == nil {
                        switch self.eraseMode {
                        // Uploading from the card keeps it in, which the user is told before it's left.
                        case .never where readsCard: break
                        case .never: finish(.leave)
                        case .now: finish(.eraseNow)
                        case .afterUpload: finish(.eraseWhenUploaded)
                        }
                    }
                    askAboutCard()
                } else {
                    // Left unrecorded, as when it's removed while being asked about.
                    Self.note("\(cardName) was removed before it could be erased")
                    if eraseMode != .never {
                        tell("\(cardName) wasn't erased", "It was removed before it could be, so everything is still on it. Put it back in to choose what happens to it.")
                    }
                    dismiss()
                }
                nudge()
            } catch {
                Self.problem("Copying \(CardScanner.name(of: card)) to this \(Device.name) failed, so the import was cancelled; what it had copied is kept for another try: \(error)")
                let message = choice?.isCardPresent == true
                    ? error.localizedDescription
                    : "\(cardName) was removed while it was being copied. Nothing on the card was changed. Put it back in and import again."
                await refreshKeptCopies()
                let kept = keptCopies.first { $0.id == copiesFolder }
                step = .failed([message, kept.map(\.note)].compactMap(\.self).joined(separator: "\n\n"))
            }
            updateKeepAwake()
        }
    }

    private func stage(_ plan: ImportPlan, from card: URL) async throws -> ImportRecord {
        var record = ImportRecord(
            id: UUID(), started: .now, cardName: CardScanner.name(of: card),
            shots: plan.shots, rejectedShots: plan.rejectedShots, entries: []
        )
        let binFolder = RejectedBin.newFolderName(card: card)
        if !plan.rejectedFiles.isEmpty { record.rejectFolder = binFolder }
        record.destination = plan.destination
        record.volume = choice?.volume
        var staged: [CopyAhead.Taken] = []
        var setAsideFiles: [CopyAhead.Taken] = []
        var unread = Unread()
        let areAheadSaved = await copyAhead.beginImport(of: card, key: CardSession.cardKey(for: card), taking: plan.transfers.map(\.file) + plan.rejectedFiles)
        await refreshKeptCopies()
        do {
            try record.beginStaging()
            if !areAheadSaved { record.markOnlyCopies() }
            let shots = Dictionary(grouping: plan.transfers, by: \.shot)
            var suffixes: [String: String] = [:]
            for transfer in plan.transfers {
                // Taking what was copied ahead waits for nothing, so without this the app would freeze until the end.
                await Task.yield()
                try noteCopying(transfer.file, from: card)
                let folder = (transfer.destination as NSString).deletingLastPathComponent
                let name = transfer.file.url.lastPathComponent
                let stem = (transfer.shot as NSString).lastPathComponent
                let suffix = suffixes[transfer.shot] ?? record.stagedSuffix(
                    for: (shots[transfer.shot] ?? []).map { ($0.file.url.lastPathComponent, ($0.destination as NSString).deletingLastPathComponent) }, shot: stem
                )
                suffixes[transfer.shot] = suffix
                let stagedName = record.stagedName(for: name, suffix: suffix, shot: stem, in: folder)
                let url = record.stagingFolder.appending(path: NASPath.join(folder, stagedName ?? name))
                guard let (copy, wasAhead) = try await take(transfer.file, from: card, to: url, for: record, unread: &unread) else { continue }
                staged.append(copy)
                Self.note("\(wasAhead ? "Already copied ahead" : "Copied to this \(Device.name)") and verified: \(transfer.file.url.path(within: card)) (\(transfer.file.size.formatted(.byteCount(style: .file))), SHA-256 \(copy.hash.prefix(16)))")
                record.entries.append(ImportRecord.Entry(
                    shot: transfer.shot,
                    folder: folder,
                    originalName: name,
                    size: transfer.file.size,
                    hash: copy.hash,
                    state: .staged,
                    stagedName: stagedName,
                    day: transfer.day,
                    beside: transfer.beside,
                    sample: await Self.sample(of: url)
                ))
            }
            let bin = RejectedBin.root.appending(path: binFolder, directoryHint: .isDirectory)
            let earlierBins = RejectedBin.folders(cardName: CardScanner.name(of: card))
            var setAside = 0
            var isAnySafeAlready = !plan.filesToConfirm.isEmpty
            for shot in plan.rejected {
                for file in shot { try noteCopying(file, from: card) }
                // One that can't be compared is copied, which says if it can't be read.
                if let kept = (try? await RejectedBin.folder(holding: shot, from: card, in: earlierBins)) ?? nil {
                    copiedBytes += shot.reduce(0) { $0 + $1.size }
                    isAnySafeAlready = true
                    Self.note("Already in the Rejected bin from an earlier import, so not copied again: \(shot.map { $0.url.path(within: card) }.joined(separator: " + ")) in \(kept.lastPathComponent)")
                    continue
                }
                var isSetAside = false
                for file in shot {
                    await Task.yield()
                    // Again, as the stamp must be from just before it's copied.
                    try noteCopying(file, from: card)
                    guard let (copy, _) = try await take(file, from: card, to: bin.appending(path: file.url.path(within: card)), for: record, unread: &unread) else { continue }
                    setAsideFiles.append(copy)
                    isSetAside = true
                    Self.note("Set aside in the Rejected bin: \(file.url.path(within: card))")
                }
                if isSetAside { setAside += 1 }
            }
            if let first = unread.first, staged.isEmpty, setAsideFiles.isEmpty, !isAnySafeAlready { throw first }
            record.noteUnread(unread.files, of: plan, on: card)
            record.rejectedShots = setAside
            if setAside == 0 { record.rejectFolder = nil }
            if !plan.rejected.isEmpty {
                record.rememberedRejects = zip(plan.rejectKeys, plan.rejected).map { key, shot in
                    ImportRecord.RememberedReject(key: key, files: shot.map { $0.url.path(within: card) })
                }
            }
            record.requestPhotos(of: plan)
            try record.finishStaging()
            // Saved only now, so the upload never starts on a half-copied card.
            try record.save()
            try await record.settle()
            await copyAhead.endImport(succeeded: true, unread: unread.files)
            await refreshKeptCopies()
        } catch {
            await abandon(record, staged: staged, setAside: setAsideFiles, in: RejectedBin.root.appending(path: binFolder, directoryHint: .isDirectory))
            await copyAhead.endImport(succeeded: false)
            throw error
        }
        return record
    }

    @concurrent
    private static func sample(of file: URL) async -> String? {
        try? FileTransfer.sample(of: file)
    }

    /// Records the card's files to be uploaded straight from it, each read in full for the hash its
    /// upload is checked against. Nothing is copied, and the rejects stay on the card.
    private func fingerprint(_ plan: ImportPlan, from card: URL) async throws -> ImportRecord {
        var record = ImportRecord(
            id: UUID(), started: .now, cardName: CardScanner.name(of: card),
            shots: plan.shots, rejectedShots: 0, entries: []
        )
        record.destination = plan.destination
        record.volume = choice?.volume
        record.readsCard = card
        var unread = Unread()
        for transfer in plan.transfers {
            try noteCopying(transfer.file, from: card)
            guard let hash = try await hash(transfer.file, from: card, unread: &unread) else { continue }
            Self.note("Read and fingerprinted, to upload from the card: \(transfer.file.url.path(within: card)) (\(transfer.file.size.formatted(.byteCount(style: .file))), SHA-256 \(hash.prefix(16)))")
            record.entries.append(ImportRecord.Entry(
                shot: transfer.shot,
                folder: (transfer.destination as NSString).deletingLastPathComponent,
                originalName: transfer.file.url.lastPathComponent,
                size: transfer.file.size,
                hash: hash,
                state: .staged,
                day: transfer.day,
                beside: transfer.beside,
                sample: await Self.sample(of: transfer.file.url)
            ))
        }
        if let first = unread.first, record.entries.isEmpty { throw first }
        record.noteUnread(unread.files, of: plan, on: card)
        record.requestPhotos(of: plan)
        try record.save()
        try await record.settle()
        return record
    }

    /// The hash of `file` read in full, or nil if it can't be read, which is noted in `unread`. Throws if
    /// the card has gone.
    private func hash(_ file: CardFile, from card: URL, unread: inout Unread) async throws -> String? {
        let read = copiedBytes
        for attempt in 1...2 {
            do {
                guard unread.inARow < Self.unreadableInARow else { throw FileTransfer.Unreadable(underlying: NotTried()) }
                let progress = ProgressBatch { [weak self] in self?.copiedBytes += $0 }
                defer { progress.flush() }
                let hash = try await Self.hashFile(file.url, progress: progress.add)
                unread.noteRead()
                return hash
            } catch let error as FileTransfer.Unreadable {
                copiedBytes = read
                let isWorthTrying = attempt == 1 && unread.inARow < Self.unreadableInARow
                if isWorthTrying { try await Task.sleep(for: retryDelay) }
                try noteCopying(file, from: card)
                if isWorthTrying { continue }
                Self.problem("Going on without \(file.url.path(within: card)), which couldn't be read: \(String(describing: error.underlying))")
                unread.add(file, error)
                copyTotal -= file.size
                return nil
            }
        }
        return nil
    }

    @concurrent
    private static func hashFile(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        try FileTransfer.hash(of: url, isSource: true, progress: progress)
    }

    /// The card's files an import couldn't read, and so goes on without.
    private struct Unread {
        private(set) var files: Set<CardFile> = []
        private(set) var first: (any Error)?
        private(set) var inARow = 0

        mutating func add(_ file: CardFile, _ error: any Error) {
            files.insert(file)
            first = first ?? error
            inARow += 1
        }

        mutating func noteRead() { inARow = 0 }
    }

    /// As `take(_:to:for:)`; nil if the card's file can't be read, which is noted in `unread`. Throws if it's
    /// the card that has gone, or if anything else is wrong.
    private func take(_ file: CardFile, from card: URL, to destination: URL, for record: ImportRecord, unread: inout Unread) async throws -> (copy: CopyAhead.Taken, wasAhead: Bool)? {
        let copied = copiedBytes
        for attempt in 1...2 {
            do {
                let taken = try await take(file, to: destination, for: record, isReading: unread.inARow < Self.unreadableInARow)
                if !taken.wasAhead { unread.noteRead() }
                return taken
            } catch let error as FileTransfer.Unreadable {
                copiedBytes = copied
                let isWorthTrying = attempt == 1 && unread.inARow < Self.unreadableInARow
                // A card that's pulled out can stop being read a moment before it's gone.
                if isWorthTrying { try await Task.sleep(for: retryDelay) }
                try noteCopying(file, from: card)
                if isWorthTrying { continue }
                Self.problem("Going on without \(file.url.path(within: card)), which couldn't be read: \(String(describing: error.underlying))")
                unread.add(file, error)
                copyTotal -= file.size
                return nil
            }
        }
        return nil
    }

    private struct NotTried: LocalizedError {
        var errorDescription: String? { "Too many files before it couldn't be read" }
    }

    /// The copy of `file` made ahead, or one made now, at `destination`. That is kept with those made
    /// ahead at once, for if the import fails or is cut off.
    private func take(_ file: CardFile, to destination: URL, for record: ImportRecord, isReading: Bool) async throws -> (copy: CopyAhead.Taken, wasAhead: Bool) {
        let modified = try FileTransfer.Unreadable.telling { try CardCopies.modificationDate(of: file.url) }
        if let hash = copyAhead.take(file, to: destination) {
            copiedBytes += file.size
            return (CopyAhead.Taken(file: file, url: destination, modified: modified, hash: hash), true)
        }
        guard isReading else { throw FileTransfer.Unreadable(underlying: NotTried()) }
        let hash = try await copy(file.url, to: destination)
        let made = CopyAhead.Taken(file: file, url: destination, modified: modified, hash: hash)
        if !(await copyAhead.keep([made])).isEmpty { record.markOnlyCopies() }
        return (made, false)
    }

    /// Removes what a failed import had copied, once all of it is with the card's copies made ahead:
    /// the card is untouched, but may never be read again. Anything that can't be kept there stays where it is.
    private func abandon(_ record: ImportRecord, staged: [CopyAhead.Taken], setAside: [CopyAhead.Taken], in bin: URL) async {
        func remove(_ copies: [CopyAhead.Taken], except left: [CopyAhead.Taken]) {
            let left = Set(left.map(\.url))
            for copy in copies where !left.contains(copy.url) { try? FileManager.default.removeItem(at: copy.url) }
        }
        let stagedLeft = await copyAhead.keep(staged)
        if stagedLeft.isEmpty {
            record.discard()
        } else {
            Self.problem("\(stagedLeft.count) of the files copied from \(record.cardName) couldn't be kept for another try, so they stay among the staged copies (import \(record.id))")
            record.markOnlyCopies()
            record.removeRecord()
            remove(staged, except: stagedLeft)
            unreadableImports.insert(record.id)
        }
        let setAsideLeft = await copyAhead.keep(setAside)
        if setAsideLeft.isEmpty {
            // It had a name of its own; any other folder without a record may hold the only copies.
            try? FileManager.default.removeItem(at: bin)
        } else {
            Self.problem("\(setAsideLeft.count) of the rejects copied from \(record.cardName) couldn't be kept for another try, so they stay in the Rejected bin (\(bin.lastPathComponent))")
            remove(setAside, except: setAsideLeft)
        }
    }

    /// Leaves the shots `files` are of out of what erasing is said to do. They're kept without this, as
    /// `basis(of:imported:)` has no copy of them.
    private func noteUnread(_ files: [String], of plan: ImportPlan, on card: URL) {
        let unread = Set(files)
        func isWhole(_ shot: [CardFile]) -> Bool { !shot.contains { unread.contains($0.url.path(within: card)) } }
        shotsOnCard = plan.cardShots.count(where: isWhole) - (readsCard ? plan.rejected.count(where: isWhole) : 0)
        if !readsCard { rejectedShots = plan.rejected.count(where: isWhole) }
    }

    private struct CardRemoved: LocalizedError {
        var errorDescription: String? { "The card was removed while it was being copied" }
    }

    /// Takes the file's stamp before it's copied. Throws if the card has gone, as the rest could
    /// then be read from another in its place.
    private func noteCopying(_ file: CardFile, from card: URL) throws {
        guard choice?.isCardPresent == true else { throw CardRemoved() }
        choice?.copied[file.url.path(within: card)] = FileStamp(of: file.url)
    }

    private func copy(_ source: URL, to destination: URL) async throws -> String {
        let progress = ProgressBatch { [weak self] in self?.copiedBytes += $0 }
        defer { progress.flush() }
        return try await copyFile(source, destination, progress.add)
    }

    @concurrent
    static func copyFile(_ source: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        try FileTransfer.copyVerified(source, to: destination, keepsDate: true, progress: progress)
    }
}

private extension ImportRecord {
    /// Lists the card's `files` that couldn't be read, and counts only the shots it has more of than
    /// an edit or a clip's extras.
    mutating func noteUnread(_ files: Set<CardFile>, of plan: ImportPlan, on card: URL) {
        guard !files.isEmpty else { return }
        unread = files.map { $0.url.path(within: card) }
        let missed = Set(plan.transfers.filter { files.contains($0.file) }.map(\.shot))
        let whole = entries.filter { !$0.isSideFile }
        shots -= missed.subtracting(whole.map(\.shot)).count
    }
}
