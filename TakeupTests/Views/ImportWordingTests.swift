// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// What the import sheet's steps, the status bar and the rows in Imports say in each state, set by hand.
@MainActor
struct ImportWordingTests {
    let nas = NAS.destination

    func importer() -> Importer { Importer(retryDelay: .milliseconds(5), eraseSetting: { .never }) { _, _ in } }

    func record(entries states: [ImportRecord.State] = [], shots: Int = 3, rejected: Int = 0) -> ImportRecord {
        var record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: shots, rejectedShots: rejected, entries: [])
        record.entries = states.enumerated().map { index, state in
            ImportRecord.Entry(shot: "S\(index)", folder: "Camera", originalName: "DSC_000\(index).JPG", size: 1_000_000, hash: "x", state: state)
        }
        return record
    }

    @Test func importsListsTheCardBeingCopiedOrErased() {
        let importer = importer()
        #expect(importer.cardAtWork == nil)
        importer.step = .cleaning
        let work = importer.cardAtWork
        #expect(work?.doing == CardWork.erasing)
        #expect(work?.state.tone == .keep)
        importer.step = .copying
        #expect(importer.cardAtWork?.state == CardState(.reading, cardName: importer.cardName))
    }

    // MARK: The status bar

    @Test func theStatusBarCountsTheUpload() {
        let importer = importer()
        let job = record(entries: [.uploaded, .staged])
        importer.jobs = [job]
        #expect(importer.uploadStatus == nil)
        importer.set(.uploading(job.id))
        #expect(importer.uploadStatus == StatusLine(text: nas.sending, symbol: Symbol.upload, tone: .plain, percent: 50))
        importer.set(.erasing(job.id))
        #expect(importer.uploadStatus?.text == "Erasing SANDCARD")
    }

    @Test func theStatusBarSaysWhetherUploadingWaitsHasTroubleOrHasStopped() {
        let importer = importer()
        let job = record(entries: [.staged])
        importer.jobs = [job]
        importer.set(.stopped(.waiting(for: nas)))
        #expect(importer.uploadStatus == StatusLine(text: "Waiting for \(nas.phrase)", symbol: UploadProblem.waiting(for: nas).symbol, tone: .plain))
        importer.set(.stopped(.needsAttention(nas.fullMessage)))
        #expect(importer.uploadStatus?.text == "Having trouble \(nas.sending.lowercasedFirst)")
        #expect(importer.uploadStatus?.tone == .plain)
        importer.troubles[job.id] = UploadTrouble(problem: .needsAttention(nas.fullMessage), attempt: 3, hasGivenUp: true)
        #expect(importer.uploadStatus == StatusLine(text: "Stopped \(nas.sending.lowercasedFirst)", symbol: Symbol.trouble, tone: .attention))
    }

    @Test func onceEverythingHasArrivedTheStatusBarSaysSo() {
        let importer = importer()
        var job = record(shots: 42)
        job.finished = .now
        importer.noteArrived(job)
        #expect(importer.uploadStatus == StatusLine(text: "All 42 shots \(nas.located)", symbol: "checkmark.circle.fill", tone: .done))
        #expect(importer.headline == "All 42 shots \(nas.located)")
        importer.uploadReceipt = nil
        #expect(importer.uploadStatus == nil)
        #expect(importer.headline == "Uploads finished")
    }

    @Test func copyingAheadIsSaidOnlyWhenItRunsOutOfRoom() {
        #expect(CopyAhead.status(of: .copying) == nil)
        #expect(CopyAhead.status(of: .done) == nil)
        #expect(CopyAhead.status(of: .outOfRoom)?.tone == .attention)
    }

    // MARK: Imports under way

    @Test func troubleIsSaidCalmlyUntilItsGivenUpOn() {
        let waiting = Importer.troubleNote(UploadTrouble(problem: .waiting(for: nas)), destination: nas, cardName: "SANDCARD", arrived: 0, files: 4, readsCard: false)
        #expect(waiting == TroubleNote(title: "Waiting for \(nas.phrase)", detail: "Carries on by itself when it's back.", hasGivenUp: false))

        let full = UploadProblem.needsAttention(nas.fullMessage)
        let retrying = Importer.troubleNote(UploadTrouble(problem: full, attempt: 1), destination: nas, cardName: "SANDCARD", arrived: 1, files: 4, readsCard: false)
        #expect(retrying == TroubleNote(title: "Having trouble. Trying again (2 of 3)", detail: nas.fullMessage, hasGivenUp: false))

        let stopped = Importer.troubleNote(UploadTrouble(problem: full, attempt: 3, hasGivenUp: true), destination: nas, cardName: "SANDCARD", arrived: 1, files: 4, readsCard: false)
        #expect(stopped.title == "Stopped \(nas.sending.lowercasedFirst)")
        #expect(stopped.detail == "\(nas.fullMessage) The copies are safe on this \(Device.name). 1 of 4 files have arrived.")
        #expect(stopped.hasGivenUp)

        let fromCard = Importer.troubleNote(UploadTrouble(problem: full, attempt: 3, hasGivenUp: true), destination: nas, cardName: "SANDCARD", arrived: 0, files: 4, readsCard: true)
        #expect(fromCard.detail == "\(nas.fullMessage) Its shots are safe on SANDCARD. None of its 4 files have arrived yet.")

        var pulled = UploadTrouble(problem: .waiting(for: nas))
        pulled.waitsForCard = true
        #expect(Importer.troubleNote(pulled, destination: nas, cardName: "SANDCARD", arrived: 0, files: 4, readsCard: true).title == "Waiting for SANDCARD")
    }

    /// One import stopping mustn't make another carrying on look stopped.
    @Test func anotherImportCarryingOnDoesntLookStopped() {
        let importer = importer()
        let stuck = record(entries: [.staged])
        let moving = record(entries: [.uploaded, .staged])
        importer.jobs = [moving, stuck]
        importer.troubles[stuck.id] = UploadTrouble(problem: .needsAttention("No room"), attempt: 3, hasGivenUp: true)
        importer.set(.uploading(moving.id))
        #expect(importer.troubleNote(for: moving) == nil)
        #expect(importer.uploadDetail(of: moving).contains(" of "))
        #expect(importer.troubleNote(for: stuck)?.hasGivenUp == true)
        #expect(importer.uploadDetail(of: stuck).contains(" of "))
    }

    @Test func anImportLeftWhileItsDestinationIsAwayWaitsToo() {
        let importer = importer()
        let first = record(entries: [.staged])
        let second = record(entries: [.staged])
        importer.jobs = [second, first]
        importer.troubles[first.id] = UploadTrouble(problem: .waiting(for: nas))
        importer.set(.stopped(.waiting(for: nas)))
        #expect(importer.troubleNote(for: second)?.title == "Waiting for \(nas.phrase)")
        importer.set(.idle)
        #expect(importer.troubleNote(for: second) == nil)
        #expect(importer.uploadDetail(of: second).hasPrefix("Waiting its turn"))
    }

    // MARK: Finished imports

    @Test func aFinishedImportSaysWhereItsShotsAreThenTheRestInOneLine() {
        var job = record(shots: 42, rejected: 2)
        job.card = .erased
        let summary = job.summary(rejectsExpire: Calendar.current.date(byAdding: .day, value: 28, to: .now))
        #expect(summary.headline == "42 shots \(nas.located)")
        #expect(!summary.needsAttention)
        #expect(summary.details == "Card erased and 2 rejects kept 28 more days.")
        #expect(!summary.detailsAreUrgent)

        job.card = .left
        job.rejectedShots = 0
        #expect(job.summary(rejectsExpire: nil).details == "Card left as is.")
        job.card = nil
        #expect(job.summary(rejectsExpire: nil).details == nil)
    }

    @Test func somethingNeedingAttentionLeadsTheRow() {
        var job = record(shots: 42, rejected: 1)
        job.unread = ["DSC_0001.JPG", "DSC_0002.JPG"]
        job.card = .left
        let summary = job.summary(rejectsExpire: Calendar.current.date(byAdding: .day, value: 3, to: .now))
        #expect(summary.headline == "2 files are still only on the card, as they couldn't be read")
        #expect(summary.needsAttention)
        #expect(summary.details == "42 shots \(nas.located), card left as is, and 1 reject kept 3 more days.")
        #expect(summary.detailsAreUrgent)

        var removed = record(shots: 1)
        removed.card = .notErased
        removed.notErased = .cardRemoved
        #expect(removed.summary(rejectsExpire: nil).headline == "Card not erased: it was removed first")
        removed.notErased = .cancelled
        #expect(!removed.summary(rejectsExpire: nil).needsAttention)
    }

    @Test func aCardWaitingToBeErasedSaysSoOnItsRow() {
        let importer = importer()
        let card = URL(filePath: "/Volumes/SANDCARD", directoryHint: .isDirectory)
        var job = record(shots: 2)
        job.pendingErase = CardErase(card: card, mode: .afterUpload, destination: nas, shots: [], checksCardFiles: true) { _ in .nowhere }
        job.finished = .now
        importer.jobs = [job]
        #expect(importer.cardState(of: job)?.sentence == "Keep SANDCARD in until it's erased")
        #expect(job.summary(rejectsExpire: nil).details == nil)
        let other = record()
        #expect(importer.cardState(of: other) == nil)
    }

    @Test func anArrivalClaimsOnlyWhatItCan() {
        let arrival = UploadReceipt.Arrival(importID: UUID(), cardName: "SANDCARD", shots: 1, destination: Destination(kind: .photos), claim: .addedToPhotos)
        let receipt = UploadReceipt(arrivals: [arrival])
        #expect(receipt.title == "1 shot from SANDCARD is in Photos")
        #expect(receipt.shortTitle == "1 shot in Photos")
        #expect(receipt.detail.contains("can't read them back"))
        let checked = UploadReceipt.Arrival(importID: UUID(), cardName: "OTHER", shots: 5, destination: nas, claim: .checked)
        let both = UploadReceipt(arrivals: [checked, arrival])
        #expect(both.title == "Shots from 2 cards have arrived")
        #expect(both.shortTitle == "2 imports arrived")
    }
}
