// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Whether a card may come out of the reader, as far as Takeup is concerned with it.
nonisolated enum CardSafety: Equatable, Sendable {
    /// Nothing of it has been imported since it was opened, so its shots may be on it alone.
    case notImported
    /// An import is copying it, or reading it to upload from.
    case reading
    /// Copied, and waiting to hear whether to erase it. Taking it out leaves it as it is.
    case choosing
    /// Its files are being checked against their copies, or deleted.
    case erasing
    /// Its shots are uploaded straight from it, so it has to stay in until they've all arrived.
    case neededUntilUploaded
    /// It's to be erased once its import has arrived. Taking it out leaves it as it is.
    case neededUntilErased
    /// It was to be erased once its import arrived, but that has stopped until the user tries again,
    /// which may be never. Taking it out leaves it as it is.
    case eraseStopped
    /// Takeup is done with it.
    case safeToRemove(isEjected: Bool)

    var isSafeToRemove: Bool {
        if case .safeToRemove = self { true } else { false }
    }
}

extension Importer {
    /// Whether `card` may come out now. Goes by what's in memory alone, so it's never safe while an
    /// import reads it, deletes from it, or still relies on it.
    func safety(of card: URL) -> CardSafety {
        let isCurrent = choice?.card.isSameCard(as: card) == true
        if deleting.values.contains(where: { $0.card.isSameCard(as: card) }) || isCurrent && step == .cleaning {
            return .erasing
        }
        if case .erasing(let id) = activity, job(id)?.pendingErase?.card.isSameCard(as: card) == true { return .erasing }
        if isCurrent, step == .copying { return .reading }
        let toErase = jobs.filter { $0.erasesWhenUploaded && $0.pendingErase?.card.isSameCard(as: card) == true }
        // One read from is needed until it's all uploaded, whatever was given up on for another of its name.
        let isRead = pendingJobs.contains { $0.readsCard?.isSameCard(as: card) == true }
        if !toErase.isEmpty {
            if !toErase.allSatisfy({ hasGivenUp(on: $0.id) && ($0.isFinished || $0.readsCard == nil) }) { return .neededUntilErased }
            if !isRead { return .eraseStopped }
        }
        if isRead { return .neededUntilUploaded }
        if isCurrent, step == .choosing { return .choosing }
        if let doneCard, !doneCard.hasLeftReader, doneCard.card.isSameCard(as: card) { return .safeToRemove(isEjected: doneCard.isEjected) }
        // Copied, and then something went wrong with erasing or ejecting it, which leaves it alone.
        if isCurrent, case .failed = step, currentJobID != nil { return .safeToRemove(isEjected: false) }
        return .notImported
    }
}
