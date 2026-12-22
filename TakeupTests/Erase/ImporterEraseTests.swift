// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// The importer itself, from a card to an erased one, in the test run's sandbox.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)), .restoringDefaults(EraseMode.key))
struct ImporterEraseTests {
    let card: URL
    let nas: URL
    let rejects: RejectMemory

    init() throws {
        // Never against this device's own imports.
        let sandbox = try #require(Sandbox.root)
        try #require(!Sandbox.isTestMode)
        nas = sandbox.appending(path: "NAS", directoryHint: .isDirectory)
        for folder in [nas, ImportRecord.folder, ImportRecord.staging, RejectedBin.root] where folder.fileExists {
            try FileManager.default.removeItem(at: folder)
        }
        let base = URL.testFolder.appending(path: "importer-\(UUID().uuidString)", directoryHint: .isDirectory)
        card = base.appending(path: "SANDCARD", directoryHint: .isDirectory)
        rejects = RejectMemory(fileURL: base.appending(path: "rejects.json"))
        try FileManager.default.createDirectory(at: card.appending(path: "DCIM/100_FUJI"), withIntermediateDirectories: true)
        for n in 1...3 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        try Data([1]).write(to: card.appending(path: "DCIM/100_FUJI/DSCF0001.CTG"))
    }

    func shot(_ n: Int) -> URL { card.appending(path: "DCIM/100_FUJI/DSCF000\(n).JPG") }
    var left: [Int] { (1...3).filter { shot($0).fileExists } }

    func connectNAS() throws {
        try FileManager.default.createDirectory(at: nas.appending(path: NAS.importFolder), withIntermediateDirectories: true)
    }

    final class Said { var titles: [String] = [] }

    func importer(_ said: Said = Said(), setting: @escaping () -> EraseMode = { .afterUpload }) -> Importer {
        Importer(retryDelay: .milliseconds(20), eraseSetting: setting) { title, _ in said.titles.append(title) }
    }

    /// The app opened again with the card still in: it asks about the card once more, and is told to
    /// erase it once uploaded.
    func relaunched() async throws -> Importer {
        let again = importer()
        again.startWorking()
        again.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(again.step == .choosing)
        again.finish(.eraseWhenUploaded)
        return again
    }

    /// Fails the import at a file that can't be read, as a full disk would, rather than going on without it.
    @concurrent
    static func copyOrFail(_ source: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        do {
            return try await Importer.copyFile(source, to: destination, progress: progress)
        } catch is FileTransfer.Unreadable {
            throw POSIXError(.ENOSPC)
        }
    }

    /// Imports the card up to where its fate is asked, with the last shot rejected.
    func copyCard(_ importer: Importer, _ mode: EraseMode, rejecting: Bool = true, library: NASIndex = NASIndex(), to destination: Destination? = nil) async throws {
        let session = if let destination {
            CardSession(library: library, rejects: rejects, target: { NAS.target(for: destination) })
        } else {
            CardSession(library: library, rejects: rejects)
        }
        await session.open(card)
        if rejecting { rejects.set(session.items.filter { $0.stem == "DSCF0003" }, rejected: true) }
        importer.start(ImportPlan(session: session, target: NAS.target(for: destination)), eraseMode: mode)
        try await until("the card is copied") { importer.step != .copying }
        #expect(importer.step == .choosing)
    }

    @Test func offErasesNothingWhateverIsAsked() async throws {
        let importer = importer()
        try await copyCard(importer, .never)
        importer.finish(.eraseNow)
        importer.finish(.eraseWhenUploaded)
        #expect(importer.step == .choosing)
        importer.finish(.leave)
        #expect(importer.step == .idle)
        #expect(importer.jobs.first?.card == .left)
        #expect(left == [1, 2, 3])
    }

    /// Import is the go-ahead for the erase chosen in its plan.
    @Test(arguments: [EraseMode.now, .afterUpload]) func importingErasesAsChosenWithoutAsking(mode: EraseMode) async throws {
        let importer = importer(setting: { mode })
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        importer.start(ImportPlan(session: session), eraseMode: mode, asks: false)
        try await until("the card is dealt with") { importer.step == .idle }
        if mode == .now {
            #expect(importer.jobs.first?.card == .erased)
            #expect(left == [])
        } else {
            #expect(importer.waitsToErase)
            #expect(left == [1, 2, 3])
        }
    }

    final class Ejected {
        var cards: [URL] = []
        var fails = false
    }

    /// Ejecting a card is only noted, as a test card is a folder.
    func importer(ejected: Ejected, ejects: Bool = true, said: Said = Said(), setting: @escaping () -> EraseMode = { .afterUpload }) -> Importer {
        Importer(retryDelay: .milliseconds(20), eraseSetting: setting, notify: { title, _ in said.titles.append(title) }, ejectsCard: { ejects }) { card in
            if ejected.fails { throw CocoaError(.fileWriteNoPermission) }
            ejected.cards.append(card)
            return true
        }
    }

    func importing(_ importer: Importer, _ mode: EraseMode) async {
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        importer.start(ImportPlan(session: session), eraseMode: mode, asks: false)
    }

    @Test(arguments: [true, false]) func leavingTheCardIsDoneOnceItIsCopiedWithoutAsking(ejects: Bool) async throws {
        let ejected = Ejected()
        let importer = importer(ejected: ejected, ejects: ejects, setting: { .never })
        await importing(importer, .never)
        try await until("the card is done with") { importer.step == .idle }
        #expect(importer.jobs.first?.card == .left)
        #expect(left == [1, 2, 3])
        #expect(ejected.cards == (ejects ? [card] : []))
        #expect(importer.doneCard?.card == card)
        #expect(importer.doneCard?.isEjected == ejects)
    }

    @Test func aCardThatCannotBeEjectedSaysSo() async throws {
        let ejected = Ejected()
        ejected.fails = true
        let importer = importer(ejected: ejected, setting: { .never })
        await importing(importer, .never)
        try await until("the card is done with") { importer.step != .copying }
        guard case .failed(let message) = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(message.contains("SANDCARD couldn't be ejected"))
        #expect(importer.jobs.first?.card == .left)
        #expect(importer.doneCard == nil)
    }

    @Test func erasingNowEjectsTheCard() async throws {
        let ejected = Ejected()
        let importer = importer(ejected: ejected, setting: { .now })
        await importing(importer, .now)
        try await until("the card is erased") { importer.step == .idle }
        #expect(importer.jobs.first?.card == .erased)
        #expect(ejected.cards == [card])
        #expect(importer.doneCard?.isEjected == true)
    }

    /// What's left is shown instead, as it may have to be imported again.
    @Test func erasingNowLeavesInACardWithShotsStillOnIt() async throws {
        try connectNAS()
        // Passes for the first shot by its sample, so it's left on the card as not the same.
        try Bench.bytes(1, differingBetweenSamples: true).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0001.JPG"))
        let library = NASIndex()
        await library.refresh()
        let ejected = Ejected()
        let importer = importer(ejected: ejected, setting: { .now })
        let session = CardSession(library: library, rejects: rejects)
        await session.open(card)
        let plan = ImportPlan(session: session)
        try #require(!plan.filesToConfirm.isEmpty)
        importer.start(plan, eraseMode: .now, asks: false)
        try await until("the card is erased") { importer.step == .idle }
        #expect(importer.jobs.first?.eraseReport?.kept.map(\.reason) == [.copyDiffers])
        #expect(left == [1])
        #expect(ejected.cards.isEmpty)
        #expect(importer.doneCard?.isEjected == false)
    }

    @Test(arguments: [true, false]) func erasingOnceUploadedEjectsTheCardIfNothingIsLeftOnIt(ejects: Bool) async throws {
        try connectNAS()
        let ejected = Ejected()
        let importer = importer(ejected: ejected, ejects: ejects)
        await importing(importer, .afterUpload)
        try await until("the card is copied") { importer.step == .idle }
        #expect(ejected.cards.isEmpty)
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card == .erased }
        #expect(left == [])
        #expect(ejected.cards == (ejects ? [card] : []))
        #expect(importer.doneCard?.isEjected == ejects)
        // Shown as it is now only while it's still in.
        #expect((importer.erasedCard != nil) == !ejects)
        await importer.retire()
    }

    /// A reject that's off the card has nothing left to be remembered for; one left on it would be
    /// offered as a keeper next time otherwise.
    @Test(arguments: [true, false]) func aRejectIsRememberedOnlyWhileItIsOnTheCard(erases: Bool) async throws {
        let importer = importer(setting: { .now })
        importer.onRejectsErased = { [rejects] in rejects.forget($0) }
        try await copyCard(importer, .now)
        #expect(rejects.keys.count == 1)
        importer.finish(erases ? .eraseNow : .leave)
        try await until("the card is dealt with") { importer.step == .idle }
        #expect(left == (erases ? [] : [1, 2, 3]))
        #expect(rejects.keys.count == (erases ? 0 : 1))
        #expect(RejectMemory(fileURL: card.deletingLastPathComponent().appending(path: "rejects.json")).keys == rejects.keys)
    }

    /// The camera's own file beside the shots, which is on the card still once it's erased.
    @Test func anErasedCardsOtherFilesAreToldOf() async throws {
        let importer = importer(setting: { .now })
        try await copyCard(importer, .now)
        #expect(importer.currentJob?.otherFiles?.kinds == ["CTG": 1])
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(importer.importStatus?.steps.contains(ImportStep(kind: .erase, title: "Card erased", detail: "1 other file is still on it", state: .done)) == true)
    }

    @Test func nowErasesShotsCopiedHereBeforeAnyUpload() async throws {
        let importer = importer()
        try await copyCard(importer, .now)
        #expect(importer.shotsOnCard == 3)
        #expect(importer.shotsOnlyHere == 2)
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [])
        #expect(card.appending(path: "DCIM/100_FUJI/DSCF0001.CTG").fileExists)
        let job = try #require(importer.jobs.first)
        #expect(job.card == .erased)
        #expect(job.eraseReport?.erasedShots == 3)
        #expect(job.entries.allSatisfy { job.stagedURL(of: $0).fileExists })
    }

    /// With nothing left to upload, nothing else would say there's work under way.
    @Test func erasingNowIsWorkUnderWay() async throws {
        try connectNAS()
        for n in 1...3 { try Bench.bytes(UInt8(n)).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF000\(n).JPG")) }
        let library = NASIndex()
        await library.refresh()
        let importer = importer()
        try await copyCard(importer, .now, rejecting: false, library: library)
        #expect(importer.jobs.first?.hasStaged == false)
        #expect(!importer.hasUnsentWork)
        #expect(!importer.isKeepingAwake)

        importer.finish(.eraseNow)
        #expect(importer.step == .cleaning)
        #expect(importer.hasUnsentWork)
        #expect(importer.hasWorkLeft)
        #expect(importer.isKeepingAwake)

        try await until("the card is erased") { importer.step == .idle }
        try await until("the Mac may sleep") { !importer.isKeepingAwake }
        #expect(!importer.hasUnsentWork)
        #expect(left == [])
    }

    @Test func nowReportsFilesItCouldNotDelete() async throws {
        let importer = importer()
        try await copyCard(importer, .now)
        let folder = shot(1).deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        importer.finish(.eraseNow)
        try await until("erasing ends") { importer.step != .cleaning }
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(importer.jobs.first?.card == .partlyErased)
        #expect(importer.jobs.first?.eraseReport?.failed.count == 3)
        #expect(left == [1, 2, 3])
    }

    /// Quitting mid-upload calls the erase off: the second importer is the app opened again, which
    /// asks about the card once it's open.
    @Test func afterUploadErasesNothingUntilEverythingIsOnTheNAS() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        #expect(first.step == .idle)
        #expect(first.waitsToErase)
        #expect(left == [1, 2, 3])

        let second = importer()
        second.startWorking()
        try await until("the upload finds no NAS") { if case .stopped = second.activity { true } else { false } }
        #expect(!second.waitsToErase)
        #expect(second.jobs.first?.card == nil && second.jobs.first?.notErased == .interrupted)
        #expect(left == [1, 2, 3])

        try connectNAS()
        second.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(second.step == .choosing)
        second.finish(.eraseWhenUploaded)
        #expect(second.jobs.first?.notErased == nil)
        second.nudge()
        try await until("the card is erased") { second.history.first?.card != nil }
        let job = try #require(second.history.first)
        #expect(job.card == .erased)
        #expect(job.entries.allSatisfy { $0.state == .uploaded && $0.checkedWhole == true })
        #expect(left == [])
        #expect(card.appending(path: "DCIM/100_FUJI/DSCF0001.CTG").fileExists)
        #expect(second.erasedCard?.card.isSameCard(as: card) == true)
        // What makes a mistake recoverable is still here: staged copies and the reject.
        #expect(job.entries.allSatisfy { job.stagedURL(of: $0).fileExists })
        #expect(RejectedBin.folder(of: job)?.appending(path: "DCIM/100_FUJI/DSCF0003.JPG").fileExists == true)
        #expect(ImportRecord.all().first?.pendingErase == nil)
    }

    /// Changes the first byte of `url` in place, putting its date back if `keepingDate`, so that only
    /// reading it whole tells it from the file that was copied.
    func change(_ url: URL, keepingDate: Bool) throws {
        var info = stat()
        try #require(stat(url.path(percentEncoded: false), &info) == 0)
        let handle = try FileHandle(forUpdating: url)
        let first = try #require(try handle.read(upToCount: 1))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data([first[0] ^ 0xFF]))
        try handle.close()
        if keepingDate {
            // To the nanosecond, as FileStamp compares it.
            let times = [info.st_atimespec, info.st_mtimespec]
            try #require(utimensat(AT_FDCWD, url.path(percentEncoded: false), times, 0) == 0)
        }
    }

    /// Even on the Mac, which sees every unmount and so knows the card stayed in the reader: a file
    /// that looks just as it did when copied is read again all the same.
    @Test func afterUploadReadsACardThatStayedInAgain() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try change(shot(1), keepingDate: true)
        try change(shot(2), keepingDate: false)

        try connectNAS()
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(left == [1, 2])
        #expect(importer.history.first?.eraseReport?.kept.map(\.reason) == [.changedOnCard, .changedOnCard])
    }

    /// Nothing is seen of the card while Takeup isn't running.
    @Test func afterUploadReadsTheWholeCardAgainOnceOpenedAgain() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        try change(shot(1), keepingDate: true)

        try connectNAS()
        let second = importer()
        second.startWorking()
        second.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(second.step == .choosing)
        second.finish(.eraseWhenUploaded)
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(second.history.first?.eraseReport?.kept.map(\.reason) == [.changedOnCard])
        #expect(left == [1])
    }

    @Test func aCardRemovedBeforeTheUploadIsNotErasedUnlessChosenAgain() async throws {
        let said = Said()
        let importer = importer(said)
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        #expect(importer.saysIfRemoved(card) == "It was removed before Takeup could erase it, so everything is still on it. Put it back in to choose again.")
        #expect(importer.cardRemoved(card))
        #expect(importer.saysIfRemoved(card) == nil)
        #expect(importer.jobs.first?.card == nil)
        #expect(importer.jobs.first?.notErased == .cardRemoved)
        #expect(said.titles == ["SANDCARD wasn't erased"])

        try connectNAS()
        importer.startWorking()
        try await until("the upload finishes") { !importer.history.isEmpty && importer.activity == .idle }
        #expect(importer.history.first?.notErased == .cardRemoved)
        #expect(left == [1, 2, 3])

        importer.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        try #require(importer.step == .choosing)
        importer.finish(.eraseWhenUploaded)
        try await until("the card is erased") { importer.history.first?.card == .erased }
        #expect(importer.history.first?.notErased == nil)
        #expect(left == [])
    }

    @Test func aCardGoneOnceUploadedIsSaidNotToBeErased() async throws {
        let said = Said()
        let importer = importer(said)
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        let away = card.deletingLastPathComponent().appending(path: "pulled")
        try FileManager.default.moveItem(at: card, to: away)

        try connectNAS()
        importer.startWorking()
        try await until("the card is given up on") { importer.history.first?.notErased != nil }
        #expect(importer.history.first?.notErased == .cardRemoved)
        #expect(said.titles.contains("SANDCARD wasn't erased"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: away.appending(path: "DCIM/100_FUJI").path(percentEncoded: false)).count == 4)
    }

    @Test func aVolumeUnmountedAndMountedAgainCountsAsRemoved() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        importer.volumeUnmounted(card.deletingLastPathComponent().appending(path: "SANDCARD 2"))
        #expect(importer.waitsToErase)
        importer.volumeUnmounted(card)
        #expect(importer.jobs.first?.notErased == .cardRemoved)
    }

    @Test func turningErasingOffCallsOffACardWaiting() async throws {
        var mode = EraseMode.afterUpload
        let importer = importer(setting: { mode })
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        mode = .never
        try connectNAS()
        importer.startWorking()
        try await until("erasing is called off") { importer.history.first?.card != nil }
        #expect(importer.history.first?.notErased == .cancelled)
        #expect(left == [1, 2, 3])
    }

    @Test func aCardChangedSinceKeepsWhatIsNew() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        try Bench.bytes(99).write(to: shot(1))
        let new = card.appending(path: "DCIM/100_FUJI/DSCF0009.JPG")
        try Bench.bytes(9).write(to: new)

        try connectNAS()
        first.startWorking()
        try await until("the card is erased") { first.history.first?.card != nil }
        #expect(left == [1])
        #expect(new.fileExists)
        #expect(first.history.first?.eraseReport?.kept == [KeptShot(shot: "DCIM/100_FUJI/DSCF0001", reason: .changedOnCard)])
    }

    /// The NAS has a file that passes for the first shot by name, size and sample.
    @Test func aShotOnlySampledAsOnTheNASStaysOnTheCard() async throws {
        try connectNAS()
        try Bench.bytes(1, differingBetweenSamples: true).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0001.JPG"))
        try Bench.bytes(2).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0002.JPG"))
        let library = NASIndex()
        await library.refresh()
        let importer = importer()
        try await copyCard(importer, .now, library: library)
        #expect(importer.shotsStaying == 0)
        #expect(importer.currentJob?.entries.isEmpty == true)
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [1])
        #expect(importer.jobs.first?.eraseReport?.kept.map(\.reason) == [.copyDiffers])
    }

    /// A name taken by a file that only samples the same: counting it as this one's upload would
    /// leave no whole copy once the card's and this device's are gone.
    @Test func anUploadIsNeverTakenAsDoneOnASampledMatch() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload, rejecting: false)
        first.finish(.eraseWhenUploaded)
        try connectNAS()
        let entry = try #require(first.jobs.first?.entries.first { $0.originalName == "DSCF0001.JPG" })
        let taken = nas.appending(path: entry.stagedPath)
        try FileManager.default.createDirectory(at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Bench.bytes(1, differingBetweenSamples: true).write(to: taken)

        first.startWorking()
        try await until("the card is erased") { first.history.first?.card != nil }
        let sent = try #require(first.history.first?.entries.first { $0.originalName == "DSCF0001.JPG" })
        #expect(sent.nasName == "DSCF0001_1.JPG")
        #expect(try FileTransfer.hash(of: nas.appending(path: try #require(sent.nasPath))) == entry.hash)
        #expect(left == [])
    }

    /// A shot half sent before a quit, whose other name was then taken by something else.
    @Test func aNameTakenDuringAnInterruptionIsNotTakenForTheUpload() async throws {
        let hif = card.appending(path: "DCIM/100_FUJI/DSCF0001.HIF")
        try Bench.bytes(50).write(to: hif)
        let first = importer()
        try await copyCard(first, .afterUpload, rejecting: false)
        first.finish(.eraseWhenUploaded)
        try connectNAS()
        var record = try #require(ImportRecord.all().first)
        let sent = try #require(record.entries.firstIndex { $0.originalName == "DSCF0001.HIF" })
        let other = try #require(record.entries.first { $0.originalName == "DSCF0001.JPG" })
        record.entries[sent].state = .uploaded
        record.entries[sent].nasName = "DSCF0001.HIF"
        try record.save()
        let folder = nas.appending(path: other.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Bench.bytes(50).write(to: folder.appending(path: "DSCF0001.HIF"))
        try Bench.bytes(77).write(to: folder.appending(path: "DSCF0001.JPG"))

        let second = try await relaunched()
        try await until("the card is erased") { second.history.first?.card != nil }
        let path = try #require(second.history.first?.entries.first { $0.originalName == "DSCF0001.JPG" }?.nasPath)
        #expect(try FileTransfer.hash(of: nas.appending(path: path)) == other.hash)
        #expect(left == [])
        #expect(!hif.fileExists)
    }

    /// An import from before this change, interrupted before its card was decided on.
    @Test func anUndecidedCardIsAskedAboutAgainOnlyIfErasingIsOn() async throws {
        let first = importer()
        try await copyCard(first, .now)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        let shots = session.items.map(\.files)

        var setting = EraseMode.never
        let again = importer(setting: { setting })
        again.startWorking()
        again.offerCardChoice(for: card, shots: shots, nasCopies: [:])
        #expect(again.step == .idle)
        setting = .now
        again.offerCardChoice(for: card, shots: shots, nasCopies: [:])
        #expect(again.step == .choosing)
        try Bench.bytes(99).write(to: shot(2))
        again.finish(.eraseNow)
        try await until("the card is erased") { again.step == .idle }
        #expect(left == [2])
        #expect(again.jobs.first?.eraseReport?.kept.map(\.reason) == [.changedOnCard])
        // So nothing is left waiting to upload once this ends.
        try connectNAS()
        again.nudge()
        try await until("uploads finish") { again.pendingJobs.isEmpty }
    }
}
