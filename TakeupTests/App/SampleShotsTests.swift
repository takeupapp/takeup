// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
@testable import Takeup

/// Sample shots from entering to leaving, through the models the apps use. XCTest rather than Swift
/// Testing: entering changes the folders and destination of the whole process, and XCTest's tests
/// run one at a time, never beside Swift Testing's.
nonisolated final class SampleShotsTests: XCTestCase {
    @MainActor private var host: AppHost!
    @MainActor private var realRoot: URL!

    @MainActor override func setUp() async throws {
        // Never against this device's own imports.
        realRoot = try XCTUnwrap(Sandbox.launchRoot)
        XCTAssertFalse(SampleShots.isOn)
        host = AppHost()
        host.model.importer.startWorking()
    }

    @MainActor override func tearDown() async throws {
        await host.leaveSampleShots()
        await host.model.retire()
        XCTAssertFalse(SampleShots.isOn)
        XCTAssertEqual(contents(SampleShots.folder), [])
    }

    @MainActor private func contents(_ folder: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }

    /// What's in the app's folder apart from sample shots' own, and what the app running the tests saves
    /// when a test card happens to be in this Mac.
    @MainActor private func outside() -> [String] {
        contents(realRoot).filter {
            !$0.hasPrefix(SampleShots.folder.lastPathComponent) && !$0.hasPrefix("sample-settings")
                && !$0.hasSuffix("shot-metadata.json") && !$0.contains("Thumbnails") && !$0.contains("Copied Ahead")
        }
    }

    @MainActor private func files(_ folder: URL) -> [String] {
        contents(folder).filter { !folder.appending(path: $0).hasDirectoryPath && !($0 as NSString).pathExtension.isEmpty }
    }

    @MainActor private func until(_ what: String, _ condition: () -> Bool) async throws {
        if try await !comesTrue(within: .seconds(60), every: .milliseconds(20), condition) { throw TimedOut(waitingFor: what) }
    }

    @MainActor private func enter() async throws -> SampleShots.Visit {
        await host.trySampleShots()
        let visit = try XCTUnwrap(SampleShots.visit)
        await host.model.startUp(opening: visit.card)
        return visit
    }

    /// Imports the card up to where its fate is asked.
    @MainActor private func copyCard() async throws {
        let model = host.model
        var plan = ImportPlan(session: model.session)
        // With little room on the runner, an import reads from the card, and can't erase it until uploaded.
        plan.macFreeBytes = 100_000_000_000
        model.importer.start(plan, eraseMode: .saved())
        try await until("the card is copied") { model.importer.step != .copying }
        XCTAssertEqual(model.importer.step, .choosing)
    }

    @MainActor func testTheCardHasVariedShotsWithTheirDates() async throws {
        let visit = try await enter()
        let session = host.model.session
        XCTAssertEqual(session.source, visit.card)
        XCTAssertEqual(session.items.filter { $0.kind == .photo }.count, 28)
        XCTAssertEqual(session.items.filter { $0.kind == .video }.count, 1)
        XCTAssertTrue(session.items.contains { $0.aspectRatio < 1 })
        XCTAssertTrue(session.items.allSatisfy { Calendar.current.component(.month, from: $0.captureDate) == 10 })
        XCTAssertGreaterThan(Set(session.items.map { Calendar.current.component(.day, from: $0.captureDate) }).count, 1)
        XCTAssertEqual(session.allShots(in: .onNAS).count, SampleShots.alreadyOnNAS)
        XCTAssertEqual(session.allShots(in: .selected).count, 29 - SampleShots.alreadyOnNAS)
    }

    @MainActor func testImportingAndErasingStaysInTheVisitsFolder() async throws {
        let before = outside()
        let visit = try await enter()
        let model = host.model
        model.session.rejects.set(model.session.allShots(in: .selected).prefix(1), rejected: true)
        try await copyCard()
        model.importer.finish(.eraseWhenUploaded)
        try await until("the card is erased") { model.importer.history.first?.card != nil }
        XCTAssertEqual(model.importer.history.first?.card, .erased)
        XCTAssertEqual(files(visit.card), [])
        // All but the reject, which is in the bin.
        XCTAssertEqual(files(visit.nas).count, 28)
        XCTAssertEqual(files(RejectedBin.root).count, 1)
        XCTAssertTrue(RejectedBin.root.path(percentEncoded: false).hasPrefix(visit.root.path(percentEncoded: false)))
        XCTAssertEqual(outside(), before)

        await host.leaveSampleShots()
        XCTAssertEqual(host.model.importer.jobs.map(\.id), ImportRecord.all().reversed().map(\.id))
        XCTAssertFalse(host.model.importer.jobs.contains { $0.cardName == visit.card.lastPathComponent })
        XCTAssertFalse(visit.root.fileExists)
    }

    @MainActor func testErasingNow() async throws {
        let visit = try await enter()
        EraseMode.now.save()
        try await copyCard()
        let importer = host.model.importer
        // What Erase Now needs, each checked on its own so a failure says which wasn't so.
        XCTAssertEqual(importer.eraseMode, .now)
        XCTAssertFalse(importer.readsCard)
        XCTAssertNotNil(importer.choice)
        XCTAssertNotNil(importer.currentJob)
        XCTAssertFalse(importer.isRetired)
        importer.finish(.eraseNow)
        XCTAssertEqual(importer.step, .cleaning)
        try await until("the card is erased") { host.model.importer.step != .cleaning }
        XCTAssertEqual(host.model.importer.step, .idle)
        XCTAssertEqual(files(visit.card), [])
    }

    @MainActor func testStartingOverAndReenteringBringTheCardBack() async throws {
        let first = try await enter()
        host.model.session.rejects.set(host.model.session.items, rejected: true)
        EraseMode.never.save()
        try FileManager.default.removeItem(at: first.card.appending(path: "DCIM"))

        await host.startOver()
        let second = try XCTUnwrap(SampleShots.visit)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(first.root.fileExists)
        XCTAssertEqual(EraseMode.saved(), .afterUpload)
        XCTAssertEqual(host.model.session.rejects.keys, [])
        XCTAssertEqual(host.model.importer.jobs.count, 0)
        XCTAssertEqual(files(second.card).count, 29)

        await host.leaveSampleShots()
        let third = try await enter()
        XCTAssertEqual(host.model.session.items.count, 29)
        XCTAssertEqual(files(third.card).count, 29)
    }

    /// The notice would show it over the sample shots, once they've opened after all.
    @MainActor func testOpeningClearsAnEarlierProblem() async throws {
        host.problem = "No space"
        _ = try await enter()
        XCTAssertNil(host.problem)
    }

    @MainActor func testOnlyTheSampleCardOpensInside() async throws {
        let card = URL.testFolder.appending(path: "SANDCARD-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: card) }
        try FileManager.default.createDirectory(at: card.appending(path: "DCIM/100"), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: card.appending(path: "DCIM/100/A.JPG"))
        await host.model.open(card)
        XCTAssertEqual(host.model.session.source, card)
        let plan = ImportPlan(session: host.model.session)

        let visit = try await enter()
        XCTAssertFalse(Sandbox.allows(card))
        XCTAssertFalse(Sandbox.allowsPicked(card))
        await host.model.open(card)
        XCTAssertEqual(host.model.session.source, visit.card)
        host.model.importer.start(plan, eraseMode: .now)
        XCTAssertEqual(host.model.importer.step, .idle)
    }

    @MainActor func testTheSampleCardNeverOpensOutside() async throws {
        XCTAssertFalse(SampleShots.allows(SampleShots.folder.appending(path: "x/Sample Card")))
        let visit = try await enter()
        let plan = ImportPlan(session: host.model.session)
        let left = host.model
        await host.leaveSampleShots()
        await host.model.open(visit.card)
        XCTAssertNil(host.model.session.source)
        for importer in [host.model.importer, left.importer] {
            importer.start(plan, eraseMode: .now)
            XCTAssertEqual(importer.step, .idle)
        }
    }

    /// Whatever still holds one side's connection can't reach the other's place with it.
    @MainActor func testEachSidesConnectionsLeadOnlyToItsOwnPlace() async throws {
        let real = NAS.live
        var other = Destination()
        other.smb.homeAddress = "nas.invalid"
        other.smb.share = "Photos"
        let visit = try await enter()
        let sample = NAS.live
        XCTAssertFalse(real === sample)
        func root(_ store: any NASStore) throws -> URL { try XCTUnwrap(store.fileURL(of: "")) }
        XCTAssertEqual(try root(sample.target(for: other).store), visit.nas)
        XCTAssertEqual(try root(real.target(for: other).store), realRoot.appending(path: "NAS", directoryHint: .isDirectory))
        await host.leaveSampleShots()
        XCTAssertEqual(try root(sample.target(for: nil).store), visit.nas)
        XCTAssertEqual(try root(NAS.store), realRoot.appending(path: "NAS", directoryHint: .isDirectory))
        // A sample import's destination names no server, so outside the sandbox it reaches nothing.
        XCTAssertTrue(NAS.makeStore(for: SampleShots.destination, testMode: false) is UnsetNAS)
    }

    @MainActor func testSettingsAreItsOwn() async throws {
        let mode = EraseMode.saved(), destination = Destination.saved()
        _ = try await enter()
        XCTAssertEqual(EraseMode.saved(), .afterUpload)
        EraseMode.now.save()
        XCTAssertFalse(host.model.showsSetup)
        XCTAssertEqual(NAS.destination, SampleShots.destination)
        await host.leaveSampleShots()
        XCTAssertEqual(EraseMode.saved(), mode)
        XCTAssertEqual(Destination.saved(), destination)
        XCTAssertEqual(NAS.destination, destination)
    }

    /// Leaving waits for a copy under way, so it can't go on to be recorded among the real imports.
    @MainActor func testLeavingMidCopyFinishesItWhereItWas() async throws {
        let before = ImportRecord.all().map(\.id)
        _ = try await enter()
        let model = host.model
        model.importer.start(ImportPlan(session: model.session), eraseMode: .afterUpload)
        XCTAssertEqual(model.importer.step, .copying)
        await host.leaveSampleShots()
        XCTAssertNotEqual(model.importer.step, .copying)
        XCTAssertEqual(ImportRecord.all().map(\.id), before)
        // Nor can the model left behind change anything there.
        if let job = model.importer.jobs.first { model.importer.forget(job) }
        model.importer.finish(.eraseWhenUploaded)
        XCTAssertEqual(ImportRecord.all().map(\.id), before)
    }

    /// Every recovery under way, not only the one begun last.
    @MainActor func testLeavingWhileRejectsAreRecoveredFinishesItWhereItWas() async throws {
        let before = ImportRecord.all().map(\.id)
        _ = try await enter()
        let model = host.model
        let rejects = model.session.allShots(in: .selected)
        model.session.rejects.set(rejects, rejected: true)
        try await copyCard()
        model.importer.finish(.leave)
        try await until("the import is done") { model.importer.history.count == 1 }
        let job = try XCTUnwrap(model.importer.history.first)
        model.openPast(job)
        try await until("the import is open") { model.session.past != nil && model.session.loading == nil }
        let shots = model.session.allShots(in: .rejected)
        XCTAssertGreaterThan(shots.count, 5)
        model.recover(Array(shots.dropLast()))
        model.recover(Array(shots.suffix(1)))
        try await Task.sleep(for: .milliseconds(5))
        await host.leaveSampleShots()
        // Long enough for one left behind to finish.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(ImportRecord.all().map(\.id), before)
        XCTAssertFalse(contents(ImportRecord.staging).contains { $0.hasSuffix(".JPG") || $0.hasSuffix(".part") })
    }

    /// As on the Mac, where uploading carries on with the window closed.
    @MainActor func testANewWindowShowsWhatErasingLeftWithoutOne() async throws {
        let visit = try await enter()
        let model = host.model
        let rejected = Array(model.session.allShots(in: .selected).prefix(1))
        model.session.rejects.set(rejected, rejected: true)
        try await copyCard()
        model.importer.finish(.eraseWhenUploaded)
        try await until("the card is erased") { model.importer.erasedCard != nil }
        XCTAssertEqual(model.session.items.count, 29)
        await model.startUp(opening: visit.card)
        XCTAssertLessThan(model.session.items.count, 29)
    }

    @MainActor func testRecoveringLeavesACardOpenedMeanwhileAlone() async throws {
        let visit = try await enter()
        let model = host.model
        model.session.rejects.set(model.session.allShots(in: .selected), rejected: true)
        try await copyCard()
        model.importer.finish(.leave)
        try await until("the import is done") { model.importer.history.count == 1 }
        let job = try XCTUnwrap(model.importer.history.first)
        model.openPast(job)
        try await until("the import is open") { model.session.past != nil && model.session.loading == nil }
        let shots = model.session.allShots(in: .rejected)

        model.recover(Array(shots.prefix(1)))
        await model.session.open(visit.card)
        try await until("the shot is recovered") { model.importer.jobs.count == 2 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(model.session.past)
        XCTAssertEqual(model.session.source, visit.card)

        // Where it's still the import that's open, what was recovered is shown as such.
        model.openPast(job)
        try await until("the import is open again") { model.session.past != nil && model.session.loading == nil }
        model.recover(Array(model.session.allShots(in: .rejected).prefix(1)))
        try await until("both are shown as recovered") { model.session.past?.notes.count == 2 && model.session.loading == nil }
    }

    /// Not about sample shots, but the whole model is here to ask.
    @MainActor func testADestinationThatNeverAnswersHoldsUpNoOther() async throws {
        _ = try await enter()
        let model = host.model, answer = Flag()
        let stuck = NAS.target(for: nil)
        var asked: [String] = []
        model.askPlace = { target, card in
            asked.append(target.key)
            while target.key == stuck.key, !answer.isSet { try? await Task.sleep(for: .milliseconds(5)) }
            return await ImportPlan.Place.ask(target, card: card)
        }
        model.planImport()
        model.planImport()
        try await until("it's asked") { !asked.isEmpty }
        XCTAssertNil(model.plan)

        var other = stuck.destination
        other.smb.importFolder = "Elsewhere"
        NAS.live.set(other)
        model.planImport()
        try await until("the plan is shown") { model.plan != nil }
        XCTAssertEqual(asked, [stuck.key, NAS.target(for: nil).key])
        XCTAssertEqual(model.plan?.destination, other)

        // Nor does it show its plan once it does, with its destination back in use.
        model.plan = nil
        NAS.live.set(stuck.destination)
        answer.set(true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(model.plan)
    }

    @MainActor func testNotOfferedWhileAnImportIsUnfinished() async throws {
        var record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        record.entries = [ImportRecord.Entry(shot: "A", folder: "Elsewhere", originalName: "A.JPG", size: 1, hash: "x", state: .staged)]
        try record.save()
        defer { record.discard() }
        let host = AppHost()
        XCTAssertTrue(host.canTrySampleShots)
        host.model.importer.startWorking()
        XCTAssertFalse(host.canTrySampleShots)
        await host.trySampleShots()
        XCTAssertFalse(SampleShots.isOn)
        await host.model.retire()
    }
}

private struct TimedOut: Error {
    let waitingFor: String
}
