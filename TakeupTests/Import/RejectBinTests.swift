// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Deletes as the app does, but from one card only once it's let go.
nonisolated final class HeldDeletion: Sendable {
    private let card: URL
    let release = Flag()
    private let held = Mutex<Flag?>(nil)
    /// The flag its deletion was given, once it has got that far.
    var gone: Flag? { held.withLock { $0 } }

    init(of card: URL) { self.card = card }

    var delete: Importer.Deleting {
        { verdict, card, volume, gone in
            if card.isSameCard(as: self.card) {
                self.held.withLock { $0 = gone }
                await self.release.waitUntilSet()
            }
            return await CardEraser.delete(verdict, from: card, volume: volume, gone: gone)
        }
    }
}

/// Once a card is erased, a reject can only be recovered by opening an import that has its folder in
/// the Rejected bin.
extension ImporterEraseTests {
    private func canRecover(_ n: Int, from importer: Importer) -> Bool {
        importer.jobs.contains { RejectedBin.folder(of: $0)?.appending(path: "DCIM/100_FUJI/DSCF000\(n).JPG").fileExists == true }
    }

    private func eraseNow(_ importer: Importer) async throws {
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
    }

    /// One import quit while copying left a folder and no record. Another fails, which removes only its own.
    @Test func aRejectSetAsideByAnImportWithNoRecordCanBeRecoveredAfterTheNext() async throws {
        let quit = RejectedBin.root.appending(path: "2026-11-19 14.05 SANDCARD", directoryHint: .isDirectory)
        for n in 2...3 {
            let copy = quit.appending(path: "DCIM/100_FUJI/DSCF000\(n).JPG")
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Bench.bytes(UInt8(n)).write(to: copy)
        }
        func folders() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: RejectedBin.root.path(percentEncoded: false)) }
        let importer = Importer(seesCards: true, retryDelay: .milliseconds(20), copyFile: Self.copyOrFail, eraseSetting: { .afterUpload }) { _, _ in }
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        rejects.set(session.items.filter { $0.stem != "DSCF0001" }, rejected: true)
        // Newest first, so the third is in the bin by the time the second can't be read.
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: shot(2).path(percentEncoded: false)) }
        try allow(0)
        importer.start(ImportPlan(session: session), eraseMode: .now)
        try await until("the import fails") { importer.step != .copying }
        try allow(0o644)
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        try #require(importer.jobs.isEmpty)
        // The first shot and the third, which was in the failed import's own folder.
        #expect(importer.copiedBytes == 2_000_000)
        #expect(try folders() == [quit.lastPathComponent])
        importer.dismiss()

        try await copyCard(importer, .now)
        try await eraseNow(importer)
        #expect(left == [])
        #expect(try folders().count == 2 && folders().contains(quit.lastPathComponent))
        #expect(canRecover(2, from: importer))
        #expect(canRecover(3, from: importer))
    }

    @Test func aRejectCanBeRecoveredAfterItsFirstImportIsGivenUpOn() async throws {
        let importer = importer()
        try await copyCard(importer, .now)
        importer.dismiss()
        importer.remove(try #require(importer.jobs.first?.id))
        try #require(importer.jobs.isEmpty)

        try await copyCard(importer, .now)
        try await eraseNow(importer)
        #expect(left == [])
        #expect(canRecover(3, from: importer))
    }

    @Test func aRejectCanBeRecoveredAfterItsFirstImportLeavesTheHistory() async throws {
        try connectNAS()
        let importer = importer()
        importer.startWorking()
        try await copyCard(importer, .now)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 }
        importer.forget(try #require(importer.history.first))
        try #require(importer.jobs.isEmpty)

        try await copyCard(importer, .now)
        try await eraseNow(importer)
        #expect(left == [])
        #expect(canRecover(3, from: importer))
        await importer.retire()
    }

    /// The later import relied on the first's folder, and only then lost it.
    @Test func aRejectStaysOnACardWaitingToBeErasedIfItsFolderLosesItsImport() async throws {
        try connectNAS()
        let importer = importer()
        importer.startWorking()
        try await copyCard(importer, .afterUpload)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 }
        let first = try #require(importer.history.first)

        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        importer.forget(first)
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(shot(3).fileExists || canRecover(3, from: importer))
        await importer.retire()
    }

    /// The reject has been checked by then, and a big card's check goes on for a long time after.
    @Test func aRejectStaysIfItsFolderLosesItsImportDuringTheCheck() async throws {
        try connectNAS()
        try Bench.bytes(1).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0001.JPG"))
        let library = NASIndex()
        await library.refresh()
        let armed = Flag(), reached = Flag(), release = Flag()
        let store = BusyNAS(base: MountedNAS(root: nas, importFolder: NAS.importFolder), onItem: { _ in
            guard armed.isSet else { return }
            reached.set(true)
            while !release.isSet { usleep(5000) }
        })
        defer { release.set(true) }
        let importer = Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, eraseSetting: { .now }, notify: { _, _ in })
        importer.startWorking()
        try await copyCard(importer, .now, library: library)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 }
        let first = try #require(importer.history.first)

        try await copyCard(importer, .now, library: library)
        try await until("the second upload finishes") { importer.pendingJobs.isEmpty && importer.activity == .idle }
        armed.set(true)
        importer.finish(.eraseNow)
        try await until("the shot on the NAS is looked up") { reached.isSet }
        importer.forget(first)
        release.set(true)
        try await until("erasing ends") { importer.step != .cleaning }
        #expect(left == [3])
        #expect(importer.history.first?.eraseReport?.kept == [KeptShot(shot: "DCIM/100_FUJI/DSCF0003", reason: .copyMissing)])
        await importer.retire()
    }

    @Test func anImportIsNotRemovedWhileFilesAreDeletedAgainstItsRejects() async throws {
        try connectNAS()
        let held = HeldDeletion(of: card)
        defer { held.release.set(true) }
        let importer = Importer(seesCards: true, deleteFiles: held.delete, eraseSetting: { .now }, notify: { _, _ in })
        importer.startWorking()
        try await copyCard(importer, .now)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 }
        let first = try #require(importer.history.first)
        try await copyCard(importer, .now)
        try await until("the second upload finishes") { importer.pendingJobs.isEmpty && importer.activity == .idle }
        // Its own card is being decided on.
        let second = try #require(importer.currentJob)
        #expect(!importer.canForget(second) && importer.canForget(first))

        importer.finish(.eraseNow)
        try await until("files are about to be deleted") { held.gone != nil }
        importer.forget(first)
        importer.forget(second)
        #expect(importer.history.map(\.id) == [second.id, first.id])
        held.release.set(true)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [])
        #expect(canRecover(3, from: importer))
        #expect(importer.canForget(first) && importer.canForget(second))
        await importer.retire()
    }

    /// In two readers, with one name. The second is erased while the first still is after its upload.
    @Test func erasingOneCardLeavesAnothersDeletionProtected() async throws {
        try connectNAS()
        let other = card.deletingLastPathComponent().appending(path: "Reader 2/SANDCARD", directoryHint: .isDirectory)
        let shot7 = other.appending(path: "DCIM/100_FUJI/DSCF0007.JPG")
        try FileManager.default.createDirectory(at: shot7.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Bench.bytes(7).write(to: shot7)
        func plan(_ card: URL) async -> ImportPlan {
            let session = CardSession(library: NASIndex(), rejects: rejects)
            await session.open(card)
            return ImportPlan(session: session)
        }
        let held = HeldDeletion(of: card)
        defer { held.release.set(true) }
        let importer = Importer(seesCards: true, deleteFiles: held.delete, eraseSetting: { .afterUpload }, notify: { _, _ in })
        importer.startWorking()
        try await copyCard(importer, .afterUpload)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 }
        let first = try #require(importer.history.first)
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await until("files are about to be deleted") { held.gone != nil }
        let erasing = try #require(importer.history.first)

        importer.start(await plan(other), eraseMode: .now)
        try await until("the other card is copied") { importer.step != .copying }
        importer.finish(.eraseNow)
        try await until("the other card is erased") { importer.step != .cleaning }
        try #require(importer.step == .idle && !shot7.fileExists)

        // The first's rejects, and the other's copies, which wait for the worker.
        importer.forget(first)
        #expect(importer.history.contains { $0.id == first.id })
        let waiting = try #require(importer.pendingJobs.first)
        importer.remove(waiting.id)
        #expect(importer.pendingJobs.map(\.id) == [waiting.id])
        importer.stopErasing(erasing)
        #expect(importer.erasesWhenUploaded(card))
        importer.start(await plan(card), eraseMode: .now)
        guard case .failed = importer.step else { Issue.record("Expected a refusal, got \(importer.step)"); return }
        importer.dismiss()

        importer.volumeUnmounted(card)
        #expect(held.gone?.isSet == true)
        #expect(importer.erasesWhenUploaded(card))
        held.release.set(true)
        try await until("the first is given up on") { !importer.waitsToErase }
        #expect(importer.jobs.first { $0.id == erasing.id }?.notErased == .cardRemoved)
        #expect(left == [1, 2, 3])
        #expect(importer.canForget(first))
        await importer.retire()
    }

    @Test func onlyFoldersOfImportsThatCanBeReadCount() async throws {
        func add(_ folder: String, cardName: String = "SAND \"é\" CARD", damaged: Bool = false) throws {
            let url = RejectedBin.root.appending(path: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var record = ImportRecord(id: UUID(), started: .now, cardName: cardName, shots: 0, rejectedShots: 1, entries: [])
            record.rejectFolder = folder
            try record.save()
            let file = ImportRecord.folder.appending(path: "\(record.id.uuidString).json")
            if damaged { try Data(contentsOf: file).dropLast().write(to: file) }
        }
        let name = "SAND \"é\" CARD"
        try add("2026-11-19 14.05 \(name)")
        try add("2026-11-19 14.06 \(name)", damaged: true)
        try add("2026-11-19 14.07 OLD \(name)", cardName: "OLD \(name)")
        try FileManager.default.createDirectory(at: RejectedBin.root.appending(path: "2026-11-19 14.08 \(name)"), withIntermediateDirectories: true)
        #expect(RejectedBin.folders(cardName: name).map(\.lastPathComponent) == ["2026-11-19 14.05 \(name)"])
    }

    enum Original: CaseIterable { case there, gone, replaced, expired }

    /// The bin is emptied in the same launch, after what the quit left is looked at.
    @Test(arguments: Original.allCases)
    func aRecoveryCutOffIsClearedAwayOnlyWhileItsRejectIsInTheBin(original: Original) async throws {
        let first = importer()
        try await copyCard(first, .never)
        first.finish(.leave)
        let job = try #require(first.jobs.first)
        var bin = try #require(RejectedBin.folder(of: job))
        let (past, shots) = await PastImport.load(job, bin: bin, recoveries: [], earlierBins: [])
        try await first.recover([try #require(shots.first { past.rejected.contains($0.id) })], from: job, bin: bin)
        let recovery = try #require(first.jobs.first { $0.recoveredFrom == job.id })
        let staged = recovery.stagedURL(of: try #require(recovery.entries.first))
        // As it was before it got its record.
        try recovery.beginStaging()
        recovery.removeRecord()

        let reject = bin.appending(path: "DCIM/100_FUJI/DSCF0003.JPG")
        switch original {
        case .there, .expired:
            var values = URLResourceValues()
            values.creationDate = Calendar.current.date(byAdding: .day, value: original == .there ? 1 - RejectedBin.keepDays : -RejectedBin.keepDays - 1, to: .now)
            try bin.setResourceValues(values)
        case .gone: try FileManager.default.removeItem(at: reject)
        case .replaced: try Bench.bytes(77).write(to: reject, options: .atomic)
        }
        let again = importer()
        again.startWorking()
        RejectedBin.emptyOld()
        #expect(staged.fileExists == (original != .there))
        #expect(recovery.stagingFolder.fileExists == (original != .there))
        #expect(again.unreadableImports == (original == .there ? [] : [recovery.id]))
        let left = original == .there ? reject : staged
        #expect(try Data(contentsOf: left) == Bench.bytes(3))
        if original == .there { #expect(try #require(RejectedBin.expiry(of: bin)) > .now.addingTimeInterval(20 * 86_400)) }
        await again.retire()
    }

    /// As the button puts it together.
    @Test func givingUpOnAnImportSaysItsRejectsGoToo() async throws {
        let importer = importer()
        try await copyCard(importer, .now)
        try await eraseNow(importer)
        let job = try #require(importer.jobs.first)
        try #require(importer.canRemove(job) && canRecover(3, from: importer))
        let removal = ImportRescue.Removal.unfinished(job, losesRejects: RejectedBin.holdsRejects(of: job))
        #expect(removal.message.contains("recover its rejects"))
        // Whatever became of its own card, as a later import may have erased it against this one's rejects.
        var left = job
        (left.card, left.eraseStarted) = (.left, nil)
        #expect(ImportRescue.Removal.unfinished(left, losesRejects: true).message.contains("only copies"))
        #expect(!ImportRescue.Removal.unfinished(left, losesRejects: false).message.contains("only copies"))
    }

    @Test(arguments: [true, false])
    func removingFromTheHistoryAsksFirstOnlyIfRejectsWouldBeLost(rejecting: Bool) async throws {
        try connectNAS()
        let importer = importer()
        importer.startWorking()
        try await copyCard(importer, .now, rejecting: rejecting)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 }
        let rescue = ImportRescue()
        rescue.removeFromHistory(try #require(importer.history.first), with: importer)
        #expect(importer.history.count == (rejecting ? 1 : 0))
        if rejecting {
            let removal = try #require(rescue.removal)
            #expect(removal.message.contains("recover its rejects"))
            rescue.confirm(removal, with: importer)
            #expect(importer.history.isEmpty)
        }
        await importer.retire()
    }
}

extension ImporterEraseTests {
    /// The bin is emptied as a window opens, so a Mac left running can hold a folder past its time.
    @Test func aRejectIsNotErasedAgainstABinFolderAboutToBeEmptied() async throws {
        let first = importer()
        try await copyCard(first, .never)
        first.finish(.leave)
        let job = try #require(first.jobs.first)
        var bin = try #require(RejectedBin.folder(of: job))
        var values = URLResourceValues()
        values.creationDate = Calendar.current.date(byAdding: .day, value: -(RejectedBin.keepDays + 1), to: .now)
        try bin.setResourceValues(values)

        let second = importer()
        try await copyCard(second, .now)
        second.finish(.eraseNow)
        try await until("the card is erased") { second.step == .idle }
        RejectedBin.emptyOld()

        let kept = RejectedBin.folders(cardName: "SANDCARD").contains { $0.appending(path: "DCIM/100_FUJI/DSCF0003.JPG").fileExists }
        #expect(kept || shot(3).fileExists)
    }

    @Test func erasingAgainstAnEarlierBinFolderKeepsItForAsLongAgain() async throws {
        let first = importer()
        try await copyCard(first, .never)
        first.finish(.leave)
        var bin = try #require(first.jobs.first.flatMap(RejectedBin.folder(of:)))
        var values = URLResourceValues()
        values.creationDate = Calendar.current.date(byAdding: .day, value: -(RejectedBin.keepDays - 1), to: .now)
        try bin.setResourceValues(values)

        let second = importer()
        try await copyCard(second, .now)
        second.finish(.eraseNow)
        try await until("the card is erased") { second.step == .idle }
        #expect(left == [])
        #expect(RejectedBin.folders(cardName: "SANDCARD").count == 1)
        let expiry = try #require(RejectedBin.expiry(of: bin))
        #expect(expiry > Date.now.addingTimeInterval(Double(RejectedBin.keepDays - 1) * 86_400))
    }

    /// The card was decided on while the folder still had time, but not the upload.
    @Test func aRejectWhoseBinFolderExpiredWhileWaitingStaysOnTheCard() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        var bin = try #require(first.jobs.first.flatMap(RejectedBin.folder(of:)))
        var values = URLResourceValues()
        values.creationDate = Calendar.current.date(byAdding: .day, value: -(RejectedBin.keepDays + 1), to: .now)
        try bin.setResourceValues(values)

        try connectNAS()
        let second = importer()
        second.startWorking()
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(left == [3])
    }
}
