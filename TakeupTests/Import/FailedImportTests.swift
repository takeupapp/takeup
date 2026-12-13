// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A card whose import fails may never be read again, so what had been copied from it by then may be
/// all there is.
extension ImporterEraseTests {
    private var copies: URL { card.deletingLastPathComponent().appending(path: "Copied Ahead", directoryHint: .isDirectory) }

    private func shots(in folder: URL) -> [String] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.map(\.lastPathComponent).filter { $0.hasSuffix(".JPG") && !$0.hasPrefix(".") }.sorted()
    }

    private func fileNumber(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.systemFileNumber] as? Int)
    }

    private func allow(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path(percentEncoded: false))
    }

    /// Nine shots, of which the third can't be read. It's rejected, so it's copied last.
    private func failingCard() async throws -> CardSession {
        for n in 4...9 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        // Named as its files are listed, as a real card is: the sandbox is behind a symlink.
        let card = URL(filePath: try #require(card.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath), directoryHint: .isDirectory)
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        rejects.set(session.items.filter { $0.stem == "DSCF0003" }, rejected: true)
        try allow(0, shot(3))
        return session
    }

    private func copyAhead() -> CopyAhead {
        let root = copies
        return CopyAhead(root: { root }, floor: 0, isAllowed: { _ in true })
    }

    private func importer(_ copyAhead: CopyAhead) -> Importer {
        Importer(seesCards: true, retryDelay: .milliseconds(20), copyFile: Self.copyOrFail, eraseSetting: { .never }, copyAhead: copyAhead) { _, _ in }
    }

    private func failImport(_ session: CardSession, with importer: Importer) async throws {
        importer.start(ImportPlan(session: session), eraseMode: .never)
        try await until("the import ends") { importer.step != .copying }
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(importer.jobs.isEmpty && ImportRecord.all().isEmpty)
    }

    /// As after relaunching: the manifest on disk is all there is.
    private func savedCopies(of session: CardSession) throws -> CardCopies {
        let card = try #require(session.source)
        return CardCopies(card: card, key: CardSession.cardKey(for: card), root: copies)
    }

    /// Nothing is cleared away at launch before there's been an import, as there are then no records to go by.
    private func makeImportsFolder() throws {
        try FileManager.default.createDirectory(at: ImportRecord.folder, withIntermediateDirectories: true)
    }

    /// Every shot but the third, whole and listed, and nowhere else.
    private func expectAllKept(_ session: CardSession) throws {
        let saved = try savedCopies(of: session)
        for file in session.items.flatMap(\.files) {
            let isBad = file.url.lastPathComponent == "DSCF0003.JPG"
            #expect(saved.has(file) == !isBad)
            if !isBad { #expect(try FileTransfer.hash(of: saved.url(of: file)) == FileTransfer.hash(of: file.url)) }
        }
        #expect(shots(in: ImportRecord.staging).isEmpty)
        #expect(shots(in: RejectedBin.root).isEmpty)
    }

    @Test func aFailedImportKeepsWhatWasCopiedAhead() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let copyAhead = copyAhead()
        let card = try #require(session.source), files = session.items.flatMap(\.files)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { copyAhead.state == .done }
        try #require(shots(in: copies).count == 8)

        let importer = importer(copyAhead)
        try await failImport(session, with: importer)
        try expectAllKept(session)
        #expect(copyAhead.copiedBytes(of: files) == 8_000_000)
        #expect(importer.unreadableImports.isEmpty)
    }

    /// Nothing was copied ahead, as with little space.
    @Test func aFailedImportKeepsWhatItCopiedItself() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        // Newest first, so it's in the bin by the time the third can't be read.
        rejects.set(session.items.filter { $0.stem == "DSCF0008" }, rejected: true)
        let importer = importer(copyAhead())
        try await failImport(session, with: importer)
        try expectAllKept(session)

        // Once the card can be read, another try takes them all and leaves one set of rejects.
        try allow(0o644, shot(3))
        let kept = try savedCopies(of: session)
        let numbers = try Dictionary(uniqueKeysWithValues: session.items.flatMap(\.files).filter(kept.has).map {
            ($0.url.lastPathComponent, try fileNumber(kept.url(of: $0)))
        })
        importer.dismiss()
        importer.start(ImportPlan(session: session), eraseMode: .never)
        try await until("the import ends") { importer.step != .copying }
        try #require(importer.step == .choosing)
        let job = try #require(importer.jobs.first)
        #expect(job.entries.count == 7)
        for entry in job.entries {
            #expect(try fileNumber(job.stagedURL(of: entry)) == numbers[entry.originalName])
            #expect(try FileTransfer.hash(of: job.stagedURL(of: entry)) == entry.hash)
            #expect(try FileTransfer.hash(of: URL(filePath: entry.cardPath)) == entry.hash)
        }
        #expect(shots(in: RejectedBin.root) == ["DSCF0003.JPG", "DSCF0008.JPG"])
        #expect(!kept.folder.fileExists)
    }

    @Test func aFileChangedSinceAFailedImportIsCopiedAgain() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let importer = importer(copyAhead())
        try await failImport(session, with: importer)
        try allow(0o644, shot(3))
        // Of the same size, as uncompressed files are.
        try Bench.bytes(99).write(to: shot(1))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: shot(1).path(percentEncoded: false))
        importer.dismiss()
        importer.start(ImportPlan(session: session), eraseMode: .never)
        try await until("the import ends") { importer.step != .copying }
        try #require(importer.step == .choosing)
        let job = try #require(importer.jobs.first)
        let entry = try #require(job.entries.first { $0.originalName == "DSCF0001.JPG" })
        #expect(try Data(contentsOf: job.stagedURL(of: entry)) == Bench.bytes(99))
        #expect(try FileTransfer.hash(of: shot(1)) == entry.hash)
    }

    /// As when this device is full. They stay where they are, and are told of now and after relaunching.
    @Test func copiesThatCannotBeKeptForAnotherTryAreNotDeleted() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        rejects.set(session.items.filter { $0.stem == "DSCF0008" }, rejected: true)
        // In the way of the folder.
        try Data().write(to: copies)
        let importer = importer(copyAhead())
        try await failImport(session, with: importer)
        #expect(shots(in: ImportRecord.staging).count == 7)
        #expect(shots(in: RejectedBin.root) == ["DSCF0008.JPG"])
        #expect(importer.unreadableImports.count == 1)

        let again = self.importer()
        again.startWorking()
        #expect(again.unreadableImports == importer.unreadableImports)
        #expect(shots(in: ImportRecord.staging).count == 7)
        await again.retire()
    }

    enum LastFile: CaseIterable {
        case kept
        /// It couldn't be kept, and that was noted.
        case marked
        /// Cut off before either, or there was no room to note it.
        case neither
    }

    /// By a quit or a crash, so the import got no record and nothing tidied up after it.
    @Test(arguments: LastFile.allCases)
    func copiesOutlastAnImportCutOffWhileCopying(last: LastFile) async throws {
        try makeImportsFolder()
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let card = try #require(session.source)
        let files = session.items.flatMap(\.files).filter { $0.url.lastPathComponent != "DSCF0003.JPG" }
        let copyAhead = copyAhead()
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { Array(files.dropLast()) }
        try await until("all but one are copied ahead") { copyAhead.state == .done }
        let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 8, rejectedShots: 0, entries: [])
        try record.beginStaging()
        await copyAhead.beginImport(of: card, key: CardSession.cardKey(for: card))
        for file in files.dropLast() {
            #expect(copyAhead.take(file, to: record.stagingFolder.appending(path: file.url.lastPathComponent)) != nil)
        }
        let file = try #require(files.last), url = record.stagingFolder.appending(path: file.url.lastPathComponent)
        let hash = try FileTransfer.copyVerified(file.url, to: url)
        switch last {
        case .kept:
            let made = CopyAhead.Taken(file: file, url: url, modified: try CardCopies.modificationDate(of: file.url), hash: hash)
            #expect(await copyAhead.keep([made]).isEmpty)
        case .marked: record.markOnlyCopies()
        case .neither: break
        }

        // Nor at the launch after.
        for _ in 1...2 {
            let again = importer(copyAhead)
            again.startWorking()
            #expect(again.unreadableImports == (last == .kept ? [] : [record.id]))
            #expect(shots(in: ImportRecord.staging).count == [.kept: 0, .marked: 8, .neither: 8][last])
            await again.retire()
        }
        let saved = try savedCopies(of: session)
        #expect(files.dropLast().allSatisfy(saved.has))
        #expect(saved.has(file) == (last == .kept))
        #expect(Set(shots(in: copies) + shots(in: ImportRecord.staging)).count == 8)
        await copyAhead.endImport(succeeded: false)
    }

    /// The same launch deletes other copies made ahead that have gone unused for days.
    @Test func copiesOfAnImportCutOffDaysAgoAreKept() async throws {
        try makeImportsFolder()
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let card = try #require(session.source), files = session.items.flatMap(\.files).filter { $0.url.lastPathComponent != "DSCF0003.JPG" }
        let copyAhead = copyAhead()
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { copyAhead.state == .done }
        let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 7, rejectedShots: 0, entries: [])
        try record.beginStaging()
        await copyAhead.beginImport(of: card, key: CardSession.cardKey(for: card), taking: files)
        for file in files {
            #expect(copyAhead.take(file, to: record.stagingFolder.appending(path: file.url.lastPathComponent)) != nil)
        }
        try CardCopies.age(try savedCopies(of: session).folder, days: 4)

        let again = importer(self.copyAhead())
        again.startWorking()
        CopyAhead.removeStale(in: copies)
        #expect(shots(in: copies).count == files.count)
        #expect(shots(in: ImportRecord.staging).isEmpty)
        #expect(again.unreadableImports.isEmpty)
        try await until("they're listed") { again.keptCopies.map(\.files) == [files.count] }
        await again.retire()
        await copyAhead.endImport(succeeded: false)
    }

    /// It moved copies made ahead, which the manifest went on listing.
    @Test func copiesStagedByAnEarlierVersionOutlastAnImportCutOff() async throws {
        try makeImportsFolder()
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let copyAhead = copyAhead()
        let card = try #require(session.source), files = session.items.flatMap(\.files)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { copyAhead.state == .done }
        let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 8, rejectedShots: 0, entries: [])
        try record.beginStaging()
        let ahead = try savedCopies(of: session)
        for file in files where ahead.has(file) {
            try FileManager.default.moveItem(at: ahead.url(of: file), to: record.stagingFolder.appending(path: file.url.lastPathComponent))
        }
        let again = importer(copyAhead)
        again.startWorking()
        #expect(shots(in: ImportRecord.staging).count == 8)
        #expect(again.unreadableImports == [record.id])
        await again.retire()
    }

    /// No import opens that folder, and it's emptied after a while.
    @Test func aStagedCopyWhoseOtherNameIsInTheRejectedBinStays() async throws {
        try makeImportsFolder()
        let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        try record.beginStaging()
        let staged = record.stagingFolder.appending(path: "A.JPG")
        try Data([1]).write(to: staged)
        let bin = RejectedBin.root.appending(path: "2026-11-19 14.05 SANDCARD", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: staged, to: bin.appending(path: "A.JPG"))
        let importer = importer(copyAhead())
        importer.startWorking()
        #expect(staged.fileExists)
        await importer.retire()
    }

    /// The card gets worse between two tries, and a folder that can't be read is listed as if it weren't there.
    @Test func anImportKeepsCopiesOfShotsItsCardNoLongerLists() async throws {
        let second = card.appending(path: "DCIM/101_FUJI", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        for n in 10...11 { try Bench.bytes(UInt8(n)).write(to: second.appending(path: "DSCF00\(n).JPG")) }
        let session = try await failingCard()
        defer {
            try? allow(0o644, shot(3))
            try? allow(0o755, second)
        }
        let copyAhead = copyAhead()
        let card = try #require(session.source), files = session.items.flatMap(\.files)
        try #require(files.count == 11)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { copyAhead.state == .done }
        let importer = importer(copyAhead)
        try await failImport(session, with: importer)

        try allow(0o644, shot(3))
        try allow(0, second)
        importer.dismiss()
        await session.open(card)
        try #require(session.items.count == 9)
        importer.start(ImportPlan(session: session), eraseMode: .never)
        try await until("the import ends") { importer.step != .copying }
        try #require(importer.step == .choosing)

        let saved = try savedCopies(of: session)
        try allow(0o755, second)
        for file in files {
            let isUnlisted = file.url.path(percentEncoded: false).contains("101_FUJI")
            #expect(saved.has(file) == isUnlisted)
            if isUnlisted { #expect(try FileTransfer.hash(of: saved.url(of: file)) == FileTransfer.hash(of: file.url)) }
        }
        #expect(shots(in: copies) == ["DSCF0010.JPG", "DSCF0011.JPG"])
    }

    /// As when it was copied with the disk full, so that after a quit nothing would list the copies.
    @Test func copiesWhoseListCannotBeSavedAreNotDeleted() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let copyAhead = copyAhead()
        let card = try #require(session.source), files = session.items.flatMap(\.files)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { copyAhead.state == .done }
        let folder = try savedCopies(of: session).folder
        // Its last save has to be over, not just the copying.
        await copyAhead.stop()
        try FileManager.default.removeItem(at: folder.appending(path: CardCopies.manifestName))
        try allow(0o555, folder)
        defer { try? allow(0o755, folder) }
        let importer = importer(copyAhead)
        try await failImport(session, with: importer)
        #expect(shots(in: ImportRecord.staging).count == 8)
        #expect(importer.unreadableImports.count == 1)
    }

    /// They're deleted some days after the manifest was last saved.
    @Test func copiesAreKeptFromWhenTheirImportBegan() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let copyAhead = copyAhead()
        let card = try #require(session.source), files = session.items.flatMap(\.files)
        await copyAhead.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { copyAhead.state == .done }
        await copyAhead.stop()
        let manifest = try savedCopies(of: session).folder.appending(path: CardCopies.manifestName)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-86_400)], ofItemAtPath: manifest.path(percentEncoded: false))
        #expect(await copyAhead.beginImport(of: card, key: CardSession.cardKey(for: card)))
        #expect(try #require(try CardCopies.modificationDate(of: manifest)) > .now.addingTimeInterval(-60))
        await copyAhead.endImport(succeeded: false)
    }

    @Test func aFailedImportRenewsTheCopiesItWasToTake() async throws {
        let session = try await failingCard()
        defer { try? allow(0o644, shot(3)) }
        let before = copyAhead()
        let card = try #require(session.source), files = session.items.flatMap(\.files)
        await before.start(card: card, key: CardSession.cardKey(for: card)) { files }
        try await until("the rest is copied ahead") { before.state == .done }
        await before.close()
        let folder = try savedCopies(of: session).folder
        try CardCopies.age(folder, days: 2)
        try await failImport(session, with: importer(copyAhead()))
        try CardCopies.age(folder, days: 2)
        CopyAhead.removeStale(in: copies)
        try expectAllKept(session)
    }
}

extension CopyAheadTests {
    /// Copied just before a crash, and the card can't be read since.
    @Test func aCopyNeverListedStaysUntilTheCardHasBeenReadAgain() async throws {
        let (card, root, file) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        let hash = try FileTransfer.copyVerified(file.url, to: store.url(of: file))
        let path = file.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        await #expect(throws: (any Error).self) { try await CopyAhead.copy(file, into: store, stopping: Flag()) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        #expect(try FileTransfer.hash(of: store.url(of: file)) == hash)

        try await CopyAhead.copy(file, into: store, stopping: Flag())
        #expect(store.has(file))
        #expect(try FileTransfer.hash(of: store.url(of: file)) == hash)
        // With nothing hidden left beside them.
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: store.folder.path(percentEncoded: false))) == ["DCIM", CardCopies.manifestName])
    }

    /// What the import has is of the file as it is now, and this one's of the file as it was.
    @Test func aCopyTheImportDoesNotHaveStaysWhenItIsComplete() throws {
        let (card, root, file) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        try copy(file, into: store)
        let staged = root.deletingLastPathComponent().appending(path: "Staging/DSCF0001.RAF")
        try FileTransfer.copyVerified(file.url, to: staged)
        #expect(store.discard([(file: file, url: staged)]) == 1)
        #expect(CardCopies(card: card, key: "card", root: root).has(file))
    }

    @Test func aCopyIsOnlyHeldWhileItIsTheSameFile() throws {
        let (card, root, file) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        let staged = root.deletingLastPathComponent().appending(path: "Staging/DSCF0001.RAF")
        let hash = try FileTransfer.copyVerified(file.url, to: staged)
        #expect(!store.holds(staged, as: file))
        try store.add(staged, of: file, modified: CardCopies.modificationDate(of: file.url), hash: hash)
        #expect(store.holds(staged, as: file))
        try FileManager.default.removeItem(at: store.url(of: file))
        try FileManager.default.copyItem(at: file.url, to: store.url(of: file))
        #expect(!store.holds(staged, as: file))

        let elsewhere = CardFile(url: root.appending(path: "elsewhere/DSCF0001.RAF"), size: file.size)
        #expect(throws: (any Error).self) { try store.add(staged, of: elsewhere, modified: nil, hash: hash) }
    }

    /// The card's file system can tell case apart where this device's doesn't.
    @Test func aFileDifferingOnlyInCaseDoesNotReplaceAnothersCopy() throws {
        let (card, root, file) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        try copy(file, into: store)
        let hash = try FileTransfer.hash(of: file.url)
        let staged = root.deletingLastPathComponent().appending(path: "Staging/other.RAF")
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: staged)
        let other = CardFile(url: file.url.deletingLastPathComponent().appending(path: "dscf0001.raf"), size: 1)
        // Nothing to replace where this device's does.
        guard store.url(of: other).fileExists else { return }
        #expect(throws: (any Error).self) { try store.add(staged, of: other, modified: nil, hash: "") }
        #expect(try FileTransfer.hash(of: store.url(of: file)) == hash)
    }
}
