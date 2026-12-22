// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A few words on how importing goes, for the status bar, the iPhone's line and the menu bar.
nonisolated struct StatusLine: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case plain
        /// Waits for the user.
        case attention
        /// Everything arrived.
        case done
    }

    let text: String
    let symbol: String
    let tone: Tone
    /// How far an upload has got, shown beside the words.
    var percent: Int?
}

/// The whole of how importing goes in a line or two, which opens the status screen: whether the card
/// can come out, and beside or under it how the upload goes.
nonisolated struct StatusSummary: Equatable, Sendable {
    let symbol: String
    let tone: ImportStatus.Tone
    let title: String
    var detail: String?
    var percent: Int?

    var spoken: String { [title, detail, percent.map { "\($0)%" }].compactMap(\.self).joined(separator: ", ") }
}

/// A card Takeup is working on: see `Importer.cardAtWork`.
nonisolated struct CardWork: Equatable {
    static let erasing = "Checking, then erasing it"

    let job: ImportRecord.ID?
    let cardName: String
    let doing: String
    let state: CardState
}

/// Why an import isn't uploading just now, on its row in Imports.
nonisolated struct TroubleNote: Equatable, Sendable {
    let title: String
    let detail: String?
    /// Left until the user tries again, so the row offers that and the other ways out.
    let hasGivenUp: Bool
}

/// What a finished import's row in Imports says.
nonisolated struct ImportSummary: Equatable, Sendable {
    /// e.g. "42 shots on the NAS", or what needs attention.
    let headline: String
    let needsAttention: Bool
    /// What became of the card, its rejects and its shots in Photos, in one sentence.
    let details: String?
    /// The rejects are about to leave the bin.
    let detailsAreUrgent: Bool
}

extension Importer {
    /// The card being copied or erased, which Imports lists with the uploads in progress.
    var cardAtWork: CardWork? {
        switch (step, activity) {
        case (.copying, _):
            return CardWork(job: currentJobID, cardName: cardName, doing: "Copying to this \(Device.name)", state: CardState(.reading, cardName: cardName))
        case (.cleaning, _):
            return CardWork(job: currentJobID, cardName: cardName, doing: CardWork.erasing, state: CardState(.erasing, cardName: cardName))
        case (_, .erasing(let id)):
            let name = job(id)?.cardName ?? "The card"
            return CardWork(job: id, cardName: name, doing: CardWork.erasing, state: CardState(.erasing, cardName: name))
        default:
            return nil
        }
    }

    /// How far `cardAtWork` has got.
    var cardWorkProgress: Double {
        step == .copying ? copyProgress : Double(filesChecked) / Double(max(filesToCheck, 1))
    }

    /// What the status bar says, given the state of the card that's open, if there's anything to say of
    /// it. Nil when there's nothing to say of any import.
    func statusSummary(openCard: CardState?) -> StatusSummary? {
        let upload = uploadStatus
        let work = cardAtWork
        if let upload, upload.tone == .attention {
            return StatusSummary(symbol: upload.symbol, tone: .trouble, title: upload.text, detail: (work?.state ?? openCard)?.title)
        }
        if let card = work?.state ?? openCard, card.tone != .quiet {
            let tone: ImportStatus.Tone = card.tone == .keep ? .keep : .done
            func summary(_ detail: String?, _ progress: Double?) -> StatusSummary {
                StatusSummary(symbol: card.symbol, tone: tone, title: card.title, detail: detail, percent: progress.map { min(99, $0.wholePercent) })
            }
            if let work { return summary(work.doing, cardWorkProgress) }
            // The percentage is of everything on its way, which may be more than this card's.
            let several = upload?.percent != nil && pendingJobs.count > 1 ? ", \(pendingJobs.count) imports" : ""
            return StatusSummary(symbol: card.symbol, tone: tone, title: card.title, detail: upload.map { $0.text + several } ?? card.reason?.capitalizedFirst, percent: upload?.percent)
        }
        guard let upload else { return nil }
        let pending = pendingJobs
        let detail: String? = if upload.tone == .done { nil }
            else if pending.count > 1 { "\(pending.count) imports" }
            else { pending.first.map { "\($0.shots) \($0.shots == 1 ? "shot" : "shots") from \($0.cardName)" } }
        return StatusSummary(symbol: upload.symbol, tone: upload.tone == .done ? .done : .working, title: upload.text, detail: detail, percent: upload.percent)
    }

    /// How uploading goes, or that it all arrived; nil when there's nothing to say.
    var uploadStatus: StatusLine? {
        switch activity {
        case .uploading:
            let sending = uploadingTo?.sending ?? "Uploading"
            return StatusLine(text: sending, symbol: Symbol.upload, tone: .plain, percent: min(99, uploadProgress.wholePercent))
        case .erasing(let id):
            return StatusLine(text: "Erasing \(job(id)?.cardName ?? "a card")", symbol: "sdcard", tone: .plain)
        case .stopped(let problem):
            if let stuck = givenUp.first.flatMap(job) {
                return StatusLine(text: "Stopped \(target(stuck.destination).destination.sending.lowercasedFirst)", symbol: Symbol.trouble, tone: .attention)
            }
            if let erase = eraseTrouble, erase.trouble.hasGivenUp || erase.trouble.problem == problem {
                return Self.eraseStatus(erase.trouble, cardName: erase.job.cardName)
            }
            if problem.needsUser {
                return StatusLine(text: "Having trouble \(nextDestination.sending.lowercasedFirst)", symbol: "arrow.clockwise", tone: .plain)
            }
            return StatusLine(text: problem.title, symbol: problem.symbol, tone: .plain)
        case .idle:
            return uploadReceipt.map { StatusLine(text: $0.shortTitle, symbol: Symbol.done, tone: .done) }
        }
    }

    /// The card whose erase after its upload can't go ahead, one given up on first.
    var eraseTrouble: (job: ImportRecord, trouble: UploadTrouble)? {
        let troubled = history.filter(\.erasesWhenUploaded).compactMap { job in trouble(with: job.id).map { (job: job, trouble: $0) } }
        return troubled.first { $0.trouble.hasGivenUp } ?? troubled.first
    }

    nonisolated static func eraseStatus(_ trouble: UploadTrouble, cardName: String) -> StatusLine {
        if trouble.hasGivenUp {
            return StatusLine(text: "Stopped before erasing \(cardName)", symbol: Symbol.trouble, tone: .attention)
        }
        if case .waiting(let destination) = trouble.problem {
            return StatusLine(text: "Waiting for \(destination.phrase) to erase \(cardName)", symbol: trouble.problem.symbol, tone: .plain)
        }
        return StatusLine(text: "Having trouble erasing \(cardName)", symbol: "arrow.clockwise", tone: .plain)
    }

    /// Why erasing `job`'s card after its upload can't go ahead, as an upload's trouble is told.
    nonisolated static func eraseTroubleNote(_ trouble: UploadTrouble, cardName: String) -> TroubleNote {
        if trouble.hasGivenUp {
            return TroubleNote(title: "Stopped before erasing \(cardName)",
                               detail: "\(trouble.problem.message) Every shot has arrived, and nothing on \(cardName) was deleted.", hasGivenUp: true)
        }
        if case .waiting(let destination) = trouble.problem {
            return TroubleNote(title: "Waiting for \(destination.phrase)", detail: "\(cardName) is erased once it's back, which checks each shot against its copy there.", hasGivenUp: false)
        }
        return TroubleNote(title: "Having trouble. Trying again (\(min(trouble.attempt + 1, trouble.attempts)) of \(trouble.attempts))",
                           detail: trouble.problem.message, hasGivenUp: false)
    }

    /// Why `job` isn't uploading, if it isn't for a reason worth showing.
    func troubleNote(for job: ImportRecord) -> TroubleNote? {
        let destination = target(job.destination).destination
        if let trouble = trouble(with: job.id), trouble.isErasing { return Self.eraseTroubleNote(trouble, cardName: job.cardName) }
        guard let trouble = trouble(with: job.id) else {
            // Left this round, as its destination didn't answer for another import.
            if job.hasStaged, case .stopped(.waiting(let away)) = activity, away == destination {
                return Self.troubleNote(UploadTrouble(problem: .waiting(for: away)), destination: destination, cardName: job.cardName,
                                        arrived: 0, files: 0, readsCard: false)
            }
            return nil
        }
        return Self.troubleNote(trouble, destination: destination, cardName: job.cardName,
                                arrived: job.entries.count { $0.state != .staged }, files: job.entries.count, readsCard: job.readsCard != nil)
    }

    nonisolated static func troubleNote(_ trouble: UploadTrouble, destination: Destination, cardName: String, arrived: Int, files: Int, readsCard: Bool) -> TroubleNote {
        if trouble.hasGivenUp {
            let safe = readsCard ? "Its shots are safe on \(cardName)." : "The copies are safe on this \(Device.name)."
            let progress = arrived == 0 ? "None of its \(files) files have arrived yet." : "\(arrived) of \(files) files have arrived."
            return TroubleNote(title: "Stopped \(destination.sending.lowercasedFirst)", detail: "\(trouble.problem.message) \(safe) \(progress)", hasGivenUp: true)
        }
        if trouble.waitsForCard {
            return TroubleNote(title: "Waiting for \(cardName)", detail: "Put it back in to carry on.", hasGivenUp: false)
        }
        if trouble.problem.needsUser {
            return TroubleNote(title: "Having trouble. Trying again (\(min(trouble.attempt + 1, trouble.attempts)) of \(trouble.attempts))",
                               detail: trouble.problem.message, hasGivenUp: false)
        }
        return TroubleNote(title: "Waiting for \(destination.phrase)", detail: "Carries on by itself when it's back.", hasGivenUp: false)
    }

    /// How far `job`'s upload has got, under its bar.
    func uploadDetail(of job: ImportRecord) -> String {
        let destination = target(job.destination).destination
        if !job.hasStaged { return job.waitsForPhotos ? "Adding to Photos" : destination.sent }
        let sent = uploadedBytes(of: job).formatted(.byteCount(style: .file, spellsOutZero: false))
        let total = job.totalBytes.formatted(.byteCount(style: .file))
        if activity == .uploading(job.id) || troubleNote(for: job) != nil { return "\(sent) of \(total)" }
        return "Waiting its turn, \(total) to send"
    }

    /// Where `job` still needs its card, so its row says whether it can come out.
    func cardState(of job: ImportRecord) -> CardState? {
        guard let card = job.pendingErase?.card ?? (job.isFinished ? nil : job.readsCard) else { return nil }
        let safety = safety(of: card)
        return safety == .notImported ? nil : CardState(safety, cardName: job.cardName)
    }

    /// What the menu bar's window and the iPad's background task say is going on.
    var headline: String {
        if let status = uploadStatus, status.tone != .done { return status.text }
        if step == .copying { return "Copying \(cardName) to this \(Device.name)" }
        if !pendingJobs.isEmpty { return nextDestination.sending }
        if isRemovingTestFiles { return "Removing test files" }
        if hasTestFilesToRemove { return "Test files still to be removed" }
        return uploadReceipt?.shortTitle ?? "Uploads finished"
    }
}

nonisolated extension CopyAhead {
    /// Said only when it stops for want of room: it changes nothing that's asked of the user, and how
    /// far it has got would look like importing.
    static func status(of state: State) -> StatusLine? {
        guard case .outOfRoom = state else { return nil }
        return StatusLine(text: "This \(Device.name) is low on space", symbol: Symbol.trouble, tone: .attention)
    }
}

nonisolated extension ImportRecord {
    /// What its row says once it has finished uploading. `rejectsExpire` is when its rejects leave
    /// the bin, nil once they have or if there were none.
    func summary(rejectsExpire: Date?) -> ImportSummary {
        let shots = "\(self.shots) \(recoveredFrom != nil ? (self.shots == 1 ? "recovered reject" : "recovered rejects") : (self.shots == 1 ? "shot" : "shots")) \(located)"
        if recoveredFrom != nil { return ImportSummary(headline: shots, needsAttention: false, details: nil, detailsAreUrgent: false) }
        var attention: [String] = []
        var details: [String] = []
        if let unreadNote { attention.append(unreadNote) }
        let kept = keptOnCard ?? 0
        switch card {
        case .erased:
            details.append(kept > 0 ? "card erased except \(kept) unconfirmed" : "card erased")
        case .partlyErased:
            let failed = eraseReport?.failed.count ?? 0
            attention.append(eraseReport?.interrupted == true ? "Card only partly erased, as it was removed"
                : failed > 0 ? "Card only partly erased: \(failed) \(failed == 1 ? "file" : "files") couldn't be deleted" : "Card only partly erased")
        case .notErased:
            if notErased == .cancelled || notErased == .sentElsewhere {
                details.append(notErased?.explanation.lowercasedFirst ?? "")
            } else {
                attention.append(notErased?.explanation ?? "Card not erased: \(kept) unconfirmed")
            }
        case .left:
            details.append("card left as is")
        case .unknown:
            attention.append(CardOutcome.unknownNote)
        case nil:
            // Waiting to erase it: the row says so with the card's state.
            if !erasesWhenUploaded, let notErased {
                attention.append(eraseStarted == true ? "Card only partly erased" : notErased.explanation)
            }
        }
        if let photos, destination?.kind != .photos {
            if !photos.failed.isEmpty {
                attention.append("\(photos.failed.count) not added to Photos")
            } else if !photos.added.isEmpty {
                details.append("\(photos.added.count) added to \(photos.addedTo)")
            }
        }
        var urgent = false
        if rejectedShots > 0 {
            let count = "\(rejectedShots) \(rejectedShots == 1 ? "reject" : "rejects")"
            if let rejectsExpire {
                let days = PastImport.days(until: rejectsExpire)
                details.append(days == 0 ? "\(count) deleted today" : "\(count) kept \(days) more \(days == 1 ? "day" : "days")")
                urgent = days <= 7
            } else {
                details.append("\(count) emptied")
            }
        }
        guard attention.isEmpty else {
            let rest = ([shots] + details).formatted(.list(type: .and))
            return ImportSummary(headline: attention.joined(separator: ". "), needsAttention: true, details: "\(rest).", detailsAreUrgent: urgent)
        }
        return ImportSummary(headline: shots, needsAttention: false,
                             details: details.isEmpty ? nil : "\(details.formatted(.list(type: .and)).capitalizedFirst).", detailsAreUrgent: urgent)
    }
}

nonisolated extension ImportRecord.NotErased {
    var explanation: String {
        switch self {
        case .cardRemoved: "Card not erased: it was removed first"
        case .cardClosed: "Card not erased: it was closed first"
        case .interrupted: "Card not erased: Takeup was closed first"
        case .cancelled: "Card left as is"
        case .sentElsewhere: "Card not erased: the import was sent elsewhere"
        case .unknown: "Card not erased"
        }
    }
}

nonisolated extension ImportRecord.CardOutcome {
    /// Of `unknown`, which says nothing of the card that this version can vouch for.
    static let unknownNote = "Card's outcome was saved by a newer Takeup, and may be erased"
}

nonisolated extension Destination {
    /// As a step still to come, e.g. "Upload to the NAS" or "Add to Photos".
    var sendTo: String {
        switch kind {
        case .smb: "Upload to \(phrase)"
        case .folder: "Copy to \(phrase)"
        case .photos: "Add to \(phrase)"
        }
    }
}
