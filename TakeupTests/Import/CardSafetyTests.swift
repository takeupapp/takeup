// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// What `Importer.safety(of:)` says of a card in each state an import can leave it in, set by hand.
@MainActor
struct CardSafetyTests {
    let card = URL(filePath: "/Volumes/SANDCARD", directoryHint: .isDirectory)
    let other = URL(filePath: "/Volumes/OTHERCARD", directoryHint: .isDirectory)

    func importer() -> Importer { Importer(retryDelay: .milliseconds(5), eraseSetting: { .afterUpload }) { _, _ in } }

    func record(readsCard: URL? = nil, erases: URL? = nil, finished: Bool = false) -> ImportRecord {
        var record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        record.readsCard = readsCard
        if let erases {
            record.pendingErase = CardErase(card: erases, mode: .afterUpload, destination: NAS.destination, shots: [], checksCardFiles: true) { _ in .nowhere }
        }
        if finished { record.finished = .now }
        return record
    }

    func choosing(_ importer: Importer, _ step: Importer.Step, card: URL? = nil) {
        importer.choice = Importer.CardChoice(card: card ?? self.card, volume: nil, shots: [], filesToConfirm: [], destination: NAS.destination)
        importer.step = step
    }

    @Test func aCardNothingHasBeenDoneWithIsNotImported() {
        let importer = importer()
        #expect(importer.safety(of: card) == .notImported)
        choosing(importer, .copying, card: other)
        #expect(importer.safety(of: card) == .notImported)
    }

    @Test func aCardBeingCopiedIsBeingRead() {
        let importer = importer()
        choosing(importer, .copying)
        #expect(importer.safety(of: card) == .reading)
        // Even when Takeup was done with it before.
        importer.doneCard = Importer.DoneCard(card: card, name: "SANDCARD", isEjected: false, volume: nil)
        #expect(importer.safety(of: card) == .reading)
    }

    @Test func aCardAskedAboutIsChoosing() {
        let importer = importer()
        choosing(importer, .choosing)
        #expect(importer.safety(of: card) == .choosing)
    }

    @Test func aCardReadFromCanComeOutOnceUploadedAndItsEraseIsGivenUpOn() {
        let importer = importer()
        for (finished, expected) in [(false, CardSafety.neededUntilErased), (true, .eraseStopped)] {
            let job = record(readsCard: card, erases: card, finished: finished)
            importer.jobs = [job]
            importer.troubles[job.id] = UploadTrouble(problem: .needsAttention(""), attempt: 3, hasGivenUp: true, isErasing: finished)
            #expect(importer.safety(of: card) == expected)
        }
    }

    /// Another card of the same name, whose erase was given up on, says nothing of this one.
    @Test func aCardReadFromStaysInWhateverWasGivenUpOnForAnotherOfItsName() {
        let importer = importer()
        let earlier = record(erases: card, finished: true)
        importer.jobs = [record(readsCard: card), earlier]
        importer.troubles[earlier.id] = UploadTrouble(problem: .needsAttention(""), attempt: 3, hasGivenUp: true, isErasing: true)
        #expect(importer.safety(of: card) == .neededUntilUploaded)
    }

    @Test func aCardErasedNowIsErasing() {
        let importer = importer()
        choosing(importer, .cleaning)
        #expect(importer.safety(of: card) == .erasing)
    }

    @Test func aCardFilesAreDeletedFromIsErasing() {
        let importer = importer()
        let job = record(erases: card)
        importer.jobs = [job]
        importer.deleting[job.id] = (card, Flag())
        #expect(importer.safety(of: card) == .erasing)
        #expect(importer.safety(of: other) == .notImported)
    }

    @Test func aCardCheckedBeforeItsEraseAfterUploadIsErasing() {
        let importer = importer()
        let job = record(erases: card, finished: true)
        importer.jobs = [job]
        importer.set(.erasing(job.id))
        #expect(importer.safety(of: card) == .erasing)
        importer.set(.idle)
        #expect(importer.safety(of: card) == .neededUntilErased)
    }

    @Test func aCardUploadedFromIsNeededUntilUploaded() {
        let importer = importer()
        importer.jobs = [record(readsCard: card)]
        #expect(importer.safety(of: card) == .neededUntilUploaded)
        importer.jobs = [record(readsCard: card, finished: true)]
        #expect(importer.safety(of: card) == .notImported)
    }

    @Test func aCardToBeErasedIsNeededUntilErased() {
        let importer = importer()
        importer.jobs = [record(erases: card)]
        #expect(importer.safety(of: card) == .neededUntilErased)
        // Uploading from it comes first, but erasing it is what it waits for last.
        importer.jobs = [record(readsCard: card, erases: card)]
        #expect(importer.safety(of: card) == .neededUntilErased)
        // Not once it's done with, whatever became of it.
        var done = record(erases: card)
        done.card = .notErased
        importer.jobs = [done]
        #expect(importer.safety(of: card) == .notImported)
    }

    @Test(arguments: [true, false]) func aCardDoneWithIsSafeToRemove(isEjected: Bool) {
        let importer = importer()
        importer.doneCard = Importer.DoneCard(card: card, name: "SANDCARD", isEjected: isEjected, volume: nil)
        #expect(importer.safety(of: card) == .safeToRemove(isEjected: isEjected))
        #expect(importer.safety(of: other) == .notImported)
        // A new import of it relies on it again.
        importer.jobs = [record(erases: card)]
        #expect(importer.safety(of: card) == .neededUntilErased)
    }

    @Test func aCardWhoseEraseFailedAfterCopyingIsSafeToRemove() {
        let importer = importer()
        let job = record()
        importer.jobs = [job]
        choosing(importer, .failed("Couldn't erase"))
        #expect(importer.safety(of: card) == .notImported)
        importer.currentJobID = job.id
        #expect(importer.safety(of: card) == .safeToRemove(isEjected: false))
    }

    /// Whatever else is true, a card that's read, deleted from or relied on is never safe to remove.
    @Test func neverSafeWhileAnythingReliesOnIt() {
        let steps: [Importer.Step] = [.copying, .choosing, .cleaning]
        for step in steps {
            for reliance in 0..<3 {
                let importer = importer()
                importer.doneCard = Importer.DoneCard(card: card, name: "SANDCARD", isEjected: true, volume: nil)
                let job = switch reliance {
                case 0: record(readsCard: card)
                case 1: record(erases: card)
                default: record()
                }
                importer.jobs = [job]
                if reliance == 2 { importer.deleting[job.id] = (card, Flag()) }
                #expect(!importer.safety(of: card).isSafeToRemove, "\(reliance)")
                choosing(importer, step)
                importer.currentJobID = job.id
                #expect(!importer.safety(of: card).isSafeToRemove, "\(step) \(reliance)")
            }
        }
    }
}
