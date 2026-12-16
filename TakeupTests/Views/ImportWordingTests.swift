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

    // MARK: The sheet's steps

    @Test func copyingListsOnlyTheStepsTheImportHas() {
        let left = Importer.steps(for: .copying, readsCard: false, eraseMode: .never, destination: nas, isUploaded: false)
        #expect(left == [
            ImportStep(title: "Copying to this \(Device.name)", state: .now),
            ImportStep(title: nas.sendTo, state: .toCome),
        ])
        let erased = Importer.steps(for: .copying, readsCard: false, eraseMode: .afterUpload, destination: nas, isUploaded: false)
        #expect(erased.map(\.title) == ["Copying to this \(Device.name)", nas.sendTo, "Erase the card"])
        #expect(erased.last?.state == .toCome)
        let read = Importer.steps(for: .copying, readsCard: true, eraseMode: .never, destination: Destination(kind: .photos), isUploaded: false)
        #expect(read.map(\.title) == ["Reading the card", "Add to Photos"])
    }

    @Test func erasingNowComesBeforeTheUploadEnds() {
        let steps = Importer.steps(for: .cleaning, readsCard: false, eraseMode: .now, destination: nas, isUploaded: false)
        #expect(steps == [
            ImportStep(title: "Copied to this \(Device.name) and checked", state: .done),
            ImportStep(title: "Checking the card, then erasing it", state: .now),
            ImportStep(title: nas.sending, state: .behind),
        ])
        // What's already done reads first, not under the check still running.
        let uploaded = Importer.steps(for: .cleaning, readsCard: false, eraseMode: .now, destination: nas, isUploaded: true)
        #expect(uploaded == [
            ImportStep(title: "Copied to this \(Device.name) and checked", state: .done),
            ImportStep(title: nas.sent, state: .done),
            ImportStep(title: "Checking the card, then erasing it", state: .now),
        ])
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

    @Test func choosingWaitsWithTheUploadBehind() {
        let steps = Importer.steps(for: .choosing, readsCard: false, eraseMode: .afterUpload, destination: nas, isUploaded: false)
        #expect(steps.map(\.state) == [.done, .behind, .toCome])
        // Only one step at a time has the sheet's bar.
        for step in [Importer.Step.copying, .choosing, .cleaning] {
            for mode in [EraseMode.never, .now, .afterUpload] {
                let steps = Importer.steps(for: step, readsCard: false, eraseMode: mode, destination: nas, isUploaded: false)
                #expect(steps.count { $0.state == .now } <= 1, "\(step) \(mode)")
            }
        }
    }

    // MARK: The status bar

    @Test func theStatusBarCountsTheUploadOnlyWhereImportsDoesnt() {
        let importer = importer()
        let job = record(entries: [.uploaded, .staged])
        importer.jobs = [job]
        #expect(importer.uploadStatus(showsPercent: true) == nil)
        importer.set(.uploading(job.id))
        #expect(importer.uploadStatus(showsPercent: true) == StatusLine(text: "\(nas.sending) 50%", symbol: "arrow.up.circle", tone: .plain))
        #expect(importer.uploadStatus(showsPercent: false)?.text == nas.sending)
        importer.set(.erasing(job.id))
        #expect(importer.uploadStatus(showsPercent: true)?.text == "Erasing SANDCARD")
    }

    @Test func theStatusBarSaysWhetherUploadingWaitsHasTroubleOrHasStopped() {
        let importer = importer()
        let job = record(entries: [.staged])
        importer.jobs = [job]
        importer.set(.stopped(.waiting(for: nas)))
        #expect(importer.uploadStatus(showsPercent: true) == StatusLine(text: "Waiting for \(nas.phrase)", symbol: UploadProblem.waiting(for: nas).symbol, tone: .plain))
        importer.set(.stopped(.needsAttention(nas.fullMessage)))
        #expect(importer.uploadStatus(showsPercent: true)?.text == "Having trouble \(nas.sending.lowercasedFirst)")
        #expect(importer.uploadStatus(showsPercent: true)?.tone == .plain)
        importer.troubles[job.id] = UploadTrouble(problem: .needsAttention(nas.fullMessage), attempt: 3, hasGivenUp: true)
        #expect(importer.uploadStatus(showsPercent: true) == StatusLine(text: "Stopped \(nas.sending.lowercasedFirst)", symbol: "exclamationmark.triangle.fill", tone: .attention))
    }

    @Test func onceEverythingHasArrivedTheStatusBarSaysSo() {
        let importer = importer()
        var job = record(shots: 42)
        job.finished = .now
        importer.noteArrived(job)
        #expect(importer.uploadStatus(showsPercent: true) == StatusLine(text: "All 42 shots \(nas.located)", symbol: "checkmark.circle.fill", tone: .done))
        #expect(importer.headline == "All 42 shots \(nas.located)")
        importer.dismissUploadReceipt()
        #expect(importer.uploadStatus(showsPercent: true) == nil)
        #expect(importer.headline == "Uploads finished")
    }

    @Test func copyingAheadDoesntLookLikeImporting() {
        #expect(CopyAhead.status(of: .copying, progress: 0.45, totalBytes: 10)?.text == "Copying ahead 45%, not imported yet")
        #expect(CopyAhead.status(of: .copying, progress: 0.45, totalBytes: 10, showsPercent: false)?.text == "Copying ahead, not imported yet")
        #expect(CopyAhead.status(of: .done, progress: 1, totalBytes: 10)?.text == "Copied ahead, not imported yet")
        #expect(CopyAhead.status(of: .done, progress: 1, totalBytes: 0) == nil)
        #expect(CopyAhead.status(of: .outOfRoom, progress: 0.5, totalBytes: 10)?.tone == .attention)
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
        #expect(importer.uploadDetail(of: moving).hasPrefix("\(nas.sendingVerb) "))
        #expect(importer.troubleNote(for: stuck)?.hasGivenUp == true)
        #expect(importer.uploadDetail(of: stuck).hasSuffix("sent"))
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
