// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Importer {
    // MARK: The card

    /// Leaves a card whose shots are uploaded straight from it, as the status screen has just said.
    func finishReadingCard() {
        finish(.leave)
        hideStatus()
    }

    /// Leaves the card, or erases what's safe to, or leaves it in the reader to be erased once the
    /// upload is done, as the user chose. A card that's left, or erased with nothing left on it, is
    /// ejected if `ejectsCard`.
    func finish(_ action: CardAction) {
        guard step == .choosing, !isRetired, let choice else { return }
        let card = choice.card
        // Erasing only ever does what was offered.
        switch (action, eraseMode) {
        case (.leave, _), (.eraseNow, .now), (.eraseWhenUploaded, .afterUpload): break
        default: return
        }
        if action == .eraseNow, currentJob?.readsCard != nil { return }
        // The latest choice for a card is the one that counts.
        cancelErasing(card, because: .cancelled)
        saveUnsaved()
        couldNotSaveChoice = !unsaved.isEmpty
        guard unsaved.isEmpty else {
            step = .failed(choiceNotSaved)
            return
        }
        switch action {
        case .leave where currentJob?.readsCard != nil:
            Self.note("Leaving \(CardScanner.name(of: card)) in, as its shots are uploaded from it")
            record(.left, kept: nil)
            // The status screen says what's to become of the card, and VoiceOver hears it there.
            issueCardReceipt()
            done()
            nudge()
        case .leave:
            Self.note("Done with \(CardScanner.name(of: card)) without erasing it")
            record(currentJob?.eraseStarted == true ? .partlyErased : .left, kept: nil)
            eject(card)
        case .eraseNow:
            eraseNow(choice)
        case .eraseWhenUploaded:
            let erase = choice.erase(.afterUpload)
            guard let id = currentJobID else { return }
            do {
                try update(id) {
                    $0.pendingErase = erase
                    $0.notErased = nil
                }
            } catch {
                // It's held in memory even so, where it would still be acted on.
                if let index = jobIndex(id) { jobs[index].pendingErase = nil }
                couldNotSaveChoice = true
                Self.problem("Couldn't save the choice to erase \(cardName) once it's uploaded, so it was left as it is: \(error)")
                step = .failed("\(cardName) won't be erased, as Takeup couldn't save that choice: \(error.localizedDescription).\(untouched)")
                return
            }
            #if os(macOS)
            // The Mac sees every unmount, which calls the erase off.
            if !choice.offeredAgain, choice.volume != nil { stampsSinceCopied[id] = choice.copied }
            #endif
            Self.note("\(cardName) will be erased once its import is uploaded and checked (import \(id)); it stays in the reader until then")
            issueCardReceipt()
            done()
            nudge()
        }
    }

    /// Deletes every shot that has a confirmed copy, the copies on this device included. Shots
    /// relying on the NAS are compared there in full first; any that can't be stay on the card, whole.
    private func eraseNow(_ choice: CardChoice) {
        let card = choice.card
        let erase = choice.erase(.now)
        guard let job = currentJob else { return }
        step = .cleaning
        updateKeepAwake()
        filesChecked = 0
        filesToCheck = erase.fileCount
        cardWork = Task {
            defer { updateKeepAwake() }
            var copies = copies(for: job, erase: erase)
            copies.copied = choice.copied
            var verdict = await CardEraser.check(erase, against: copies) { checked in
                Task { @MainActor in self.filesChecked = checked }
            }
            guard !verdict.cardMissing, !choice.gone.isSet else { return cardRemovedBeforeErasing() }
            let deletion: CardEraser.Deletion
            do {
                deletion = try await delete(&verdict, of: erase, for: job, copies, gone: choice.gone)
            } catch {
                Self.problem("Couldn't save that \(cardName) was about to be erased, so nothing was deleted from it: \(error)")
                step = .failed(choiceNotSaved)
                return
            }
            if deletion.interrupted {
                if deletion.deleted == 0 { return cardRemovedBeforeErasing() }
                // Left unrecorded, so putting the card back asks again whether to erase the rest.
                step = .failed("\(cardName) was removed partway through erasing. \(deletion.deleted) \(deletion.deleted == 1 ? "file was" : "files were") deleted from it, all safe on this \(Device.name) or \(destination.located). Put the card back in to finish erasing it.")
                return
            }
            let report = EraseReport(erasedShots: deletion.erasedShots, kept: verdict.kept + deletion.kept, failed: deletion.failed, interrupted: false)
            saveErased(job.id, report)
            await forgetErasedRejects(of: job.id, erase)
            if !report.failed.isEmpty {
                step = .failed("\(report.failed.count) \(report.failed.count == 1 ? "file" : "files") couldn't be deleted from the card, so it wasn't fully erased. Every shot is safe on this \(Device.name) or \(destination.located); the card was left in the reader.")
                return
            }
            eject(card, after: report)
        }
    }

    /// Deletes what `verdict` found erasable, less any rejects whose import was removed meanwhile. Saves
    /// first that it will, on the disk itself; throws if it can't, having deleted nothing.
    private func delete(_ verdict: inout CardEraser.Verdict, of erase: CardErase, for job: ImportRecord, _ copies: CardEraser.Copies, gone: Flag) async throws -> CardEraser.Deletion {
        // From here on, no import whose rejects this may rely on can be removed.
        deleting[job.id] = (erase.card, gone)
        defer { deleting[job.id] = nil }
        let startedBefore = self.job(job.id)?.eraseStarted
        if !verdict.erasable.isEmpty {
            do {
                try update(job.id) { $0.eraseStarted = true }
                try await job.settle()
                if erase.mode == .afterUpload, eraseSetting() == .never { throw CancellationError() }
            } catch {
                if let index = jobIndex(job.id) {
                    jobs[index].eraseStarted = startedBefore
                    unsaved.insert(job.id)
                }
                throw error
            }
        }
        keepRejectsNoLongerOpened(&verdict, of: erase, copies)
        Self.note("Erasing \(job.cardName): deleting \(verdict.erasable.count) shots, leaving \(verdict.kept.count)")
        for kept in verdict.kept { Self.note("Stays on the card (\(kept.reason.rawValue)): \(kept.shot)") }
        let deletion = await deleteFiles(verdict, erase.card, erase.volume, gone)
        if deletion.deleted == 0 { try? update(job.id) { $0.eraseStarted = startedBefore } }
        return deletion
    }

    private var choiceNotSaved: String {
        "Takeup couldn't save your choice for \(cardName), so it won't be erased.\(untouched) Check that this \(Device.name) has free space."
    }

    /// Nothing is said of a card an earlier try may have erased part of.
    private var untouched: String { currentJob?.eraseStarted == true ? "" : " Nothing on the card was changed." }

    private func cardRemovedBeforeErasing() {
        Self.problem("\(cardName) was removed before it could be erased; nothing was deleted")
        step = .failed(currentJob?.eraseStarted == true
            ? "\(cardName) was removed before the rest of it could be erased. Put it back in to choose again."
            : "\(cardName) was removed before it could be erased. Nothing on it was changed. Put it back in to choose again.")
    }

    /// The copies erasing the card of `job` relies on.
    private func copies(for job: ImportRecord, erase: CardErase) -> CardEraser.Copies {
        CardEraser.Copies(
            entries: job.entries, staging: job.stagingFolder,
            uploads: target(job.destination).store,
            destination: target(erase.destination).store,
            bins: RejectedBin.folders(cardName: CardScanner.name(of: erase.card))
        )
    }

    /// An import whose folder held rejects may have been removed during the check, which can take hours.
    private func keepRejectsNoLongerOpened(_ verdict: inout CardEraser.Verdict, of erase: CardErase, _ copies: CardEraser.Copies) {
        guard !copies.bins.isEmpty, !Set(copies.bins).isSubset(of: RejectedBin.folders(cardName: CardScanner.name(of: erase.card))) else { return }
        verdict.keepRejects(of: erase)
    }

    private func saveErased(_ id: ImportRecord.ID, _ report: EraseReport) {
        stampsSinceCopied[id] = nil
        // Erasing keeps the folders it relied on for longer.
        defer { refreshRejectBins() }
        do {
            try update(id) { record in
                record.card = report.outcome == .notErased && record.eraseStarted == true ? .partlyErased : report.outcome
                record.keptOnCard = report.kept.count
                record.eraseReport = report
                record.pendingErase = nil
                record.notErased = nil
            }
        } catch {
            Self.problem("Couldn't save what erasing did (import \(id)): \(error)")
        }
    }

    /// A reject that's gone from its card needn't be remembered as one. One still there is, or the
    /// card would offer it as a keeper next time.
    private func forgetErasedRejects(of id: ImportRecord.ID, _ erase: CardErase) async {
        guard let rejects = job(id)?.rememberedRejects else { return }
        let erased = await Self.erased(rejects, from: erase)
        if !erased.isEmpty { onRejectsErased(erased) }
    }

    @concurrent
    private static func erased(_ rejects: [ImportRecord.RememberedReject], from erase: CardErase) async -> [String] {
        // A card that's out shows none of its files.
        guard erase.isCardPresent else { return [] }
        let gone = rejects.filter { reject in !reject.files.contains { erase.card.appending(path: $0).fileExists } }
        return erase.isCardPresent ? gone.map(\.key) : []
    }

    private func record(_ outcome: ImportRecord.CardOutcome, kept: Int?) {
        try? update(currentJobID ?? UUID()) { record in
            record.card = outcome
            record.keptOnCard = kept
            record.notErased = nil
        }
    }

    /// Where each of the card's files has its copy once `record` has staged the import.
    static func basis(of plan: ImportPlan, on card: URL, imported record: ImportRecord) -> [URL: CardErase.Basis] {
        var basis: [URL: CardErase.Basis] = [:]
        for request in plan.filesToConfirm {
            if let path = request.candidates.first { basis[request.file.url] = .atDestination(path) }
        }
        let unread = Set(record.unread ?? [])
        // Left on the card, with no copy, when there was no room to set them aside.
        for file in plan.rejectedFiles where record.readsCard == nil && !unread.contains(file.url.path(within: card)) { basis[file.url] = .rejected }
        let entries = Dictionary(record.entries.indices.map { (record.entries[$0].cardPath, $0) }, uniquingKeysWith: { a, _ in a })
        for transfer in plan.transfers {
            if let index = entries[transfer.file.url.path(percentEncoded: false)] { basis[transfer.file.url] = .imported(entry: index) }
        }
        return basis
    }

    /// Shots with a file whose only copy off the card is on this device: staged, or at a destination
    /// that's here.
    nonisolated static func shotsOnlyHere(_ shots: [[CardFile]], basis: [URL: CardErase.Basis], entries: [ImportRecord.Entry], destinationIsHere: Bool = false) -> Int {
        shots.filter { shot in
            // One with a file that has no copy stays on the card.
            shot.allSatisfy { basis[$0.url] != nil } && shot.contains { file in
                switch basis[file.url] {
                case .imported(let index): entries.indices.contains(index) && (destinationIsHere || entries[index].state == .staged)
                case .atDestination: destinationIsHere
                case .rejected, .nowhere, nil: false
                }
            }
        }.count
    }

    /// Counted as files are uploaded rather than when shown, as the progress shown changes many times a second.
    func countShotsOnlyHere() {
        var count = 0
        if let choice, let job = currentJob, job.readsCard == nil {
            let isHere = choice.destination.copiesStayHere || job.destination?.copiesStayHere == true
            count = Self.shotsOnlyHere(choice.shots, basis: choice.basis, entries: job.entries, destinationIsHere: isHere)
        }
        if count != shotsOnlyHere { shotsOnlyHere = count }
    }

    /// How many shots erasing would leave on the card, as far as can be told before `CardEraser`
    /// checks them: any with a file neither copied by this import nor found on the NAS.
    nonisolated static func staying(_ shots: [[CardFile]], needing: [NASCheck.Request], confirmed: [URL: String]) -> Int {
        let needed = Set(needing.map(\.file.url))
        return shots.count { shot in
            shot.contains { needed.contains($0.url) && confirmed[$0.url] == nil }
        }
    }

    /// Ends the card's part of the import. It's ejected if `ejectsCard`, unless erasing left shots on
    /// it, which it's then opened again to show.
    private func eject(_ card: URL, after report: EraseReport? = nil) {
        let news = report.map { "\(Self.outcome(of: $0, on: cardName, startedBefore: currentJob?.eraseStarted == true).title). " } ?? ""
        let keepsShots = report.map { !$0.kept.isEmpty } ?? false
        var isEjected = false
        if !keepsShots, ejectsCard() {
            do {
                isEjected = try ejectCard(card)
            } catch {
                Self.problem("Couldn't eject \(CardScanner.name(of: card)): \(error)")
                step = .failed("\(news)\(cardName) couldn't be ejected: \(error.localizedDescription)")
                return
            }
        }
        if isEjected {
            Self.note("Ejected \(CardScanner.name(of: card))")
        } else {
            Self.note("Done with \(CardScanner.name(of: card)), which is left in\(keepsShots ? " with shots still on it" : "")")
        }
        doneCard = DoneCard(card: card, name: cardName, isEjected: isEjected, volume: choice?.volume)
        // The status screen says what became of the card, and VoiceOver hears it there.
        issueCardReceipt()
        done()
    }

    /// Unmounts and ejects `card` if it's a volume of its own; false if it isn't, as with a folder.
    static func ejectVolume(_ card: URL) throws -> Bool {
        #if os(macOS)
        guard (try? card.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true else { return false }
        try NSWorkspace.shared.unmountAndEjectDevice(at: card)
        return true
        #else
        // iPadOS has no ejecting; the card can simply be pulled out.
        return false
        #endif
    }

    /// Takeup is done with no card now, as one has been opened since.
    func forgetDoneCard() { doneCard = nil }

    /// A card was opened, which may be another put where the last one was under the same name, as
    /// "Untitled" often is: what was said of the last one isn't said of it.
    func cardOpened(_ card: URL, volume: String?) {
        if let doneCard, !doneCard.isCard(card, volume: volume) { forgetDoneCard() }
        if let cardReceipt, !(cardReceipt.card.isSameCard(as: card) && cardReceipt.volume == volume) || cardReceipt.volume == nil && (cardReceipt.hasLeftReader || cardReceipt.safety == .safeToRemove(isEjected: true)) {
            dismissCardReceipt()
        }
    }

    /// Closes the card's part of the import, and what was said of it; the upload carries on.
    func dismiss() {
        done()
        showsStatus = false
    }

    /// Stops asking what happens to `card` once it's been pulled out. Left unrecorded, so
    /// putting it back asks again. Whatever is being done with it won't go on to erase what's in
    /// its place, and a card waiting to be erased once uploaded no longer will be, until it's back
    /// and chosen again. True if it was waiting.
    @discardableResult
    func cardRemoved(_ card: URL) -> Bool {
        if let choice, choice.card.isSameCard(as: card) {
            choice.gone.set(true)
            if step == .choosing {
                Self.note("\(cardName) was removed before it was decided whether to erase it")
                dismiss()
            }
        }
        for deletion in deleting.values where deletion.card.isSameCard(as: card) { deletion.gone.set(true) }
        if let doneCard, doneCard.card.isSameCard(as: card) { self.doneCard?.hasLeftReader = true }
        noteReceiptCardLeft(where: { $0.isSameCard(as: card) })
        return cancelErasing(card, because: .cardRemoved)
    }

    /// The card the status screen told of is out, which is what it was there to say could be done. One
    /// Takeup ejected has still to be taken out.
    private func noteReceiptCardLeft(where isCard: (URL) -> Bool) {
        guard let receipt = cardReceipt, isCard(receipt.card), receipt.safety != .safeToRemove(isEjected: true) else { return }
        cardReceipt?.hasLeftReader = true
        if step == .idle, showsStatus, pickedStatus == nil, receipt.safety.isSafeToRemove { hideStatus() }
    }

    /// `card` was closed, which on the iPad lets go of it, so a card waiting to be erased once
    /// uploaded no longer will be, until it's opened and chosen again. True if it was waiting.
    @discardableResult
    func cardClosed(_ card: URL) -> Bool {
        cardLetGo(card)
        return cancelErasing(card, because: .cardClosed)
    }

    /// `card` was let go of: closed, or another picked where it was. One without a volume ID can't be
    /// told from whatever is there next, so what was said of it isn't said again.
    func cardLetGo(_ card: URL) {
        if let doneCard, doneCard.volume == nil, doneCard.card.isSameCard(as: card) { self.doneCard?.hasLeftReader = true }
        if let cardReceipt, cardReceipt.volume == nil, cardReceipt.card.isSameCard(as: card) { dismissCardReceipt() }
    }

    /// The card, or a folder on it, went with `volume`, even if it's mounted again at once.
    func volumeUnmounted(_ volume: URL) {
        if doneCard?.card.isOnVolume(volume) == true { doneCard?.hasLeftReader = true }
        noteReceiptCardLeft(where: { $0.isOnVolume(volume) })
        let gone = ([choice?.card] + deleting.values.map(\.card) + jobs.filter(\.erasesWhenUploaded).map { $0.pendingErase?.card }).compactMap(\.self)
        for card in gone where card.isOnVolume(volume) {
            cardRemoved(card)
        }
    }

    /// Whether `card` is waiting to be erased once its import is uploaded.
    func erasesWhenUploaded(_ card: URL) -> Bool {
        jobs.contains { $0.erasesWhenUploaded && $0.pendingErase?.card.isSameCard(as: card) == true }
    }

    /// What removing `card` now does to its erase once uploaded; nil if it isn't waiting for one,
    /// or is being erased already, which says so itself.
    func saysIfRemoved(_ card: URL) -> String? {
        let waiting = jobs.first { $0.erasesWhenUploaded && $0.pendingErase?.card.isSameCard(as: card) == true && deleting[$0.id] == nil }
        return waiting.flatMap { Self.cutShort(.cardRemoved, partly: $0.eraseStarted == true) }
    }

    /// Leaves `job`'s card as it is after all. Nothing has been deleted from it yet.
    func stopErasing(_ job: ImportRecord) {
        guard let job = self.job(job.id), job.erasesWhenUploaded, deleting[job.id] == nil else { return }
        skipErasing(job, because: .cancelled)
    }

    @discardableResult
    private func cancelErasing(_ card: URL, because reason: ImportRecord.NotErased) -> Bool {
        var cancelled = false
        for job in jobs where job.erasesWhenUploaded && job.pendingErase?.card.isSameCard(as: card) == true {
            // Deleting stops by itself if the card goes, and says how far it got.
            if deleting[job.id] != nil { continue }
            skipErasing(job, because: reason)
            cancelled = true
        }
        return cancelled
    }

    /// Calls off erasing `job`'s card once it's uploaded. An erase that was cut short, rather than
    /// called off by the user, leaves the card undecided, so `offerCardChoice` asks about it again.
    func skipErasing(_ job: ImportRecord, because reason: ImportRecord.NotErased) {
        unansweredChecks.forget(job.id)
        if troubles[job.id]?.isErasing == true { troubles[job.id] = nil }
        stampsSinceCopied[job.id] = nil
        // Cut short earlier, as by a crash.
        let partly = job.eraseStarted == true
        Self.note("\(job.cardName) won't be erased after its import (\(job.id)), and \(partly ? "some of it may have been already" : "nothing was deleted from it"): \(reason.rawValue)")
        do {
            try update(job.id) { record in
                if reason.asksAgain {
                    record.card = nil
                    record.notErased = reason
                } else {
                    record.card = partly ? .partlyErased : .notErased
                    record.notErased = partly ? nil : reason
                }
                record.pendingErase = nil
            }
        } catch {
            Self.problem("Couldn't save that \(job.cardName) won't be erased: \(error)")
        }
        // Uploads may have settled on this erase as what's stopped, which it no longer is.
        nudge()
        if let said = Self.cutShort(reason, partly: partly) {
            tell("\(job.cardName) \(partly ? "was only partly erased" : "wasn't erased")", said)
        }
    }

    /// What's said of a card that was removed or closed while it waited to be erased once uploaded.
    nonisolated static func cutShort(_ reason: ImportRecord.NotErased, partly: Bool) -> String? {
        switch reason {
        case .cardRemoved where partly: "It was removed before Takeup could finish erasing it. Put it back in to choose again."
        case .cardClosed where partly: "It was closed before Takeup could finish erasing it. Open it to choose again."
        case .cardRemoved: "It was removed before Takeup could erase it, so everything is still on it. Put it back in to choose again."
        case .cardClosed: "It was closed before Takeup could erase it, so everything is still on it. Open it to choose again."
        case .interrupted, .cancelled, .sentElsewhere: nil
        }
    }

    func done() {
        step = .idle
        readsCard = false
        choice = nil
        currentJobID = nil
        // A card waiting to be erased that this step held off.
        if !cardsToErase.isEmpty || hasUnsaved || hasTestFilesToRemove { nudge() }
        // The uploads may have ended while this step was still going on.
        if activity == .idle { onIdle() }
        refreshCardReceipt()
    }

    /// Asks again what happens to `card` when its last import was interrupted, as by quitting,
    /// before that was decided, or before a card waiting for its upload was erased. Erasing relies only on the import's record: a file is safe to
    /// delete once its copy is in the import or the Rejected bin, or confirmed on the NAS, and
    /// each file the import copied is read again to make sure it's the same.
    /// `nasCopies` gives the NAS copy of card files believed to be there.
    func offerCardChoice(for card: URL, shots: [[CardFile]], nasCopies: [URL: String]) {
        let name = CardScanner.name(of: card)
        guard step == .idle, !isRetired,
              let job = jobs.filter({ $0.cardName == name && $0.recoveredFrom == nil }).max(by: { $0.started < $1.started }),
              job.card == nil, job.pendingErase == nil, !job.entries.isEmpty || job.rejectFolder != nil
        else { return }
        let current = target(nil).destination
        let mode = eraseSetting()
        guard mode != .never else { return }
        let imported = Dictionary(job.entries.indices.map { (job.entries[$0].fileKey, $0) }, uniquingKeysWith: { a, _ in a })
        // Two shots can have one name and size, so by path first; but the card may be mounted elsewhere now.
        let importedAt = Dictionary(job.entries.indices.map { ("\(job.entries[$0].cardPath)|\(job.entries[$0].size)", $0) }, uniquingKeysWith: { a, _ in a })
        let bins = RejectedBin.folders(cardName: name)
        var basis: [URL: CardErase.Basis] = [:]
        for file in shots.joined() {
            if let index = importedAt["\(file.url.path(percentEncoded: false))|\(file.size)"] ?? imported[ImportRecord.fileKey(file)] {
                basis[file.url] = .imported(entry: index)
            } else if RejectedBin.holdsCopy(of: file, from: card, in: bins) {
                basis[file.url] = .rejected
            } else if let path = nasCopies[file.url] {
                basis[file.url] = .atDestination(path)
            }
        }
        let volume = CardErase.volumeID(of: card)
        guard Self.isCard(of: job, volume: volume, holding: Array(basis.values)) else { return }
        // Anything else stays on the card unless the NAS has it; no candidates means it stays.
        let needing = shots.joined().filter { file in
            switch basis[file.url] {
            case .imported, .rejected: false
            default: true
            }
        }.map { file in
            NASCheck.Request(file: file, candidates: nasCopies[file.url].map { [$0] } ?? [])
        }
        // `nasCopies` were found at the destination in use.
        choice = CardChoice(card: card, volume: volume, shots: shots, filesToConfirm: needing, destination: current, basis: basis, offeredAgain: true)
        readsCard = job.readsCard != nil
        // Nothing is ever only on this device, so nothing can be erased before it's uploaded.
        eraseMode = readsCard && mode == .now ? .afterUpload : mode
        cardName = name
        shotsOnCard = shots.count
        importedShots = job.shots
        rejectedShots = shots.count { $0.contains { basis[$0.url] == .rejected } }
        let confirms = target(current).store.canReadBack
        shotsStaying = Self.staying(shots, needing: needing.filter { $0.candidates.isEmpty || !confirms }, confirmed: [:])
        currentJobID = job.id
        Self.note("Asking again what happens to \(name), as its import (\(job.id)) ended before that was decided; \(needing.count) files rely on the NAS")
        step = .choosing
        askAboutCard()
    }

    /// Whether the card with `volume`, whose files with copies are `holding`, can be the one `job` is
    /// from. Two often share a name, and what's on the NAS says nothing of which it is; but an erase cut
    /// short can have left nothing else on the right one. Some cards have no ID.
    nonisolated static func isCard(of job: ImportRecord, volume: String?, holding: [CardErase.Basis]) -> Bool {
        if let known = job.volume, let volume, known != volume { return false }
        if holding.contains(where: { if case .atDestination = $0 { false } else { true } }) { return true }
        return !holding.isEmpty && job.eraseStarted == true && job.volume == volume
    }

    /// Uploaded imports whose cards can be erased now. A card being imported or decided on again
    /// waits; `done()` comes back to it.
    var cardsToErase: [ImportRecord] {
        history.filter { job in
            guard job.erasesWhenUploaded, !hasGivenUp(on: job.id), let card = job.pendingErase?.card else { return false }
            return step == .idle || choice?.card.isSameCard(as: card) != true
        }
    }

    nonisolated struct UnansweredChecks {
        struct Subject: Equatable {
            let card: URL
            let volume: String?
            /// `Destination.key(testMode:)` of each place its copies are.
            let uploads: String
            let confirmed: String

            init(_ erase: CardErase, uploads: String, confirmed: String) {
                card = erase.card
                volume = erase.volume
                self.uploads = uploads
                self.confirmed = confirmed
            }
        }

        private var rows: [ImportRecord.ID: (subject: Subject, count: Int)] = [:]

        /// How many there have been in a row, which ends here unless the next is noted too.
        mutating func take(_ id: ImportRecord.ID, of subject: Subject) -> Int {
            guard let row = rows.removeValue(forKey: id), row.subject == subject else { return 0 }
            return row.count
        }

        mutating func note(_ count: Int, _ id: ImportRecord.ID, of subject: Subject) { rows[id] = (subject, count) }
        mutating func forget(_ id: ImportRecord.ID) { rows[id] = nil }
    }

    /// Notes that erasing `job`'s card after its upload couldn't go ahead. Something only the user can
    /// put right gets as many rounds as an upload, and is then left, card untouched, until they try
    /// again; a destination that's away is waited for. True once it's given up on.
    private func noteEraseTrouble(_ job: ImportRecord, _ problem: UploadProblem) -> Bool {
        var trouble = troubles[job.id] ?? UploadTrouble(problem: problem)
        trouble.problem = problem
        trouble.isErasing = true
        trouble.attempt = problem.needsUser ? trouble.attempt + 1 : 0
        trouble.hasGivenUp = problem.needsUser && trouble.attempt >= Self.roundsBeforeGivingUp
        if troubles[job.id] != trouble { troubles[job.id] = trouble }
        guard trouble.hasGivenUp else { return false }
        Self.problem("Stopped trying to erase \(job.cardName) after its import (\(job.id)) after \(Self.roundsBeforeGivingUp) rounds, until it's asked for: \(problem.message)")
        tell("\(job.cardName) wasn't erased", "\(problem.message) \(Self.eraseGivenUpNote(cardName: job.cardName))")
        return true
    }

    /// What's said once erasing a card after its upload is no longer tried by itself.
    nonisolated static func eraseGivenUpNote(cardName: String) -> String {
        "Nothing on \(cardName) was deleted, and it can come out. Choose Try Again in Imports once it's put right."
    }

    /// Erases each card that waited for its import to be uploaded, if it's still in the reader:
    /// the shots whose files are all confirmed at the destination, and the rejects. Returns why any
    /// destination couldn't be reached to confirm them, to try again like an upload.
    func eraseUploadedCards() async -> [UploadProblem] {
        var waiting: Set<ImportRecord.ID> = []
        var problems: [UploadProblem] = []
        func wait(_ job: ImportRecord, for target: NAS.Target, _ error: any Error) async {
            waiting.insert(job.id)
            let problem = await UploadProblem.classify(error, at: target)
            // Called off, or the card taken up again, meanwhile.
            guard cardsToErase.contains(where: { $0.id == job.id }) else { return }
            noteStopped(problem, error)
            if !noteEraseTrouble(job, problem) { problems.append(problem) }
        }
        func waitToSave(_ job: ImportRecord) {
            waiting.insert(job.id)
            let problem = UploadProblem.needsAttention("\(job.cardName) isn't being erased, as Takeup couldn't save that first. Check that this \(Device.name) has free space.")
            if !noteEraseTrouble(job, problem) { problems.append(problem) }
        }
        // Looked up afresh each time, as any may be called off while another is erased.
        while let job = cardsToErase.first(where: { !waiting.contains($0.id) }), let erase = job.pendingErase {
            if eraseSetting() == .never {
                skipErasing(job, because: .cancelled)
                continue
            }
            guard erase.isCardPresent else {
                skipErasing(job, because: .cardRemoved)
                continue
            }
            // It couldn't be saved last time, and the card needn't be read again to find that out.
            if unsaved.contains(job.id) {
                waitToSave(job)
                continue
            }
            var copies = copies(for: job, erase: erase)
            let stamps = stampsSinceCopied[job.id]
            if let stamps { copies.copied = stamps }
            // A file still as it was when copied needn't be read again.
            let erase = stamps == nil ? erase : erase.trustingStamps()
            let uploads = target(job.destination), confirmed = target(erase.destination)
            let subject = UnansweredChecks.Subject(erase, uploads: uploads.key, confirmed: confirmed.key)
            let unanswered = unansweredChecks.take(job.id, of: subject)
            do {
                if !job.entries.isEmpty { try await uploads.store.connectInBackground() }
            } catch {
                await wait(job, for: uploads, error)
                continue
            }
            do {
                if erase.reliesOnDestination { try await confirmed.store.connectInBackground() }
            } catch {
                await wait(job, for: confirmed, error)
                continue
            }
            set(.erasing(job.id))
            Self.note("Import from \(job.cardName) (\(job.id)) is uploaded, so checking \(erase.fileCount) files on the card against their copies before erasing it")
            filesChecked = 0
            filesToCheck = erase.fileCount
            var verdict = await CardEraser.check(erase, against: copies, keepsUnanswered: unanswered >= Self.failuresInARow) { checked in
                Task { @MainActor in self.filesChecked = checked }
            }
            // Called off, or the card taken up again, during the check.
            guard cardsToErase.contains(where: { $0.id == job.id }), eraseSetting() != .never else { continue }
            guard !verdict.cardMissing else {
                skipErasing(job, because: .cardRemoved)
                continue
            }
            if verdict.lostDestination {
                // The iPad drops its connection to a NAS with each request that times out.
                if verdict.wentUnanswered, !job.entries.isEmpty { await uploads.store.connectForReading() }
                let reachesUploads = await uploads.store.checkConnected()
                var isConnected = reachesUploads || job.entries.isEmpty
                if verdict.wentUnanswered, isConnected, erase.reliesOnDestination {
                    await confirmed.store.connectForReading()
                    isConnected = await confirmed.store.checkConnected()
                }
                // Unless it was called off meanwhile.
                if verdict.wentUnanswered, isConnected, cardsToErase.contains(where: { $0.id == job.id }) { unansweredChecks.note(unanswered + 1, job.id, of: subject) }
                await wait(job, for: (reachesUploads || job.entries.isEmpty) && erase.reliesOnDestination ? confirmed : uploads, UploadProblem.NotConnected())
                continue
            }
            let deletion: CardEraser.Deletion
            do {
                deletion = try await delete(&verdict, of: erase, for: job, copies, gone: Flag())
            } catch is CancellationError {
                continue
            } catch {
                Self.problem("Couldn't save that \(job.cardName) was about to be erased, so nothing was deleted from it: \(error)")
                waitToSave(job)
                continue
            }
            if deletion.interrupted, deletion.deleted == 0 {
                skipErasing(job, because: .cardRemoved)
                continue
            }
            let report = EraseReport(erasedShots: deletion.erasedShots, kept: verdict.kept + deletion.kept, failed: deletion.failed, interrupted: deletion.interrupted)
            troubles[job.id] = nil
            saveErased(job.id, report)
            await forgetErasedRejects(of: job.id, erase)
            Self.note("\(job.cardName) after its upload: \(report.erasedShots) shots erased, \(report.kept.count) left on it, \(report.failed.count) files couldn't be deleted\(report.interrupted ? ", and it was removed partway" : "")")
            let isEjected = !report.interrupted && report.failed.isEmpty && report.kept.isEmpty && ejectErased(erase.card, of: job)
            // What's left is shown while it's still in.
            if !isEjected { erasedCard = ErasedCard(card: erase.card) }
            if !report.interrupted { doneCard = DoneCard(card: erase.card, name: job.cardName, isEjected: isEjected, volume: erase.volume) }
            announce(report, for: job, isEjected: isEjected)
        }
        return problems
    }

    /// Ejects a card erased after its upload, if `ejectsCard`. True if it did.
    private func ejectErased(_ card: URL, of job: ImportRecord) -> Bool {
        guard ejectsCard() else { return false }
        do {
            guard try ejectCard(card) else { return false }
            Self.note("Ejected \(job.cardName), erased after its upload")
            return true
        } catch {
            Self.problem("Couldn't eject \(job.cardName) after erasing it: \(error)")
            tell("\(job.cardName) couldn't be ejected", "It was erased, but couldn't be ejected: \(error.localizedDescription)")
            return false
        }
    }

    private func announce(_ report: EraseReport, for job: ImportRecord, isEjected: Bool) {
        let removable = CardState(.safeToRemove(isEjected: isEjected), cardName: job.cardName).spoken
        if report.interrupted {
            tell("\(job.cardName) was only partly erased", "It was removed partway through. The shots deleted from it are safe \(target(job.destination).destination.located) or in the Rejected bin.")
        } else if !report.failed.isEmpty {
            tell("\(job.cardName) was only partly erased", "\(report.failed.count) \(report.failed.count == 1 ? "file" : "files") couldn't be deleted from it.", spoken: removable)
        } else {
            let outcome = Self.outcome(of: report, on: job.cardName, startedBefore: self.job(job.id)?.eraseStarted == true)
            tell(outcome.title, "\(outcome.detail) \(removable)", onlyWhenAway: report.kept.isEmpty)
        }
    }

    /// How a card that was neither pulled out nor refused deleting came out of being erased.
    /// `startedBefore` matters only if nothing was erased this time.
    nonisolated static func outcome(of report: EraseReport, on cardName: String, startedBefore: Bool) -> (title: String, detail: String) {
        let kept = report.kept.count
        guard kept > 0 else { return ("\(cardName) was erased", "Every shot was confirmed first.") }
        let shots = "\(kept) \(kept == 1 ? "shot" : "shots")"
        return (report.erasedShots == 0 ? "\(startedBefore ? "The rest of \(cardName)" : cardName) wasn't erased" : "\(cardName) was erased, except \(shots)",
                "\(shots) couldn't be confirmed elsewhere, so \(kept == 1 ? "it's" : "they're") still on the card.")
    }
}
