import Foundation
import Testing
@testable import Takeup

/// A real destination with photos in it, and Test Mode's use of it.
@MainActor
struct TestModeBench {
    let bench = FolderBench()
    let destination: Destination
    let real: URL
    let ledgers: TestLedgers

    init(_ kind: Destination.Kind = .folder, visibly: Bool = false) throws {
        real = try bench.folder("Photos")
        if kind == .folder {
            destination = {
                var destination = $0
                destination.testsVisibly = visibly
                return destination
            }(Destination(kind: .folder, folder: try bench.place()))
        } else {
            var settings = NASSettings()
            settings.homeAddress = "nas.invalid"
            settings.share = "Photos"
            settings.importFolder = "Camera"
            destination = Destination(smb: settings)
            _ = try bench.folder("Photos/Camera")
        }
        ledgers = TestLedgers(folder: bench.root.appending(path: "Test Files", directoryHint: .isDirectory))
    }

    var ledgerFolder: URL { bench.root.appending(path: "Test Files", directoryHint: .isDirectory) }
    /// As after a relaunch.
    var relaunched: TestLedgers { TestLedgers(folder: ledgerFolder) }
    var base: any TestFilesStore {
        destination.folder.map { FolderStore(place: $0) } ?? MountedNAS(root: real, importFolder: destination.importFolder)
    }
    var store: TestStore { store(ledgers) }
    func store(_ ledgers: TestLedgers, base: (any TestFilesStore)? = nil) -> TestStore { TestStore(base ?? self.base, for: destination, ledgers: ledgers) }
    func target(_ ledgers: TestLedgers, base: (any TestFilesStore)? = nil) -> NAS.Target {
        NAS.Target(destination: destination, key: destination.key(testMode: true), store: store(ledgers, base: base))
    }
    func cleaner(_ ledgers: TestLedgers? = nil, keeps: Bool = false, base: (any TestFilesStore)? = nil) -> TestCleaner {
        let ledgers = ledgers ?? self.ledgers
        let target = target(ledgers, base: base)
        return TestCleaner(ledgers: ledgers, target: { _ in target }, keeps: { keeps })
    }

    /// Where Test Mode's files are.
    var area: URL { real.appending(path: store.area.root, directoryHint: .isDirectory) }

    @discardableResult
    func send(_ data: Data, to path: String, ledgers: TestLedgers? = nil) async throws -> URL {
        let file = try bench.file("\(UUID().uuidString)", data)
        try await store(ledgers ?? self.ledgers).send(file, to: NASPath.join(destination.importFolder, path))
        return area.appending(path: path)
    }

    /// Every file and folder there, by path.
    func contents() throws -> Set<String> {
        Set(try FileManager.default.subpathsOfDirectory(atPath: real.path(percentEncoded: false)))
    }
}

struct TestAreaTests {
    @Test func `paths never lead out of the test folder`() throws {
        let area = TestArea(Destination(kind: .folder), device: "Mac-1")
        #expect(area.root == ".takeup-test/Mac-1")
        #expect(try area.path(for: "") == ".takeup-test/Mac-1")
        #expect(try area.path(for: "2026/11/A.JPG") == ".takeup-test/Mac-1/2026/11/A.JPG")
        for path in ["..", "../\u{301}A.JPG", "2026\\..\\A.JPG", "../A.JPG", "2026/../../A.JPG", "/A.JPG", "2026//A.JPG", "./A.JPG", "2026/", "A\0.JPG"] {
            #expect(throws: TestArea.Outside.self) { try area.path(for: path) }
        }
        #expect(area.holds(".takeup-test") && area.holds(".takeup-test/Mac-1/A.JPG"))
        for path in ["", "A.JPG", ".takeup-test/../A.JPG", ".takeup-testing/A.JPG", "2026/.takeup-test/A.JPG"] { #expect(!area.holds(path)) }
    }

    @Test func `a NAS keeps to the test folder, on its test share if it has one`() throws {
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Media"
        settings.importFolder = "Camera"
        var destination = Destination(smb: settings)
        let real = destination.key(testMode: false)
        #expect(TestArea(destination, device: "Mac-1").root == "Camera/.takeup-test/Mac-1")
        #expect(throws: TestArea.Outside.self) { try TestArea(destination, device: "Mac-1").path(for: "Other/A.JPG") }
        #expect(throws: TestArea.Outside.self) { try TestArea(destination, device: "Mac-1").path(for: "Cameras/A.JPG") }
        #expect(destination.smb.share(testMode: true) == "Media")
        #expect(destination.key(testMode: true) != real)

        destination.smb.testShare = "Media Test"
        #expect(TestArea(destination, device: "Mac-1").root == "Camera/Takeup Test/Mac-1")
        #expect(destination.smb.share(testMode: true) == "Media Test")
        #expect(destination.smb.share(testMode: false) == "Media")

        destination.smb.prefersTestFolder = true
        #expect(destination.smb.share(testMode: true) == "Media")
        #expect(TestArea(destination, device: "Mac-1").root == "Camera/.takeup-test/Mac-1")

        // The real share by another spelling isn't a test share.
        destination.smb.prefersTestFolder = false
        destination.smb.testShare = " media/ "
        #expect(destination.smb.share(testMode: true) == "Media")
        #expect(TestArea(destination, device: "Mac-1").own == "Camera/.takeup-test")
        #expect(destination.key(testMode: false) == real)
    }

    @Test func `folders are counted from the top of the test area`() {
        #expect(TestArea(Destination(kind: .folder), device: "M").folders(to: ".takeup-test/M/2026/11") == [".takeup-test", ".takeup-test/M", ".takeup-test/M/2026", ".takeup-test/M/2026/11"])
        var settings = NASSettings()
        settings.share = "Media"
        settings.importFolder = "Camera"
        #expect(TestArea(Destination(smb: settings), device: "M").folders(to: "Camera/.takeup-test/M") == ["Camera/.takeup-test", "Camera/.takeup-test/M"])
    }
}

@MainActor
@Suite(.serialized)
struct TestStoreTests {
    @Test(arguments: [Destination.Kind.folder, .smb])
    func `only the test folder is written to and seen`(kind: Destination.Kind) async throws {
        let bench = try TestModeBench(kind)
        let top = bench.destination.importFolder
        let mine = try bench.bench.folder("Photos/\(top)/2026/11").appending(path: "A.JPG")
        try Bench.bytes(1).write(to: mine)
        #expect(try await bench.store.item(at: NASPath.join(top, "2026/11/A.JPG")) == nil)
        let (empty, _) = await NASIndex.update([:], from: top, in: bench.store)
        #expect(empty.isEmpty)

        let sent = try await bench.send(Bench.bytes(1), to: "2026/11/A.JPG")
        #expect(sent.fileExists && sent.path(percentEncoded: false).contains("/.takeup-test/"))
        let (listed, _) = await NASIndex.update([:], from: top, in: bench.store)
        #expect(listed[NASPath.join(top, "2026/11")]?.files == ["A.JPG": 1_000_000])
        #expect(listed.values.flatMap(\.files.keys) == ["A.JPG"])
        #expect(try await bench.store.hash(of: NASPath.join(top, "2026/11/A.JPG")) == FileTransfer.hash(of: mine))
        // The real library, in turn, doesn't see the test folder.
        let (outside, _) = await NASIndex.update([:], from: top, in: bench.base)
        #expect(outside.keys.allSatisfy { !$0.contains("takeup") })
    }

    @Test func `a visible test folder isn't taken for the real library's`() async throws {
        let bench = try TestModeBench(visibly: true)
        try await bench.send(Bench.bytes(1), to: "A.JPG")
        #expect(try bench.contents().contains("Takeup Test"))
        let (outside, _) = await NASIndex.update([:], from: "", in: bench.base)
        #expect(outside.keys.sorted() == [""])
    }

    /// Through a link in place of one of its folders, test files would land among the real ones.
    @Test(arguments: [".takeup-test", "area", "area/2026"])
    func `nothing is written through a link`(link: String) async throws {
        let bench = try TestModeBench()
        let elsewhere = try bench.bench.folder("Elsewhere")
        let path = link.hasPrefix("area") ? link.replacing("area", with: bench.store.area.root) : link
        let url = bench.real.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: elsewhere)
        await #expect(throws: LocalTestFiles.NotPlain.self) { try await bench.send(Bench.bytes(1), to: "2026/A.JPG") }
        #expect(filesLeft(in: elsewhere).isEmpty)
        #expect(bench.ledgers.all.flatMap(\.files).isEmpty)
    }
}

@MainActor
@Suite(.serialized)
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

/// Whole imports in Test Mode, to a folder with photos in it already.
@MainActor
@Suite(.serialized)
struct TestModeImportTests {
    let card: ImporterEraseTests
    let bench: TestModeBench
    let live: LiveDestination
    let before: Set<String>

    init() throws {
        card = try ImporterEraseTests()
        bench = try TestModeBench()
        // The first shot is in the real library already.
        try Bench.bytes(1).write(to: try bench.bench.folder("Photos/Mine").appending(path: "DSCF0001.JPG"))
        before = try bench.contents()
        live = Self.live(bench, bench.ledgers)
    }

    /// As made at launch.
    static func live(_ bench: TestModeBench, _ ledgers: TestLedgers) -> LiveDestination {
        LiveDestination(bench.destination, testMode: true) { destination in
            TestStore(FolderStore(place: destination.folder!), for: destination, ledgers: ledgers)
        }
    }

    func importer(_ live: LiveDestination? = nil, _ ledgers: TestLedgers? = nil, keeps: Bool = false, seesCards: Bool = true) -> (Importer, TestCleaner) {
        let live = live ?? self.live
        let importer = Importer(seesCards: seesCards, target: { live.target(for: $0) }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }) { _, _ in }
        let cleaner = TestCleaner(ledgers: ledgers ?? bench.ledgers, target: { live.target(for: $0) }, keeps: { keeps })
        importer.testCleaner = cleaner
        return (importer, cleaner)
    }

    func copyCard(_ importer: Importer) async throws {
        let library = NASIndex(live: live, cacheURL: bench.bench.root.appending(path: "index.json"))
        await library.refresh()
        let session = CardSession(library: library, rejects: card.rejects, target: { live.current })
        await session.open(card.card)
        let plan = ImportPlan(session: session, target: live.current)
        #expect(plan.transfers.count == 3)
        importer.start(plan, eraseMode: .afterUpload)
        try await card.until("the card is copied") { importer.step != .copying }
        #expect(importer.step == .choosing)
    }

    var testFiles: [String] { filesLeft(in: bench.area).filter { $0.hasSuffix(".JPG") }.sorted() }

    @Test func `an import's files are sent, then removed, and the library is as it was`() async throws {
        let (importer, cleaner) = importer()
        importer.startWorking()
        try await copyCard(importer)
        try await card.until("everything is uploaded") { importer.pendingJobs.isEmpty }
        // While the card's fate is being decided, they may be what it's erased against.
        try await Task.sleep(for: .milliseconds(200))
        #expect(testFiles.count == 3)
        #expect(importer.hasTestFilesToRemove)
        importer.finish(.leave)
        try await card.until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        #expect(cleaner.reports.map(\.files) == [3])
        #expect(card.left == [1, 2, 3])
        await importer.retire()
    }

    @Test func `the card is erased before what it's erased against is removed`() async throws {
        let (importer, cleaner) = importer()
        importer.startWorking()
        try await copyCard(importer)
        importer.finish(.eraseWhenUploaded)
        try await card.until("the card is erased") { card.left.isEmpty }
        try await card.until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(importer.jobs.first?.eraseReport?.erasedShots == 3)
        #expect(try bench.contents() == before)
        await importer.retire()
    }

    /// As on an iPad until it's known which cards are in.
    @Test func `a card that's still to be erased is waited for`() async throws {
        let (importer, cleaner) = importer(seesCards: false)
        importer.startWorking()
        try await copyCard(importer)
        importer.finish(.eraseWhenUploaded)
        try await card.until("everything is uploaded") { importer.pendingJobs.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(importer.waitsToErase)
        #expect(testFiles.count == 3)
        importer.cardsRestored()
        try await card.until("the card is erased") { card.left.isEmpty }
        try await card.until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(importer.jobs.first?.eraseReport?.erasedShots == 3)
        #expect(try bench.contents() == before)
        await importer.retire()
    }

    @Test func `kept files stay until asked for`() async throws {
        let (importer, cleaner) = importer(keeps: true)
        importer.startWorking()
        try await copyCard(importer)
        try await card.until("everything is uploaded") { importer.pendingJobs.isEmpty }
        importer.finish(.leave)
        try await Task.sleep(for: .milliseconds(200))
        #expect(testFiles.count == 3)
        #expect(!importer.hasTestFilesToRemove)
        cleaner.removeAll()
        importer.nudge()
        try await card.until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        await importer.retire()
    }

    @Test func `quit before they're removed, the next launch does it`() async throws {
        let (first, _) = importer()
        first.startWorking()
        try await copyCard(first)
        try await card.until("everything is uploaded") { first.pendingJobs.isEmpty }
        await first.retire()
        #expect(testFiles.count == 3)

        let ledgers = bench.relaunched
        let (second, cleaner) = importer(Self.live(bench, ledgers), ledgers)
        second.startWorking()
        try await card.until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        await second.retire()
    }

    @Test func `nothing is removed while an import is being planned`() async throws {
        _ = try await bench.send(Bench.bytes(7), to: "Old.JPG")
        let (importer, cleaner) = importer()
        var isPlanning = true
        importer.isPlanning = { isPlanning }
        importer.startWorking()
        try await Task.sleep(for: .milliseconds(300))
        #expect(testFiles == ["Old.JPG"])
        isPlanning = false
        importer.nudge()
        try await card.until("the test files are removed") { !cleaner.hasWork && !cleaner.isRemoving }
        #expect(try bench.contents() == before)
        await importer.retire()
    }
}

#if os(macOS)
@MainActor
@Suite(.serialized)
struct TestModeDriveTests {
    /// On a share mounted from the server `TestModeServerTests` describes, when `TAKEUP_TEST_MOUNT` says where.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKEUP_TEST_MOUNT"] != nil), arguments: [false, true])
    func `a mounted share is cleaned`(visibly: Bool) async throws {
        let bench = FolderBench()
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment["TAKEUP_TEST_MOUNT"]), directoryHint: .isDirectory)
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Photos"
        settings.importFolder = "Camera"
        var destination = Destination(smb: settings)
        destination.testsVisibly = visibly
        let ledgers = TestLedgers(folder: bench.root.appending(path: "Test Files", directoryHint: .isDirectory))
        let store = TestStore(MountedNAS(root: root, importFolder: "Camera"), for: destination, ledgers: ledgers)
        let cleaner = TestCleaner(ledgers: ledgers, target: { _ in NAS.Target(destination: destination, key: destination.key(testMode: true), store: store) }, keeps: { false })
        for n in 1...3 { try await store.send(try bench.file("\(n)", Bench.bytes(UInt8(n))), to: "Camera/2026/1\(n)/\(n).JPG") }
        let changed = root.appending(path: "\(store.area.root)/2026/11/1.JPG")
        try Bench.bytes(1, differingBetweenSamples: true).write(to: changed)
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(cleaner.reports.map(\.files) == [2])
        #expect(filesLeft(in: root.appending(path: store.area.own)) == ["1.JPG"])
        #expect(root.appending(path: "Camera/2026/Mine.JPG").fileExists)
        try FileManager.default.removeItem(at: root.appending(path: store.area.own))
    }

    // One with volume UUIDs and one without; `DriveTests` covers the rest.
    @Test(arguments: ["APFS", "MS-DOS FAT32"])
    func `a drive is cleaned, but not another in its place`(fileSystem: String) async throws {
        let bench = FolderBench()
        let drive = try TestDrive(fileSystem), other = try TestDrive(fileSystem)
        let photos = try drive.folder("Photos")
        try Bench.bytes(1).write(to: photos.appending(path: "Mine.JPG"))
        let destination = Destination(kind: .folder, folder: try FolderPlace(choosing: photos, card: nil, storage: asDrive))
        let ledgers = TestLedgers(folder: bench.root.appending(path: "Test Files", directoryHint: .isDirectory))
        let store = TestStore(FolderStore(drive: try #require(destination.folder)), for: destination, ledgers: ledgers)
        let cleaner = TestCleaner(ledgers: ledgers, target: { _ in NAS.Target(destination: destination, key: destination.key(testMode: true), store: store) }, keeps: { false })
        try await store.send(try bench.file("A", Bench.bytes(1)), to: "2026/A.JPG")
        try await store.send(try bench.file("B", Bench.bytes(2)), to: "2026/B.JPG")

        // A copy of it, to the last file, in its place.
        try other.unplug()
        try other.plugIn(at: other.mountPoint)
        try FileManager.default.copyItem(at: photos, to: other.mountPoint.appending(path: "Photos"))
        try drive.unplug()
        try other.unplug()
        try other.plugIn(at: drive.mountPoint)
        let there = filesLeft(in: other.mountPoint).sorted()
        #expect(there.count { $0.hasSuffix(".JPG") } == 3)
        #expect(await cleaner.tidy { _ in true } != nil)
        #expect(filesLeft(in: other.mountPoint).sorted() == there)
        try other.unplug()
        #expect(await cleaner.tidy { _ in true } != nil)

        try drive.plugIn()
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(cleaner.reports.map(\.files) == [2])
        #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path(percentEncoded: false)).filter { !$0.hasPrefix("._") } == ["Mine.JPG"])
    }
}
#endif

#if os(iOS)
/// Against a real server with a share "Photos" holding `Camera/2026/Mine.JPG`, for the user "test" with that
/// password, when `TAKEUP_TEST_SMB` gives its `host:port`:
///
///     docker run -d --rm --name takeup-samba -p 127.0.0.1:1445:445 dperson/samba -p -u "test;test" -s "Photos;/share;yes;no;no;test"
///     TEST_RUNNER_TAKEUP_TEST_SMB=127.0.0.1:1445 Tools/test.sh ipad TakeupTests/TestModeServerTests
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] != nil))
struct TestModeServerTests {
    let bench = FolderBench()
    let nas = SMBNAS(addresses: { [ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] ?? ""] }, share: "Photos", user: "test", importFolder: "Camera", password: "test")

    func destination(visibly: Bool = false) -> Destination {
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Photos"
        settings.importFolder = "Camera"
        var destination = Destination(smb: settings)
        destination.testsVisibly = visibly
        return destination
    }

    func make(_ destination: Destination) -> (TestStore, TestCleaner, TestLedgers) {
        let ledgers = TestLedgers(folder: bench.root.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        let store = TestStore(nas, for: destination, ledgers: ledgers)
        let target = NAS.Target(destination: destination, key: destination.key(testMode: true), store: store)
        return (store, TestCleaner(ledgers: ledgers, target: { _ in target }, keeps: { false }), ledgers)
    }

    @Test(arguments: [false, true])
    func `test files come and go`(visibly: Bool) async throws {
        let (store, cleaner, _) = make(destination(visibly: visibly))
        for n in 1...3 { try await store.send(try bench.file("\(n)", Bench.bytes(UInt8(n))), to: "Camera/2026/1\(n)/\(n).JPG") }
        #expect(try await nas.item(at: "\(store.area.root)/2026/12/2.JPG")?.size == 1_000_000)
        #expect(try await store.contents(of: "Camera/2026").map(\.name).sorted() == ["11", "12", "13"])
        let (seen, _) = await NASIndex.update([:], from: "Camera", in: nas)
        #expect(seen.keys.sorted() == ["Camera", "Camera/2026"])
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(cleaner.reports.map(\.files) == [3])
        #expect(cleaner.reports.allSatisfy { $0.notes.isEmpty })
        #expect(try await nas.item(at: store.area.own) == nil)
        #expect(try await nas.item(at: "Camera/2026/Mine.JPG") != nil)
    }

    @Test func `what isn't as it was left stays`() async throws {
        let (store, cleaner, ledgers) = make(destination())
        let root = store.area.root
        for path in ["Changed", "Good", "Swapped/Photo"] { try await store.send(try bench.file(UUID().uuidString, Bench.bytes(1)), to: "Camera/\(path).JPG") }
        // The same length, under the same name.
        try await nas.perform { try await $0.removeFile(atPath: "\(root)/Changed.JPG") }
        try await nas.send(try bench.file("changed", Bench.bytes(1, differingBetweenSamples: true)), to: "\(root)/Changed.JPG")
        // Another folder, with the same photo in it.
        try await nas.perform { try await $0.moveItem(atPath: "\(root)/Swapped", toPath: "\(root)/Aside") }
        try await nas.send(try bench.file("photo", Bench.bytes(1)), to: "\(root)/Swapped/Photo.JPG")
        // Cut off, and never sent again.
        let ledger = try #require(ledgers.all.first)
        try ledger.sending("\(root)/Cut.JPG", size: 1_000_000, hash: FileTransfer.hash(of: try bench.file("cut", Bench.bytes(4))))
        let part = "\(root)/.Cut.JPG.\(UUID().uuidString).part"
        try await nas.perform { try await $0.write(data: Data([1, 2, 3]), toPath: part, progress: nil) }

        _ = await cleaner.tidy { _ in true }
        #expect(try await nas.item(at: "\(root)/Good.JPG") == nil)
        #expect(try await nas.item(at: part) == nil)
        for path in ["Changed.JPG", "Swapped/Photo.JPG", "Aside/Photo.JPG"] { #expect(try await nas.item(at: "\(root)/\(path)") != nil) }
        #expect(cleaner.reports.first?.files == 1)
        #expect(cleaner.reports.first?.left.count == 2)
        try await nas.perform { try await $0.removeDirectory(atPath: store.area.own, recursive: true) }
    }
}
#endif
