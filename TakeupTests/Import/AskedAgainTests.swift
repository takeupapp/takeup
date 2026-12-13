// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A card whose import ended before it was decided on, or partway through erasing it.
extension ImporterEraseTests {
    private func openedShots() async -> [[CardFile]] {
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        return session.items.map(\.files)
    }

    @Test func anImportWhoseEraseWasCutShortSaysItsCopiesMayBeTheOnlyOnes() async throws {
        let importer = Importer(seesCards: true, deleteFiles: { verdict, card, volume, gone in
            var first = verdict
            first.erasable = Array(verdict.erasable.prefix(1))
            var deletion = await CardEraser.delete(first, from: card, volume: volume, gone: gone)
            deletion.interrupted = true
            return deletion
        }, eraseSetting: { .now }, notify: { _, _ in })
        try await copyCard(importer, .now, rejecting: false)
        importer.finish(.eraseNow)
        try await until("erasing ends") { importer.step != .cleaning }
        guard case .failed = importer.step else { Issue.record("Expected to be cut short, got \(importer.step)"); return }
        try #require(left.count == 2)
        importer.dismiss()

        func warns() throws -> Bool {
            let job = try #require(importer.jobs.first)
            try #require(importer.canRemove(job))
            return ImportRescue.Removal.unfinished(job, losesRejects: false).message.contains("only copies")
        }
        #expect(try warns())
        var elsewhere = try #require(importer.jobs.first)
        elsewhere.redirect(from: try #require(elsewhere.destination), to: Destination())
        #expect(elsewhere.card != .left)

        importer.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(importer.step == .choosing)
        importer.finish(.leave)
        #expect(try warns())
        #expect(importer.jobs.first?.card == .partlyErased)
        #expect(ImportRecord.all().first?.eraseStarted == true)
    }

    @Test func nothingIsErasedIfItCannotBeSavedThatItWillBe() async throws {
        let importer = importer(setting: { .now })
        try await copyCard(importer, .now)
        let folder = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        importer.finish(.eraseNow)
        try await until("erasing ends") { importer.step != .cleaning }
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(left == [1, 2, 3])
        #expect(importer.jobs.first?.eraseStarted == nil)
        importer.dismiss()

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        importer.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(importer.step == .choosing)
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [])
    }

    private func flagged(_ change: (inout ImportRecord) -> Void = { _ in }) throws {
        var record = try #require(ImportRecord.all().first)
        record.eraseStarted = true
        change(&record)
        try record.save()
    }

    @Test func whatIsSaidOfASecondTryAllowsForTheFirst() {
        let kept = EraseReport(erasedShots: 0, kept: [KeptShot(shot: "A", reason: .copyMissing)], failed: [], interrupted: false)
        #expect(Importer.outcome(of: kept, on: "CARD", startedBefore: true).title == "The rest of CARD wasn't erased")
        #expect(Importer.outcome(of: kept, on: "CARD", startedBefore: false).title == "CARD wasn't erased")
    }

    @Test(arguments: [true, false])
    func aChoiceThatCannotBeSavedSaysNothingWasChangedOnlyIfSo(started: Bool) async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        if started { try flagged() }
        let again = importer()
        again.startWorking()
        try await until("uploads wait") { if case .stopped = again.activity { true } else { false } }
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(again.step == .choosing)
        let folder = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        again.finish(.eraseWhenUploaded)
        guard case .failed(let message) = again.step else { Issue.record("Expected a failure, got \(again.step)"); return }
        #expect(message.contains("Nothing on the card was changed") == !started)
        #expect(left == [1, 2, 3])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        again.dismiss()
        await again.retire()
    }

    /// A crash while deleting after an upload, with the card out at the next launch.
    @Test func aCardCutShortAfterItsUploadIsNotSaidToBeWhole() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        try flagged()
        try FileManager.default.moveItem(at: card, to: card.deletingLastPathComponent().appending(path: "pulled"))
        try connectNAS()
        var said: [String] = []
        let second = Importer(seesCards: true, eraseSetting: { .afterUpload }) { said += [$0, $1] }
        second.startWorking()
        try await until("the card is given up on") { second.history.first?.card != nil }
        #expect(second.history.first?.card == .partlyErased)
        #expect(said.contains("SANDCARD was only partly erased"))
        #expect(!said.contains { $0.contains("everything is still on it") || $0.contains("wasn't erased") })
        await second.retire()
    }

    @Test func aCardCutShortIsStillPartlyErasedWhateverIsChosenNext() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        var sent = try #require(first.jobs.first)
        sent.eraseStarted = true
        sent.redirect(from: try #require(sent.destination), to: Destination())
        #expect(sent.card == .partlyErased && sent.notErased == nil && sent.pendingErase == nil)

        // The rest has changed, so a second try deletes nothing.
        try flagged { $0.pendingErase = nil }
        for n in 1...3 { try Bench.bytes(UInt8(90 + n)).write(to: shot(n)) }
        let again = importer(setting: { .now })
        again.startWorking()
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(again.step == .choosing)
        again.finish(.eraseNow)
        try await until("erasing ends") { again.step != .cleaning }
        #expect(left == [1, 2, 3])
        #expect(again.jobs.first?.card == .partlyErased)
        await again.retire()
    }

    @Test func afterAnUploadNothingIsErasedUntilItIsSavedThatItWillBe() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        try connectNAS()
        let second = importer(seesCards: false)
        second.startWorking()
        try await until("the upload finishes") { !second.history.isEmpty && second.activity == .idle }
        let folder = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        second.cardsRestored()
        try await until("it says why it waits") { if case .stopped(.needsAttention) = second.activity { true } else { false } }
        #expect(left == [1, 2, 3])
        #expect(second.waitsToErase && second.history.first?.eraseStarted == nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        second.retryAll()
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(second.history.first?.card == .erased)
        #expect(ImportRecord.all().first?.eraseStarted == true)
        #expect(left == [])
        await second.retire()
    }

    /// Every file turns out to have changed on the card.
    @Test func anEraseThatDeletesNothingIsNotSaidToHaveStarted() async throws {
        let importer = importer(setting: { .now })
        try await copyCard(importer, .now, rejecting: false)
        for n in 1...3 { try Bench.bytes(UInt8(90 + n)).write(to: shot(n)) }
        importer.finish(.eraseNow)
        try await until("erasing ends") { importer.step == .idle }
        #expect(left == [1, 2, 3])
        let job = try #require(importer.jobs.first)
        #expect(job.card == .notErased && !job.mayHaveErased)
    }

    @Test func aCardWithNothingTheImportCopiedIsNotAskedAbout() async throws {
        let first = importer()
        try await copyCard(first, .now)
        try FileManager.default.moveItem(at: card, to: card.deletingLastPathComponent().appending(path: "pulled"))
        let folder = shot(1).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 4...5 { try Data(repeating: UInt8(n), count: 5000).write(to: shot(n)) }

        let again = importer(setting: { .now })
        again.startWorking()
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        #expect(again.step == .idle)
        await again.retire()
    }

    /// One with no ID at all is, as it may be the same card.
    @Test(arguments: [true, false])
    func aCardWithAnotherVolumeIDIsNotAskedAboutWhateverItHolds(another: Bool) async throws {
        let first = importer()
        try await copyCard(first, .now)
        var record = try #require(ImportRecord.all().first)
        #expect(record.volume == CardErase.volumeID(of: card))
        record.volume = another ? "another card's" : nil
        try record.save()
        let again = importer(setting: { .now })
        again.startWorking()
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        #expect(again.step == (another ? .idle : .choosing))
        await again.retire()
    }

    @Test(arguments: [nil, true] as [Bool?])
    func aCardIsToldFromAnotherOfItsName(eraseStarted started: Bool?) {
        var job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: [])
        let its: [CardErase.Basis] = [.imported(entry: 0)], onNAS: [CardErase.Basis] = [.atDestination("A.JPG")]
        func isIts(_ volume: String?, _ holding: [CardErase.Basis]) -> Bool { Importer.isCard(of: job, volume: volume, holding: holding) }
        job.eraseStarted = started
        for volume in [nil, "a"] {
            job.volume = volume
            #expect(isIts(volume, its))
            #expect(isIts(volume, [.rejected]))
            // All an erase cut short may have left, on a card with no ID too.
            #expect(isIts(volume, onNAS) == (started == true))
            // Emptied, then used for new shots.
            #expect(!isIts(volume, []))
            #expect(!isIts("b", onNAS))
        }
        #expect(!isIts("b", its))
        #expect(isIts(nil, its))
        #expect(!isIts(nil, onNAS))
    }

    /// What was on the NAS before the import is deleted last, so it can be all an erase cut short left.
    @Test(arguments: [true, false])
    func aCardLeftWithOnlyWhatWasOnTheNASIsAskedAboutIfItsEraseHadStarted(started: Bool) async throws {
        try connectNAS()
        try Bench.bytes(1).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0001.JPG"))
        let library = NASIndex()
        await library.refresh()
        let first = importer()
        try await copyCard(first, .now, library: library)
        var record = try #require(ImportRecord.all().first)
        record.eraseStarted = started ? true : nil
        try record.save()
        for n in 2...3 { try FileManager.default.removeItem(at: shot(n)) }

        let again = importer(setting: { .now })
        again.startWorking()
        let shots = await openedShots()
        let file = try #require(shots.first?.first)
        again.offerCardChoice(for: card, shots: shots, nasCopies: [file.url: NASPath.join(NAS.importFolder, "DSCF0001.JPG")])
        #expect(again.step == (started ? .choosing : .idle))
        if started {
            again.finish(.eraseNow)
            try await until("the card is erased") { again.step == .idle }
            #expect(left == [])
        }
        await again.retire()
    }

    /// What's deleted is the same as when first asked, whichever import has the copies.
    @Test func askingAgainCountsRejectsAnEarlierImportSetAside() async throws {
        let first = importer()
        try await copyCard(first, .now)
        first.finish(.leave)
        try await copyCard(first, .now)
        #expect(first.rejectedShots == 1)

        let again = importer(setting: { .now })
        again.startWorking()
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(again.step == .choosing)
        #expect(again.rejectedShots == 1)
        await again.retire()
    }

    @Test func onceUploadedTheCopyHereIsNotSaidToBeTheOnlyOne() async throws {
        try connectNAS()
        let importer = importer(setting: { .now })
        importer.startWorking()
        try await copyCard(importer, .now, rejecting: false)
        try await until("the upload finishes") { importer.pendingJobs.isEmpty }
        try #require(importer.step == .choosing)
        #expect(importer.shotsOnlyHere == 0)
        importer.finish(.leave)
        await importer.retire()
    }

    /// Cameras that number each folder from 1 again, and whose files are all of one size.
    @Test func shotsOfOneNameAndSizeAreBothErasedWhenAskedAgain() async throws {
        let twin = card.appending(path: "DCIM/101_FUJI/DSCF0001.JPG")
        try FileManager.default.createDirectory(at: twin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Bench.bytes(44).write(to: twin)
        let first = importer()
        try await copyCard(first, .now, rejecting: false)

        let again = importer(setting: { .now })
        again.startWorking()
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(again.step == .choosing)
        again.finish(.eraseNow)
        try await until("the card is erased") { again.step == .idle }
        #expect(left == [])
        #expect(!twin.fileExists)
        #expect(again.jobs.first?.eraseReport?.kept == [])
        await again.retire()
    }
}
