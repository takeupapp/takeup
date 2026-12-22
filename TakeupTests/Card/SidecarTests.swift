// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Takeup

struct SidecarScannerTests {
    private func items(_ names: [String]) throws -> [MediaItem] {
        let card = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        for name in names {
            let url = card.appending(path: "DCIM/\(name)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: url)
        }
        return CardScanner.items(in: CardScanner.list(volume: card))
    }

    private func names(_ item: MediaItem?) -> [String] { item?.files.map(\.url.lastPathComponent) ?? [] }

    @Test(arguments: ["PEF", "RWL", "3FR", "fff", "IIQ", "X3F", "SRW", "NRW", "CRW", "SR2", "SRF", "GPR", "ORI", "INSP", "TIF", "TIFF"])
    func everyFormatIsAShotAndPairsWithItsJPEG(ext: String) throws {
        let items = try items(["100/A.\(ext)", "100/B.\(ext)", "100/B.JPG"])
        #expect(items.map(\.stem).sorted() == ["A", "B"])
        #expect(items.allSatisfy { $0.kind == .photo })
        #expect(items.first { $0.stem == "B" }?.displayFile.ext == "jpg")
    }

    @Test func aHighResShotsThreeFilesAreOneShot() throws {
        let items = try items(["100OMSYS/PC010001.ORF", "100OMSYS/PC010001.ORI", "100OMSYS/PC010001.JPG"])
        #expect(items.map(\.label) == ["JPG + ORF + ORI"])
    }

    @Test func memosAndEditsArePartOfTheirShot() throws {
        let items = try items([
            "100/IMG_0001.CR3", "100/IMG_0001.JPG", "100/IMG_0001.WAV", "100/IMG_0001.xmp",
            "100/IMG_0002.CR3", "100/IMG_0002.CR3.xmp",
            "100/GX010003.MP4", "100/GX010003.WAV", "100/GL010003.LRV",
            "100/IMG_0004.CR3", "100/img_0004.XMP",
        ])
        #expect(items.count == 4)
        let shot = items.first { $0.stem == "IMG_0001" }
        #expect(names(shot) == ["IMG_0001.JPG", "IMG_0001.CR3", "IMG_0001.WAV", "IMG_0001.xmp"])
        #expect(shot?.label == "JPG + CR3 + WAV + XMP")
        #expect(names(items.first { $0.stem == "IMG_0002" }) == ["IMG_0002.CR3", "IMG_0002.CR3.xmp"])
        #expect(names(items.first { $0.stem == "GX010003" }) == ["GX010003.MP4", "GL010003.LRV", "GX010003.WAV"])
        #expect(names(items.first { $0.stem == "IMG_0004" }) == ["IMG_0004.CR3", "img_0004.XMP"])
    }

    @Test func aSidecarWithoutItsShotOrWithTwoIsLeftOut() throws {
        let items = try items([
            "100/IMG_0001.CR3", "101/IMG_0001.xmp", "101/IMG_0001.WAV",
            // Names a file that isn't there, though its shot is.
            "100/IMG_0002.CR3", "100/IMG_0002.JPG.xmp",
            // Either the whole name of one shot or one file of another.
            "100/IMG_0003.CR3", "100/IMG_0003.CR3.JPG", "100/IMG_0003.CR3.xmp",
            "100/ZOOM0001.WAV",
        ])
        #expect(items.count == 4)
        #expect(items.allSatisfy { $0.files.count == 1 })
    }

    @Test func anEditDoesNotMakeARejectAnotherShot() throws {
        let card = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        let folder = card.appending(path: "DCIM/100")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("A".utf8).write(to: folder.appending(path: "A.RAF"))
        let before = CardScanner.items(in: CardScanner.list(volume: card))
        try Data("edit".utf8).write(to: folder.appending(path: "A.xmp"))
        let after = CardScanner.items(in: CardScanner.list(volume: card))
        #expect(after.first?.files.count == 2)
        #expect(before.first?.memoryKey == after.first?.memoryKey)
    }

    @Test func sidecarsTakeTheirShotsNumber() {
        func adding(_ name: String) -> String { SidecarName.adding("_1", to: name, shot: "DSCF0001") }
        #expect(["DSCF0001.RAF", "DSCF0001.xmp", "DSCF0001.RAF.xmp", "GL010001.LRV"].map(adding) == ["DSCF0001_1.RAF", "DSCF0001_1.xmp", "DSCF0001_1.RAF.xmp", "GL010001_1.LRV"])
        for name in ["DSCF0001.RAF", "DSCF0001.RAF.xmp", "GL010001.LRV"] {
            #expect(SidecarName.suffix(from: name, to: adding(name), shot: "DSCF0001") == "_1")
            #expect(SidecarName.suffix(from: name, to: name, shot: "DSCF0001") == "")
        }
        #expect(SidecarName.numbered("DSCF0001.RAF.xmp", 2) == "DSCF0001.RAF (2).xmp")
        #expect(SidecarName.unnumbered("DSCF0001.RAF (2).xmp") == "DSCF0001.RAF.xmp")
        #expect(SidecarName.unnumbered("DSCF0001 (2).RAF") == "DSCF0001 (2).RAF")
    }
}

struct PreviewTests {
    private func file(_ name: String, _ data: Data) throws -> MediaItem {
        let folder = URL.testFolder.appending(path: "preview-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: name))
        return try #require(CardScanner.items(in: CardScanner.list(volume: folder)).first)
    }

    private func jpeg(_ width: Int, _ height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func aPhotoThatCannotBeDecodedIsStillAShot() async throws {
        let item = try file("A.GPR", Data(repeating: 7, count: 5000))
        #expect(await Thumbnails().image(for: item, maxPixelSize: 800) == nil)
        #expect(item.aspectRatio == 1.5)
        #expect(item.captureDate > .distantPast)
    }

    @Test func anX3FShowsTheJPEGInIt() async throws {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func section(_ format: Int, _ data: Data) -> Data {
            Data("SECi".utf8) + [131_072, 2, format, 0, 0, 0].map(number).joined() + data
        }
        var data = Data("FOVb".utf8) + Data(count: 60), entries = Data()
        for part in [section(18, try jpeg(40, 20)), section(18, try jpeg(1200, 600)), section(37, Data(count: 90_000))] {
            entries += number(data.count) + number(part.count) + Data("IMA2".utf8)
            data += part
        }
        let list = data.count
        data += Data("SECd".utf8) + number(131_072) + number(3) + entries + number(list)
        let item = try file("A.X3F", data)
        #expect(item.aspectRatio == 2)
        #expect(await Thumbnails().image(for: item, maxPixelSize: 800)?.width == 800)
        // Cut short, as by a card pulled out.
        #expect(PhotoSource.open(try file("B.X3F", data.prefix(50_000)).displayFile.url) == nil)
        #expect(PhotoSource.open(try file("C.X3F", Data("FOVb".utf8) + Data(repeating: 0xFF, count: 99)).displayFile.url) == nil)
    }
}

extension CardEraserTests {
    @Test(arguments: [EraseMode.now, .afterUpload])
    func aShotWhoseSidecarIsMissingOrDifferentThereStaysWhole(mode: EraseMode) async throws {
        let bench = try Bench()
        var basis: [URL: CardErase.Basis] = [:]
        let shots = try ["A", "B", "C"].enumerated().map { index, stem in
            let raw = try bench.cardFile("\(stem).RAF", Bench.bytes(UInt8(index))), edit = try bench.cardFile("\(stem).xmp", Data("edit \(stem)".utf8))
            try bench.write(Bench.bytes(UInt8(index)), to: "Camera/\(stem).RAF", in: bench.nas)
            basis[raw.url] = .atDestination("Camera/\(stem).RAF")
            basis[edit.url] = .atDestination("Camera/\(stem).xmp")
            return [raw, edit]
        }
        try bench.write(Data("edit A".utf8), to: "Camera/A.xmp", in: bench.nas)
        try bench.write(Data("edit X".utf8), to: "Camera/B.xmp", in: bench.nas)
        let verdict = await bench.check(shots, mode, basis: basis)
        #expect(verdict.erasable == [shots[0].map(\.url)])
        #expect(verdict.kept.map(\.reason) == [.copyDiffers, .copyMissing])
    }

    /// Read back when it was uploaded, then edited there without changing size.
    @Test func anUploadedSidecarIsReadAgainBeforeErasing() async throws {
        let bench = try Bench()
        let raw = try bench.cardFile("A.RAF", Bench.bytes(1)), edit = try bench.cardFile("A.xmp", Data("rating 3".utf8))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        try bench.write(Data("rating 4".utf8), to: "Camera/A.xmp", in: bench.nas)
        let entries = [try bench.entry(raw, state: .uploaded, checkedWhole: true), try bench.entry(edit, state: .uploaded, checkedWhole: true)]
        let verdict = await bench.check([[raw, edit]], .afterUpload, entries: entries, basis: [raw.url: .imported(entry: 0), edit.url: .imported(entry: 1)])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.copyDiffers])
    }

    @Test func aSidecarSavedSinceTheCheckKeepsItsShot() async throws {
        let bench = try Bench()
        let a = try bench.cardFile("A.RAF", Bench.bytes(1)), b = try bench.cardFile("B.RAF", Bench.bytes(2))
        let verdict = bench.verdict([[a.url], [b.url]])
        let edit = try bench.cardFile("A.RAF.xmp", Data("edit".utf8))
        let deletion = await CardEraser.delete(verdict, from: bench.card, volume: nil, gone: Flag())
        #expect(deletion.kept == [KeptShot(shot: "DCIM/100_FUJI/A", reason: .noCopy)])
        #expect(deletion.erasedShots == 1)
        #expect(a.url.fileExists && edit.url.fileExists && !b.url.fileExists)
    }
}

/// The suite's card has three JPEGs. Here the first has an edit, too.
extension ImporterEraseTests {
    private var edit: URL { card.appending(path: "DCIM/100_FUJI/DSCF0001.XMP") }
    private var camera: URL { nas.appending(path: NAS.importFolder, directoryHint: .isDirectory) }

    private func addEdit() throws { try Data([1]).write(to: edit) }

    private func put(_ data: Data, _ path: String) throws {
        let url = camera.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func library() async -> NASIndex {
        let library = NASIndex()
        await library.refresh()
        return library
    }

    private func opened(_ library: NASIndex) async -> CardSession {
        let session = CardSession(library: library, rejects: rejects)
        await session.open(card)
        return session
    }

    /// Everything the NAS holds, by path in the import folder.
    private func arrived() -> [String: Data] {
        let paths = FileManager.default.enumerator(atPath: camera.path(percentEncoded: false))?.allObjects as? [String] ?? []
        return paths.reduce(into: [:]) { found, path in
            if !path.contains("/."), !path.hasPrefix("."), let data = try? Data(contentsOf: camera.appending(path: path)) { found[path] = data }
        }
    }

    private func importing(_ library: NASIndex) async throws -> ImportRecord {
        let importer = importer()
        try await copyCard(importer, .afterUpload, rejecting: false, library: library)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }
        return try #require(importer.history.first)
    }

    /// Where a shot of now is filed, e.g. `2026/12`.
    private var month: String { NAS.destination.layout.subfolder(for: .now) }

    @Test func aSidecarIsImportedAndErasedWithItsShot() async throws {
        try addEdit()
        try connectNAS()
        let job = try await importing(library())
        #expect(job.shots == 3)
        #expect(arrived().keys.sorted() == ["DSCF0001.JPG", "DSCF0001.XMP", "DSCF0002.JPG", "DSCF0003.JPG"].map { "\(month)/\($0)" })
        #expect(job.eraseReport?.erasedShots == 3)
        #expect(left == [] && !edit.fileExists)
    }

    /// As for every shot imported before sidecars were: nothing but the sidecar goes, to where its shot is.
    @Test func onlyAMissingSidecarIsSentBesideItsShot() async throws {
        try addEdit()
        for n in 1...3 { try put(Bench.bytes(UInt8(n)), "Old/DSCF000\(n).JPG") }
        // Another shot's, the same to the byte.
        try put(Data([1]), "Other/DSCF0001.XMP")
        let library = await library()
        let session = await opened(library)
        #expect(session.allShots(in: .onNAS).map(\.stem).sorted() == ["DSCF0002", "DSCF0003"])
        let shot = try #require(session.allShots(in: .selected).first)
        #expect(session.filesOnNAS(shot).map(\.ext) == ["jpg"])

        let job = try await importing(library)
        #expect(job.entries.map(\.originalName) == ["DSCF0001.XMP"])
        #expect(arrived().count == 5)
        #expect(arrived()["Old/DSCF0001.XMP"] == Data([1]))
        #expect(left == [] && !edit.fileExists)
    }

    @Test func aDifferentEditIsKeptBesideTheOneThere() async throws {
        try addEdit()
        for n in 1...3 { try put(Bench.bytes(UInt8(n)), "Old/DSCF000\(n).JPG") }
        try put(Data("edited there".utf8), "Old/DSCF0001.XMP")
        let job = try await importing(library())
        #expect(job.entries.map(\.nasName) == ["DSCF0001 (2).XMP"])
        #expect(arrived()["Old/DSCF0001.XMP"] == Data("edited there".utf8))
        #expect(arrived()["Old/DSCF0001 (2).XMP"] == Data([1]))
        #expect(left == [] && !edit.fileExists)

        // The same card again, which has nothing new.
        for n in 1...3 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        try Data([1]).write(to: edit)
        let again = await opened(library())
        #expect(again.allShots(in: .onNAS).count == 3)
        // Until it's edited once more.
        try Data("edited again".utf8).write(to: edit)
        let edited = await opened(library())
        #expect(edited.allShots(in: .selected).map(\.stem) == ["DSCF0001"])
    }

    @Test func aRenamedShotTakesItsSidecarWithIt() async throws {
        try addEdit()
        try Data("memo".utf8).write(to: card.appending(path: "DCIM/100_FUJI/DSCF0002.JPG.xmp"))
        try put(Bench.bytes(88), "\(month)/DSCF0001.JPG")
        try put(Data("edit of another shot".utf8), "\(month)/DSCF0001.XMP")
        try put(Bench.bytes(89), "\(month)/DSCF0002.JPG")
        _ = try await importing(library())
        let files = arrived()
        #expect(files["\(month)/DSCF0001.JPG"] == Bench.bytes(88))
        #expect(files["\(month)/DSCF0001.XMP"] == Data("edit of another shot".utf8))
        #expect(files["\(month)/DSCF0001_1.JPG"] == Bench.bytes(1))
        #expect(files["\(month)/DSCF0001_1.XMP"] == Data([1]))
        #expect(files["\(month)/DSCF0002_1.JPG"] == Bench.bytes(2))
        #expect(files["\(month)/DSCF0002_1.JPG.xmp"] == Data("memo".utf8))
        #expect(left == [])
    }

    /// An edit left behind by a shot that's gone would otherwise be taken for this one's.
    @Test func aShotIsNotSavedBesideAnEditThatIsNotIts() async throws {
        try addEdit()
        try put(Data("stray".utf8), "\(month)/DSCF0001.XMP")
        _ = try await importing(library())
        let files = arrived()
        #expect(files["\(month)/DSCF0001.XMP"] == Data("stray".utf8))
        #expect(files["\(month)/DSCF0001.JPG"] == nil)
        #expect(files["\(month)/DSCF0001_1.JPG"] == Bench.bytes(1))
        #expect(files["\(month)/DSCF0001_1.XMP"] == Data([1]))
    }

    /// Quit with the shot sent, under another name, and its sidecar not yet.
    @Test func aSidecarSentAfterAnInterruptionTakesItsShotsName() async throws {
        try addEdit()
        let first = importer()
        try await copyCard(first, .afterUpload, rejecting: false)
        first.finish(.eraseWhenUploaded)
        try connectNAS()
        try put(Bench.bytes(88), "\(month)/DSCF0001.JPG")
        try put(Bench.bytes(1), "\(month)/DSCF0001_1.JPG")
        var record = try #require(ImportRecord.all().first)
        let sent = try #require(record.entries.firstIndex { $0.originalName == "DSCF0001.JPG" })
        record.entries[sent].state = .uploaded
        record.entries[sent].nasName = "DSCF0001_1.JPG"
        try record.save()

        let second = try await relaunched()
        try await until("the card is erased") { second.history.first?.card != nil }
        #expect(arrived()["\(month)/DSCF0001_1.XMP"] == Data([1]))
        #expect(arrived()["\(month)/DSCF0001.XMP"] == nil)
        #expect(left == [] && !edit.fileExists)
    }

    @Test func aSidecarWaitsForAShotThatCannotBeSent() async throws {
        try addEdit()
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: ["DSCF0001.JPG": .EIO])
        let importer = Importer(target: { NAS.Target(destination: $0 ?? NAS.destination, key: ($0 ?? NAS.destination).key(testMode: false), store: store) }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { _, _ in })
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("uploads stop") { if case .stopped = importer.activity { true } else { false } }
        #expect(importer.jobs.first?.entries.filter { $0.state == .staged }.map(\.originalName).sorted() == ["DSCF0001.JPG", "DSCF0001.XMP"])
        #expect(left == [1, 2, 3])
        store.accept("DSCF0001.JPG")
        importer.retryAll()
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(left == [] && !edit.fileExists)
    }

    /// As an erase waiting from the version before this one is: it lists no sidecars.
    @Test func aShotEditedWhileItsCardWaitsToBeErasedStaysWhole() async throws {
        try addEdit()
        let first = importer()
        try await copyCard(first, .afterUpload, rejecting: false)
        first.finish(.eraseWhenUploaded)
        try Data("later".utf8).write(to: edit)
        let new = card.appending(path: "DCIM/100_FUJI/DSCF0002.xmp")
        try Data("new".utf8).write(to: new)
        try connectNAS()
        first.startWorking()
        try await until("the card is erased") { first.history.first?.card != nil }
        #expect(left == [1, 2])
        #expect(edit.fileExists && new.fileExists)
        #expect(Set(first.history.first?.eraseReport?.kept ?? []) == [
            KeptShot(shot: "DCIM/100_FUJI/DSCF0001", reason: .changedOnCard), KeptShot(shot: "DCIM/100_FUJI/DSCF0002", reason: .noCopy),
        ])
    }

    @Test func aRejectsSidecarIsSetAsideAndRecoveredWithIt() async throws {
        try addEdit()
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.dismiss()
        rejects.set(await opened(NASIndex()).items.filter { $0.stem == "DSCF0001" }, rejected: true)
        let second = importer()
        try await copyCard(second, .afterUpload)
        let before = try #require(second.jobs.first)
        let earlier = try #require(RejectedBin.folder(of: before))
        second.dismiss()
        // The shot is in the bin, but not with this edit.
        try Data("later".utf8).write(to: edit)
        let third = importer()
        try await copyCard(third, .afterUpload)
        let job = try #require(third.jobs.first)
        third.dismiss()
        let bin = try #require(RejectedBin.folder(of: job))
        #expect(job.rejectedShots == 1)
        #expect(bin != earlier)

        let (past, shots) = await PastImport.load(job, bin: bin, recoveries: [], earlierBins: [earlier])
        let reject = try #require(shots.first { past.rejected.contains($0.id) })
        #expect(reject.files.map(\.url.lastPathComponent) == ["DSCF0001.JPG", "DSCF0001.XMP"])
        try connectNAS()
        try put(Bench.bytes(1), "\(month)/DSCF0001.JPG")
        try put(Data("edited there".utf8), "\(month)/DSCF0001.XMP")
        try await third.recover([reject], from: job, bin: bin)
        let recovery = try #require(third.jobs.first)
        let (during, _) = await PastImport.load(job, bin: bin, recoveries: [recovery], earlierBins: [earlier])
        #expect(during.rejected.isEmpty)
        third.startWorking()
        try await until("uploads finish") { third.pendingJobs.isEmpty }
        // After the edit from the first import, which was also different.
        #expect(arrived()["\(month)/DSCF0001 (3).XMP"] == Data("later".utf8))
        #expect(arrived()["\(month)/DSCF0001.XMP"] == Data("edited there".utf8))
        #expect(arrived()["\(month)/DSCF0001_1.JPG"] == nil)
        #expect(!reject.files.contains { $0.url.fileExists })
    }

    @Test func aPastImportOfASidecarShowsTheShotItWentWith() async throws {
        try addEdit()
        for n in 1...3 { try put(Bench.bytes(UInt8(n)), "Old/DSCF000\(n).JPG") }
        let job = try await importing(library())
        let (past, shots) = await PastImport.load(job, bin: nil, recoveries: [])
        #expect(shots.map(\.label) == ["JPG + XMP"])
        #expect(past.hiddenShots == 0)
        try FileManager.default.removeItem(at: camera.appending(path: "Old/DSCF0001.JPG"))
        let (without, none) = await PastImport.load(job, bin: nil, recoveries: [])
        #expect(none.isEmpty)
        #expect(without.hiddenShots == 1)
    }

    /// An index saved before sidecars and the newer formats were listed, of a folder unchanged since.
    @Test func anOlderIndexIsListedAgain() async throws {
        try put(Bench.bytes(1), "DSCF0001.JPG")
        try put(Data([1]), "DSCF0001.XMP")
        _ = await library()
        let saved = AppPaths.support.appending(path: "nas-index.json")
        var index = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any])
        #expect(index.removeValue(forKey: "listed") != nil)
        var folders = try #require(index["folders"] as? [String: [String: Any]])
        for (path, var folder) in folders {
            folder["files"] = (folder["files"] as? [String: Int])?.filter { $0.key != "DSCF0001.XMP" }
            folders[path] = folder
        }
        index["folders"] = folders
        try JSONSerialization.data(withJSONObject: index).write(to: saved)

        let old = NASIndex()
        let path = NASPath.join(NAS.importFolder, "DSCF0001.XMP")
        #expect(old.hasFile(at: NASPath.join(NAS.importFolder, "DSCF0001.JPG")))
        #expect(!old.hasFile(at: path))
        await old.refresh()
        #expect(old.hasFile(at: path))
    }

    /// As saved by the version before sidecars were imported, with a GoPro proxy under its own name.
    @Test func anImportFromBeforeSidecarsCarriesOn() async throws {
        let id = UUID()
        let folder = NASPath.join(NAS.importFolder, "2026/11")
        var entries: [[String: Any]] = []
        for (name, seed) in [("GX010001.MP4", UInt8(1)), ("GL010001.LRV", 2)] {
            let staged = ImportRecord.stagingFolder(of: id).appending(path: "\(folder)/\(name)")
            try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Bench.bytes(seed).write(to: staged)
            entries.append(["shot": "/Volumes/CARD/DCIM/100GOPRO/\(name.prefix(8))", "folder": folder, "originalName": name,
                            "size": 1_000_000, "hash": try FileTransfer.hash(of: staged), "state": "staged"])
        }
        try FileManager.default.createDirectory(at: ImportRecord.folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["id": id.uuidString, "started": 0, "cardName": "CARD", "shots": 1, "rejectedShots": 0, "entries": entries])
            .write(to: ImportRecord.folder.appending(path: "\(id.uuidString).json"))
        try connectNAS()
        let importer = importer()
        importer.startWorking()
        try await until("uploads finish") { importer.history.count == 1 }
        #expect(arrived() == ["2026/11/GX010001.MP4": Bench.bytes(1), "2026/11/GL010001.LRV": Bench.bytes(2)])
    }
}
