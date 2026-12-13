// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Things made to go wrong in Test Mode, through whole imports.
extension TestModeImportTests {
    private func faulty(_ copyAhead: CopyAhead = .shared) -> (Importer, TestCleaner) {
        let importer = Importer(seesCards: true, target: { [live] in live.target(for: $0) }, retryDelay: .milliseconds(20), copyFile: TestFaults.copyFile,
                                eraseSetting: { .afterUpload }, copyAhead: copyAhead) { _, _ in }
        let cleaner = TestCleaner(ledgers: bench.ledgers, target: { [live] in live.target(for: $0) }, keeps: { false })
        importer.testCleaner = cleaner
        TestFaults.shared.onChange = { [weak importer] in importer?.retryAll() }
        return (importer, cleaner)
    }

    private func stop() {
        TestFaults.shared.onChange = {}
        TestFaults.shared.clear()
    }

    private func finish(_ importer: Importer, _ cleaner: TestCleaner) async throws {
        TestFaults.shared.clear()
        try await until("everything is uploaded") { importer.pendingJobs.isEmpty }
        importer.finish(.leave)
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        #expect(card.left == [1, 2, 3])
        await importer.retire()
    }

    private func problem(of importer: Importer) -> UploadProblem? {
        if case .stopped(let problem) = importer.activity { problem } else { nil }
    }

    @Test(arguments: [TestFaults.Place.full, .refused, .damaged])
    func `what goes wrong at the destination is said, and it carries on once that's over`(fault: TestFaults.Place) async throws {
        defer { stop() }
        // The fourth file, or the next of three, is too many.
        for n in 4...5 { try Bench.bytes(UInt8(n)).write(to: card.shot(n)) }
        let (importer, cleaner) = faulty()
        importer.startWorking()
        TestFaults.shared.place = fault
        let session = CardSession(library: NASIndex(live: live, cacheURL: bench.bench.root.appending(path: "index.json")), rejects: card.rejects, target: { [live] in live.current })
        await session.open(card.card)
        importer.start(ImportPlan(session: session, target: live.current), eraseMode: .afterUpload)
        try await until("uploading stops") { self.problem(of: importer) != nil }
        #expect(problem(of: importer)?.needsUser == true)
        #expect(testFiles.count == (fault == .full ? TestFaults.filesFirst : 0))
        try await finish(importer, cleaner)
        #expect(cleaner.reports.map(\.files) == [5])
    }

    @Test func `a destination that vanishes is waited for, also while test files are removed`() async throws {
        defer { stop() }
        for n in 4...5 { try Bench.bytes(UInt8(n)).write(to: card.shot(n)) }
        let (importer, cleaner) = faulty()
        importer.startWorking()
        TestFaults.shared.place = .away
        let session = CardSession(library: NASIndex(live: live, cacheURL: bench.bench.root.appending(path: "index.json")), rejects: card.rejects, target: { [live] in live.current })
        await session.open(card.card)
        importer.start(ImportPlan(session: session, target: live.current), eraseMode: .afterUpload)
        try await until("it's waited for") { self.problem(of: importer) == .waiting(for: bench.destination) }
        #expect(testFiles.count == TestFaults.filesFirst)
        let target = live.current
        #expect(await !target.store.checkConnected())

        TestFaults.shared.clear()
        try await until("everything is uploaded") { importer.pendingJobs.isEmpty }
        TestFaults.shared.place = .away
        importer.finish(.leave)
        try await until("removing waits") { cleaner.state == .waiting(for: bench.destination) }
        #expect(testFiles.count == 5 - TestFaults.filesFirst)
        try await finish(importer, cleaner)
    }

    @Test func `files that can't be read are left, and said to be`() async throws {
        defer { stop() }
        let bad = try #require((1...99).first { TestFaults.isUnreadable("DSCF000\($0).JPG") && $0 < 10 })
        for n in 4...9 { try Bench.bytes(UInt8(n)).write(to: card.shot(n)) }
        let unread = (1...9).filter { TestFaults.isUnreadable("DSCF000\($0).JPG") }
        #expect(unread.contains(bad) && unread.count < 5)
        let (importer, _) = faulty()
        importer.startWorking()
        TestFaults.shared.card = .unreadable
        let session = CardSession(library: NASIndex(live: live, cacheURL: bench.bench.root.appending(path: "index.json")), rejects: card.rejects, target: { [live] in live.current })
        await session.open(card.card)
        importer.start(ImportPlan(session: session, target: live.current), eraseMode: .afterUpload)
        try await until("the card is copied") { importer.step != .copying }
        #expect(importer.jobs.first?.unread?.sorted() == unread.map { "DCIM/100_FUJI/DSCF000\($0).JPG" })
        importer.finish(.leave)
        await importer.retire()
    }

    @Test func `a test card is pulled out partway, and can be put in again`() async throws {
        defer { stop() }
        let cards = TestCards.shared
        await cards.make(.repeated)
        let place = try #require(cards.cards.first { $0.contents == .repeated }?.url)
        let copies = bench.bench.root.appending(path: "Copied Ahead", directoryHint: .isDirectory)
        let (importer, _) = faulty(CopyAhead(root: { copies }, floor: 0, isAllowed: { _ in false }))
        importer.startWorking()
        TestFaults.shared.card = .pulled
        let session = CardSession(library: NASIndex(live: live, cacheURL: bench.bench.root.appending(path: "index.json")), rejects: card.rejects, target: { [live] in live.current })
        await session.open(place)
        importer.start(ImportPlan(session: session, target: live.current), eraseMode: .afterUpload)
        try await until("the import ends") { importer.step != .copying }
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(cards.cards.first { $0.contents == .repeated }?.url == nil)
        #expect(importer.jobs.isEmpty)
        #expect(importer.keptCopies.map(\.files) == [TestFaults.filesFirst])
        #expect(importer.unreadableImports.isEmpty)
        await cards.insert(.repeated)
        #expect(CardScanner.list(volume: place).groups.count == 12)
        await cards.deleteAll()
        #expect(cards.cards.isEmpty)
        await importer.retire()
    }

    // MARK: Examples

    @Test func `examples are added and taken away, and nothing else is`() async throws {
        let (importer, cleaner) = importer()
        importer.startWorking()
        try await copyCard(importer)
        importer.finish(.leave)
        try await until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving && importer.pendingJobs.isEmpty }
        let mine = try #require(importer.jobs.first?.id)
        func stored() throws -> Set<String> {
            Set([ImportRecord.folder, ImportRecord.staging, RejectedBin.root, CopyAhead.folder].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path(percentEncoded: false))) ?? [] })
        }
        let storedBefore = try stored()

        for _ in 1...2 {
            try await TestExamples.add(to: importer, for: bench.destination)
            #expect(importer.jobs.count == TestExamples.allCases.count)
            #expect(TestExamples.areThere(in: importer))
        }
        #expect(importer.jobs.first { $0.id == mine } != nil)
        let half = try #require(importer.jobs.first { $0.id == TestExamples.halfUploaded.id })
        #expect(half.uploadedBytes > 0 && half.hasStaged)
        #expect(half.entries.allSatisfy { half.stagedURL(of: $0).fileExists })
        try await until("the drive is waited for") { self.problem(of: importer) == .waiting(for: half.destination!) }
        let bin = try #require(importer.rejectBins[TestExamples.expiringRejects.id])
        let daysLeft = try #require(bin.expires).timeIntervalSinceNow / 86400
        #expect(daysLeft > 1 && daysLeft < 3)
        #expect(importer.keptCopies.contains { $0.cardName == TestExamples.failed.cardName && $0.files == 7 })
        #expect(importer.jobs.first { $0.id == TestExamples.partlyErased.id }?.eraseReport?.kept.count == 2)
        // It's of no use to a relaunch if its records can't be read.
        #expect(Set(ImportRecord.all().map(\.id)) == Set(importer.jobs.map(\.id)))
        #expect(!cleaner.hasWork)

        #expect(await TestExamples.remove(from: importer))
        #expect(importer.jobs.map(\.id) == [mine])
        #expect(try stored() == storedBefore)
        #expect(try bench.contents() == before)
        await importer.retire()
    }
}
