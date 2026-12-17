// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How one import goes, from copying its card to every shot having arrived: what the status screen
/// shows throughout, so that it keeps its shape and can be closed and opened again at any point.
nonisolated struct ImportStatus: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        /// The card has to stay in.
        case keep
        /// The card can come out, or everything has arrived.
        case done
        case trouble
        /// Under way, with nothing asked of the user.
        case working
    }

    let tone: Tone
    let symbol: String
    let title: String
    var subtitle: String?
    /// Whether the card may come out, where the title is about something else.
    var card: CardState?
    var steps: [ImportStep] = []
    /// Files the card wouldn't give up, which are still on it.
    var unread: [String] = []
    /// The other imports still to arrive.
    var others: [Other] = []

    struct Other: Equatable, Sendable, Identifiable {
        let id: ImportRecord.ID
        let cardName: String
        let detail: String
    }

    var spoken: String { [title, subtitle, card?.sentence].compactMap(\.self).joined(separator: ". ") }
}

/// One of the steps the status screen lists, in the order they happen.
nonisolated struct ImportStep: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable { case copy, erase, upload, photos }

    enum State: Equatable, Sendable {
        case done
        case now
        /// Held up by something that passes by itself, or that comes first.
        case waiting
        /// Left until the user tries again, or done only in part.
        case trouble
        case toCome
    }

    let kind: Kind
    let title: String
    var detail: String?
    let state: State
    /// While it's under way and can be measured.
    var progress: Double?

    var id: Kind { kind }
}

/// Where the status screen is open.
nonisolated enum StatusPlace: Equatable, Sendable {
    case sheet
    /// From the status bar, on the Mac and iPad.
    case bar
}

extension Importer {
    // MARK: Opening and closing it

    /// Opens the status screen again, on the import that needs the user if one does.
    func openStatus(in place: StatusPlace) {
        if let statusShown {
            // It was kept from showing, as by another sheet, so it's asked for afresh.
            self.statusShown = nil
            Task { if self.statusShown == nil, hasStatus { self.statusShown = isBusy ? .sheet : statusShown } }
            return
        }
        pickedStatus = givenUp.first ?? eraseTrouble.flatMap { $0.trouble.hasGivenUp ? $0.job.id : nil }
        guard importStatus != nil else { return }
        // Asking what happens to the card takes the sheet, which a popover would be in the way of.
        statusShown = isBusy ? .sheet : place
    }

    /// Opens the status screen if it has something to ask about the card, even with it hidden.
    func askAboutCard() {
        guard step == .choosing else { return }
        let wasHidden = statusShown == nil
        if statusShown == .bar {
            // A sheet asked for while a popover is still up can be dropped.
            statusShown = nil
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                if step == .choosing { statusShown = .sheet }
            }
        } else {
            statusShown = .sheet
        }
        // With it hidden, the Mac's window may have been closed meanwhile.
        guard wasHidden, let status = importStatus else { return }
        tell(status.title, status.subtitle ?? "Open Takeup to carry on.", onlyWhenAway: true)
    }

    /// Closes the status screen, which `openStatus(in:)` brings back. Nothing is called off by it. A
    /// question about the card is left only by answering it.
    func hideStatus() {
        guard step != .choosing else { return }
        if case .failed = step { return dismiss() }
        guard statusShown != nil else { return }
        // Seen, so what's said from now on is how the upload goes.
        if cardReceipt?.safety == .safeToRemove(isEjected: true) { cardReceipt = nil }
        if pendingJobs.isEmpty, !waitsToErase { uploadReceipt = nil }
        statusShown = nil
        pickedStatus = nil
    }

    // MARK: What it says

    /// The import the status screen is about: the one in hand, then the last whose card was dealt
    /// with, then what's being uploaded, then the last to arrive. Nil while a card is first copied.
    var statusJob: ImportRecord? {
        if isBusy { return currentJob }
        if let picked = pickedStatus.flatMap(job) { return picked }
        if let last = (cardReceipt?.importID).flatMap(job) { return last }
        switch activity {
        case .uploading(let id), .erasing(let id): return job(id)
        case .idle, .stopped: break
        }
        return eraseTrouble?.job ?? pendingJobs.last ?? history.first(where: \.erasesWhenUploaded)
            ?? uploadReceipt?.arrivals.first.flatMap { job($0.importID) }
    }

    /// Whether there's an import for the status screen to show.
    var hasStatus: Bool { isBusy || statusJob != nil }

    /// Nil when there's nothing to say of any import.
    var importStatus: ImportStatus? {
        if case .failed(let message) = step {
            return ImportStatus(tone: .trouble, symbol: Symbol.trouble, title: currentJob == nil ? "Import stopped" : "Something went wrong", subtitle: message, card: stepCard)
        }
        guard hasStatus else { return nil }
        let job = statusJob
        var status = headline(of: job)
        status.steps = steps(of: job)
        status.unread = job?.unread ?? []
        status.others = pendingJobs.reversed().filter { $0.id != job?.id }.map {
            ImportStatus.Other(id: $0.id, cardName: $0.cardName, detail: otherDetail(of: $0))
        }
        return status
    }

    /// The state of the card in hand.
    private var stepCard: CardState? {
        guard let card = choice?.card else { return nil }
        let state = CardState(safety(of: card), cardName: cardName)
        return state.tone == .quiet ? nil : state
    }

    private func headline(of job: ImportRecord?) -> ImportStatus {
        switch step {
        case .copying, .cleaning:
            // Before anything else is asked of the card, whether it can come out.
            let state = stepCard ?? CardState(.reading, cardName: cardName)
            return ImportStatus(tone: .keep, symbol: state.symbol, title: state.title, subtitle: state.reason?.capitalizedFirst)
        case .choosing: return question(about: job)
        case .idle, .failed: break
        }
        guard let job else { return ImportStatus(tone: .working, symbol: Symbol.upload, title: "Uploading") }
        let trouble = troubleNote(for: job)
        let card = currentCardState(of: job)
        if let trouble, trouble.hasGivenUp {
            return ImportStatus(tone: .trouble, symbol: Symbol.trouble, title: trouble.title, subtitle: trouble.detail, card: card)
        }
        let destination = target(job.destination).destination
        if let card {
            let isSafe = card.tone == .safe
            let follows = job.isFinished ? (job.entries.isEmpty ? nil : UploadReceipt(arrivals: [arrival(of: job)]).sentence) : "\(destination.sending) carries on without it."
            let reason = card.reason?.capitalizedFirst
            return ImportStatus(tone: isSafe ? .done : .keep, symbol: card.symbol, title: card.title,
                                subtitle: isSafe ? [reason, follows].compactMap(\.self).joined(separator: " ").nilIfEmpty : reason)
        }
        if job.isFinished {
            let arrived = UploadReceipt(arrivals: [arrival(of: job)])
            return ImportStatus(tone: .done, symbol: Symbol.done, title: job.entries.isEmpty ? "Finished with \(job.cardName)" : arrived.title)
        }
        let shots = "\(job.shots) \(job.shots == 1 ? "shot" : "shots") from \(job.cardName)"
        if let trouble { return ImportStatus(tone: .working, symbol: Symbol.waiting, title: trouble.title, subtitle: trouble.detail ?? shots) }
        return ImportStatus(tone: .working, symbol: Symbol.upload, title: job.hasStaged ? destination.sending : "Adding to Photos", subtitle: shots)
    }

    /// Whether `job`'s card may come out, while that still matters: nothing once it's out.
    private func currentCardState(of job: ImportRecord) -> CardState? {
        if let receipt = cardReceipt, receipt.importID == job.id {
            return receipt.hasLeftReader ? nil : receipt.cardState
        }
        return cardState(of: job)
    }

    /// Asked while `step` is `.choosing`.
    private func question(about job: ImportRecord?) -> ImportStatus {
        if let unread = job?.unread?.count, unread > 0 {
            let one = unread == 1
            let stay = "\(one ? "It's" : "They're") only on the card\(eraseMode == .never ? "." : ", and \(one ? "stays" : "stay") there if it's erased.")"
            return ImportStatus(tone: .trouble, symbol: Symbol.trouble, title: "\(unread) \(one ? "file" : "files") couldn't be read", subtitle: stay,
                                card: readsCard && eraseMode == .never ? CardState(.neededUntilUploaded, cardName: cardName) : stepCard)
        }
        if readsCard, eraseMode == .never {
            let state = CardState(.neededUntilUploaded, cardName: cardName)
            return ImportStatus(tone: .keep, symbol: state.symbol, title: state.title, subtitle: state.reason?.capitalizedFirst)
        }
        let asks = switch eraseMode {
        case .never: "Nothing on it was changed."
        case .afterUpload: "Once every shot on it is \(destination.copiesStayHere ? "copied" : "uploaded") and checked."
        case .now: "Each shot is checked against its copy first."
        }
        return ImportStatus(tone: .keep, symbol: Symbol.keepIn, title: "Erase \(cardName)?", subtitle: asks, card: stepCard)
    }

    private func otherDetail(of job: ImportRecord) -> String {
        if let trouble = troubleNote(for: job) { return trouble.title }
        return activity == .uploading(job.id) ? "\(min(99, uploadProgress(of: job).wholePercent))%" : "Waiting"
    }

    // MARK: Its steps

    private func steps(of job: ImportRecord?) -> [ImportStep] {
        var steps: [ImportStep] = []
        if job?.recoveredFrom == nil { steps.append(copyStep) }
        let erase = eraseStep(of: job)
        let erasesFirst = isBusy ? eraseMode == .now : job?.isFinished != true && job?.card != nil || cardReceipt?.importID == job?.id && cardReceipt?.wasErasedFirst == true
        if let erase, erasesFirst { steps.append(erase) }
        if let upload = uploadStep(of: job) { steps.append(upload) }
        if let photos = photosStep(of: job) { steps.append(photos) }
        if let erase, !erasesFirst { steps.append(erase) }
        return steps
    }

    private var copyStep: ImportStep {
        let readsCard = isBusy ? readsCard : statusJob?.readsCard != nil
        guard step == .copying else {
            let unread = statusJob?.unread?.count ?? 0
            let except = unread > 0 ? ", except \(unread) \(unread == 1 ? "file" : "files")" : readsCard ? "" : " and checked"
            return ImportStep(kind: .copy, title: (readsCard ? "Card read" : "Copied to this \(Device.name)") + except, state: .done)
        }
        return ImportStep(kind: .copy, title: readsCard ? "Reading the card" : "Copying to this \(Device.name)",
                          detail: Self.amount(copiedBytes, of: copyTotal), state: .now, progress: copyProgress)
    }

    private func eraseStep(of job: ImportRecord?) -> ImportStep? {
        let checking = "\(filesChecked) of \(filesToCheck) files checked"
        let checked = Double(filesChecked) / Double(max(filesToCheck, 1))
        if isBusy {
            switch step {
            case .cleaning: return ImportStep(kind: .erase, title: "Checking, then erasing the card", detail: checking, state: .now, progress: checked)
            // It's what's being asked.
            case .choosing: return nil
            default: return eraseMode == .never ? nil : ImportStep(kind: .erase, title: "Erase the card", state: .toCome)
            }
        }
        guard let job else { return nil }
        if job.erasesWhenUploaded {
            if activity == .erasing(job.id) {
                return ImportStep(kind: .erase, title: "Checking, then erasing the card", detail: checking, state: .now, progress: checked)
            }
            if let trouble = trouble(with: job.id), trouble.isErasing {
                let note = Self.eraseTroubleNote(trouble, cardName: job.cardName)
                // Given up on, the title says why.
                return ImportStep(kind: .erase, title: note.hasGivenUp ? "Card not erased" : note.title, detail: note.hasGivenUp ? nil : note.detail,
                                  state: note.hasGivenUp ? .trouble : .waiting)
            }
            return ImportStep(kind: .erase, title: "Erase the card", state: .toCome)
        }
        let kept = job.keptOnCard ?? 0
        switch job.card {
        case .erased:
            return ImportStep(kind: .erase, title: "Card erased",
                              detail: kept > 0 ? "Except \(kept) \(kept == 1 ? "shot" : "shots") that couldn't be confirmed elsewhere" : nil, state: .done)
        case .partlyErased: return ImportStep(kind: .erase, title: "Card only partly erased", state: .trouble)
        case .notErased where job.notErased == .cancelled: return nil
        case .notErased:
            return ImportStep(kind: .erase, title: job.notErased?.explanation ?? "Card not erased",
                              detail: job.notErased == nil && kept > 0 ? "\(kept) \(kept == 1 ? "shot" : "shots") couldn't be confirmed elsewhere" : nil, state: .trouble)
        case .left: return nil
        // The user's own choice, which needs no telling.
        case nil where job.notErased == .cancelled: return nil
        case nil: return job.notErased.map { ImportStep(kind: .erase, title: $0.explanation, state: .trouble) }
        }
    }

    private func uploadStep(of job: ImportRecord?) -> ImportStep? {
        let destination = target(job?.destination ?? self.destination).destination
        guard let job else {
            return importedShots == 0 ? nil : ImportStep(kind: .upload, title: destination.sendTo, state: .toCome)
        }
        guard !job.entries.isEmpty else { return nil }
        if job.isFinished {
            let places = arrival(of: job).places
            return ImportStep(kind: .upload, title: places.map(\.done).formatted(.list(type: .and)),
                              detail: places.compactMap(\.caveat).first, state: .done)
        }
        guard job.hasStaged else { return ImportStep(kind: .upload, title: destination.sent, state: .done) }
        let progress = uploadProgress(of: job)
        let amount = Self.amount(uploadedBytes(of: job), of: job.totalBytes)
        if let note = troubleNote(for: job) {
            return ImportStep(kind: .upload, title: note.hasGivenUp ? destination.sendTo : note.title, detail: amount, state: note.hasGivenUp ? .trouble : .waiting, progress: progress)
        }
        if activity == .uploading(job.id) { return ImportStep(kind: .upload, title: destination.sending, detail: amount, state: .now, progress: progress) }
        if case .uploading(let id) = activity, let first = self.job(id) {
            return ImportStep(kind: .upload, title: destination.sendTo, detail: "After \(first.cardName)", state: .waiting)
        }
        return ImportStep(kind: .upload, title: destination.sendTo, state: .waiting)
    }

    private func photosStep(of job: ImportRecord?) -> ImportStep? {
        func shots(_ count: Int) -> String { "\(count) \(count == 1 ? "shot" : "shots")" }
        guard let job else {
            return shotsForPhotos == 0 ? nil : ImportStep(kind: .photos, title: "Add \(shots(shotsForPhotos)) to Photos", state: .toCome)
        }
        guard let photos = job.photos, target(job.destination).destination.kind != .photos else { return nil }
        if !photos.waiting.isEmpty {
            return job.hasStaged ? ImportStep(kind: .photos, title: "Add \(shots(photos.waiting.count)) to Photos", state: .toCome)
                : ImportStep(kind: .photos, title: "Adding \(shots(photos.waiting.count)) to Photos", state: .now)
        }
        if !photos.failed.isEmpty { return ImportStep(kind: .photos, title: "\(shots(photos.failed.count)) not added to Photos", state: .trouble) }
        return photos.added.isEmpty ? nil : ImportStep(kind: .photos, title: "\(shots(photos.added.count)) added to \(photos.addedTo)", state: .done)
    }

    nonisolated static func amount(_ done: Int64, of total: Int64) -> String {
        "\(done.formatted(.byteCount(style: .file, spellsOutZero: false))) of \(total.formatted(.byteCount(style: .file)))"
    }
}

nonisolated extension UploadReceipt.Place {
    /// What became of the files there, "checked" only where each was read back.
    var done: String { claim == .checked ? "\(destination.sent) and checked" : destination.sent }

    /// What can't be told of them, in a few words.
    var caveat: String? {
        switch claim {
        case .checked: nil
        case .addedToPhotos: "Takeup can't read them back to check"
        case .inCloudFolder(let service): "Sending them on is up to \(service.uploader)"
        case .unchecked: "It can't be read back, so they weren't checked there"
        }
    }
}

private nonisolated extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
