// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Importer {
    // MARK: Uploading

    /// Loads earlier imports and uploads whatever they left unfinished, as on launch.
    func startWorking() {
        guard worker == nil, !isRetired else { return }
        let saved = ImportRecord.saved()
        let choseHere = Set(jobs.map(\.id))
        jobs = saved.records.reversed()
        unreadableImports = saved.unreadable
        for job in pendingJobs {
            Self.note("Unfinished import from \(job.cardName) (\(job.id)) found at launch: \(job.stagedCount) files to upload")
        }
        // An erase that waited on an upload isn't carried over a quit or a crash: the card is asked
        // about again instead, once it's open.
        for job in jobs where job.erasesWhenUploaded && !choseHere.contains(job.id) { skipErasing(job, because: .interrupted) }
        recordDestinations()
        removeAbandonedStaging(known: saved.known)
        removeOldStaging()
        Task { await refreshKeptCopies() }
        watchForNAS()
        worker = Task { await runUploads() }
    }

    #if TEST_MODE
    /// Takes up imports recorded elsewhere, as it does those found at launch.
    func add(_ records: [ImportRecord]) {
        guard !isRetired else { return }
        jobs = (jobs + records).sorted { $0.started > $1.started }
        refreshRejectBins()
        retryAll()
    }
    #endif

    /// Gives unfinished imports from before destinations were recorded the one in use, so a later
    /// change in Settings doesn't move them. One that isn't set up yet would strand them for good.
    private func recordDestinations() {
        let current = target(nil).destination
        guard current.isConfigured else { return }
        for job in pendingJobs where job.destination?.isConfigured != true {
            try? update(job.id) { $0.destination = current }
        }
    }

    /// Removes staged copies of an import that was quit while copying, and so never got a record, if all
    /// are also listed among a card's copies made ahead, for another try, or in the Rejected bin folder
    /// of a saved import, as after a quit while recovering them. Any others without a record may be the
    /// only copies, so they stay.
    private func removeAbandonedStaging(known: Set<ImportRecord.ID>?) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: ImportRecord.staging, includingPropertiesForKeys: nil)) ?? []
        lazy var listed = copyAhead.listed()
        lazy var binned = jobs.compactMap(RejectedBin.folder(of:)).reduce(into: [FileStamp: URL]()) { found, bin in
            for stamp in RejectedBin.stamps(in: bin) { found[stamp] = bin }
        }
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), known?.contains(id) != true else { continue }
            guard ImportRecord.isIncomplete(folder) else {
                Self.problem("Keeping copies that have no import record: \(folder.lastPathComponent)")
                unreadableImports.insert(id)
                continue
            }
            guard known != nil else { continue }
            let left = ImportRecord.clearIncomplete(folder) { file in
                guard let stamp = FileStamp(of: file) else { return false }
                // The bin is emptied at launch too.
                return listed.contains(stamp) || binned[stamp].map(RejectedBin.keep) ?? false
            }
            if left == 0 {
                Self.note("Removed copies left by an import that was quit while copying: \(folder.lastPathComponent)")
            } else {
                Self.problem("Keeping \(left) copies left by an import that was quit while copying, as not all are listed elsewhere: \(folder.lastPathComponent)")
                unreadableImports.insert(id)
            }
        }
    }

    /// Stops for good, before sample shots are entered or left. A copy, upload or erase under way is
    /// finished first, so nothing is still writing once the folders change; nothing new is started.
    func retire() async {
        isRetired = true
        network.cancel()
        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        #else
        let center = NotificationCenter.default
        #endif
        observers.forEach(center.removeObserver)
        observers = []
        await cardWork?.value
        _ = await exporting?.result
        nudge()
        await worker?.value
    }

    /// Wakes the uploads if they're waiting, as when the NAS might be back.
    func nudge() {
        alarm?.cancel()
        alarm = nil
        if wake == nil { nudged = true }
        wake?.resume()
        wake = nil
    }

    /// Not while its card is decided on, or while files are deleted that may rely on its rejects.
    func canForget(_ job: ImportRecord) -> Bool {
        job.isFinished && (step == .idle || job.id != currentJobID) && !isDeleting(fromCardNamed: job.cardName)
            && export?.imports.contains(job.id) != true && place == SampleShots.place
    }

    private func isDeleting(fromCardNamed name: String) -> Bool {
        jobs.contains { $0.cardName == name && deleting[$0.id] != nil }
    }

    /// Removes a finished import from the history.
    func forget(_ job: ImportRecord) {
        guard canForget(job) else { return }
        Self.note("Removed the import from \(job.cardName) (\(job.id)) from the history")
        job.discard()
        jobs.removeAll { $0.id == job.id }
        unsaved.remove(job.id)
        rejectBins[job.id] = nil
    }

    /// Whether `job` can be given up on: anything of it is still to send, and nothing else needs it now.
    func canRemove(_ job: ImportRecord) -> Bool {
        !job.isFinished && job.hasStaged && job.id != currentJobID && export?.imports.contains(job.id) != true
            && !isDeleting(fromCardNamed: job.cardName) && !isRetired && place == SampleShots.place
    }

    /// Gives up on an unfinished import, deleting the copies of it on this device. What has arrived stays
    /// where it is, and its card is left as it is.
    func remove(_ id: ImportRecord.ID) {
        guard let job = self.job(id), canRemove(job) else { return }
        Self.note("Removed the unfinished import from \(job.cardName) (\(id)), with the copies here of \(job.stagedCount) files that hadn't been sent")
        job.discard()
        jobs.removeAll { $0.id == id }
        unsaved.remove(id)
        rejectBins[id] = nil
        troubled[id] = nil
        // What's left may have waited on it.
        retry(id)
    }

    /// The same for imports whose records can't be read.
    func removeUnreadable(_ ids: Set<ImportRecord.ID>) {
        guard !isRetired, place == SampleShots.place, export?.imports.isDisjoint(with: ids) != false else { return }
        for id in ids.intersection(unreadableImports) {
            Self.note("Removed the import \(id), whose record couldn't be read, with its copies here")
            ImportRecord.discard(id)
            unreadableImports.remove(id)
        }
    }

    private func runUploads() async {
        while !isRetired {
            nudged = false
            saveUnsaved()
            recordDestinations()
            let pending = Array(activeJobs.reversed())
            guard !pending.isEmpty || !cardsToErase.isEmpty else {
                // What's given up on stays to be seen, without waking for it.
                if let stuck = (pendingJobs + history.filter(\.erasesWhenUploaded)).lazy.compactMap({ self.troubles[$0.id] }).first(where: \.hasGivenUp) {
                    set(.stopped(stuck.problem))
                } else {
                    set(.idle)
                }
                // Checked now and then too, for a Mac that stays open for days.
                let wait: Duration = unsaved.isEmpty ? .seconds(6 * 3600) : .seconds(60)
                await pause(min(wait, await removeTestFiles() ?? wait))
                removeOldStaging()
                continue
            }
            // Each import goes as far as it can, as one may wait for a drive another has no need of.
            var problems: [UploadProblem] = []
            var toTell: [UploadProblem] = []
            var unreachable: Set<String> = []
            for id in pending.map(\.id) {
                if isRetired { return }
                // Read afresh, as it may have been sent elsewhere while another was uploading.
                guard let job = self.job(id), job.hasStaged || job.waitsForPhotos, !hasGivenUp(on: id) else { continue }
                if let trouble = troubles[id], let until = trouble.until, until > .now {
                    problems.append(trouble.problem)
                    continue
                }
                let target = self.target(job.destination)
                guard !job.hasStaged || !unreachable.contains(target.key) else { continue }
                let arrivedBefore = arrived(of: job)
                let round = RoundWatch(interruptions: interruptions)
                bytesSent = 0
                do {
                    if job.hasStaged {
                        try await target.store.connectInBackground()
                        guard isHeaded(id, to: job.destination) else { continue }
                        Self.note("Uploading \(job.stagedCount) files from \(job.cardName) (\(job.id)) to \(target.key)")
                        set(.uploading(job.id))
                        if target.store is PhotosStore {
                            try await addToLibrary(job.id, at: target)
                        } else {
                            try await send(job.id, to: target)
                        }
                    } else if !job.isCardPresent {
                        // Only adding to Photos is left, from the card.
                        throw CardNeeded(cardName: job.cardName)
                    }
                    reported = nil
                    troubles[id] = nil
                } catch {
                    // Of no interest once it's headed elsewhere, which the nudge for that tries next.
                    guard isHeaded(id, to: job.destination) else { continue }
                    let problem = await UploadProblem.classify(error, at: target)
                    // Asking the destination can take a while.
                    guard isHeaded(id, to: job.destination) else { continue }
                    if !problem.needsUser { unreachable.insert(target.key) }
                    noteStopped(problem, error)
                    let madeProgress = self.job(id).map(arrived(of:)).map { $0 > arrivedBefore } ?? true
                    let wasCutShort = round.wasCutShort(interruptions: interruptions)
                    if wasCutShort { Self.note("The round for \(id) was cut short by the system, so it isn't counted as \(target.key) dropping") }
                    if let trouble = noteTrouble(id, problem, error, at: target.destination, madeProgress: madeProgress, wasCutShort: wasCutShort) {
                        problems.append(trouble.problem)
                        if trouble.waitsForCard { toTell.append(trouble.problem) }
                    }
                }
                await addShotsToPhotos(of: id)
            }
            await NASCheck.saveRemembered()
            finishUploaded()
            let erasing = await eraseUploadedCards()
            // Told of once given up on, as an upload's trouble is.
            problems += erasing
            if isRetired { return }
            let testFilesWait = await removeTestFiles()
            if let told = toTell.first, told != reported {
                reported = told
                tell("Uploads have stopped", told.message)
            }
            guard let problem = problems.first(where: \.needsUser) ?? problems.first else {
                failures = 0
                continue
            }
            set(.stopped(problem))
            let wait = min(retryWaits[min(failures, retryWaits.count - 1)], testFilesWait ?? .seconds(3600))
            // Nothing says when a folder is back, and looking for one costs next to nothing.
            let waitsForFolder = problems.contains { if case .waiting(let destination) = $0 { destination.kind == .folder } else { false } }
            await pause(waitsForFolder ? min(wait, Self.folderWait) : wait)
            failures += 1
        }
    }

    /// Files of `job` that are there, less shots still to add to Photos, to tell whether a round got anywhere.
    private func arrived(of job: ImportRecord) -> Int {
        job.entries.count { $0.state != .staged } - (job.photos?.waiting.count ?? 0)
    }

    /// Notes that a round of `id` ended in `problem`, and when to try it again, if ever. Returns the
    /// trouble, unless it has just been given up on, which is told of then and only then.
    private func noteTrouble(_ id: ImportRecord.ID, _ problem: UploadProblem, _ error: any Error, at destination: Destination, madeProgress: Bool, wasCutShort: Bool) -> UploadTrouble? {
        var trouble = troubles[id] ?? UploadTrouble(problem: problem)
        trouble.problem = problem
        trouble.waitsForCard = error is CardNeeded
        if let failed = error as? UploadProblem.FilesFailed {
            trouble.failedFiles = failed.files
        } else if let job = self.job(id) {
            trouble.failedFiles = (troubled[id] ?? []).sorted().filter(job.entries.indices.contains).map { job.entries[$0].originalName }
        }
        if madeProgress {
            trouble.attempt = 0
            trouble.dropped = 0
        }
        let wait = { self.retryWaits[min($0, self.retryWaits.count - 1)] }
        if trouble.waitsForCard {
            // Putting the card back tries again at once; see `cardAvailable()`.
            trouble.until = .now + wait(trouble.attempt)
        } else if problem.needsUser {
            if !madeProgress { trouble.attempt += 1 }
            trouble.until = .now + wait(trouble.attempt)
        } else {
            trouble.until = nil
            // A destination that takes some of a file and then drops, every time, isn't simply away.
            // The system cutting the round short says nothing of the destination.
            if !madeProgress, bytesSent > 0, !wasCutShort {
                trouble.dropped += 1
                trouble.attempt += 1
                if trouble.dropped >= Self.roundsBeforeGivingUp { trouble.problem = .needsAttention(destination.droppingMessage) }
            }
        }
        let givesUp = !trouble.waitsForCard && trouble.problem.needsUser && trouble.attempt >= Self.roundsBeforeGivingUp
        if givesUp {
            trouble.hasGivenUp = true
            trouble.until = nil
        }
        if troubles[id] != trouble { troubles[id] = trouble }
        guard givesUp else { return trouble }
        let name = job(id)?.cardName ?? ""
        Self.problem("Stopped retrying the import from \(name) (\(id)) after \(Self.roundsBeforeGivingUp) rounds with nothing arriving, until it's asked for: \(trouble.problem.message)")
        tell("Uploads have stopped", "\(trouble.problem.message) \(Self.givenUpNote(cardName: name))")
        return nil
    }

    /// What's said once an import is no longer tried by itself.
    nonisolated static func givenUpNote(cardName: String) -> String {
        "Takeup has stopped trying to send the rest of \(cardName). Nothing is lost, and the card is left as it is. Choose Try Again in Imports once it's put right."
    }

    /// Removes test files wherever no import still needs them: not while one is being planned, copied or decided
    /// on, nor before its files have all arrived and its card has been erased, which relies on them. Returns
    /// when to try again, if there's more to do.
    private func removeTestFiles() async -> Duration? {
        #if TEST_MODE
        guard let testCleaner, testCleaner.hasWork else { return nil }
        func isFree(_ key: String) -> Bool {
            guard !isRetired, !holdsDestination, !isPlanning() else { return false }
            return !jobs.contains { job in
                guard !job.isFinished || job.erasesWhenUploaded else { return false }
                return ([job.destination, job.pendingErase?.destination].compactMap(\.self) + job.places).contains { target($0).key == key }
            }
        }
        let wait = await testCleaner.tidy(isFree: isFree)
        if activity == .idle { onIdle() }
        return wait ?? (testCleaner.hasWork && isPlanning() ? .seconds(5) : nil)
        #else
        return nil
        #endif
    }

    /// Stops when the import is sent elsewhere, once the file in hand has finished or failed.
    private func send(_ id: ImportRecord.ID, to target: NAS.Target) async throws {
        guard let job = self.job(id) else { return }
        if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
        var isHeadedHere: Bool { isHeaded(id, to: job.destination) }
        let shots = Dictionary(grouping: job.entries.indices) { job.entries[$0].shot }
        let last = troubled[id] ?? []
        let ordered = shots.sorted { $0.key < $1.key }
        var failed: [(index: Int, error: any Error)] = []
        var inARow = 0
        /// Returns if the rest may still get there, and otherwise throws `error`.
        func goOn(without index: Int, _ error: any Error) async throws {
            // Taken out partway, which says nothing of the file or the destination.
            if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
            troubled[id, default: []].insert(index)
            failed.append((index, error))
            // No retry will help it, and it says nothing of the destination.
            if error is FolderStore.TooBig { return }
            inARow += 1
            guard inARow < Self.failuresInARow, !(error is any NeedsUser),
                  await UploadProblem.classify(error, at: target).needsUser, await target.store.checkConnected()
            else { throw error }
            Self.problem("Going on without \(job.entries[index].originalName), which couldn't be uploaded: \(error)")
        }
        for (_, indices) in ordered.filter({ last.isDisjoint(with: $0.value) }) + ordered.filter({ !last.isDisjoint(with: $0.value) }) {
            guard isHeadedHere, let current = self.job(id) else { return }
            // What went elsewhere has no say in the names here. Sidecars go last, by their shot's name.
            let here = indices.filter { current.entries[$0].sentTo == nil }
            let indices = here.filter { !current.entries[$0].isSidecar } + here.filter { current.entries[$0].isSidecar }
            let entries = indices.map { current.entries[$0] }
            guard let firstStaged = indices.first(where: { current.entries[$0].state == .staged }) else { continue }
            var names: [String] = []
            do {
                // The first request on a connection closed while it was idle fails.
                try await withRetries(at: target, while: { isHeadedHere }) {
                    names = try await Self.nasNames(for: entries, at: target.store)
                }
            } catch {
                guard isHeadedHere else { return }
                try await goOn(without: firstStaged, error)
                continue
            }
            for (index, plannedName) in zip(indices, names) where current.entries[index].state == .staged {
                guard isHeadedHere else { return }
                let entry = current.entries[index]
                var plannedName = plannedName
                if entry.isSidecar, let latest = self.job(id)?.entries {
                    let shot = indices.map { latest[$0] }.filter { !$0.isSidecar }
                    // Held until its shot is there, as the name that gets may yet change.
                    if shot.contains(where: { $0.state == .staged }) { continue }
                    if entry.beside == nil, let sent = shot.first { plannedName = Self.name(of: entry, with: sent) }
                }
                var name = plannedName
                // The name is chosen afresh each time, as something else may have taken it since.
                do {
                    try await withRetries(at: target, while: { isHeadedHere }) {
                        let free = try await Self.freeName(plannedName, for: entry, at: target.store)
                        name = free.name
                        let destination = NASPath.join(entry.folder, name)
                        if free.holdsEntry {
                            Self.note("Already on the NAS from an earlier attempt, checked the same: \(destination)")
                            return
                        }
                        try await ActivityLog.timed("upload", "Uploading \(destination)", expected: .seconds(60)) {
                            try await self.sendFile(current.sourceURL(of: entry), to: destination, in: target.store, hash: entry.hash)
                        }
                        Self.note("Uploaded and verified: \(destination) (\(entry.size.formatted(.byteCount(style: .file))))")
                    }
                } catch {
                    guard isHeadedHere else { return }
                    try await goOn(without: index, error)
                    continue
                }
                inARow = 0
                troubled[id]?.remove(index)
                do {
                    try update(id) { record in
                        record.entries[index].nasName = name
                        record.entries[index].checkedWhole = true
                        record.markUploaded(index, at: job.destination, in: entry.folder)
                    }
                } catch {
                    // The file arrived, so this says nothing of the destination. It's saved again later,
                    // and after quitting before then the file there is compared whole.
                    Self.problem("Couldn't save that \(name) was uploaded: \(error)")
                }
                await Self.remember(NASPath.join(entry.folder, name), fingerprintOf: current.sourceURL(of: entry), at: target)
            }
        }
        guard let first = failed.first else { return }
        // It names the file itself.
        if failed.count == 1, first.error is FolderStore.TooBig { throw first.error }
        throw UploadProblem.FilesFailed(
            files: failed.map { job.entries[$0.index].originalName }, destination: target.destination,
            reason: await UploadProblem.classify(first.error, at: target)
        )
    }

    /// A shot of an import to Photos whose files aren't what its asset would be made of.
    struct NotTaken: NeedsUser {
        let name: String
        var errorDescription: String? { "Photos doesn't take \(name) as it was imported." }
    }

    /// Adds each shot of an import headed for Photos as one asset, from the copies here or the card.
    /// Its files count as there once Photos has taken it, which is all that can be known, as Takeup
    /// can't read the library back. A shot that fails is tried again later; the rest go on. Stops when
    /// the import is sent elsewhere, once the shot in hand is added or has failed.
    private func addToLibrary(_ id: ImportRecord.ID, at target: NAS.Target) async throws {
        guard let job = self.job(id) else { return }
        if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
        let shots = Dictionary(grouping: job.entries.indices) { job.entries[$0].shot }
        var failed: [(names: [String], error: any Error)] = []
        for (shot, indices) in shots.sorted(by: { $0.key < $1.key }) {
            guard isHeaded(id, to: job.destination), let current = self.job(id) else { return }
            let staged = indices.filter { current.entries[$0].state == .staged && current.entries[$0].sentTo == nil }
            guard !staged.isEmpty else { continue }
            let name = (shot as NSString).lastPathComponent
            let files = staged.map { (name: current.entries[$0].originalName, url: current.sourceURL(of: current.entries[$0])) }
            // The plan imported only what goes into the asset, RAW files included only when chosen then.
            guard let asset = PhotosAsset(files: files, includesRaw: true), asset.resources.count == files.count else {
                Self.problem("Not added to Photos, as its files aren't what Photos takes: \(name) (\(files.map(\.name).joined(separator: " + ")))")
                failed.append((files.map(\.name), NotTaken(name: name)))
                continue
            }
            let added: String
            do {
                added = try await ActivityLog.timed("upload", "Adding \(name) to Photos", expected: .seconds(60)) {
                    try await self.addToPhotos(asset)
                }
            } catch let refusal as PhotosLibrary.NotAllowed {
                throw refusal
            } catch {
                if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
                Self.problem("Couldn't add \(name) to Photos: \(error)")
                failed.append((files.map(\.name), error))
                continue
            }
            Self.note("Added to Photos: \(name) (\(files.map(\.name).joined(separator: " + ")))")
            do {
                try update(id) { record in
                    for index in staged { record.markUploaded(index, at: job.destination, in: current.entries[index].folder) }
                    var photos = record.photos ?? PhotosRequest(waiting: [], includesRaw: true)
                    photos.settle(shot, added: added)
                    record.photos = photos
                }
            } catch {
                // Saved again later. After quitting before then, it would be added again.
                Self.problem("Couldn't save that \(name) was added to Photos: \(error)")
            }
        }
        guard let first = failed.first else { return }
        throw UploadProblem.FilesFailed(
            files: failed.flatMap(\.names), destination: target.destination,
            reason: UploadProblem.classify(first.error, at: target.destination)
        )
    }

    /// Adds each shot of the import marked for Photos whose files are all on the destination, from
    /// the copies here or the card. One that can't be added is given up on, so the import can finish:
    /// it's on the destination either way.
    private func addShotsToPhotos(of id: ImportRecord.ID) async {
        guard let job = self.job(id), let request = job.photos, job.isCardPresent else { return }
        for shot in request.waiting {
            guard let current = self.job(id), let files = current.photosFiles(of: shot) else { continue }
            let name = (shot as NSString).lastPathComponent
            guard let asset = PhotosAsset(files: files, includesRaw: request.includesRaw) else {
                Self.problem("Not added to Photos, as nothing imported of it is a photo or video: \(name)")
                settlePhotos(of: id) { $0.settle(shot, failed: "Nothing imported of it is a photo or video.") }
                continue
            }
            do {
                let asset = try await addToPhotos(asset)
                Self.note("Added to Photos: \(name) (\(files.map(\.name).joined(separator: " + ")))")
                settlePhotos(of: id) { $0.settle(shot, added: asset) }
            } catch let refusal as PhotosLibrary.NotAllowed {
                Self.problem("Couldn't add \(job.cardName)'s shots to Photos: \(refusal.localizedDescription)")
                settlePhotos(of: id) { request in
                    for shot in request.waiting { request.settle(shot, failed: refusal.localizedDescription) }
                }
                return
            } catch {
                Self.problem("Couldn't add \(name) to Photos: \(error)")
                settlePhotos(of: id) { $0.settle(shot, failed: error.localizedDescription) }
            }
        }
    }

    private func settlePhotos(of id: ImportRecord.ID, _ change: (inout PhotosRequest) -> Void) {
        do {
            try update(id) { record in
                guard var request = record.photos else { return }
                change(&request)
                record.photos = request
            }
        } catch {
            // Added again after a relaunch, if it's still waiting then.
            Self.problem("Couldn't save what was added to Photos: \(error)")
        }
    }

    @concurrent
    private static func remember(_ path: String, fingerprintOf staged: URL, at target: NAS.Target) async {
        await NASCheck.remember(path, fingerprintOf: staged, at: target)
    }

    /// An import uploaded from its card can't go on while the card is out.
    struct CardNeeded: NeedsUser {
        let cardName: String
        var errorDescription: String? {
            "Put \(cardName) back in to finish uploading it. Its shots are uploaded straight from the card, as there wasn't room to copy them to this \(Device.name)."
        }
    }

    /// A card was opened: any import waiting to upload from it goes on at once.
    func cardAvailable() {
        let waiting = jobs.filter { job in
            guard let trouble = troubles[job.id], !trouble.hasGivenUp else { return false }
            return job.readsCard != nil && (job.hasStaged || job.waitsForPhotos) && job.isCardPresent
        }
        guard !waiting.isEmpty else { return }
        for job in waiting { troubles[job.id]?.until = nil }
        nudge()
    }

    private func sendFile(_ source: URL, to destination: String, in store: any NASStore, hash: String) async throws {
        fileBytes = 0
        let progress = ProgressBatch { [weak self] in
            self?.fileBytes += $0
            self?.bytesSent += $0
        }
        defer {
            progress.flush()
            fileBytes = 0
        }
        try await store.upload(source, to: destination, hash: hash, progress: progress.add)
    }

    private func withRetries(at target: NAS.Target, while isWanted: () -> Bool, _ operation: () async throws -> Void) async throws {
        for attempt in 1...Self.attempts {
            do {
                return try await operation()
            } catch {
                guard attempt < Self.attempts, !(error is FolderStore.TooBig), isWanted() else { throw error }
                if !UploadProblem.classify(error, at: target.destination).needsUser {
                    guard await target.store.checkConnected(), isWanted() else { throw error }
                }
                Self.note("Attempt \(attempt) failed, retrying: \(error)")
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    // MARK: Finishing

    /// How long an import's copies stay on this device once everything is on the NAS, in case
    /// anything happens to the NAS's copies early on.
    nonisolated static let keptDays = 3

    /// Finishes each import whose files are all on the NAS and checked.
    private func finishUploaded() {
        for job in pendingJobs where !job.hasStaged && !job.waitsForPhotos {
            try? update(job.id) { $0.finished = .now }
            let arrival = noteArrived(job)
            if job.recoveredFrom == nil, !Sandbox.isOn, !SampleShots.isOn { SupportAsk.shared.importFinished(job.id) }
            for path in job.recoveredFiles ?? [] {
                try? FileManager.default.removeItem(at: RejectedBin.root.appending(path: path))
                Self.note("Recovered and \(job.located), so removed from the Rejected bin: \(path)")
            }
            if (job.destination ?? NAS.destination).kind != .photos {
                Self.note("Import from \(job.cardName) (\(job.id)) finished: every file is \(job.located) and checked; copies on this \(Device.name) kept for \(Self.keptDays) days")
            } else {
                Self.note("Import from \(job.cardName) (\(job.id)) finished: Photos took every shot, which can't be read back to check; copies on this \(Device.name) kept for \(Self.keptDays) days")
            }
            // Uploading from the card was all that kept it in, unless it's to be erased.
            let removable = job.readsCard != nil && !job.erasesWhenUploaded ? CardState(.safeToRemove(isEjected: false), cardName: job.cardName).spoken : nil
            if removable != nil, let card = job.readsCard { doneCard = DoneCard(card: card, name: job.cardName, isEjected: false, volume: job.volume) }
            let receipt = UploadReceipt(arrivals: [arrival])
            tell(receipt.title, [receipt.detail, job.photosNote, job.unreadNote.map { "\($0)." }, removable].compactMap(\.self).joined(separator: " "), onlyWhenAway: removable == nil && job.photos == nil)
        }
    }

    /// Deletes the copies of imports finished more than `keptDays` ago.
    private func removeOldStaging() {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.keptDays, to: .now) ?? .distantPast
        // A record that couldn't be saved may still count on its copies at the next launch.
        for job in history where !unsaved.contains(job.id) {
            guard let finished = job.finished, finished < cutoff,
                  job.stagingFolder.fileExists
            else { continue }
            job.removeStaging()
            Self.note("Removed the copies on this \(Device.name) of the import from \(job.cardName) (\(job.id)), \(Self.keptDays) days after it finished")
        }
    }
}
