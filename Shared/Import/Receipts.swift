// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What an import did with its card, once it's done with it or has copied what it needs from it.
nonisolated struct CardReceipt: Equatable, Sendable {
    let importID: ImportRecord.ID
    let card: URL
    let cardName: String
    let shots: Int
    /// Rejected shots set aside in the Rejected bin.
    let rejectsSetAside: Int
    /// Files left on the card as they couldn't be read.
    let unread: Int
    /// Where the shots go.
    let destination: Destination
    /// Kept up to date while the receipt is shown.
    var safety: CardSafety
}

/// Imports whose every file has arrived, newest first, with what can honestly be said of them.
nonisolated struct UploadReceipt: Equatable, Sendable {
    var arrivals: [Arrival]

    struct Arrival: Equatable, Sendable {
        let importID: ImportRecord.ID
        let cardName: String
        let shots: Int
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
            importID: job.id, card: choice.card, cardName: job.cardName, shots: job.shots,
            rejectsSetAside: job.rejectedShots, unread: job.unread?.count ?? 0,
            destination: target(job.destination).destination, safety: safety(of: choice.card)
        )
    }

    func dismissCardReceipt() { cardReceipt = nil }
    func dismissUploadReceipt() { uploadReceipt = nil }

    /// Once nothing relies on the card any more, its import no longer counts it as needed: whatever
    /// called that off left it as it was.
    func refreshCardReceipt() {
        guard let receipt = cardReceipt else { return }
        var safety = safety(of: receipt.card)
        if safety == .notImported { safety = .safeToRemove(isEjected: false) }
        if safety != receipt.safety { cardReceipt?.safety = safety }
    }

    func noteArrived(_ job: ImportRecord) {
        let target = target(job.destination)
        let destination = target.destination
        let claim: UploadReceipt.Claim = if destination.kind == .photos {
            .addedToPhotos
        } else if let service = destination.cloudService {
            .inCloudFolder(service)
        } else {
            target.store.canReadBack ? .checked : .unchecked
        }
        let arrival = UploadReceipt.Arrival(importID: job.id, cardName: job.cardName, shots: job.shots, destination: destination, claim: claim)
        uploadReceipt = UploadReceipt(arrivals: [arrival] + (uploadReceipt?.arrivals ?? []).filter { $0.importID != job.id })
    }
}
