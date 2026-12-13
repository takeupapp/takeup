// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A destination that can be listed but fails to be read.
nonisolated private struct FailingNAS: ForwardingNAS {
    let base: MountedNAS
    var isConnected = true
    var code = POSIXErrorCode.EIO
    /// Called before each read fails.
    var onRead: @Sendable () -> Void = {}

    func connect() async throws { if !isConnected { throw UploadProblem.NotConnected() } }
    func hash(of path: String) async throws -> String {
        onRead()
        throw POSIXError(code)
    }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
    func fileURL(of path: String) -> URL? { nil }
}

struct CardEraserTests {
    @Test func offErasesNothingHoweverSafeItIs() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        let verdict = await bench.check([[file]], .never, entries: [try bench.entry(file, state: .uploaded, checkedWhole: true)], basis: [file.url: .imported(entry: 0)])
        #expect(verdict.erasable.isEmpty)
    }

    @Test func nowErasesOnlyWhatIsStagedHere() async throws {
        let bench = try Bench()
        let staged = try bench.cardFile("A.RAF", Bench.bytes(1))
        let gone = try bench.cardFile("B.RAF", Bench.bytes(2))
        let uncopied = try bench.cardFile("C.RAF", Bench.bytes(3))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.staging)
        let entries = [try bench.entry(staged, state: .staged), try bench.entry(gone, state: .staged)]

        let verdict = await bench.check([[staged], [gone], [uncopied]], .now, entries: entries,
                                        basis: [staged.url: .imported(entry: 0), gone.url: .imported(entry: 1)])

        #expect(verdict.erasable == [[staged.url]])
        #expect(verdict.kept.map(\.reason) == [.copyMissing, .noCopy])
        #expect(verdict.kept.first?.shot == "DCIM/100_FUJI/B")
    }

    @Test func nowRereadsBothCopiesWhenTheCardMayHaveBeenOut() async throws {
        let bench = try Bench()
        let changed = try bench.cardFile("A.RAF", Bench.bytes(1))
        let rotten = try bench.cardFile("B.RAF", Bench.bytes(2))
        let entries = [try bench.entry(changed, state: .staged), try bench.entry(rotten, state: .staged)]
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.staging)
        try bench.write(Bench.bytes(2, differingBetweenSamples: true), to: "Camera/B.RAF", in: bench.staging)
        try bench.write(Bench.bytes(1, differingBetweenSamples: true), to: "DCIM/100_FUJI/A.RAF", in: bench.card)

        let verdict = await bench.check([[changed], [rotten]], .now, entries: entries, rereads: true,
                                        basis: [changed.url: .imported(entry: 0), rotten.url: .imported(entry: 1)])

        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.changedOnCard, .copyMissing])
    }

    @Test func afterUploadTheCopyHereIsNeverEnough() async throws {
        let bench = try Bench()
        let waiting = try bench.cardFile("A.RAF", Bench.bytes(1))
        let sent = try bench.cardFile("B.RAF", Bench.bytes(2))
        for (file, seed) in [(waiting, UInt8(1)), (sent, 2)] { try bench.write(Bench.bytes(seed), to: "Camera/\(file.url.lastPathComponent)", in: bench.staging) }
        try bench.write(Bench.bytes(2), to: "Camera/B.RAF", in: bench.nas)
        let entries = [try bench.entry(waiting, state: .staged), try bench.entry(sent, state: .uploaded, checkedWhole: true)]

        let verdict = await bench.check([[waiting], [sent]], .afterUpload, entries: entries,
                                        basis: [waiting.url: .imported(entry: 0), sent.url: .imported(entry: 1)])

        #expect(verdict.erasable == [[sent.url]])
        #expect(verdict.kept.map(\.reason) == [.notUploaded])
    }

    @Test func aShotWithOneUnconfirmedFileStaysWhole() async throws {
        let bench = try Bench()
        let jpeg = try bench.cardFile("A.HIF", Bench.bytes(1))
        let raw = try bench.cardFile("A.RAF", Bench.bytes(2))
        try bench.write(Bench.bytes(1), to: "Camera/A.HIF", in: bench.nas)
        let entries = [try bench.entry(jpeg, state: .uploaded, checkedWhole: true), try bench.entry(raw, state: .staged)]
        let verdict = await bench.check([[jpeg, raw]], .afterUpload, entries: entries,
                                        basis: [jpeg.url: .imported(entry: 0), raw.url: .imported(entry: 1)])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept == [KeptShot(shot: "DCIM/100_FUJI/A", reason: .notUploaded)])
    }

    @Test func anUploadMissingOrResizedAtTheDestinationSinceKeepsItsShot() async throws {
        let bench = try Bench()
        let deleted = try bench.cardFile("A.RAF", Bench.bytes(1))
        let truncated = try bench.cardFile("B.RAF", Bench.bytes(2))
        try bench.write(Bench.bytes(2).prefix(10), to: "Camera/B.RAF", in: bench.nas)
        let entries = [try bench.entry(deleted, state: .uploaded, checkedWhole: true), try bench.entry(truncated, state: .uploaded, checkedWhole: true)]
        let verdict = await bench.check([[deleted], [truncated]], .afterUpload, entries: entries,
                                        basis: [deleted.url: .imported(entry: 0), truncated.url: .imported(entry: 1)])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.copyMissing, .copyDiffers])
        #expect(!verdict.lostDestination)
    }

    @Test(arguments: [EraseMode.now, .afterUpload])
    func aMatchingSampleIsNotEnoughForAShotAlreadyThere(mode: EraseMode) async throws {
        let bench = try Bench()
        let same = try bench.cardFile("A.RAF", Bench.bytes(1))
        let different = try bench.cardFile("B.RAF", Bench.bytes(2))
        let missing = try bench.cardFile("C.RAF", Bench.bytes(3))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        let copy = try bench.write(Bench.bytes(2, differingBetweenSamples: true), to: "Camera/B.RAF", in: bench.nas)
        #expect(try FileTransfer.sample(of: copy) == FileTransfer.sample(of: different.url))

        let verdict = await bench.check([[same], [different], [missing]], mode, basis: [
            same.url: .atDestination("Camera/A.RAF"), different.url: .atDestination("Camera/B.RAF"), missing.url: .atDestination("Camera/C.RAF"),
        ])

        #expect(verdict.erasable == [[same.url]])
        #expect(verdict.kept.map(\.reason) == [.copyDiffers, .copyMissing])
    }

    @Test func aDestinationThatCannotBeReadConfirmsNothing() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        let basis = [file.url: CardErase.Basis.atDestination("Camera/A.RAF")]

        let failing = await bench.check([[file]], .afterUpload, store: FailingNAS(base: MountedNAS(root: bench.nas)), basis: basis)
        #expect(failing.erasable.isEmpty)
        #expect(failing.kept.map(\.reason) == [.copyMissing])
        #expect(!failing.lostDestination)

        let lost = await bench.check([[file]], .afterUpload, store: FailingNAS(base: MountedNAS(root: bench.nas), isConnected: false), basis: basis)
        #expect(lost.erasable.isEmpty)
        #expect(lost.lostDestination)

        // Answering again by the time it's asked whether it's there.
        let late = await bench.check([[file]], .afterUpload, store: FailingNAS(base: MountedNAS(root: bench.nas), code: .ETIMEDOUT), basis: basis)
        #expect(late.erasable.isEmpty)
        #expect(late.lostDestination)
    }

    /// Opening the destination's own folder as a card: each file would otherwise confirm itself.
    @Test func aFileIsNotItsOwnCopy() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        let store = MountedNAS(root: bench.card)
        let there = await bench.check([[file]], .now, store: store, basis: [file.url: .atDestination("DCIM/100_FUJI/A.RAF")])
        #expect(there.erasable.isEmpty)
        #expect(there.kept.map(\.reason) == [.noCopy])

        var entry = ImportRecord.Entry(shot: "A", folder: "DCIM/100_FUJI", originalName: "A.RAF", size: file.size,
                                       hash: try FileTransfer.hash(of: file.url), state: .uploaded)
        entry.nasName = "A.RAF"
        entry.checkedWhole = true
        let imported = await bench.check([[file]], .afterUpload, entries: [entry], store: store, basis: [file.url: .imported(entry: 0)])
        #expect(imported.erasable.isEmpty)
    }

    @Test func aRejectIsErasedOnlyIfTheBinHoldsTheSameFile() async throws {
        let bench = try Bench()
        let kept = try bench.cardFile("A.RAF", Bench.bytes(1))
        let different = try bench.cardFile("B.RAF", Bench.bytes(2))
        let emptied = try bench.cardFile("C.RAF", Bench.bytes(3))
        try bench.write(Bench.bytes(1), to: "DCIM/100_FUJI/A.RAF", in: bench.bin)
        try bench.write(Bench.bytes(2, differingBetweenSamples: true), to: "DCIM/100_FUJI/B.RAF", in: bench.bin)
        let verdict = await bench.check([[kept], [different], [emptied]], .afterUpload,
                                        basis: [kept.url: .rejected, different.url: .rejected, emptied.url: .rejected])
        #expect(verdict.erasable == [[kept.url]])
        #expect(verdict.kept.map(\.reason) == [.copyDiffers, .copyMissing])
    }

    /// The card was used again meanwhile: same names, different shots.
    @Test func aDifferentShotUnderTheSameNameStays() async throws {
        let bench = try Bench()
        let sameSize = try bench.cardFile("A.RAF", Bench.bytes(1))
        let otherSize = try bench.cardFile("B.RAF", Bench.bytes(2))
        let entries = [try bench.entry(sameSize, state: .uploaded, checkedWhole: true), try bench.entry(otherSize, state: .uploaded, checkedWhole: true)]
        for (name, seed) in [("A.RAF", UInt8(1)), ("B.RAF", 2)] { try bench.write(Bench.bytes(seed), to: "Camera/\(name)", in: bench.nas) }
        try bench.write(Bench.bytes(9), to: "DCIM/100_FUJI/A.RAF", in: bench.card)
        try bench.write(Data([1]), to: "DCIM/100_FUJI/B.RAF", in: bench.card)
        let verdict = await bench.check([[sameSize], [otherSize]], .afterUpload, entries: entries,
                                        basis: [sameSize.url: .imported(entry: 0), otherSize.url: .imported(entry: 1)])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.changedOnCard, .changedOnCard])
    }

    @Test(arguments: [EraseMode.now, .afterUpload])
    func uploadsFromBeforeReadBacksWereRecordedAreComparedInFull(mode: EraseMode) async throws {
        let bench = try Bench()
        let same = try bench.cardFile("A.RAF", Bench.bytes(1))
        let different = try bench.cardFile("B.RAF", Bench.bytes(2))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        try bench.write(Bench.bytes(2, differingBetweenSamples: true), to: "Camera/B.RAF", in: bench.nas)
        // Still staged here too, which is no reason to skip the comparison: it's deleted in days.
        try bench.write(Bench.bytes(2), to: "Camera/B.RAF", in: bench.staging)
        let entries = [try bench.entry(same, state: .uploaded), try bench.entry(different, state: .uploaded)]
        let verdict = await bench.check([[same], [different]], mode, entries: entries,
                                        basis: [same.url: .imported(entry: 0), different.url: .imported(entry: 1)])
        #expect(verdict.erasable == [[same.url]])
        #expect(verdict.kept.map(\.reason) == [.copyDiffers])
    }

    @Test func aMissingCardIsNotTakenForAnErasedOne() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try FileManager.default.removeItem(at: bench.card)
        let verdict = await bench.check([[file]], .afterUpload, basis: [file.url: .rejected])
        #expect(verdict.cardMissing)
        #expect(verdict.erasable.isEmpty)
    }

    @Test func aCardPulledDuringTheCheckIsMissing() async throws {
        let bench = try Bench()
        let files = try (1...3).map { try bench.cardFile("\($0).RAF", Bench.bytes(UInt8($0))) }
        for n in 1...3 { try bench.write(Bench.bytes(UInt8(n)), to: "Camera/\(n).RAF", in: bench.nas) }
        let card = bench.card
        let store = FailingNAS(base: MountedNAS(root: bench.nas), onRead: { try? FileManager.default.removeItem(at: card) })
        let verdict = await bench.check(files.map { [$0] }, .afterUpload, store: store,
                                        basis: Dictionary(uniqueKeysWithValues: files.map { ($0.url, .atDestination("Camera/\($0.url.lastPathComponent)")) }))
        #expect(verdict.cardMissing)
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.isEmpty)
    }

    @Test func aFileThatCannotBeDeletedIsReportedAndNotCountedAsErased() async throws {
        let bench = try Bench()
        let locked = try bench.cardFile("A.RAF", Bench.bytes(1))
        let free = CardFile(url: try bench.write(Bench.bytes(2), to: "DCIM/101_FUJI/B.RAF", in: bench.card), size: 1_000_000)
        let folder = locked.url.deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        let deletion = await bench.delete([[locked.url], [free.url]])

        #expect(deletion.failed == ["DCIM/100_FUJI/A.RAF"])
        #expect(deletion.erasedShots == 1)
        #expect(locked.url.fileExists)
        #expect(!free.url.fileExists)
        let report = EraseReport(erasedShots: deletion.erasedShots, kept: [], failed: deletion.failed, interrupted: deletion.interrupted)
        #expect(report.outcome == .partlyErased)
    }

    @Test func deletingStopsWhenTheCardGoes() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        let verdict = bench.verdict([[file.url]])
        try FileManager.default.removeItem(at: bench.card)
        let deletion = await CardEraser.delete(verdict, from: bench.card, volume: nil, gone: Flag())
        #expect(deletion.interrupted)
        #expect(deletion.erasedShots == 0)
        #expect(deletion.failed.isEmpty)
    }

    @Test func nothingIsDeletedOnceTheCardHasGoneOrIsAnother() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        let gone = Flag()
        gone.set(true)
        #expect(await bench.delete([[file.url]], gone: gone).interrupted)
        #expect(await bench.delete([[file.url]], volume: "another card's").interrupted)
        #expect(file.url.fileExists)
    }

    @Test func aShotChangedAfterItWasConfirmedStaysWhole() async throws {
        let bench = try Bench()
        let jpeg = try bench.cardFile("A.HIF", Bench.bytes(1))
        let raw = try bench.cardFile("A.RAF", Bench.bytes(2))
        let replaced = try bench.cardFile("B.RAF", Bench.bytes(3))
        let same = try bench.cardFile("C.RAF", Bench.bytes(4))
        let date = Date(timeIntervalSince1970: 1_000_000)
        func setDate(_ url: URL) throws { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false)) }
        try setDate(replaced.url)
        let verdict = bench.verdict([[jpeg.url, raw.url], [replaced.url], [same.url]])
        // Same name, size and date, but another file.
        try FileManager.default.removeItem(at: replaced.url)
        try bench.cardFile("B.RAF", Bench.bytes(5))
        try setDate(replaced.url)
        try setDate(raw.url)

        let deletion = await CardEraser.delete(verdict, from: bench.card, volume: nil, gone: Flag())

        #expect(deletion.kept == ["A", "B"].map { KeptShot(shot: "DCIM/100_FUJI/\($0)", reason: .changedOnCard) })
        #expect(deletion.erasedShots == 1)
        #expect(jpeg.url.fileExists && raw.url.fileExists && replaced.url.fileExists && !same.url.fileExists)
    }

    @Test(arguments: [false, true])
    func aCardWithAnotherVolumeIDIsMissing(another: Bool) async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try bench.write(Bench.bytes(1), to: "DCIM/100_FUJI/A.RAF", in: bench.bin)
        let store = MountedNAS(root: bench.nas)
        let volume = another ? "another card's" : CardErase.volumeID(of: bench.card)
        let erase = CardErase(card: bench.card, volume: volume, mode: .now, destination: Destination(), shots: [[file]], checksCardFiles: false) { _ in .rejected }
        let verdict = await CardEraser.check(erase, against: .init(entries: [], staging: bench.staging, uploads: store, destination: store, bins: [bench.bin]))
        #expect(verdict.cardMissing == another)
        #expect(verdict.erasable.isEmpty == another)
    }

    /// With no ID to tell the card by, only reading it whole shows it's the one that was copied.
    @Test func aCardWithoutAVolumeIDIsReadAgainInFull() {
        func erase(_ volume: String?) -> CardErase {
            CardErase(card: URL(filePath: "/CARD"), volume: volume, mode: .now, destination: Destination(), shots: [], checksCardFiles: false) { _ in .nowhere }
        }
        #expect(erase(nil).checksCardFiles)
        #expect(!erase("id").checksCardFiles)
    }

    @Test func aFileChangedSinceItWasCopiedIsReadAgainBeforeErasingNow() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.staging)
        let entries = [try bench.entry(file, state: .staged)]
        let copied = ["DCIM/100_FUJI/A.RAF": try #require(FileStamp(of: file.url))]
        try bench.write(Bench.bytes(1, differingBetweenSamples: true), to: "DCIM/100_FUJI/A.RAF", in: bench.card)
        let erase = CardErase(card: bench.card, volume: CardErase.volumeID(of: bench.card) ?? "", mode: .now, destination: Destination(), shots: [[file]], checksCardFiles: false) { _ in .imported(entry: 0) }
        let store = MountedNAS(root: bench.nas)
        let verdict = await CardEraser.check(erase, against: .init(entries: entries, staging: bench.staging, uploads: store, destination: store, bins: [], copied: copied))
        #expect(verdict.kept.map(\.reason) == [.changedOnCard])
    }

    @Test func keepingEverythingIsNotErasing() {
        let kept = [KeptShot(shot: "A", reason: .copyDiffers)]
        #expect(EraseReport(erasedShots: 0, kept: kept, failed: [], interrupted: false).outcome == .notErased)
        #expect(EraseReport(erasedShots: 2, kept: kept, failed: [], interrupted: false).outcome == .erased)
        #expect(EraseReport(erasedShots: 2, kept: [], failed: [], interrupted: true).outcome == .partlyErased)
    }

    @Test func recordsFromBeforeErasingWaitedStillLoadAndEraseNothing() throws {
        let json = #"{"id":"6F1B2C3D-0000-4000-8000-000000000002","started":0,"finished":5,"cardName":"CARD","shots":1,"rejectedShots":0,"card":"erased","keptOnCard":2,"entries":[{"shot":"DSCF0001","folder":"Camera","originalName":"DSCF0001.HIF","size":1,"hash":"x","nasName":"DSCF0001.HIF","state":"uploaded"}]}"#
        let record = try JSONDecoder().decode(ImportRecord.self, from: Data(json.utf8))
        #expect(record.card == .erased)
        #expect(record.keptOnCard == 2)
        #expect(!record.erasesWhenUploaded)
        #expect(record.entries[0].checkedWhole == nil)
    }
}
