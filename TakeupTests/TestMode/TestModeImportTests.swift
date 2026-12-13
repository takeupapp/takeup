// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Whole imports in Test Mode, to a folder with photos in it already.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TestModeImportTests {
    let card: ImporterEraseTests
    let bench: TestModeBench
    let live: LiveDestination
    let before: Set<String>

    init() throws {
        card = try ImporterEraseTests()
        bench = try TestModeBench()
        // The first shot is in the real library already.
        try Bench.bytes(1).write(to: try bench.bench.folder("Photos/Mine").appending(path: "DSCF0001.JPG"))
        before = try bench.contents()
        live = Self.live(bench, bench.ledgers)
    }

    /// As made at launch.
    static func live(_ bench: TestModeBench, _ ledgers: TestLedgers) -> LiveDestination {
        LiveDestination(bench.destination, testMode: true) { destination in
            TestStore(FolderStore(place: destination.folder!), for: destination, ledgers: ledgers)
        }
    }

    func importer(_ live: LiveDestination? = nil, _ ledgers: TestLedgers? = nil, keeps: Bool = false, seesCards: Bool = true) -> (Importer, TestCleaner) {
        let live = live ?? self.live
        let importer = Importer(seesCards: seesCards, target: { live.target(for: $0) }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }) { _, _ in }
        let cleaner = TestCleaner(ledgers: ledgers ?? bench.ledgers, target: { live.target(for: $0) }, keeps: { keeps })
        importer.testCleaner = cleaner
        return (importer, cleaner)
    }

    func copyCard(_ importer: Importer) async throws {
        let library = NASIndex(live: live, cacheURL: bench.bench.root.appending(path: "index.json"))
        await library.refresh()
        let session = CardSession(library: library, rejects: card.rejects, target: { live.current })
        await session.open(card.card)
        let plan = ImportPlan(session: session, target: live.current)
        #expect(plan.transfers.count == 3)
        importer.start(plan, eraseMode: .afterUpload)
        try await until("the card is copied") { importer.step != .copying }
        #expect(importer.step == .choosing)
    }

    var testFiles: [String] { filesLeft(in: bench.area).filter { $0.hasSuffix(".JPG") }.sorted() }

    @Test func `an import's files are sent, then removed, and the library is as it was`() async throws {
        let (importer, cleaner) = importer()
        importer.startWorking()
        try await copyCard(importer)
        try await until("everything is uploaded") { importer.pendingJobs.isEmpty }
        // While the card's fate is being decided, they may be what it's erased against.
        try await Task.sleep(for: .milliseconds(200))
        #expect(testFiles.count == 3)
        #expect(importer.hasTestFilesToRemove)
        importer.finish(.leave)
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        #expect(cleaner.reports.map(\.files) == [3])
        #expect(card.left == [1, 2, 3])
        await importer.retire()
    }

    @Test func `the card is erased before what it's erased against is removed`() async throws {
        let (importer, cleaner) = importer()
        importer.startWorking()
        try await copyCard(importer)
        importer.finish(.eraseWhenUploaded)
        try await until("the card is erased") { card.left.isEmpty }
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(importer.jobs.first?.eraseReport?.erasedShots == 3)
        #expect(try bench.contents() == before)
        await importer.retire()
    }

    /// As on an iPad until it's known which cards are in.
    @Test func `a card that's still to be erased is waited for`() async throws {
        let (importer, cleaner) = importer(seesCards: false)
        importer.startWorking()
        try await copyCard(importer)
        importer.finish(.eraseWhenUploaded)
        try await until("everything is uploaded") { importer.pendingJobs.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(importer.waitsToErase)
        #expect(testFiles.count == 3)
        importer.cardsRestored()
        try await until("the card is erased") { card.left.isEmpty }
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(importer.jobs.first?.eraseReport?.erasedShots == 3)
        #expect(try bench.contents() == before)
        await importer.retire()
    }

    @Test func `kept files stay until asked for`() async throws {
        let (importer, cleaner) = importer(keeps: true)
        importer.startWorking()
        try await copyCard(importer)
        try await until("everything is uploaded") { importer.pendingJobs.isEmpty }
        importer.finish(.leave)
        try await Task.sleep(for: .milliseconds(200))
        #expect(testFiles.count == 3)
        #expect(!importer.hasTestFilesToRemove)
        cleaner.removeAll()
        importer.nudge()
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        await importer.retire()
    }

    @Test func `quit before they're removed, the next launch does it`() async throws {
        let (first, _) = importer()
        first.startWorking()
        try await copyCard(first)
        try await until("everything is uploaded") { first.pendingJobs.isEmpty }
        await first.retire()
        #expect(testFiles.count == 3)

        let ledgers = bench.relaunched
        let (second, cleaner) = importer(Self.live(bench, ledgers), ledgers)
        second.startWorking()
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        await second.retire()
    }

    @Test func `nothing is removed while an import is being planned`() async throws {
        _ = try await bench.send(Bench.bytes(7), to: "Old.JPG")
        let (importer, cleaner) = importer()
        var isPlanning = true
        importer.isPlanning = { isPlanning }
        importer.startWorking()
        try await Task.sleep(for: .milliseconds(300))
        #expect(testFiles == ["Old.JPG"])
        isPlanning = false
        importer.nudge()
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        await importer.retire()
    }
}
