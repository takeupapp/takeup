// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Imports uploaded straight from the card, when this device has no room to copy it first.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CardReadingTests {
    let base: URL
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
        base = URL.testFolder.appending(path: "reading-\(UUID().uuidString)", directoryHint: .isDirectory)
        card = base.appending(path: "SANDCARD", directoryHint: .isDirectory)
        rejects = RejectMemory(fileURL: base.appending(path: "rejects.json"))
        try FileManager.default.createDirectory(at: card.appending(path: "DCIM/100_FUJI"), withIntermediateDirectories: true)
        for n in 1...3 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
    }

    func shot(_ n: Int) -> URL { card.appending(path: "DCIM/100_FUJI/DSCF000\(n).JPG") }
    var left: [Int] { (1...3).filter { shot($0).fileExists } }

    func connectNAS() throws {
        try FileManager.default.createDirectory(at: nas.appending(path: NAS.importFolder), withIntermediateDirectories: true)
    }

    var uploaded: [String] {
        let folder = nas.appending(path: NAS.importFolder)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.filter { $0.pathExtension == "JPG" }.map(\.lastPathComponent).sorted()
    }

    func importer() -> Importer {
        Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }) { _, _ in }
    }

    /// A plan for the card with the third shot rejected, on a device with `free` bytes.
    func plan(free: Int64) async -> ImportPlan {
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        rejects.set(session.items.filter { $0.stem == "DSCF0003" }, rejected: true)
        var plan = ImportPlan(session: session)
        plan.macFreeBytes = free
        return plan
    }

    @Test func readsTheCardOnlyWithoutRoomToCopyIt() async throws {
        let roomy = await plan(free: 100_000_000_000)
        #expect(!roomy.readsCard)
        #expect(roomy.hasRoomOnMac)

        let tight = await plan(free: 3_000_000_000)
        #expect(tight.readsCard)
        #expect(tight.hasRoomOnMac)

        let full = await plan(free: 500_000_000)
        #expect(full.readsCard)
        #expect(!full.hasRoomOnMac)
    }

    @Test func uploadsFromTheCardAndErasesAllButTheRejects() async throws {
        try connectNAS()
        let importer = importer()
        importer.start(await plan(free: 3_000_000_000), eraseMode: .now, asks: false)
        #expect(importer.readsCard)
        // Erase Now needs a copy here, so it waits for the upload instead.
        #expect(importer.eraseMode == .afterUpload)
        try await until("the card is read") { importer.step == .idle }
        let job = try #require(importer.jobs.first)
        #expect(job.readsCard?.isSameCard(as: card) == true)
        #expect(job.rejectFolder == nil)
        #expect(!job.stagingFolder.fileExists)
        let binned = (try? FileManager.default.contentsOfDirectory(atPath: RejectedBin.root.path(percentEncoded: false))) ?? []
        #expect(binned.isEmpty)

        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(uploaded == ["DSCF0001.JPG", "DSCF0002.JPG"])
        let done = try #require(importer.history.first)
        #expect(done.card == .erased)
        #expect(done.entries.allSatisfy { $0.state == .uploaded && $0.checkedWhole == true })
        // The reject has no copy anywhere else, so it stays.
        #expect(left == [3])
    }

    /// Erase Now needs a copy here, which an import read from its card never has.
    @Test func aCardReadFromIsOnlyOfferedErasingOnceUploadedWhenAskedAgain() async throws {
        let first = importer()
        first.start(await plan(free: 3_000_000_000), eraseMode: .never)
        try await until("the card is read") { first.step == .choosing }

        let again = Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: { .now }) { _, _ in }
        again.startWorking()
        try #require(again.jobs.first?.readsCard != nil)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        again.offerCardChoice(for: card, shots: session.items.map(\.files), nasCopies: [:])
        try #require(again.step == .choosing)
        #expect(again.readsCard)
        #expect(again.eraseMode == .afterUpload)
        again.finish(.eraseWhenUploaded)
        #expect(again.step == .idle)
        #expect(again.waitsToErase)
        #expect(left == [1, 2, 3])
        await again.retire()
    }

    @Test func leavingTheCardInDoesNotEjectItAndUploadingWaitsWhileItIsOut() async throws {
        try connectNAS()
        let importer = importer()
        importer.start(await plan(free: 3_000_000_000), eraseMode: .never, asks: false)
        try await until("the card is read") { importer.step == .choosing }
        importer.finish(.leave)
        #expect(importer.step == .idle)
        #expect(card.fileExists)

        let away = base.appending(path: "away", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: card, to: away)
        importer.startWorking()
        try await until("uploading waits for the card") {
            if case .stopped(let problem) = importer.activity { problem.message.contains("Put SANDCARD back in") } else { false }
        }
        #expect(uploaded.isEmpty)

        try FileManager.default.moveItem(at: away, to: card)
        importer.cardAvailable()
        try await until("the import finishes") { importer.history.first?.isFinished == true }
        #expect(uploaded == ["DSCF0001.JPG", "DSCF0002.JPG"])
        #expect(importer.history.first?.card == .left)
        #expect(left == [1, 2, 3])
    }
}
