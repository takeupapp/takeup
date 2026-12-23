// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SwiftUI
import Testing
@testable import Takeup

/// What the windows do with the open card around an import.
extension ImporterEraseTests {
    /// The card open in a window, copied and about to be decided on. The model is given `mode` as its
    /// setting, rather than reading the one saved for the whole test run.
    private func importing(_ mode: EraseMode) async throws -> AppModel {
        let model = AppModel(importer: Importer(eraseSetting: { mode }))
        await model.session.open(card)
        model.importer.start(ImportPlan(session: model.session), eraseMode: mode)
        try await until("the card is copied") { model.importer.step != .copying }
        try #require(model.importer.step == .choosing)
        return model
    }

    private func finish(_ model: AppModel) async {
        await model.retire()
    }

    private func hasFailed(_ model: AppModel) -> Bool { if case .failed = model.importer.step { true } else { false } }

    @Test func aCardStillInTheReaderAfterErasingFailedShowsWhatIsLeft() async throws {
        let other = card.appending(path: "DCIM/101_FUJI/DSCF0010.JPG")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Bench.bytes(10).write(to: other)
        let model = try await importing(.now)
        let folder = shot(1).deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        model.importer.finish(.eraseNow)
        try await until("erasing ends") { model.importer.step != .cleaning }
        try #require(hasFailed(model))
        #expect(!other.fileExists)
        #expect(model.session.items.count == 4)

        model.importer.dismiss()
        await model.reopenCardAfterImport()
        #expect(model.session.items.map(\.stem).sorted() == ["DSCF0001", "DSCF0002", "DSCF0003"])
        await finish(model)
    }

    /// The upload finished while the question was up, which ends its background task.
    @Test(arguments: [EraseMode.now, .afterUpload])
    func choosingToEraseAsksToKeepRunning(mode: EraseMode) async throws {
        try connectNAS()
        let model = try await importing(mode)
        let importer = model.importer
        importer.startWorking()
        try await until("the upload finishes") { importer.history.count == 1 && importer.activity == .idle }
        try #require(importer.step == .choosing && !importer.hasWorkLeft)
        var asked: [String] = []
        model.keepRunning = { asked.append($0) }
        importer.finish(mode == .now ? .eraseNow : .eraseWhenUploaded)
        model.keepErasing(from: .choosing, to: importer.step)
        #expect(asked == ["Erasing SANDCARD"])
        try await until("the card is erased") { importer.step == .idle && importer.history.first?.card == .erased }
        model.keepErasing(from: .cleaning, to: .idle)
        #expect(asked.count == 1)
        await finish(model)
    }

    #if os(macOS)
    /// As before a real card is erased for test shots.
    @Test func aCardIsOnlyLetGoOfOnceNothingNeedsIt() async throws {
        let model = try await importing(.now)
        #expect(await !model.letGo(of: card, volume: nil))
        #expect(model.session.source != nil)
        model.importer.finish(.leave)
        try await until("the card is done with") { model.importer.step == .idle }

        await model.session.open(card)
        model.plan = ImportPlan(session: model.session)
        #expect(await !model.letGo(of: card, volume: nil))
        model.plan = nil
        #expect(await model.letGo(of: card, volume: nil))
        #expect(model.session.source == nil)
        await finish(model)
    }

    /// Nothing may be erased under an upload that decides what to delete from the card.
    @Test func aCardWaitingToBeErasedIsNotLetGoOf() async throws {
        let model = try await importing(.afterUpload)
        model.importer.finish(.eraseWhenUploaded)
        try await until("it waits") { model.importer.erasesWhenUploaded(card) }
        #expect(await !model.letGo(of: card, volume: nil))
        await finish(model)
    }
    #endif

    /// Import's go-ahead goes from copying the card straight to waiting for its upload.
    @Test func erasingOnceUploadedWithoutBeingAskedAsksToKeepRunning() async throws {
        let model = AppModel(importer: Importer(eraseSetting: { .afterUpload }))
        await model.session.open(card)
        model.importer.start(ImportPlan(session: model.session), eraseMode: .afterUpload, asks: false)
        try await until("the card waits") { model.importer.step == .idle }
        try #require(model.importer.waitsToErase)
        var asked: [String] = []
        model.keepRunning = { asked.append($0) }
        model.keepErasing(from: .copying, to: .idle)
        #expect(asked.count == 1)
        await finish(model)
    }

    @Test func leavingTheCardAsksForNothing() async throws {
        let model = try await importing(.afterUpload)
        model.keepRunning = { _ in Issue.record("There's nothing to keep running for") }
        model.importer.finish(.leave)
        model.keepErasing(from: .choosing, to: model.importer.step)
        await finish(model)
    }

    @Test func aCardWaitingForItsUploadIsNotOpenedAgain() async throws {
        let model = try await importing(.afterUpload)
        model.importer.finish(.eraseWhenUploaded)
        try #require(model.importer.step == .idle)
        try FileManager.default.removeItem(at: shot(1))
        await model.reopenCardAfterImport()
        #expect(model.session.items.count == 3)
        await finish(model)
    }

    /// Until it has loaded, the folder shown is already its Rejected bin.
    @Test func aPastImportBeingOpenedIsNotTakenForTheCard() async throws {
        let model = AppModel()
        await model.session.open(card)
        let bin = card.deletingLastPathComponent().appending(path: "2026-11-21 11.22 OTHER", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: card, to: bin)
        let job = ImportRecord(id: UUID(), started: .now, cardName: "OTHER", shots: 0, rejectedShots: 3, entries: [])
        let opening = Task { await model.session.open(past: job, bin: bin, recoveries: [], earlierBins: []) }
        try await until("the past import begins to open", every: .zero) { model.session.source != card }
        try #require(model.session.past == nil)

        await model.reopenCardAfterImport()
        await opening.value
        #expect(model.session.past?.job == job.id)
        await model.session.closePast()
        #expect(model.session.card == card)
        await finish(model)
    }

    /// Put back before the failure is dismissed, so opening it didn't ask.
    @Test func aCardPutBackAfterErasingWasInterruptedIsAskedAboutAgain() async throws {
        let model = try await importing(.now)
        model.importer.finish(.eraseNow)
        model.importer.volumeUnmounted(card)
        try await until("erasing ends") { model.importer.step != .cleaning }
        try #require(hasFailed(model))
        await model.session.open(card)
        model.offerCardChoice()
        try #require(hasFailed(model))

        model.importer.dismiss()
        await model.reopenCardAfterImport()
        #expect(model.importer.step == .choosing)
        #expect(left == [1, 2, 3])
        await finish(model)
    }

    /// Left undecided, then still being checked against a slow NAS as Import is clicked.
    @Test func beingAskedAboutAnEarlierImportDoesNotReplaceTheOneBeingConfirmed() async throws {
        let model = try await importing(.afterUpload)
        model.importer.cardRemoved(card)
        try #require(model.importer.step == .idle)
        let earlier = try #require(model.importer.jobs.first?.id)

        let plan = ImportPlan(session: model.session)
        model.plan = plan
        model.offerCardChoice()
        #expect(model.importer.step == .idle)
        model.confirm(plan)
        model.plan = nil
        model.offerCardChoice()
        #expect(model.importer.step == .idle)
        // Import was the go-ahead to erase it once uploaded.
        try await until("the card is copied") { model.importer.jobs.count == 2 && model.importer.step == .idle }
        #expect(model.importer.jobs.first?.id != earlier)
        #expect(model.importer.jobs.first?.erasesWhenUploaded == true)
        #expect(model.importer.jobs.last?.erasesWhenUploaded == false)
        await finish(model)
    }

    @Test func anEarlierImportIsAskedAboutOnceThePlanIsCanceled() async throws {
        let model = try await importing(.afterUpload)
        model.importer.cardRemoved(card)
        model.plan = ImportPlan(session: model.session)
        #expect(!model.canOfferCardChoice)
        model.plan = nil
        #expect(model.canOfferCardChoice)
        model.offerCardChoice()
        #expect(model.importer.step == .choosing)
        await finish(model)
    }

    /// As when this device is full. The question covers what could be removed to make room.
    @Test func aCardWhoseChoiceCannotBeSavedIsNotAskedAboutInALoop() async throws {
        let model = try await importing(.afterUpload)
        let records = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: records)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: records) }
        model.importer.finish(.eraseWhenUploaded)
        try #require(hasFailed(model))
        #expect(!model.importer.waitsToErase)
        model.importer.dismiss()
        await model.reopenCardAfterImport()
        #expect(model.importer.step == .idle)

        // Asked again once the card is, when what was called off still has to be saved first.
        model.offerCardChoice()
        try #require(model.importer.step == .choosing)
        model.importer.finish(.leave)
        try #require(hasFailed(model))
        model.importer.dismiss()
        await model.reopenCardAfterImport()
        #expect(model.importer.step == .idle)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: records)
        model.offerCardChoice()
        model.importer.finish(.leave)
        #expect(model.importer.step == .idle)
        #expect(ImportRecord.all().first?.card == .left)
        #expect(left == [1, 2, 3])
        await finish(model)
    }

    #if os(macOS)
    /// A window's follow-ups, without the rest of it.
    private func window(of model: AppModel) throws -> NSWindow {
        try .showing(Color.clear.importFlow(model), size: CGSize(width: 200, height: 200))
    }

    private func importOpenCard(_ model: AppModel) async throws {
        model.importer.start(ImportPlan(session: model.session), eraseMode: .never)
        try await until("the card is copied") { model.importer.step == .choosing }
        model.importer.finish(.leave)
        try #require(model.importer.step == .idle)
    }

    /// A finished import that set two shots aside, open with both picked out, over a card whose own
    /// import can't be uploaded yet.
    private func pastImportOpenWhileAnotherWaits() async throws -> (AppModel, ImportRecord) {
        try connectNAS()
        let model = AppModel()
        let session = model.session, importer = model.importer
        importer.startWorking()
        await session.open(card)
        let rejected = session.items.filter { $0.stem != "DSCF0001" }
        session.rejects.set(rejected, rejected: true)
        try await importOpenCard(model)
        session.rejects.set(rejected, rejected: false)
        try await until("the first import finishes") { importer.history.count == 1 && importer.activity == .idle }
        let job = try #require(importer.history.first)

        try FileManager.default.removeItem(at: nas)
        let other = card.deletingLastPathComponent().appending(path: "OTHER", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other.appending(path: "DCIM/100_FUJI"), withIntermediateDirectories: true)
        try Bench.bytes(9).write(to: other.appending(path: "DCIM/100_FUJI/DSCF0009.JPG"))
        await session.open(other)
        try await importOpenCard(model)
        try #require(importer.pendingJobs.count == 1)

        model.openPast(job)
        try await until("the past import is open") { session.past?.job == job.id && session.loading == nil }
        session.tab = .rejected
        session.highlightAll()
        try #require(session.highlighted.count == 2)
        return (model, job)
    }

    /// Long enough for the window to have opened the past import again, were it going to.
    private var nothingReopens: Duration { .milliseconds(400) }

    @Test func onlyItsOwnRecoveriesReopenAPastImport() async throws {
        let (model, job) = try await pastImportOpenWhileAnotherWaits()
        let session = model.session, importer = model.importer
        let window = try window(of: model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let picked = session.highlighted

        try connectNAS()
        importer.nudge()
        try await until("the other import finishes") { importer.history.count == 2 }
        try await Task.sleep(for: nothingReopens)
        #expect(session.loading == nil)
        #expect(session.highlighted == picked)

        importer.forget(try #require(importer.history.first { $0.id != job.id }))
        try await Task.sleep(for: nothingReopens)
        #expect(session.highlighted == picked)

        model.recover(Array(session.allShots(in: .rejected).prefix(1)))
        try await until("the recovered shot is shown where it went") {
            session.loading == nil && session.past.map { Array($0.notes.values) } == ["Recovered"]
        }
        #expect(session.past?.job == job.id)
        #expect(session.allShots(in: .rejected).count == 1)
        await finish(model)
    }

    @Test func removingThePastImportShownGoesBackToTheCard() async throws {
        let (model, job) = try await pastImportOpenWhileAnotherWaits()
        let window = try window(of: model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        model.importer.forget(job)
        try await until("the card is open again") { model.session.card?.lastPathComponent == "OTHER" && model.session.loading == nil }
        #expect(model.session.past == nil)
        await finish(model)
    }
    #endif
}
