// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What an import did with its card, once it's done with it or has copied what it needs from it.
nonisolated struct CardReceipt: Equatable, Sendable {
    let importID: ImportRecord.ID
    let card: URL
    /// `CardErase.volumeID(of:)` the card, to tell it from another put in its place.
    let volume: String?
    let cardName: String
    let shots: Int
    /// Rejected shots set aside in the Rejected bin.
    let rejectsSetAside: Int
    /// Files left on the card as they couldn't be read.
    let unread: [String]
    /// Where the shots go.
    let destination: Destination
    /// Its shots are uploaded straight from the card, rather than copied here first.
    let readsCard: Bool
    /// Kept up to date while the receipt is shown, until it's safe to remove, which nothing undoes:
    /// the card may then leave the reader, and another take its place.
    var safety: CardSafety
    /// What erasing did to the card, once it's done.
    var outcome: ImportRecord.CardOutcome?
    /// Shots erasing left on the card, as they couldn't be confirmed elsewhere.
    var keptOnCard = 0
    /// Where its import's files are, once every one has arrived.
    var arrival: UploadReceipt.Arrival?
    /// The card was pulled out since, so one without a volume ID can't be told from the next there.
    var hasLeftReader = false

    var hasArrived: Bool { arrival != nil }
}

/// Imports whose every file has arrived, newest first, with what can honestly be said of them.
nonisolated struct UploadReceipt: Equatable, Sendable {
    var arrivals: [Arrival]

    struct Arrival: Equatable, Sendable {
        let importID: ImportRecord.ID
        let cardName: String
        let shots: Int
        /// Every destination its files went to, more than one when part of it was sent elsewhere.
        let places: [Place]
        /// Files that couldn't be read off the card, so are only on it.
        var unread = 0

        init(importID: ImportRecord.ID, cardName: String, shots: Int, places: [Place], unread: Int = 0) {
            self.importID = importID
            self.cardName = cardName
            self.shots = shots
            self.places = places
            self.unread = unread
        }

        init(importID: ImportRecord.ID, cardName: String, shots: Int, destination: Destination, claim: Claim, unread: Int = 0) {
            self.init(importID: importID, cardName: cardName, shots: shots, places: [Place(destination: destination, claim: claim)], unread: unread)
        }
    }

    struct Place: Equatable, Sendable {
        let destination: Destination
        let claim: Claim
    }

    /// How sure Takeup is that the files are there.
    enum Claim: Equatable, Sendable {
        /// Each file was read back from the destination and matched.
        case checked
        /// Photos took each shot, which it can't be asked to give back.
        case addedToPhotos
        /// Copied into a folder the service's app uploads from, and checked there; whether that app
        /// has sent it on can't be told.
        case inCloudFolder(CloudService)
        /// It arrived, but the destination can't be read back to check it.
        case unchecked
    }
}

extension Importer {
    /// Shows the import in hand's card as done with, or copied from, until dismissed.
    func issueCardReceipt() {
        guard let choice, let job = currentJob else { return }
        cardReceipt = CardReceipt(
            importID: job.id, card: choice.card, volume: choice.volume, cardName: job.cardName, shots: job.shots,
            rejectsSetAside: job.rejectedShots, unread: job.unread ?? [],
            destination: target(job.destination).destination, readsCard: job.readsCard != nil, safety: safety(of: choice.card),
            outcome: job.card, keptOnCard: job.keptOnCard ?? 0, arrival: job.isFinished ? arrival(of: job) : nil
        )
    }

    func dismissCardReceipt() { cardReceipt = nil }
    func dismissUploadReceipt() { uploadReceipt = nil }

    /// Once nothing relies on the card any more, its import no longer counts it as needed: whatever
    /// called that off left it as it was.
    func refreshCardReceipt() {
        guard let receipt = cardReceipt else { return }
        if let job = job(receipt.importID), job.card != receipt.outcome {
            cardReceipt?.outcome = job.card
            cardReceipt?.keptOnCard = job.keptOnCard ?? 0
        }
        // Erasing after the upload ejects the card only after its import has let go of it.
        if receipt.safety == .safeToRemove(isEjected: false), let doneCard, doneCard.isEjected, doneCard.card.isSameCard(as: receipt.card) {
            cardReceipt?.safety = .safeToRemove(isEjected: true)
        }
        guard !receipt.safety.isSafeToRemove else { return }
        var safety = safety(of: receipt.card)
        if safety == .notImported { safety = .safeToRemove(isEjected: false) }
        if safety != receipt.safety { cardReceipt?.safety = safety }
    }

    /// Where `job`'s files are, each place claimed only as far as it can be known.
    func arrival(of job: ImportRecord) -> UploadReceipt.Arrival {
        // nil is the NAS, where an import with no destination of its own goes.
        var destinations: [Destination?] = []
        for entry in job.entries where !destinations.contains(job.destination(of: entry)) { destinations.append(job.destination(of: entry)) }
        let places = (destinations.isEmpty ? [job.destination] : destinations).map { destination in
            let target = target(destination)
            let destination = target.destination
            let claim: UploadReceipt.Claim = if destination.kind == .photos {
                .addedToPhotos
            } else if let service = destination.cloudService {
                .inCloudFolder(service)
            } else {
                target.store.canReadBack ? .checked : .unchecked
            }
            return UploadReceipt.Place(destination: destination, claim: claim)
        }
        return UploadReceipt.Arrival(importID: job.id, cardName: job.cardName, shots: job.shots, places: places, unread: job.unread?.count ?? 0)
    }

    @discardableResult
    func noteArrived(_ job: ImportRecord) -> UploadReceipt.Arrival {
        let arrival = arrival(of: job)
        uploadReceipt = UploadReceipt(arrivals: [arrival] + (uploadReceipt?.arrivals ?? []).filter { $0.importID != job.id })
        if cardReceipt?.importID == job.id { cardReceipt?.arrival = arrival }
        return arrival
    }
}
