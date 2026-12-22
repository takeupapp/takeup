// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation
import Synchronization
import Testing
@testable import Takeup

/// Copying ahead as cards come and go while it's slow to stop, and while one is imported.
@Suite(.timeLimit(.minutes(2)))
struct CopyAheadOverlapTests {
    /// Copies as the app does, but holds each one until it's let go, and says how many are under way.
    nonisolated private final class Copying: Sendable {
        let release = Flag()
        private let state = Mutex((running: 0, started: [URL]()))
        var running: Int { state.withLock { $0.running } }
        var started: [URL] { state.withLock { $0.started } }

        @Sendable func copy(_ file: CardFile, into copies: CardCopies, stopping: Flag) async throws {
            state.withLock { $0.running += 1; $0.started.append(file.url) }
            defer { state.withLock { $0.running -= 1 } }
            await release.waitUntilSet()
            try await CopyAhead.copy(file, into: copies, stopping: stopping)
        }
    }

    private struct Card {
        let url: URL
        let files: [CardFile]
    }

    private let base = URL.testFolder.appending(path: "overlap-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var root: URL { base.appending(path: "Copied Ahead", directoryHint: .isDirectory) }

    private func card(_ name: String, files: Int = 2) throws -> Card {
        let url = base.appending(path: name, directoryHint: .isDirectory)
        let folder = url.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Card(url: url, files: try (1...files).map { n in
            let file = folder.appending(path: "\(name)\(n).RAF")
            try Data(repeating: UInt8(n), count: 1000 + n).write(to: file)
            return CardFile(url: file, size: Int64(1000 + n))
        })
    }

    private func copyAhead(_ copying: Copying) -> CopyAhead {
        CopyAhead(root: { [root] in root }, floor: 0, isAllowed: { _ in true }, copier: copying.copy)
    }

    private func start(_ copyAhead: CopyAhead, _ card: Card) async {
        await copyAhead.start(card: card.url, key: card.url.lastPathComponent) { card.files }
    }

    private func bytes(_ card: Card) -> Int64 { card.files.reduce(0) { $0 + $1.size } }

    /// One card pulled and the next opened while a copy off the first hasn't given up yet.
    @Test func closingACardLeavesTheNextOneAlone() async throws {
        let copying = Copying()
        let copyAhead = copyAhead(copying)
        let a = try card("A"), b = try card("B")
        await start(copyAhead, a)
        try await until("A is being copied") { copying.running == 1 }
        let closing = Task { await copyAhead.close(a.url) }
        await Task.yield()
        let opening = Task { await start(copyAhead, b) }
        await Task.yield()
        copying.release.set(true)
        await closing.value
        await opening.value
        try await until("B is copied") { copyAhead.state == .done }
        #expect(copyAhead.copiedBytes(of: b.files) == bytes(b))
    }

    /// The same card pulled and put straight back.
    @Test func closingACardLeavesItAloneOnceOpenedAgain() async throws {
        let copying = Copying()
        let copyAhead = copyAhead(copying)
        let a = try card("A")
        await start(copyAhead, a)
        try await until("A is being copied") { copying.running == 1 }
        let closing = Task { await copyAhead.close(a.url) }
        await Task.yield()
        let opening = Task { await start(copyAhead, a) }
        await Task.yield()
        copying.release.set(true)
        await closing.value
        await opening.value
        try await until("A is copied") { copyAhead.state == .done }
        #expect(copyAhead.copiedBytes(of: a.files) == bytes(a))
    }

    @Test func onlyTheCardOpenedLastIsCopiedAndItCanBeStopped() async throws {
        let copying = Copying()
        let copyAhead = copyAhead(copying)
        let a = try card("A"), b = try card("B"), c = try card("C")
        await start(copyAhead, a)
        try await until("A is being copied") { copying.running == 1 }
        let starts = [b, c].map { card in Task { await start(copyAhead, card) } }
        for _ in 0..<5 { await Task.yield() }
        copying.release.set(true)
        for start in starts { await start.value }
        try await until("C is copied") { copyAhead.state == .done }
        #expect(copyAhead.copiedBytes(of: c.files) == bytes(c))
        #expect(copying.started.allSatisfy { !$0.lastPathComponent.hasPrefix("B") })

        // Stopping waits for whatever runs, even if it began while something else was being stopped.
        copying.release.set(false)
        let d = try card("D"), e = try card("E")
        await start(copyAhead, d)
        try await until("D is being copied") { copying.running == 1 }
        let next = Task { await start(copyAhead, e) }
        await Task.yield()
        let stop = Task { await copyAhead.stop() }
        await Task.yield()
        copying.release.set(true)
        await next.value
        await stop.value
        #expect(copying.running == 0)
        #expect(copyAhead.state != .copying)
        let started = copying.started.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(copying.started.count == started)
    }

    /// The NAS check can end after Import was pressed.
    @Test func aCardBeingImportedIsNotCopiedAheadAsWell() async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let a = try card("A")
        await copyAhead.beginImport(of: a.url, key: "A")
        await start(copyAhead, a)
        try await Task.sleep(for: .milliseconds(100))
        #expect(copying.started.isEmpty)
        // Another card has come to be where it was.
        await copyAhead.start(card: a.url, key: "B") { a.files }
        try await until("B is copied") { copyAhead.state == .done }
        #expect(copying.started.count == 2)
        await copyAhead.close(a.url)
        await copyAhead.endImport(succeeded: true)
    }

    @Test(arguments: [false, true])
    func aCardHeldOffByItsImportIsCopiedAheadIfThatFails(closed: Bool) async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let a = try card("A")
        await copyAhead.beginImport(of: a.url, key: "A")
        await start(copyAhead, a)
        if closed { await copyAhead.close(a.url) }
        await copyAhead.endImport(succeeded: false)
        if closed {
            try await Task.sleep(for: .milliseconds(100))
            #expect(copying.started.isEmpty)
        } else {
            try await until("A is copied") { copyAhead.state == .done }
            #expect(copyAhead.copiedBytes(of: a.files) == bytes(a))
        }
    }

    /// The plan of the first stays on screen.
    @Test(arguments: [false, true])
    func aCardIsImportedFromItsCopiesAfterAnotherWasOpened(succeeds: Bool) async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let a = try card("A"), b = try card("B")
        for card in [a, b] {
            await start(copyAhead, card)
            try await until("it's copied") { copyAhead.state == .done && copyAhead.copiedBytes(of: card.files) == bytes(card) }
        }
        await copyAhead.beginImport(of: a.url, key: "A")
        #expect(try copyAhead.take(a.files[0], to: base.appending(path: "Staging/1.RAF")) == FileTransfer.hash(of: a.files[0].url))
        await copyAhead.endImport(succeeded: succeeds)
        let left = CardCopies(card: a.url, key: "A", root: root)
        // Nothing else has the second.
        #expect(a.files.map(left.has) == [!succeeds, true])
        #expect(copyAhead.copiedBytes(of: b.files) == bytes(b))
    }

    @Test func aCardOpenedAgainAsItsImportEndsIsNotSaidToHaveCopiesThatAreGone() async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let a = try card("A", files: 200)
        await start(copyAhead, a)
        try await until("A is copied") { copyAhead.state == .done }
        await copyAhead.beginImport(of: a.url, key: "A")
        #expect(a.files.allSatisfy { copyAhead.take($0, to: base.appending(path: "Staging/\($0.url.lastPathComponent)")) != nil })
        copying.release.set(false)
        let ending = Task { await copyAhead.endImport(succeeded: true) }
        await Task.yield()
        await start(copyAhead, a)
        await ending.value
        #expect(copyAhead.copiedBytes(of: a.files) == 0)
        #expect(a.files.allSatisfy { CopyAhead.localCopy(of: $0.url) == nil })
        copying.release.set(true)
        await copyAhead.stop()
    }

    @Test func aSecondCardCostsNeitherItsCopies() async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let a = try card("A"), b = try card("B")
        await start(copyAhead, a)
        try await until("A is copied") { copyAhead.state == .done }
        await copyAhead.beginImport(of: a.url, key: "A")
        #expect(copyAhead.take(a.files[0], to: base.appending(path: "Staging/1.RAF")) != nil)
        await start(copyAhead, b)
        try await until("B is copied") { copyAhead.state == .done && copyAhead.copiedBytes(of: b.files) == bytes(b) }
        #expect(try copyAhead.take(a.files[1], to: base.appending(path: "Staging/2.RAF")) == FileTransfer.hash(of: a.files[1].url))
        await copyAhead.endImport(succeeded: true)
        #expect(!CardCopies(card: a.url, key: "A", root: root).folder.fileExists)
        #expect(copyAhead.copiedBytes(of: b.files) == bytes(b))
        await copyAhead.beginImport(of: b.url, key: "B")
        #expect(b.files.allSatisfy { copyAhead.take($0, to: base.appending(path: "Staging/\($0.url.lastPathComponent)")) != nil })
    }

    @Test func aFailedImportKeepsTheCopiesItTook() async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let a = try card("A")
        await start(copyAhead, a)
        try await until("A is copied") { copyAhead.state == .done }
        await copyAhead.beginImport(of: a.url, key: "A")
        #expect(copyAhead.take(a.files[0], to: base.appending(path: "Staging/1.RAF")) != nil)
        await copyAhead.endImport(succeeded: false)
        try FileManager.default.removeItem(at: base.appending(path: "Staging/1.RAF"))
        #expect(copyAhead.copiedBytes(of: a.files) == bytes(a))
        let saved = CardCopies(card: a.url, key: "A", root: root)
        #expect(a.files.map(saved.has) == [true, true])
        await copyAhead.beginImport(of: a.url, key: "A")
        #expect(a.files.map { copyAhead.take($0, to: base.appending(path: "Again/\($0.url.lastPathComponent)")) != nil } == [true, true])
    }

    @Observable
    final class Sorting {
        @ObservationIgnored var timesAsked = 0
        var left: [CardFile]
        init(_ files: [CardFile]) { left = files }
        func ask() -> [CardFile] {
            timesAsked += 1
            return left
        }
    }

    /// Asking goes over every shot on the card, and the manifest lists them all.
    @Test func theCardIsOnlyGoneOverAgainWhenItsSortingChanges() async throws {
        let copying = Copying()
        let manifests = Mutex<[FileStamp?]>([])
        let card = try card("A", files: 20)
        let manifest = CardCopies(card: card.url, key: "A", root: root).folder.appending(path: CardCopies.manifestName)
        let copyAhead = CopyAhead(root: { [root] in root }, floor: 0, isAllowed: { _ in true }) { file, copies, stopping in
            manifests.withLock { $0.append(FileStamp(of: manifest)) }
            try await copying.copy(file, into: copies, stopping: stopping)
        }
        let sorting = Sorting(card.files)
        await copyAhead.start(card: card.url, key: "A", wanted: sorting.ask)
        try await until("the first is being copied") { copying.running == 1 }
        #expect(sorting.timesAsked == 1)
        // Found on the NAS meanwhile.
        sorting.left.removeLast()
        copying.release.set(true)
        try await until("the card is copied") { copyAhead.state == .done }
        #expect(sorting.timesAsked == 2)
        #expect(copying.started == card.files.dropLast().map(\.url))
        #expect(copyAhead.copiedBytes == card.files.dropLast().reduce(0) { $0 + $1.size })
        #expect(copyAhead.totalBytes == copyAhead.copiedBytes)
        let writes = manifests.withLock { stamps in zip(stamps, stamps.dropFirst()).count { $0 != $1 } }
        #expect(writes < 10)
        await copyAhead.stop()
        let saved = CardCopies(card: card.url, key: "A", root: root)
        #expect(card.files.dropLast().allSatisfy(saved.has))
    }

    /// A past import is shown, and the card can be swapped for one of the same name meanwhile.
    @Test func copiesDoNotStandInForTheCardOnceStopped() async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let card = try card("A")
        await start(copyAhead, card)
        try await until("both are copied") { copyAhead.state == .done }
        #expect(CopyAhead.localCopy(of: card.files[0].url) != nil)
        await copyAhead.stop()
        #expect(CopyAhead.localCopy(of: card.files[0].url) == nil)
        await start(copyAhead, card)
        #expect(CopyAhead.localCopy(of: card.files[0].url) != nil)
        await copyAhead.close()
    }

    /// As when a card was erased and its camera numbers from 1 again.
    @Test func aCopyOfAnEarlierFileIsNotTakenForTheOneThereNow() async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let card = try card("A")
        await start(copyAhead, card)
        try await until("both are copied") { copyAhead.state == .done }
        await copyAhead.close()
        let url = card.files[0].url, earlier = try Data(contentsOf: url)
        // Of the same size, as uncompressed files are.
        let later = Data(repeating: 99, count: earlier.count)
        try later.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: url.path(percentEncoded: false))

        copying.release.set(false)
        await start(copyAhead, card)
        #expect(CopyAhead.localCopy(of: url) == nil)
        #expect(CopyAhead.localCopy(of: card.files[1].url) != nil)
        #expect(copyAhead.copiedBytes(of: card.files) == card.files[1].size)
        let copy = CardCopies(card: card.url, key: "A", root: root).url(of: card.files[0])
        #expect(try Data(contentsOf: copy) == earlier)

        copying.release.set(true)
        try await until("it's copied again") { copyAhead.state == .done }
        #expect(copyAhead.copiedBytes(of: card.files) == bytes(card))
        await copyAhead.close()
        await start(copyAhead, card)
        let local = try #require(CopyAhead.localCopy(of: url))
        #expect(try Data(contentsOf: local) == later)
        await copyAhead.close()
    }

    /// As the version before saved them.
    private struct UndatedEntry: Codable {
        let size: Int64
        let modified: Date?
        let hash: String
    }

    /// Such as of shots found on the NAS since, on a card that's opened every other day.
    @Test(arguments: [false, true]) func copiesNoLongerWantedAreRemovedAfterSomeDays(undated: Bool) async throws {
        let copying = Copying()
        copying.release.set(true)
        let copyAhead = copyAhead(copying)
        let card = try card("A")
        await start(copyAhead, card)
        try await until("both are copied") { copyAhead.state == .done }
        await copyAhead.close()
        let folder = CardCopies(card: card.url, key: "A", root: root).folder, manifest = folder.appending(path: CardCopies.manifestName)
        let old = try #require(JSONFile.read([String: UndatedEntry].self, from: manifest))
        #expect(old.count == 2)
        if undated { try JSONFile.write(old, to: manifest) }
        try CardCopies.age(folder, days: 2)
        CopyAhead.removeStale(in: root)

        await copyAhead.start(card: card.url, key: "A") { [card.files[0]] }
        try await until("there's nothing to copy") { copyAhead.state == .done }
        #expect(copyAhead.copiedBytes(of: card.files) == bytes(card))
        await copyAhead.close()
        try CardCopies.age(folder, days: 2)
        CopyAhead.removeStale(in: root)
        let left = CardCopies(card: card.url, key: "A", root: root)
        #expect(left.has(card.files[0]) && left.url(of: card.files[0]).fileExists)
        #expect(!left.has(card.files[1]) && !left.url(of: card.files[1]).fileExists)

        try CardCopies.age(folder, days: 2)
        CopyAhead.removeStale(in: root)
        #expect(!folder.fileExists)
    }

    /// Its card may never be read again.
    @Test(arguments: [false, true]) func copiesForAnImportCutOffOrFailedAreKeptFromThen(cutOff: Bool) async throws {
        let copying = Copying()
        copying.release.set(true)
        let before = copyAhead(copying)
        let card = try card("A", files: 3)
        await start(before, card)
        try await until("all are copied") { before.state == .done }
        await before.close()
        let folder = CardCopies(card: card.url, key: "A", root: root).folder
        try CardCopies.age(folder, days: 2)

        let copyAhead = copyAhead(copying)
        #expect(await copyAhead.beginImport(of: card.url, key: "A", taking: Array(card.files.prefix(2))))
        if !cutOff { await copyAhead.endImport(succeeded: false) }
        try CardCopies.age(folder, days: 2)
        CopyAhead.removeStale(in: root)
        let left = CardCopies(card: card.url, key: "A", root: root)
        #expect(card.files.map(left.has) == [true, true, true])
        #expect(card.files.map { left.url(of: $0).fileExists } == [true, true, true])
    }
}

extension ImporterEraseTests {
    private var copies: URL { card.deletingLastPathComponent().appending(path: "Copied Ahead", directoryHint: .isDirectory) }

    /// What tells a file that was moved from one copied again.
    private func fileNumber(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.systemFileNumber] as? Int
    }

    /// The suite's card copied ahead, with the last shot rejected.
    private func copiedAhead(copier: @escaping CopyAhead.Copier = CopyAhead.copy) async throws -> (CopyAhead, CardSession) {
        // Named as its files are listed, as a card in /Volumes is: the Mac's temporary folder is behind a symlink.
        let card = URL(filePath: try #require(card.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath), directoryHint: .isDirectory)
        let root = copies
        let copyAhead = CopyAhead(root: { root }, floor: 0, isAllowed: { _ in true }, copier: copier)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        rejects.set(session.items.filter { $0.stem == "DSCF0003" }, rejected: true)
        let files = session.items.flatMap(\.files)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the card is copied ahead") { copyAhead.state == .done }
        return (copyAhead, session)
    }

    private func importer(_ copyAhead: CopyAhead) -> Importer {
        Importer(eraseSetting: { .never }, copyAhead: copyAhead) { _, _ in }
    }

    /// Nothing is read from the card then, so nothing else made the import wait.
    @Test func importingWhatWasCopiedAheadLetsTheWindowDraw() async throws {
        for n in 4...9 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        let (copyAhead, session) = try await copiedAhead()
        let folder = try #require(FileManager.default.contentsOfDirectory(at: copies, includingPropertiesForKeys: nil).first)
        let copied = try Dictionary(uniqueKeysWithValues: (1...9).map { n in
            ("DSCF000\(n).JPG", try fileNumber(folder.appending(path: "DCIM/100_FUJI/DSCF000\(n).JPG")))
        })
        let importer = importer(copyAhead)
        // What the window would show, each time it got the chance.
        var seen: Set<Int64> = []
        importer.start(ImportPlan(session: session), eraseMode: .never)
        while importer.step == .copying {
            seen.insert(importer.copiedBytes)
            await Task.yield()
        }
        #expect(importer.step == .choosing)
        #expect(seen.count >= 6)
        let job = try #require(importer.jobs.first)
        #expect(job.entries.count == 8)
        for entry in job.entries {
            #expect(try fileNumber(job.stagedURL(of: entry)) == copied[entry.originalName])
            #expect(try FileTransfer.hash(of: job.stagedURL(of: entry)) == entry.hash)
            #expect(try FileTransfer.hash(of: URL(filePath: entry.cardPath)) == entry.hash)
        }
        let bin = try #require(RejectedBin.folder(of: job))
        #expect(try Data(contentsOf: bin.appending(path: "DCIM/100_FUJI/DSCF0003.JPG")) == Bench.bytes(3))
    }

    @Test func aCardPulledWhileItsCopiesAreTakenEndsTheImport() async throws {
        for n in 4...9 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        let (copyAhead, session) = try await copiedAhead()
        let importer = importer(copyAhead)
        importer.start(ImportPlan(session: session), eraseMode: .never)
        try await until("the first bytes are copied", every: .zero) { importer.step != .copying || importer.copiedBytes > 0 }
        importer.cardRemoved(try #require(session.source))
        try await until("the import ends") { importer.step != .copying }
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(importer.jobs.isEmpty)
        #expect(ImportRecord.all().isEmpty)
        #expect(copyAhead.copiedBytes(of: session.items.flatMap(\.files)) == 9_000_000)
    }

    /// Imports what was copied ahead and erases the card as `mode` has it, to the end.
    private func importAndErase(_ copyAhead: CopyAhead, _ session: CardSession, _ mode: EraseMode) async throws -> Importer {
        if mode == .afterUpload { try connectNAS() }
        let importer = Importer(retryDelay: .milliseconds(20), eraseSetting: { mode }, copyAhead: copyAhead, notify: { _, _ in }, ejectsCard: { false })
        importer.start(ImportPlan(session: session), eraseMode: mode, asks: false)
        try await until("the card is copied") { importer.step == .idle }
        if mode == .afterUpload { importer.startWorking() }
        try await until("the card is erased") { importer.jobs.first?.card != nil }
        return importer
    }

    /// Nothing is read from the card to import it, so erasing is what reads it again.
    @Test(arguments: [EraseMode.now, .afterUpload]) func aCardCopiedAheadIsErasedOnceReadAgain(mode: EraseMode) async throws {
        let (copyAhead, session) = try await copiedAhead()
        let importer = try await importAndErase(copyAhead, session, mode)
        let job = try #require(importer.jobs.first)
        #expect(job.card == .erased)
        #expect(job.eraseReport?.erasedShots == 3)
        #expect(left == [])
        for entry in job.entries { #expect(try FileTransfer.hash(of: job.stagedURL(of: entry)) == entry.hash) }
        await importer.retire()
    }

    /// A reader that gave wrong bytes once, without an error, while the card was copied ahead: the copy
    /// matches its own record, and the card's file still has the size and date it was copied with.
    @Test(arguments: [EraseMode.now, .afterUpload]) func aShotMisreadWhenCopiedAheadStaysOnTheCard(mode: EraseMode) async throws {
        let wrong = Bench.bytes(1, differingBetweenSamples: true)
        let (copyAhead, session) = try await copiedAhead { file, copies, stopping in
            guard file.url.lastPathComponent == "DSCF0001.JPG" else { return try await CopyAhead.copy(file, into: copies, stopping: stopping) }
            let misread = copies.folder.appending(path: ".misread-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: copies.folder, withIntermediateDirectories: true)
            try wrong.write(to: misread)
            defer { try? FileManager.default.removeItem(at: misread) }
            try copies.add(misread, of: file, modified: try CardCopies.modificationDate(of: file.url), hash: try FileTransfer.hash(of: misread))
        }
        let importer = try await importAndErase(copyAhead, session, mode)
        let job = try #require(importer.jobs.first)
        // The import took the copy made ahead, as it would have.
        let entry = try #require(job.entries.first { $0.originalName == "DSCF0001.JPG" })
        #expect(entry.hash == (try FileTransfer.hash(of: job.stagedURL(of: entry))))
        #expect(entry.hash != (try FileTransfer.hash(of: shot(1))))

        #expect(job.eraseReport?.kept == [KeptShot(shot: "DCIM/100_FUJI/DSCF0001", reason: .changedOnCard)])
        #expect(left == [1])
        #expect(try Data(contentsOf: shot(1)) == Bench.bytes(1))
        await importer.retire()
    }
}
