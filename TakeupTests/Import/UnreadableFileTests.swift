// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A card that can't be read in places: the rest is imported, and what couldn't be copied is never erased.
extension ImporterEraseTests {
    private var copies: URL { card.deletingLastPathComponent().appending(path: "Copied Ahead", directoryHint: .isDirectory) }
    private func name(_ n: Int) -> String { "DCIM/100_FUJI/DSCF000\(n).JPG" }

    private func allow(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path(percentEncoded: false))
    }

    private func importer(copyFile: @escaping Importer.Copying = Importer.copyFile(_:to:progress:), setting: @escaping () -> EraseMode = { .now }) -> Importer {
        let root = copies
        return Importer(seesCards: true, retryDelay: .milliseconds(20), copyFile: copyFile, eraseSetting: setting,
                        copyAhead: CopyAhead(root: { root }, floor: 0, isAllowed: { _ in true })) { _, _ in }
    }

    private func start(_ importer: Importer, _ mode: EraseMode, rejecting: [Int] = []) async throws {
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        rejects.set(session.items.filter { item in rejecting.contains { item.stem == "DSCF000\($0)" } }, rejected: true)
        importer.start(ImportPlan(session: session), eraseMode: mode)
        try await until("the card is copied") { importer.step != .copying }
    }

    @Test(arguments: [1, 2, 3]) func aFileThatCannotBeReadIsLeftOutAndNeverErased(bad: Int) async throws {
        let importer = importer()
        try allow(0, shot(bad))
        try await start(importer, .now, rejecting: [3])
        try #require(importer.step == .choosing)
        let job = try #require(importer.jobs.first)
        #expect(job.unread == [name(bad)])
        #expect(ImportRecord.all().first?.unread == [name(bad)])
        #expect(job.entries.count == (bad == 3 ? 2 : 1))
        #expect(job.shots == job.entries.count)
        #expect(job.rejectedShots == (bad == 3 ? 0 : 1))
        #expect(importer.shotsOnCard == 2)
        #expect(importer.copiedBytes == importer.copyTotal)

        // It can be read by the time it's erased, but there's still no copy of it.
        try allow(0o644, shot(bad))
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [bad])
        #expect(try Data(contentsOf: shot(bad)) == Bench.bytes(UInt8(bad)))
        #expect(importer.jobs.first?.eraseReport?.kept.count == 1)
    }

    @Test func itIsNotErasedOnceTheRestIsUploadedEither() async throws {
        try connectNAS()
        let importer = importer(setting: { .afterUpload })
        try allow(0, shot(2))
        try await start(importer, .afterUpload)
        try #require(importer.step == .choosing)
        try allow(0o644, shot(2))
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the card is erased") { importer.jobs.first?.eraseReport != nil }
        #expect(left == [2])
        await importer.retire()
    }

    /// The other file of the shot was imported, but a shot is only ever erased whole.
    @Test func aShotWithAFileThatCannotBeReadStaysWhole() async throws {
        let raw = shot(2).deletingPathExtension().appendingPathExtension("RAF")
        try Bench.bytes(20).write(to: raw)
        try allow(0, raw)
        let importer = importer()
        try await start(importer, .now)
        try #require(importer.step == .choosing)
        #expect(importer.jobs.first?.shots == 3)
        #expect(importer.jobs.first?.entries.count == 3)
        #expect(importer.shotsOnCard == 2)
        try allow(0o644, raw)
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [2] && raw.fileExists)
    }

    @Test func aFileReadAtTheSecondTryIsImported() async throws {
        let tries = Mutex(0)
        let importer = importer(copyFile: { source, destination, progress in
            if source.lastPathComponent == "DSCF0002.JPG", tries.withLock({ $0 += 1; return $0 }) == 1 {
                progress(500_000)
                throw FileTransfer.Unreadable(underlying: POSIXError(.EIO))
            }
            return try await Importer.copyFile(source, to: destination, progress: progress)
        })
        try await start(importer, .now)
        #expect(importer.step == .choosing)
        #expect(importer.jobs.first?.entries.count == 3)
        #expect(importer.jobs.first?.unread == nil)
        #expect(importer.copiedBytes == importer.copyTotal)
    }

    @Test func anUnreadableFileSaysWhyInTheSameWordsAsTheErrorUnderneath() {
        let why = CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: "/card/A.RAF"])
        let error: any Error = FileTransfer.Unreadable(underlying: why)
        #expect(error.localizedDescription == why.localizedDescription)
        #expect((error as NSError).localizedDescription == why.localizedDescription)
    }

    @Test func aCardOfWhichNothingCanBeReadFails() async throws {
        for n in 1...3 { try allow(0, shot(n)) }
        let importer = importer()
        try await start(importer, .now, rejecting: [3])
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(importer.jobs.isEmpty && ImportRecord.all().isEmpty)
        #expect(importer.keptCopies.isEmpty)
        for n in 1...3 { try allow(0o644, shot(n)) }
    }

    /// Each can take a minute to fail.
    @Test func aCardThatStopsBeingReadIsGivenUpOnAfterTenFiles() async throws {
        for n in 4...9 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        for n in 10...30 { try Bench.bytes(UInt8(n)).write(to: card.appending(path: "DCIM/100_FUJI/DSCF00\(n).JPG")) }
        let read = Mutex<[String]>([])
        let importer = importer(copyFile: { source, destination, progress in
            let count = read.withLock { $0.append(source.lastPathComponent); return $0.count }
            guard count <= 2 else { throw FileTransfer.Unreadable(underlying: POSIXError(.EIO)) }
            return try await Importer.copyFile(source, to: destination, progress: progress)
        })
        try await start(importer, .now)
        try #require(importer.step == .choosing)
        let reads = read.withLock { $0.count }
        // Two that worked, then ten tried twice.
        #expect(reads == 22)
        let job = try #require(importer.jobs.first)
        #expect(job.entries.count == 2 && job.shots == 2)
        #expect(job.unread?.count == 28)
        #expect(Set(job.unread ?? []).count == 28)
        #expect(importer.copiedBytes == importer.copyTotal)
        #expect(importer.copyTotal == 2_000_000)
    }

    /// It's then the card that has gone, which says nothing of its files.
    @Test func aCardPulledOutWhileBeingReadFailsTheImportAndKeepsItsCopies() async throws {
        let card = card, away = card.deletingLastPathComponent().appending(path: "pulled out")
        let reads = Mutex(0)
        let importer = importer(copyFile: { source, destination, progress in
            guard reads.withLock({ $0 += 1; return $0 }) == 3 else { return try await Importer.copyFile(source, to: destination, progress: progress) }
            try FileManager.default.moveItem(at: card, to: away)
            throw FileTransfer.Unreadable(underlying: POSIXError(.EIO))
        })
        try await start(importer, .now)
        guard case .failed(let message) = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(message.contains("was removed") && message.contains("2 files already copied are kept in Imports"))
        #expect(importer.jobs.isEmpty)
        #expect(importer.keptCopies.map(\.files) == [2])
        try FileManager.default.moveItem(at: away, to: card)
    }

    // MARK: Copies of failed imports

    /// The third file of three fails, for want of room say.
    private func failed() async throws -> Importer {
        try allow(0, shot(1))
        let importer = importer(copyFile: Self.copyOrFail)
        try await start(importer, .now)
        guard case .failed = importer.step else { throw POSIXError(.EINVAL) }
        try allow(0o644, shot(1))
        importer.dismiss()
        return importer
    }

    @Test func copiesOfAFailedImportAreListedUntilAnImportTakesThem() async throws {
        let importer = try await failed()
        let kept = try #require(importer.keptCopies.first)
        #expect(kept.cardName == "SANDCARD" && kept.files == 2 && kept.bytes == 2_000_000)

        // As after relaunching, months on.
        try CardCopies.age(kept.folder, days: 90)
        CopyAhead.removeStale(in: copies)
        let again = self.importer()
        again.startWorking()
        try await until("they're listed again") { again.keptCopies.map(\.files) == [2] }
        await again.retire()

        try await start(importer, .now)
        #expect(importer.step == .choosing)
        #expect(importer.jobs.first?.entries.count == 3)
        #expect(importer.keptCopies.isEmpty)
        #expect(!kept.folder.fileExists)
    }

    @Test func copiesOfAFailedImportCanBeExportedAndRemoved() async throws {
        let importer = try await failed()
        let kept = try #require(importer.keptCopies.first)
        let folder = card.deletingLastPathComponent().appending(path: "Exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let exported = try await importer.export(kept, to: folder)
        #expect(exported.total == 2)
        for n in 2...3 { #expect(try Data(contentsOf: folder.appending(path: name(n))) == Bench.bytes(UInt8(n))) }
        #expect(!folder.appending(path: CardCopies.manifestName).fileExists)
        #expect(importer.keptCopies == [kept])

        await importer.remove(kept)
        #expect(importer.keptCopies.isEmpty)
        #expect(!kept.folder.fileExists)
        #expect(left == [1, 2, 3])
    }

    /// The card was reformatted, and its camera numbers from 1 again.
    @Test func aKeptCopyIsNotLostToAnotherFileOfItsName() async throws {
        let importer = try await failed()
        try Bench.bytes(77).write(to: shot(2))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: shot(2).path(percentEncoded: false))
        try await start(importer, .now)
        #expect(importer.step == .choosing)
        let kept = try #require(importer.keptCopies.first)
        let files = CardCopies.files(in: kept.folder)
        #expect(files.count == 1)
        #expect(try Data(contentsOf: #require(files.first)) == Bench.bytes(2))
    }

    /// Left or erased, the card isn't done with until the user has seen what's still only on it.
    @Test(arguments: [EraseMode.now, .never]) func importingAsksAboutACardThatCouldNotAllBeRead(mode: EraseMode) async throws {
        let importer = importer()
        try allow(0, shot(2))
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        importer.start(ImportPlan(session: session), eraseMode: mode, asks: false)
        try await until("the card is copied") { importer.step != .copying }
        #expect(importer.step == .choosing)
        #expect(importer.jobs.first?.unread == [name(2)])
        try allow(0o644, shot(2))
        #expect(left == [1, 2, 3])
    }

    /// Its place on the card can't be read by the time it's imported, so the copy can't be matched to it.
    @Test func aCopyMadeAheadOfAFileThatCannotBeReadIsKept() async throws {
        let card = URL(filePath: try #require(card.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath), directoryHint: .isDirectory)
        let root = copies
        let copyAhead = CopyAhead(root: { root }, floor: 0, isAllowed: { _ in true })
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        let files = session.items.flatMap(\.files)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the card is copied ahead") { copyAhead.state == .done }
        let importer = Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: { .now }, copyAhead: copyAhead) { _, _ in }
        let plan = ImportPlan(session: session)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: shot(2).path(percentEncoded: false))
        try allow(0, shot(2))
        importer.start(plan, eraseMode: .now)
        try await until("the card is copied") { importer.step != .copying }
        try allow(0o644, shot(2))
        #expect(importer.step == .choosing)
        #expect(importer.jobs.first?.unread == [name(2)])
        let kept = try #require(importer.keptCopies.first)
        #expect(kept.files == 1)
        try CardCopies.age(kept.folder, days: 90)
        CopyAhead.removeStale(in: copies)
        #expect(try Data(contentsOf: kept.folder.appending(path: name(2))) == Bench.bytes(2))
    }

    /// The mark couldn't be made as the import began, or was removed with earlier copies since.
    @Test func whatAnImportCopiesIsMarkedAsKeptEvenIfThatFailedAtFirst() async throws {
        let copies = copies, card = card
        let importer = importer(copyFile: { source, destination, progress in
            if source.lastPathComponent == "DSCF0002.JPG" {
                let folder = copies.appending(path: CardCopies.folderName(card: card, key: await CardSession.cardKey(for: card)))
                try FileManager.default.removeItem(at: folder.appending(path: ".kept.json"))
            }
            return try await Self.copyOrFail(source, to: destination, progress: progress)
        })
        try allow(0, shot(1))
        try await start(importer, .now)
        try allow(0o644, shot(1))
        #expect(importer.keptCopies.map(\.files) == [2])
    }

    @Test func aCardWhoseCopiesAreBeingExportedIsImportedAfterwards() async throws {
        let importer = try await failed()
        let kept = try #require(importer.keptCopies.first)
        let folder = card.deletingLastPathComponent().appending(path: "Exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        let plan = ImportPlan(session: session)
        let exporting = Task { try await importer.export(kept, to: folder) }
        try await until("it's exporting") { importer.export != nil }
        importer.start(plan, eraseMode: .now)
        guard case .failed = importer.step else { Issue.record("Expected a refusal, got \(importer.step)"); return }
        #expect(try await exporting.value.total == 2)
        #expect(importer.keptCopies == [kept])
    }
}

extension CardEraserTests {
    /// The card stopped showing the raw file, which was never copied.
    @Test func aShotStaysWhenAFileWithNoCopyCannotBeSeen() async throws {
        let bench = try Bench()
        let jpeg = try bench.cardFile("A.JPG", Bench.bytes(1)), raw = try bench.cardFile("A.RAF", Bench.bytes(2))
        try bench.write(Bench.bytes(1), to: "Camera/A.JPG", in: bench.nas)
        try FileManager.default.removeItem(at: raw.url)
        let verdict = await bench.check([[jpeg, raw]], .now, basis: [jpeg.url: .atDestination("Camera/A.JPG")])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.noCopy])
    }
}
