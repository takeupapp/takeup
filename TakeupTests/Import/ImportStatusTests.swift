// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// What the status screen and the status bar say of an import, and that closing one loses nothing.
@MainActor
struct ImportStatusTests {
    let nas = NAS.destination
    let card = URL(filePath: "/Volumes/SANDCARD", directoryHint: .isDirectory)

    func importer() -> Importer { Importer(retryDelay: .milliseconds(5), eraseSetting: { .never }) { _, _ in } }

    func record(_ states: [ImportRecord.State], name: String = "SANDCARD") -> ImportRecord {
        var record = ImportRecord(id: UUID(), started: .now, cardName: name, shots: 27, rejectedShots: 0, entries: [])
        record.entries = states.enumerated().map { index, state in
            ImportRecord.Entry(shot: "S\(index)", folder: "Camera", originalName: "DSC_000\(index).JPG", size: 1_000_000, hash: "x", state: state)
        }
        return record
    }

    func receipt(_ job: ImportRecord, _ safety: CardSafety) -> CardReceipt {
        CardReceipt(importID: job.id, card: card, volume: "A", cardName: job.cardName, safety: safety)
    }

    /// An import whose card is done with, and whose upload is under way.
    func uploading(_ safety: CardSafety = .safeToRemove(isEjected: false)) -> (Importer, ImportRecord) {
        let importer = importer()
        let job = record([.uploaded, .staged])
        importer.jobs = [job]
        importer.cardReceipt = receipt(job, safety)
        importer.showsStatus = true
        importer.set(.uploading(job.id))
        return (importer, job)
    }

    // MARK: Closing it and opening it again

    @Test func closingItKeepsWhatItSaidToOpenAgain() throws {
        let (importer, job) = uploading()
        let before = try #require(importer.importStatus)
        #expect(before.tone == .done)
        #expect(before.title == CardState(.safeToRemove(isEjected: false), cardName: "SANDCARD").title)
        #expect(before.subtitle == "\(nas.sending) carries on without it.")
        importer.hideStatus()
        #expect(!importer.showsStatus)
        #expect(importer.activity == .uploading(job.id))
        importer.openStatus()
        #expect(importer.showsStatus)
        #expect(importer.importStatus == before)
    }

    @Test func itCanBeClosedWhileCopyingAndErasingButNotWhileAsking() {
        let importer = importer()
        for step in [Importer.Step.copying, .cleaning] {
            importer.step = step
            importer.showsStatus = true
            importer.hideStatus()
            #expect(!importer.showsStatus)
            #expect(importer.step == step)
            importer.openStatus()
            #expect(importer.showsStatus)
        }
        importer.hideStatus()
        importer.step = .choosing
        importer.askAboutCard()
        #expect(importer.showsStatus)
        importer.hideStatus()
        #expect(importer.showsStatus)
        #expect(importer.step == .choosing)
    }

    /// Dealing with the card as chosen passes through asking, without anything being asked.
    @Test func itStaysHiddenWhenNothingIsAsked() {
        let importer = importer()
        importer.step = .copying
        importer.showsStatus = true
        importer.hideStatus()
        importer.step = .choosing
        importer.step = .idle
        importer.askAboutCard()
        #expect(!importer.showsStatus)
    }

    /// Another sheet can keep it from showing, and it mustn't then be out of reach.
    @Test func askingForItAgainShowsItAfresh() async throws {
        let (importer, _) = uploading()
        importer.openStatus()
        #expect(!importer.showsStatus)
        try await until("it's shown again") { importer.showsStatus }
    }

    @Test func aFailureBringsItBack() {
        let importer = importer()
        importer.step = .copying
        importer.hideStatus()
        importer.step = .failed("No room")
        #expect(importer.showsStatus)
        #expect(importer.importStatus?.subtitle == "No room")
        importer.hideStatus()
        #expect(importer.step == .idle)
        #expect(!importer.showsStatus)
    }

    @Test func pullingOutACardThatMayComeOutClosesIt() {
        let (importer, _) = uploading()
        importer.cardRemoved(card)
        #expect(!importer.showsStatus)
        // Opened again, it's about the upload, as the card is out.
        importer.openStatus()
        #expect(importer.importStatus?.title == nas.sending)
        #expect(importer.importStatus?.subtitle == "27 shots from SANDCARD")
    }

    /// The Mac unmounts the card in ejecting it, which is still in the reader.
    @Test func ejectingTheCardLeavesItOpen() {
        let (importer, _) = uploading(.safeToRemove(isEjected: true))
        importer.volumeUnmounted(card)
        #expect(importer.showsStatus)
        #expect(importer.importStatus?.title == "SANDCARD is ejected")
        importer.hideStatus()
        #expect(importer.importStatus?.title == nas.sending)
    }

    @Test func closingItOnceEverythingHasArrivedClearsTheStatusBar() {
        let importer = importer()
        var job = record([.uploaded])
        job.finished = .now
        importer.jobs = [job]
        importer.noteArrived(job)
        #expect(importer.statusSummary(openCard: nil)?.tone == .done)
        importer.openStatus()
        #expect(importer.importStatus?.title == "All 27 shots from SANDCARD are \(nas.located)")
        importer.hideStatus()
        #expect(importer.statusSummary(openCard: nil) == nil)
        #expect(!importer.hasStatus)
    }

    // MARK: What it says

    @Test func theCardIsSaidToStayInWhateverTheUploadDoes() {
        for safety in [CardSafety.neededUntilUploaded, .neededUntilErased] {
            let (importer, job) = uploading()
            // Set on the import itself, as the receipt goes by what still relies on the card.
            importer.cardReceipt = nil
            importer.jobs[0].readsCard = safety == .neededUntilUploaded ? card : nil
            if safety == .neededUntilErased {
                importer.jobs[0].pendingErase = CardErase(card: card, mode: .afterUpload, destination: nas, shots: [], checksCardFiles: true) { _ in .nowhere }
            }
            #expect(importer.importStatus?.tone == .keep)
            #expect(importer.importStatus?.title == "Keep SANDCARD in")
            let open = CardState(importer.safety(of: card), cardName: "SANDCARD")
            let summary = importer.statusSummary(openCard: open)
            #expect(summary?.title == "Keep SANDCARD in")
            #expect(summary?.detail == nas.sending)
            #expect(summary?.percent == 50)
            #expect(importer.activity == .uploading(job.id))
        }
    }

    @Test func anUploadGivenUpOnComesBeforeTheCardButStillSaysItCanComeOut() {
        let (importer, job) = uploading()
        importer.troubles[job.id] = UploadTrouble(problem: .needsAttention(nas.fullMessage), attempt: 3, hasGivenUp: true)
        importer.set(.stopped(.needsAttention(nas.fullMessage)))
        let status = importer.importStatus
        #expect(status?.tone == .trouble)
        #expect(status?.card?.tone == .safe)
        #expect(status?.steps.last?.state == .trouble)
        let summary = importer.statusSummary(openCard: status?.card)
        #expect(summary?.tone == .trouble)
        #expect(summary?.detail == status?.card?.title)
    }

    @Test func checkedIsClaimedOnlyWhereFilesWereReadBack() throws {
        nonisolated struct Unreadable: ForwardingNAS {
            let base: MountedNAS
            var canReadBack: Bool { false }
        }
        func upload(to destination: Destination, _ store: any NASStore = MountedNAS(root: URL.testFolder)) throws -> ImportStep {
            let importer = Importer(target: { NAS.Target(destination: $0 ?? destination, key: "test", store: store) }, eraseSetting: { .never }) { _, _ in }
            var job = record([.uploaded])
            job.destination = destination
            job.finished = .now
            importer.jobs = [job]
            importer.noteArrived(job)
            return try #require(importer.importStatus?.steps.last)
        }
        #expect(try upload(to: nas) == ImportStep(kind: .upload, title: "\(nas.sent) and checked", state: .done))
        for step in [try upload(to: Destination(kind: .photos)), try upload(to: nas, Unreadable(base: MountedNAS(root: URL.testFolder)))] {
            #expect(step.title.contains("checked") == false)
            #expect(step.detail != nil)
        }
    }

    /// Until every file has arrived and been checked, nothing says it has.
    @Test func nothingSaysItHasAllArrivedBeforeItHas() {
        let importer = importer()
        var job = record(Array(repeating: .uploaded, count: 999) + [.staged])
        job.photos = nil
        importer.jobs = [job]
        importer.set(.uploading(job.id))
        importer.fileBytes = 1_000_000
        #expect(importer.uploadProgress(of: job) == 1)
        #expect(importer.uploadStatus?.percent == 99)
        #expect(importer.statusSummary(openCard: nil)?.percent == 99)
        #expect(importer.importStatus?.steps.last?.state == .now)
        #expect(0.999.wholePercent == 99)
        #expect(1.0.wholePercent == 100)
    }

    @Test func anotherImportBehindItIsListed() {
        let (importer, job) = uploading()
        let second = record([.staged], name: "CARD2")
        importer.jobs.insert(second, at: 0)
        importer.cardReceipt = receipt(second, .safeToRemove(isEjected: false))
        let status = importer.importStatus
        #expect(status?.title.contains("CARD2") == true)
        #expect(status?.steps.last == ImportStep(kind: .upload, title: nas.sendTo, detail: "After SANDCARD", state: .waiting))
        #expect(status?.others == [ImportStatus.Other(id: job.id, cardName: "SANDCARD", detail: "50%")])
        #expect(importer.statusSummary(openCard: nil)?.detail == "2 imports")
        let open = CardState(.safeToRemove(isEjected: false), cardName: "CARD2")
        #expect(importer.statusSummary(openCard: open)?.detail == "\(nas.sending), 2 imports")
    }

    /// As tapping its row in Imports does.
    @Test func itOpensOnTheImportAskedFor() {
        let (importer, job) = uploading()
        let second = record([.staged], name: "CARD2")
        importer.jobs.insert(second, at: 0)
        importer.cardReceipt = receipt(second, .safeToRemove(isEjected: false))
        importer.hideStatus()
        importer.openStatus(of: job.id)
        #expect(importer.showsStatus)
        #expect(importer.statusJob?.id == job.id)
        #expect(importer.importStatus?.others.map(\.cardName) == ["CARD2"])
        importer.hideStatus()
        importer.openStatus()
        #expect(importer.statusJob?.id == second.id)
    }

    /// A card being sorted that hasn't been imported has nothing to say over the last one's upload.
    @Test func aSecondCardBeingSortedLeavesTheUploadInTheStatusBar() {
        let (importer, _) = uploading()
        let other = URL(filePath: "/Volumes/CARD2", directoryHint: .isDirectory)
        importer.cardOpened(other, volume: "B")
        #expect(!importer.showsStatus)
        let summary = importer.statusSummary(openCard: CardState(importer.safety(of: other), cardName: "CARD2"))
        #expect(summary?.title == nas.sending)
        #expect(summary?.detail == "27 shots from SANDCARD")
        importer.openStatus()
        #expect(importer.importStatus?.title == nas.sending)
    }

    @Test func erasingAfterCopyingComesBeforeTheUpload() {
        let importer = importer()
        importer.eraseMode = .now
        importer.importedShots = 27
        importer.step = .copying
        #expect(importer.importStatus?.steps.map(\.kind) == [.copy, .erase, .upload])
        importer.eraseMode = .afterUpload
        #expect(importer.importStatus?.steps.map(\.kind) == [.copy, .upload, .erase])
        importer.eraseMode = .never
        #expect(importer.importStatus?.steps.map(\.kind) == [.copy, .upload])
        #expect(importer.importStatus?.title == "Keep \(importer.cardName) in")
    }
}
