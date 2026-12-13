// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A shot saved as `DSCF0001_1` because another had its name, as with two cameras numbering alike.
extension ImporterEraseTests {
    /// Every shot imported and the first renamed, with the card left as it was.
    private func importRenaming() async throws {
        try connectNAS()
        let importer = importer()
        try await copyCard(importer, .never, rejecting: false)
        let folder = nas.appending(path: try #require(importer.jobs.first?.entries.first?.folder))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Bench.bytes(77).write(to: folder.appending(path: "DSCF0001.JPG"))
        importer.finish(.leave)
        importer.startWorking()
        try await until("the upload finishes") { importer.history.count == 1 && importer.activity == .idle }
        try #require(importer.history.first?.entries.first { $0.originalName == "DSCF0001.JPG" }?.nasName == "DSCF0001_1.JPG")
        await importer.retire()
    }

    @Test func aRenamedShotIsKnownToBeThereWhenItsCardComesBack() async throws {
        try await importRenaming()
        let library = NASIndex()
        await library.refresh()
        let session = CardSession(library: library, rejects: rejects)
        await session.open(card)
        #expect(Set(session.allShots(in: .onNAS).map(\.stem)) == ["DSCF0001", "DSCF0002", "DSCF0003"])
    }

    /// `ImportLayout` promises as much.
    @Test func aRenamedShotIsNotSentAgainAfterTheLayoutChanges() async throws {
        try await importRenaming()
        let library = NASIndex()
        await library.refresh()
        let here = NAS.target(for: nil)
        var other = here.destination
        other.layout = ImportLayout(levels: [.date])
        let session = CardSession(library: library, rejects: rejects)
        await session.open(card)
        let importer = importer()
        importer.startWorking()
        importer.start(ImportPlan(session: session, target: NAS.Target(destination: other, key: here.key, store: here.store)), eraseMode: .never)
        try await until("the card is copied") { importer.step == .choosing }
        importer.finish(.leave)
        try await until("the upload finishes") { importer.pendingJobs.isEmpty && importer.activity == .idle }
        let files = FileManager.default.enumerator(at: nas, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(files.filter { (try? Data(contentsOf: $0)) == Bench.bytes(1) }.map(\.lastPathComponent) == ["DSCF0001_1.JPG"])
        await importer.retire()
    }

    /// Imports and erases a card whose first shot also has `extra`, when the month's folder already
    /// holds that shot's JPEG as `DSCF0001_1` beside another's `DSCF0001`, and `there`. Returns what
    /// the folder then holds.
    private func importing(_ extra: String, there: [String: Data] = [:]) async throws -> [String: Data] {
        let file = card.appending(path: "DCIM/100_FUJI/\(extra)")
        try Data([1]).write(to: file)
        try connectNAS()
        let month = nas.appending(path: NAS.destination.importFolder(for: .now), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: month, withIntermediateDirectories: true)
        for (name, data) in there.merging(["DSCF0001.JPG": Bench.bytes(77), "DSCF0001_1.JPG": Bench.bytes(1)], uniquingKeysWith: { a, _ in a }) {
            try data.write(to: month.appending(path: name))
        }
        let library = NASIndex()
        await library.refresh()
        let importer = importer()
        try await copyCard(importer, .afterUpload, rejecting: false, library: library)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(left == [] && !file.fileExists)
        await importer.retire()
        return try filesLeft(in: month).reduce(into: [:]) { $0[$1] = try Data(contentsOf: month.appending(path: $1)) }
    }

    @Test(arguments: ["DSCF0001.XMP", "DSCF0001.JPG.xmp"])
    func aRenamedShotsEditGoesBesideItAndNotTheOther(edit: String) async throws {
        let files = try await importing(edit)
        #expect(files[edit.replacing("DSCF0001", with: "DSCF0001_1")] == Data([1]))
        #expect(files[edit] == nil)
        #expect(files["DSCF0001.JPG"] == Bench.bytes(77))
        #expect(files.count == 5)
    }

    /// Two cameras' edits can be the same to the byte.
    @Test func anotherShotsEditIsNotTakenForARenamedOnes() async throws {
        let files = try await importing("DSCF0001.XMP", there: ["DSCF0001.XMP": Data([1])])
        #expect(files["DSCF0001_1.XMP"] == Data([1]))
        #expect(files["DSCF0001.XMP"] == Data([1]))
        #expect(files.count == 6)
    }

    @Test func theRestOfARenamedShotTakesItsName() async throws {
        let files = try await importing("DSCF0001.RAF")
        #expect(files["DSCF0001_1.RAF"] == Data([1]))
        #expect(files["DSCF0001.RAF"] == nil)
        #expect(files.count == 5)
    }

    @Test func aFileGoesByTheNamesItMayHaveHad() {
        func keys(_ files: [String: Int64]) -> [String: [String]] {
            NASIndex.byKey(["": FolderListing(modified: .now, files: files, subfolders: [])])
        }
        #expect(Set(keys(["DSC_0412_1_2.RAF": 5]).keys) == ["DSC_0412_1_2|5", "DSC_0412_1|5", "DSC_0412|5"])
        #expect(Set(keys(["DSCF0001_1.XMP": 5]).keys) == ["DSCF0001_1|5"])
        #expect(Set(keys(["_1.RAF": 5]).keys) == ["_1|5"])
        // Its own name comes first.
        #expect(keys(["A_1.RAF": 5, "A.RAF": 5])["A|5"] == ["A.RAF", "A_1.RAF"])
        #expect(keys(["A_1.RAF": 5, "a (2).xmp": 1])["A|5"] == nil)
        #expect(keys(["A_1.RAF": 5, "A.RAF.xmp": 1])["A|5"] == nil)
        #expect(keys(["A_1.RAF": 5, "A_1.xmp": 1])["A|5"] == ["A_1.RAF"])
    }
}
