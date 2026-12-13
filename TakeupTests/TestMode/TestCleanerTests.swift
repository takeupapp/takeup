// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TestCleanerTests {
    @Test(arguments: [Destination.Kind.folder, .smb])
    func `test files are removed and everything else stays`(kind: Destination.Kind) async throws {
        let bench = try TestModeBench(kind)
        let top = bench.destination.importFolder
        try Bench.bytes(1).write(to: try bench.bench.folder("Photos/\(top)/2026/11").appending(path: "A.JPG"))
        let before = try bench.contents()
        try await bench.send(Bench.bytes(1), to: "2026/11/A.JPG")
        try await bench.send(Bench.bytes(2), to: "2026/11/B.JPG")
        try await bench.send(Bench.bytes(3), to: "2026/12/C.JPG")
        #expect(try bench.contents() != before)

        let cleaner = bench.cleaner()
        #expect(cleaner.hasWork)
        #expect(cleaner.batches.map(\.files) == [3])
        var isRefreshed = false
        cleaner.onRemoved = { isRefreshed = true }
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(try bench.contents() == before)
        #expect(cleaner.reports.map(\.files) == [3])
        #expect(cleaner.reports.map(\.bytes) == [3_000_000])
        #expect(cleaner.reports.allSatisfy { $0.left.isEmpty && $0.foldersLeft == 0 })
        #expect(isRefreshed && cleaner.state == .idle && !cleaner.hasWork && cleaner.batches.isEmpty)
        #expect(bench.relaunched.all.isEmpty)
    }

    @Test func `files someone else put there are left, with their folders`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/11/A.JPG")
        let other = sent.deletingLastPathComponent().appending(path: "Mine.JPG")
        // The same contents as the one that goes.
        try Bench.bytes(1).write(to: other)
        let cleaner = bench.cleaner()
        _ = await cleaner.tidy { _ in true }
        #expect(!sent.fileExists && other.fileExists)
        #expect(filesLeft(in: bench.real) == ["Mine.JPG"])
        #expect(cleaner.reports.first?.foldersLeft == 3)
        #expect(!cleaner.hasWork)
    }

    @Test func `a file changed since is left, even at the same size`() async throws {
        let bench = try TestModeBench()
        let edited = try await bench.send(Bench.bytes(1), to: "A.JPG")
        let longer = try await bench.send(Bench.bytes(2), to: "B.JPG")
        let same = try await bench.send(Bench.bytes(3), to: "C.JPG")
        // Where no sample of it would look.
        try Bench.bytes(1, differingBetweenSamples: true).write(to: edited)
        try (Bench.bytes(2) + Data([0])).write(to: longer)
        let cleaner = bench.cleaner()
        _ = await cleaner.tidy { _ in true }
        #expect(edited.fileExists && longer.fileExists && !same.fileExists)
        #expect(cleaner.reports.first?.files == 1)
        #expect(cleaner.reports.first?.left.count == 2)
        #expect(!cleaner.hasWork)
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(edited.fileExists && longer.fileExists)
    }

    /// A folder of real photos, the same to the byte as what was tested with, in place of the test folder.
    @Test(arguments: [".takeup-test", "area", "area/2026"], [true, false])
    func `nothing is deleted from a folder put in a test folder's place`(replaced: String, byLink: Bool) async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let path = replaced.replacing("area", with: bench.store.area.root)
        let folder = bench.real.appending(path: path, directoryHint: .isDirectory)
        let photos = try bench.bench.folder("Real")
        let photo = photos.appending(path: String(sent.path(percentEncoded: false).dropFirst(folder.path(percentEncoded: false).count)))
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Bench.bytes(1).write(to: photo)
        try FileManager.default.moveItem(at: folder, to: bench.bench.root.appending(path: "Aside"))
        if byLink {
            try FileManager.default.createSymbolicLink(atPath: String(folder.path(percentEncoded: false).dropLast()), withDestinationPath: photos.path(percentEncoded: false))
        } else {
            try FileManager.default.moveItem(at: photos, to: folder)
        }
        #expect(sent.fileExists)
        let cleaner = bench.cleaner()
        _ = await cleaner.tidy { _ in true }
        #expect(sent.fileExists)
        #expect(cleaner.reports.first?.files == 0)
        #expect(!cleaner.hasWork)
    }

    /// Over SMB a link looks like a folder, so there the marker is all there is.
    @Test func `a folder without its marker isn't the one that was written to`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let marker = try #require(bench.ledgers.all.first?.folder("\(bench.store.area.root)/2026")).marker(bench)
        try Data("Takeup put this here".utf8).write(to: bench.real.appending(path: marker.path))
        _ = await bench.cleaner().tidy { _ in true }
        #expect(sent.fileExists)
    }

    /// As when the folder was swapped while files from an earlier test were being kept.
    @Test func `writing to a folder put in another's place doesn't make what's in it test files`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let folder = sent.deletingLastPathComponent()
        try FileManager.default.moveItem(at: folder, to: bench.bench.root.appending(path: "Aside"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Bench.bytes(1).write(to: sent)
        let second = try await bench.send(Bench.bytes(2), to: "2026/B.JPG")
        _ = await bench.cleaner().tidy { _ in true }
        #expect(sent.fileExists && !second.fileExists)
    }

    @Test func `a link in place of a file is left, with what it leads to`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "A.JPG")
        let photo = try bench.bench.folder("Real").appending(path: "A.JPG")
        try FileManager.default.moveItem(at: sent, to: photo)
        try FileManager.default.createSymbolicLink(at: sent, withDestinationURL: photo)
        _ = await bench.cleaner().tidy { _ in true }
        #expect(photo.fileExists)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sent.path(percentEncoded: false)) == photo.path(percentEncoded: false))
    }

    /// The ledger is a file like any other, and could be damaged or come from somewhere else.
    @Test func `a ledger can't name anything outside the test folder`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let root = bench.store.area.root
        for path in ["2026/Real.JPG", "Real.JPG", "\(root)/../../Real.JPG", "\(root)/2026/../../../Real.JPG"] {
            let url = bench.real.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Bench.bytes(1).write(to: url)
            let ledger = try #require(bench.ledgers.all.first)
            let known = try #require(ledger.folder("\(root)/2026"))
            let folder = (path as NSString).deletingLastPathComponent
            // Marked as well, as if it had been written to.
            let entry = TestLedger.Folder(path: folder, id: known.id, isMade: true, isMarked: true)
            let marker = TestMarker(entry, device: bench.ledgers.device)
            try? marker.contents.write(to: bench.real.appending(path: folder).appending(path: marker.name))
            try ledger.add(entry)
            try ledger.sending(path, size: 1_000_000, hash: FileTransfer.hash(of: url))
        }
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(!sent.fileExists)
        #expect(filesLeft(in: bench.real).contains("Real.JPG"))
        #expect(bench.real.appending(path: "2026/Real.JPG").fileExists && bench.real.appending(path: "Real.JPG").fileExists)
    }

    @Test func `cut off at any point, the rest goes after a relaunch`() async throws {
        let bench = try TestModeBench()
        let before = try bench.contents()
        for n in 1...3 { try await bench.send(Bench.bytes(UInt8(n)), to: "2026/\(n).JPG") }
        // Quit partway, and files are to be kept from now on.
        var asked = 0
        _ = await bench.cleaner().tidy { _ in
            asked += 1
            return asked < 5
        }
        let left = filesLeft(in: bench.real).filter { $0.hasSuffix(".JPG") }
        #expect((1...2).contains(left.count))
        let again = bench.cleaner(bench.relaunched, keeps: true)
        #expect(again.hasWork)
        #expect(await again.tidy { _ in true } == nil)
        #expect(try bench.contents() == before)
        #expect(bench.relaunched.all.isEmpty)
    }

    /// Between taking a folder's marker away and the folder itself.
    @Test func `a folder left without its marker by a quit still goes, if it's empty`() async throws {
        let bench = try TestModeBench()
        let before = try bench.contents()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let ledger = try #require(bench.ledgers.all.first)
        let folder = try #require(ledger.folder("\(bench.store.area.root)/2026"))
        try FileManager.default.removeItem(at: sent)
        try ledger.closing(folder.path)
        try FileManager.default.removeItem(at: bench.real.appending(path: folder.marker(bench).path))
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(try bench.contents() == before)
    }

    @Test func `a file that arrived as Takeup quit is known of, and so is a copy cut off`() async throws {
        let bench = try TestModeBench()
        let before = try bench.contents()
        try await bench.send(Bench.bytes(9), to: "2026/First.JPG")
        let ledger = try #require(bench.ledgers.all.first)
        let folder = "\(bench.store.area.root)/2026"
        for (n, isWhole) in [(1, true), (2, false)] {
            let data = Bench.bytes(UInt8(n))
            let file = try bench.bench.file("\(n)", data)
            try ledger.sending("\(folder)/\(n).JPG", size: Int64(data.count), hash: FileTransfer.hash(of: file))
            let name = isWhole ? "\(n).JPG" : ".\(n).JPG.\(UUID().uuidString).part"
            try (isWhole ? data : data.prefix(1000)).write(to: bench.real.appending(path: "\(folder)/\(name)"))
        }
        // One cut off by something else.
        let other = bench.real.appending(path: "\(folder)/.2.JPG.download.part")
        try Data([1]).write(to: other)
        let cleaner = bench.cleaner(bench.relaunched)
        _ = await cleaner.tidy { _ in true }
        #expect(filesLeft(in: bench.real) == [".2.JPG.download.part"])
        try FileManager.default.removeItem(at: other)
        #expect(cleaner.reports.first?.files == 2)
        #expect(try bench.contents().subtracting(before).count == 3)
    }

    @Test func `a line of the ledger cut off by a crash costs nothing else`() async throws {
        let bench = try TestModeBench()
        let before = try bench.contents()
        try await bench.send(Bench.bytes(1), to: "A.JPG")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: bench.ledgerFolder, includingPropertiesForKeys: nil).first { $0.pathExtension == "jsonl" })
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"sending":{"_0":{"path":"#.utf8))
        try handle.close()
        let relaunched = bench.relaunched
        try await bench.send(Bench.bytes(2), to: "B.JPG", ledgers: relaunched)
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(try bench.contents() == before)
    }

    @Test func `what was cut off goes even when the file was sent again`() async throws {
        let bench = try TestModeBench(.smb)
        let before = try bench.contents()
        try await bench.send(Bench.bytes(9), to: "2026/First.JPG")
        let ledger = try #require(bench.ledgers.all.first)
        let folder = "\(bench.store.area.root)/2026"
        let data = Bench.bytes(1)
        try ledger.sending("\(folder)/A.JPG", size: Int64(data.count), hash: FileTransfer.hash(of: try bench.bench.file("a", data)))
        for name in ["A.JPG", TestMarker(try #require(ledger.folder(folder)), device: bench.ledgers.device).name] {
            try data.prefix(50).write(to: bench.real.appending(path: "\(folder)/.\(name).\(UUID().uuidString).part"))
        }
        let relaunched = bench.relaunched
        try await bench.send(data, to: "2026/A.JPG", ledgers: relaunched)
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(try bench.contents() == before)
    }

    @Test func `with one marker gone, only what was beside it is left`() async throws {
        let bench = try TestModeBench()
        let outer = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let inner = try await bench.send(Bench.bytes(2), to: "2026/11/B.JPG")
        let marker = try #require(bench.ledgers.all.first?.folder("\(bench.store.area.root)/2026")).marker(bench)
        try FileManager.default.removeItem(at: bench.real.appending(path: marker.path))
        let after = try await bench.send(Bench.bytes(3), to: "2026/12/C.JPG")
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(!inner.fileExists && !after.fileExists)
        #expect(outer.fileExists)
    }

    /// As when a folder can't be marked because of a marker in it that isn't known.
    @Test func `failing to mark a folder again forgets nothing`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let known = try #require(bench.ledgers.all.first?.folder("\(bench.store.area.root)/2026"))
        let marker = bench.real.appending(path: known.marker(bench).path)
        try Data("Something else".utf8).write(to: marker)
        await #expect(throws: TestStore.Unmarkable.self) { try await bench.send(Bench.bytes(2), to: "2026/B.JPG") }
        try known.marker(bench).contents.write(to: marker)
        _ = await bench.cleaner(bench.relaunched).tidy { _ in true }
        #expect(!sent.fileExists)
        #expect(try bench.contents().isEmpty)
    }

    @Test func `a ledger that can't be read is kept`() async throws {
        let bench = try TestModeBench()
        try await bench.send(Bench.bytes(1), to: "A.JPG")
        func ledgers() throws -> [URL] { try FileManager.default.contentsOfDirectory(at: bench.ledgerFolder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != "device" } }
        let damaged = Data("not a ledger".utf8)
        try damaged.write(to: try #require(try ledgers().first))
        await #expect(throws: TestStore.Unmarkable.self) { try await bench.send(Bench.bytes(2), to: "B.JPG", ledgers: bench.relaunched) }
        #expect(try ledgers().contains { try Data(contentsOf: $0) == damaged })
    }

    @Test func `the import folder spelled another way is still the same`() async throws {
        let bench = try TestModeBench(.smb)
        let before = try bench.contents()
        try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        var respelled = bench.destination
        respelled.smb.importFolder = "camera"
        #expect(respelled.key(testMode: true) == bench.destination.key(testMode: true))
        let ledgers = bench.relaunched
        let store = TestStore(bench.base, for: respelled, ledgers: ledgers)
        let cleaner = TestCleaner(ledgers: ledgers, target: { _ in NAS.Target(destination: respelled, key: respelled.key(testMode: true), store: store) }, keeps: { false })
        _ = await cleaner.tidy { _ in true }
        #expect(try bench.contents() == before)
        #expect(cleaner.reports.map(\.files) == [1])
    }

    @Test func `a folder of the test folder's name that was there already stays`() async throws {
        let bench = try TestModeBench(visibly: true)
        _ = try bench.bench.folder("Photos/Takeup Test")
        try await bench.send(Bench.bytes(1), to: "A.JPG")
        _ = await bench.cleaner().tidy { _ in true }
        #expect(try bench.contents() == ["Takeup Test"])
    }

    @Test func `files at a destination that isn't coming back can be left there`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "A.JPG")
        let cleaner = bench.cleaner()
        cleaner.forget(bench.destination.key(testMode: true))
        #expect(!cleaner.hasWork && cleaner.batches.isEmpty)
        _ = await cleaner.tidy { _ in true }
        #expect(sent.fileExists)
        #expect(bench.relaunched.all.isEmpty)
    }

    @Test func `files are kept until asked for`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "A.JPG")
        let cleaner = bench.cleaner(keeps: true)
        #expect(!cleaner.hasWork)
        _ = await cleaner.tidy { _ in true }
        #expect(sent.fileExists)
        #expect(cleaner.batches.map(\.files) == [1])
        cleaner.removeAll()
        #expect(cleaner.hasWork)
        _ = await cleaner.tidy { _ in true }
        #expect(!sent.fileExists)
        #expect(!cleaner.hasWork)
    }

    @Test func `nothing is removed while it's still needed`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "A.JPG")
        _ = await bench.cleaner().tidy { $0 != bench.destination.key(testMode: true) }
        #expect(sent.fileExists)
    }

    @Test func `a destination that's away is waited for`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "A.JPG")
        let aside = bench.bench.root.appending(path: ".Trash/Photos")
        try FileManager.default.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: bench.real, to: aside)
        let cleaner = bench.cleaner()
        #expect(await cleaner.tidy { _ in true } != nil)
        #expect(cleaner.state == .waiting(for: bench.destination))
        #expect(cleaner.hasWork)
        // Moved, rather than gone: the bookmark follows it, which is why the Trash doesn't count.
        #expect(filesLeft(in: aside).contains("A.JPG"))
        try FileManager.default.moveItem(at: aside, to: bench.real)
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(!sent.fileExists)
        #expect(cleaner.reports.first?.files == 1)
    }

    @Test func `a file that can't be deleted is said, and tried again when asked`() async throws {
        let bench = try TestModeBench()
        let sent = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let folder = sent.deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        let cleaner = bench.cleaner()
        _ = await cleaner.tidy { _ in true }
        #expect(sent.fileExists)
        #expect(cleaner.batches.first?.problems.count == 1)
        #expect(!cleaner.hasWork)
        // Whatever it was may have passed by the next launch.
        #expect(bench.cleaner(bench.relaunched).hasWork)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        cleaner.removeAll()
        _ = await cleaner.tidy { _ in true }
        #expect(try bench.contents().isEmpty)
    }

    /// Two devices can test with one share, and each must leave the other's files be.
    @Test func `another device's test files stay`() async throws {
        let bench = try TestModeBench()
        let other = TestLedgers(folder: bench.bench.root.appending(path: "Other device", directoryHint: .isDirectory))
        let mine = try await bench.send(Bench.bytes(1), to: "2026/A.JPG")
        let file = try bench.bench.file("other", Bench.bytes(1))
        try await bench.store(other).send(file, to: "2026/A.JPG")
        let theirs = bench.real.appending(path: "\(TestArea(bench.destination, device: other.device).root)/2026/A.JPG")
        #expect(mine.fileExists && theirs.fileExists)
        let cleaner = bench.cleaner()
        _ = await cleaner.tidy { _ in true }
        #expect(!mine.fileExists && theirs.fileExists)
        #expect(cleaner.reports.first?.foldersLeft == 0)
        _ = await bench.cleaner(other).tidy { _ in true }
        #expect(try bench.contents().isEmpty)
    }
}

private extension TestLedger.Folder {
    @MainActor func marker(_ bench: TestModeBench) -> TestMarker { TestMarker(self, device: bench.ledgers.device) }
}
