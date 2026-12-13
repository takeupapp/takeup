// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension Importer {
    // MARK: Sending elsewhere

    struct CannotRedirect: LocalizedError {
        var errorDescription: String? { "This import can't be sent there anymore." }
    }

    /// The destination in use, when `job` is headed elsewhere and has files that aren't there yet. Not
    /// Photos, as what goes there was chosen when the import was copied.
    func alternative(for job: ImportRecord) -> Destination? {
        guard !SampleShots.isOn, !isRetired, job.hasStaged, job.id != currentJobID,
              destinationInUse.isConfigured, destinationInUse.kind != .photos, let destination = job.destination,
              target(destination).key != target(destinationInUse).key
        else { return nil }
        return destinationInUse
    }

    /// Sends the files of `id` that haven't arrived yet to `new`, the destination in use, instead. A
    /// file being uploaded now finishes where it was going, and counts as there. The card is then left
    /// as it is.
    func redirect(_ id: ImportRecord.ID, to new: Destination) async throws {
        if let place = new.folder, new.kind == .folder, let refusal = await Self.refusal(for: place, cards: cards) { throw refusal }
        guard place == SampleShots.place, let index = jobIndex(id),
              alternative(for: jobs[index]) == new, target(nil).destination == new, let old = jobs[index].destination
        else { throw CannotRedirect() }
        var record = jobs[index]
        record.redirect(from: old, to: new)
        // Only once it's saved, or a launch would find it headed for the old place, erase and all.
        try record.save()
        jobs[index] = record
        unsaved.remove(id)
        troubled[id] = nil
        Self.note("Import from \(record.cardName) (\(id)): \(record.stagedCount) files now go to \(target(new).key) instead of \(target(old).key), where \(record.entries.filter { $0.sentTo != nil }.count) have gone\(record.notErased == .sentElsewhere ? "; its card won't be erased" : "")")
        retryAll()
    }

    /// Every card that's open, being imported or waiting to be erased.
    var cards: [URL] {
        [openCard(), choice?.card].compactMap(\.self) + jobs.filter(\.erasesWhenUploaded).compactMap { $0.pendingErase?.card }
    }

    /// Why nothing may be sent to `place`, as when it has come to be on a card since it was chosen.
    @concurrent
    static func refusal(for place: FolderPlace, cards: [URL]) async -> FolderPlace.Refusal? {
        guard let folder = FolderAccess.open(place) else { return nil }
        return ([nil] + cards).lazy.compactMap { FolderPlace.refusal(for: folder, card: $0) }.first
    }

    // MARK: Copies of failed imports

    func refreshKeptCopies() async {
        let place = place
        let found = await copyAhead.kept()
        guard place == SampleShots.place else { return }
        if found != keptCopies { keptCopies = found }
    }

    func canRemove(_ kept: KeptCopies) -> Bool { export?.kept != kept.id && !isRetired && place == SampleShots.place }

    func remove(_ kept: KeptCopies) async {
        guard canRemove(kept) else { return }
        _ = await copyAhead.remove(kept)
        await refreshKeptCopies()
    }
}
