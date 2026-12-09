import Foundation
import Synchronization
import Testing
@testable import Takeup

struct EraseModeTests {
    @Test func erasingIsOffUntilTurnedOn() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(EraseMode.saved(in: defaults) == .never)
        EraseMode.afterUpload.save(to: defaults)
        #expect(EraseMode.saved(in: defaults) == .afterUpload)
        defaults.set("something else", forKey: EraseMode.key)
        #expect(EraseMode.saved(in: defaults) == .never)
    }
}

/// A card, this device's staging and bins, and a destination, as folders.
struct Bench {
    let root = URL.testFolder.appending(path: "erase-\(UUID().uuidString)", directoryHint: .isDirectory)
    var card: URL { root.appending(path: "CARD", directoryHint: .isDirectory) }
    var staging: URL { root.appending(path: "Staging", directoryHint: .isDirectory) }
    var bin: URL { root.appending(path: "2026-11-19 14.05 CARD", directoryHint: .isDirectory) }
    var nas: URL { root.appending(path: "NAS", directoryHint: .isDirectory) }

    init() throws {
        for folder in [card, staging, bin, nas] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    /// Bigger than what a sample reads, so a difference can hide from one.
    static func bytes(_ seed: UInt8, differingBetweenSamples: Bool = false) -> Data {
        // Byte i is (i + seed) % 251, built a cycle at a time: byte by byte takes a tenth of a
        // second in a debug build, and most tests write several.
        let cycle = (0..<251).map { UInt8(($0 + Int(seed)) % 251) }
        var data = Data(capacity: 1_000_000 + cycle.count)
        while data.count < 1_000_000 { data.append(contentsOf: cycle) }
        data.removeLast(data.count - 1_000_000)
        if differingBetweenSamples { data[200_000] ^= 0xFF }
        return data
    }

    @discardableResult
    func write(_ data: Data, to path: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    @discardableResult
    func cardFile(_ name: String, _ data: Data) throws -> CardFile {
        CardFile(url: try write(data, to: "DCIM/100_FUJI/\(name)", in: card), size: Int64(data.count))
    }

    func entry(_ file: CardFile, state: ImportRecord.State, checkedWhole: Bool? = nil) throws -> ImportRecord.Entry {
        var entry = ImportRecord.Entry(
            shot: file.url.deletingPathExtension().path(percentEncoded: false), folder: "Camera",
            originalName: file.url.lastPathComponent, size: file.size, hash: try FileTransfer.hash(of: file.url), state: state
        )
        if state == .uploaded { entry.nasName = entry.originalName }
        entry.checkedWhole = checkedWhole
        return entry
    }

    /// Everything in `shots` confirmed as it is now.
    func verdict(_ shots: [[URL]]) -> CardEraser.Verdict {
        CardEraser.Verdict(erasable: shots, stamps: Dictionary(uniqueKeysWithValues: shots.joined().compactMap { url in FileStamp(of: url).map { (url, $0) } }))
    }

    func delete(_ shots: [[URL]], volume: String? = nil, gone: Flag = Flag()) async -> CardEraser.Deletion {
        await CardEraser.delete(verdict(shots), from: card, volume: volume, gone: gone)
    }

    func check(
        _ shots: [[CardFile]], _ mode: EraseMode, entries: [ImportRecord.Entry] = [], rereads: Bool = false,
        store: (any NASStore)? = nil, basis: [URL: CardErase.Basis]
    ) async -> CardEraser.Verdict {
        let erase = CardErase(card: card, mode: mode, destination: Destination(), shots: shots, checksCardFiles: rereads) { basis[$0.url] ?? .nowhere }
        let store = store ?? MountedNAS(root: nas)
        return await CardEraser.check(erase, against: .init(entries: entries, staging: staging, uploads: store, destination: store, bins: [bin]))
    }
}

/// A destination that can be listed but fails to be read.
nonisolated private struct FailingNAS: NASStore {
    let base: MountedNAS
    var isConnected = true
    var code = POSIXErrorCode.EIO
    /// Called before each read fails.
    var onRead: @Sendable () -> Void = {}

    func connect() async throws { if !isConnected { throw UploadProblem.NotConnected() } }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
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

    @Test func uploadsFromBeforeReadBacksWereRecordedAreComparedInFull() async throws {
        let bench = try Bench()
        let same = try bench.cardFile("A.RAF", Bench.bytes(1))
        let different = try bench.cardFile("B.RAF", Bench.bytes(2))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        try bench.write(Bench.bytes(2, differingBetweenSamples: true), to: "Camera/B.RAF", in: bench.nas)
        // Still staged here too, which is no reason to skip the comparison: it's deleted in days.
        try bench.write(Bench.bytes(2), to: "Camera/B.RAF", in: bench.staging)
        let entries = [try bench.entry(same, state: .uploaded), try bench.entry(different, state: .uploaded)]
        for mode in [EraseMode.now, .afterUpload] {
            let verdict = await bench.check([[same], [different]], mode, entries: entries,
                                            basis: [same.url: .imported(entry: 0), different.url: .imported(entry: 1)])
            #expect(verdict.erasable == [[same.url]])
            #expect(verdict.kept.map(\.reason) == [.copyDiffers])
        }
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

    @Test func aCardWithAnotherVolumeIDIsMissing() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try bench.write(Bench.bytes(1), to: "DCIM/100_FUJI/A.RAF", in: bench.bin)
        let store = MountedNAS(root: bench.nas)
        for (volume, missing) in [(CardErase.volumeID(of: bench.card), false), ("another card's", true)] {
            let erase = CardErase(card: bench.card, volume: volume, mode: .now, destination: Destination(), shots: [[file]], checksCardFiles: false) { _ in .rejected }
            let verdict = await CardEraser.check(erase, against: .init(entries: [], staging: bench.staging, uploads: store, destination: store, bins: [bench.bin]))
            #expect(verdict.cardMissing == missing)
            #expect(verdict.erasable.isEmpty == missing)
        }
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

/// The importer itself, from a card to an erased one, in the test run's sandbox.
@MainActor
@Suite(.serialized)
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

    func until(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<1500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), what)
    }

    final class Said { var titles: [String] = [] }

    func importer(_ said: Said = Said(), seesCards: Bool = true, setting: @escaping () -> EraseMode = { .afterUpload }) -> Importer {
        Importer(seesCards: seesCards, retryDelay: .milliseconds(20), eraseSetting: setting) { title, _ in said.titles.append(title) }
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
        Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: setting, notify: { title, _ in said.titles.append(title) }, ejectsCard: { ejects }) { card in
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

    /// Quitting mid-upload included: the second importer is the app opened again.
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
        #expect(second.erasesWhenUploaded(card))
        #expect(left == [1, 2, 3])

        try connectNAS()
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

    /// The Mac sees every unmount, which calls the erase off, so a card it has seen stay in the reader
    /// is only read again where a file isn't as it was when copied.
    @Test func afterUploadReadsAgainOnlyWhatChangedOnACardThatStayedIn() async throws {
        #if os(macOS)
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try change(shot(1), keepingDate: true)
        try change(shot(2), keepingDate: false)

        try connectNAS()
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }
        // The first isn't read again, as nothing about it says it changed.
        #expect(left == [2])
        #expect(importer.history.first?.eraseReport?.kept.map(\.reason) == [.changedOnCard])
        #endif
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
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(second.history.first?.eraseReport?.kept.map(\.reason) == [.changedOnCard])
        #expect(left == [1])
    }

    @Test func aCardRemovedBeforeTheUploadIsNotErasedEvenIfItComesBack() async throws {
        let said = Said()
        let importer = importer(said)
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        #expect(importer.cardRemoved(card))
        #expect(importer.jobs.first?.card == .notErased)
        #expect(importer.jobs.first?.notErased == .cardRemoved)
        #expect(said.titles == ["SANDCARD wasn't erased"])

        try connectNAS()
        let again = self.importer()
        again.startWorking()
        try await until("the upload finishes") { !again.history.isEmpty && again.activity == .idle }
        #expect(again.history.first?.card == .notErased)
        #expect(left == [1, 2, 3])
    }

    @Test func aCardGoneOnceUploadedIsSaidNotToBeErased() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        let away = card.deletingLastPathComponent().appending(path: "pulled")
        try FileManager.default.moveItem(at: card, to: away)

        try connectNAS()
        let said = Said()
        let second = importer(said)
        second.startWorking()
        try await until("the card is given up on") { second.history.first?.card != nil }
        #expect(second.history.first?.notErased == .cardRemoved)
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

    /// The iPad, at launch, until it's let back into the card.
    @Test func aCardThatCannotBeSeenYetIsWaitedFor() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        try connectNAS()
        let second = importer(seesCards: false)
        second.startWorking()
        try await until("the upload finishes") { !second.history.isEmpty && second.activity == .idle }
        second.checkWaitingCards()
        #expect(second.waitsToErase)
        #expect(left == [1, 2, 3])
        second.cardsRestored()
        try await until("the card is erased") { second.history.first?.card == .erased }
        #expect(left == [])
    }

    @Test func turningErasingOffCallsOffACardWaiting() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        try connectNAS()
        let second = importer(setting: { .never })
        second.startWorking()
        try await until("erasing is called off") { second.history.first?.card != nil }
        #expect(second.history.first?.notErased == .cancelled)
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
        let second = importer()
        second.startWorking()
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(left == [1])
        #expect(new.fileExists)
        #expect(second.history.first?.eraseReport?.kept == [KeptShot(shot: "DCIM/100_FUJI/DSCF0001", reason: .changedOnCard)])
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

        let second = importer()
        second.startWorking()
        try await until("the card is erased") { second.history.first?.card != nil }
        let sent = try #require(second.history.first?.entries.first { $0.originalName == "DSCF0001.JPG" })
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

        let second = importer()
        second.startWorking()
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

/// A share that other things happen to while it's being used.
nonisolated struct BusyNAS: NASStore {
    let base: MountedNAS
    /// Called with each path once it's been looked up, and before the answer is given.
    var onItem: @Sendable (String) -> Void = { _ in }
    var onList: @Sendable () async -> Void = {}

    var isConnected: Bool { base.isConnected }
    func connect() async throws { try await base.connect() }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? {
        let item = try await base.item(at: path)
        onItem(path)
        return item
    }
    func contents(of folder: String) async throws -> [NASItem] {
        await onList()
        return try await base.contents(of: folder)
    }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await base.upload(file, to: path, hash: hash, progress: progress)
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}

extension ImporterEraseTests {
    /// Another device saves a different shot under the name just found free.
    @Test func aNameTakenRightAfterItWasFoundFreeIsNotTakenForTheUpload() async throws {
        try connectNAS()
        let nas = nas
        let taken = Mutex<String?>(nil)
        let lookups = Mutex(0)
        let other = Bench.bytes(77)
        let base = MountedNAS(root: nas, importFolder: NAS.importFolder)
        let store = BusyNAS(base: base, onItem: { path in
            guard path.hasSuffix("/DSCF0001.JPG") else { return }
            // The first chooses its shot's name, and the second comes right before the upload.
            guard lookups.withLock({ $0 += 1; return $0 }) == 2 else { return }
            taken.withLock { taken in
                guard taken == nil else { return }
                taken = path
                let url = nas.appending(path: path)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? other.write(to: url)
            }
        })
        let importer = Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { _, _ in })
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }

        let path = try #require(taken.withLock { $0 })
        #expect(try Data(contentsOf: nas.appending(path: path)) == other)
        let sent = try #require(importer.history.first?.entries.first { $0.originalName == "DSCF0001.JPG" })
        #expect(sent.nasName == "DSCF0001_1.JPG")
        #expect(try FileTransfer.hash(of: nas.appending(path: try #require(sent.nasPath))) == sent.hash)
        #expect(left == [])
    }

    @Test(arguments: [false, true])
    func matchesFoundAtADestinationNoLongerInUseAreDropped(switches: Bool) async throws {
        try connectNAS()
        try Bench.bytes(1).write(to: nas.appending(path: "\(NAS.importFolder)/DSCF0001.JPG"))
        let library = NASIndex()
        await library.refresh()
        let listing = Flag(), release = Flag()
        release.set(true)
        let store = BusyNAS(base: MountedNAS(root: nas, importFolder: NAS.importFolder), onList: {
            listing.set(true)
            while !release.isSet { try? await Task.sleep(for: .milliseconds(5)) }
        })
        let live = LiveDestination(NAS.destination, testMode: false) { _ in store }
        let session = CardSession(library: library, rejects: rejects, target: { live.current })
        await session.open(card)
        #expect(session.nasCopies.count == 1)
        session.forgetNASCopies()

        listing.set(false)
        release.set(false)
        let check = Task { await session.checkAgainstNAS() }
        try await until("the check is under way") { listing.isSet }
        if switches {
            var other = NAS.destination
            other.smb.share = "Other"
            live.set(other)
        }
        release.set(true)
        await check.value
        #expect(session.nasCopies.count == (switches ? 0 : 1))
        #expect(session.isCheckingNAS == switches)
    }
}

/// Ways to lose shots found in review. Each failed until the importer was fixed.
extension ImporterEraseTests {
    /// Puts another card in the reader under the same name, with shots numbered alike.
    private func swapCard() throws {
        try FileManager.default.moveItem(at: card, to: card.deletingLastPathComponent().appending(path: "pulled"))
        try FileManager.default.createDirectory(at: card.appending(path: "DCIM/100_FUJI"), withIntermediateDirectories: true)
        for n in 1...3 { try Bench.bytes(UInt8(100 + n)).write(to: shot(n)) }
    }

    @Test func aCardSwappedWhileErasingNowChecksTheFirstIsNotErased() async throws {
        // Already on the NAS, and big enough that comparing it whole leaves time for the swap.
        try connectNAS()
        for url in [card.appending(path: "DCIM/100_FUJI/DSCF0009.JPG"), nas.appending(path: "\(NAS.importFolder)/DSCF0009.JPG")] {
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 6_000_000_000)
            try handle.close()
        }
        let library = NASIndex()
        await library.refresh()
        let importer = importer()
        try await copyCard(importer, .now, library: library)
        importer.finish(.eraseNow)
        try await until("the first shots are checked") { importer.filesChecked >= 3 || importer.step != .cleaning }
        try #require(importer.step == .cleaning)
        importer.volumeUnmounted(card)
        try swapCard()
        try #require(importer.step == .cleaning)

        try await until("erasing ends") { importer.step != .cleaning }
        #expect(left == [1, 2, 3])
    }

    /// Pulled once its last file was read, while the sheet still said it was copying.
    @Test func aCardSwappedBeforeItsFateIsAskedIsNotErased() async throws {
        let held = try HeldNAS()
        defer { held.release() }
        let (plan, target) = try await planHeld(at: held)
        let said = Said()
        let importer = Importer(seesCards: true, target: { _ in target }, eraseSetting: { .now }, notify: { title, _ in said.titles.append(title) })
        importer.start(plan, eraseMode: .now)
        // Its record is saved after its last file is copied.
        try await until("everything is copied") { held.isHeld.isSet && !ImportRecord.all().isEmpty }
        try #require(importer.step == .copying)
        importer.volumeUnmounted(card)
        try swapCard()
        held.release()

        try await until("the import ends") { importer.step != .copying }
        #expect(importer.step == .idle)
        #expect(said.titles == ["SANDCARD wasn't erased"])
        #expect(importer.jobs.map(\.id) == ImportRecord.all().map(\.id))
        #expect(importer.jobs.first?.hasStaged == true)
        importer.finish(.eraseNow)
        try await until("erasing ends") { importer.step != .cleaning }
        #expect(left == [1, 2, 3])
    }

    /// Swapped while Takeup wasn't running, so nothing saw the first card go.
    @Test func anotherCardUnderTheSameNameAtTheNextLaunchIsNotErased() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        let job = try #require(first.jobs.first)
        let volume = try #require(job.pendingErase?.volume)
        let file = ImportRecord.folder.appending(path: "\(job.id.uuidString).json")
        let json = try String(contentsOf: file, encoding: .utf8)
        try Data(json.replacingOccurrences(of: volume, with: "another card's").utf8).write(to: file)

        try connectNAS()
        let second = importer()
        second.startWorking()
        try await until("the card is given up on") { second.history.first?.card != nil }
        #expect(second.history.first?.notErased == .cardRemoved)
        #expect(left == [1, 2, 3])
    }

    enum Damage: CaseIterable { case fromANewerVersion, unreadable }

    /// The card is erased and nothing is uploaded, so the staged copies are the only ones.
    @Test(arguments: Damage.allCases)
    func stagedCopiesOutliveARecordThatCannotBeRead(damage: Damage) async throws {
        let first = importer()
        try await copyCard(first, .now, rejecting: false)
        first.finish(.eraseNow)
        try await until("the card is erased") { first.step == .idle }
        #expect(left == [])
        let job = try #require(first.jobs.first)
        let file = ImportRecord.folder.appending(path: "\(job.id.uuidString).json")
        switch damage {
        case .fromANewerVersion:
            let json = try String(contentsOf: file, encoding: .utf8)
            let newer = json.replacingOccurrences(of: #""kind":"smb""#, with: #""kind":"dropbox""#)
            try #require(newer != json)
            try Data(newer.utf8).write(to: file)
        case .unreadable:
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        }

        importer().startWorking()
        #expect(job.entries.allSatisfy { job.stagedURL(of: $0).fileExists })
    }

    @Test(arguments: Damage.allCases)
    func anImportThatCannotBeReadIsToldOfAndItsRecordKept(damage: Damage) async throws {
        let first = importer()
        try await copyCard(first, .never, rejecting: false)
        let job = try #require(first.jobs.first)
        let file = ImportRecord.folder.appending(path: "\(job.id.uuidString).json")
        switch damage {
        case .fromANewerVersion:
            let json = try String(contentsOf: file, encoding: .utf8)
            try Data(json.replacingOccurrences(of: #""kind":"smb""#, with: #""kind":"dropbox""#).utf8).write(to: file)
        case .unreadable:
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        }
        let again = importer()
        again.startWorking()
        #expect(again.unreadableImports == [job.id])
        #expect(again.jobs.isEmpty)
        #expect(file.fileExists)
    }

    @Test func stagedCopiesWithNoRecordAreKeptAtLaunch() throws {
        try FileManager.default.createDirectory(at: ImportRecord.folder, withIntermediateDirectories: true)
        func staged(_ name: String) throws -> ImportRecord {
            let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
            try record.beginStaging()
            try Data([1]).write(to: record.stagingFolder.appending(path: name))
            return record
        }
        let copying = try staged("A.JPG")
        // As left by versions that didn't mark what they were copying.
        let midFile = try staged(".B.JPG.\(UUID().uuidString).part")
        try midFile.finishStaging()
        let lostItsRecord = try staged("C.JPG")
        try lostItsRecord.finishStaging()

        let importer = importer()
        importer.startWorking()
        // Not copied ahead, so it may be the only one.
        #expect(copying.stagingFolder.appending(path: "A.JPG").fileExists)
        #expect(!midFile.stagingFolder.fileExists)
        #expect(lostItsRecord.stagingFolder.appending(path: "C.JPG").fileExists)
        #expect(importer.unreadableImports == [copying.id, lostItsRecord.id])
    }

    @Test func nothingIsRemovedWhenTheRecordsCannotBeListed() throws {
        let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        try record.beginStaging()
        try FileManager.default.createDirectory(at: ImportRecord.folder, withIntermediateDirectories: true)
        let path = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        importer().startWorking()
        #expect(record.stagingFolder.fileExists)
    }

    /// The bin is emptied as a window opens, so a Mac left running can hold a folder past its time.
    @Test func aRejectIsNotErasedAgainstABinFolderAboutToBeEmptied() async throws {
        let first = importer()
        try await copyCard(first, .never)
        first.finish(.leave)
        let job = try #require(first.jobs.first)
        var bin = try #require(RejectedBin.folder(of: job))
        var values = URLResourceValues()
        values.creationDate = Calendar.current.date(byAdding: .day, value: -(RejectedBin.keepDays + 1), to: .now)
        try bin.setResourceValues(values)

        let second = importer()
        try await copyCard(second, .now)
        second.finish(.eraseNow)
        try await until("the card is erased") { second.step == .idle }
        RejectedBin.emptyOld()

        let kept = RejectedBin.folders(cardName: "SANDCARD").contains { $0.appending(path: "DCIM/100_FUJI/DSCF0003.JPG").fileExists }
        #expect(kept || shot(3).fileExists)
    }

    @Test func erasingAgainstAnEarlierBinFolderKeepsItForAsLongAgain() async throws {
        let first = importer()
        try await copyCard(first, .never)
        first.finish(.leave)
        var bin = try #require(first.jobs.first.flatMap(RejectedBin.folder(of:)))
        var values = URLResourceValues()
        values.creationDate = Calendar.current.date(byAdding: .day, value: -(RejectedBin.keepDays - 1), to: .now)
        try bin.setResourceValues(values)

        let second = importer()
        try await copyCard(second, .now)
        second.finish(.eraseNow)
        try await until("the card is erased") { second.step == .idle }
        #expect(left == [])
        #expect(RejectedBin.folders(cardName: "SANDCARD").count == 1)
        let expiry = try #require(RejectedBin.expiry(of: bin))
        #expect(expiry > Date.now.addingTimeInterval(Double(RejectedBin.keepDays - 1) * 86_400))
    }

    /// The card was decided on while the folder still had time, but not the upload.
    @Test func aRejectWhoseBinFolderExpiredWhileWaitingStaysOnTheCard() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        var bin = try #require(first.jobs.first.flatMap(RejectedBin.folder(of:)))
        var values = URLResourceValues()
        values.creationDate = Calendar.current.date(byAdding: .day, value: -(RejectedBin.keepDays + 1), to: .now)
        try bin.setResourceValues(values)

        try connectNAS()
        let second = importer()
        second.startWorking()
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(left == [3])
    }

    /// Called off only in memory, it would come back at the next launch.
    @Test func aChoiceThatCannotBeSavedIsSaidAndSavedOnceItCan() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await copyCard(importer, .afterUpload)
        let folder = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        importer.finish(.leave)
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(!importer.waitsToErase)

        importer.dismiss()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        try await copyCard(importer, .afterUpload)
        importer.finish(.leave)
        #expect(importer.step == .idle)
        #expect(ImportRecord.all().filter(\.erasesWhenUploaded).isEmpty)
    }

    @Test func aLaterChoiceToEraseReplacesAnEarlierOne() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        #expect(importer.jobs.map(\.erasesWhenUploaded) == [true, false])
        #expect(importer.jobs.last?.notErased == .cancelled)
        #expect(ImportRecord.all().filter(\.erasesWhenUploaded).map(\.id) == [importer.jobs[0].id])
    }

    /// The card stays in the reader on the iPad, so it can be imported again while it waits.
    @Test func leavingACardCallsOffAnEarlierChoiceToEraseIt() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await copyCard(importer, .afterUpload)
        importer.finish(.leave)
        #expect(importer.jobs.first?.card == .left)

        try connectNAS()
        // The uploads are run by the app opened again, as the first importer has no worker.
        let again = self.importer()
        again.startWorking()
        try await until("the uploads finish") { again.pendingJobs.isEmpty && !again.waitsToErase && again.activity == .idle }
        #expect(left == [1, 2, 3])
    }
}
