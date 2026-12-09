#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A drive to plug in and unplug: a disk image mounted somewhere only the test looks.
nonisolated final class TestDrive {
    let image: URL
    let name: String
    private(set) var mountPoint: URL
    /// Another drive may be mounted at `mountPoint` once this one is unplugged.
    private var isPluggedIn = false

    /// The folder is named after it too, as that's what the app knows a test card by.
    init(_ fileSystem: String, name: String = "T7", size: String = "64m", isSparse: Bool = false) throws {
        let base = URL(filePath: "/tmp/takeup-drives/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        image = base.appending(path: isSparse ? "drive.sparseimage" : "drive.dmg")
        mountPoint = base.appending(path: name, directoryHint: .isDirectory)
        self.name = name
        try Self.hdiutil("create", "-size", size, "-fs", fileSystem, "-volname", name, "-layout", fileSystem == "APFS" ? "GPTSPUD" : "MBRSPUD", "-type", isSparse ? "SPARSE" : "UDIF", image.path(percentEncoded: false))
        try plugIn()
    }

    func plugIn(at url: URL? = nil, readOnly: Bool = false) throws {
        if let url { mountPoint = url }
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try Self.hdiutil(["attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path(percentEncoded: false), image.path(percentEncoded: false)] + (readOnly ? ["-readonly"] : []))
        isPluggedIn = true
    }

    /// Without its folder being left behind, unless asked: what's there while it's out is the point.
    func unplug(leavingMountPoint: Bool = false) throws {
        try Self.hdiutil("detach", "-force", mountPoint.path(percentEncoded: false))
        isPluggedIn = false
        if leavingMountPoint {
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        } else if mountPoint.fileExists {
            try FileManager.default.removeItem(at: mountPoint)
        }
    }

    /// Wherever it has been mounted since.
    func unplug(device: String) throws {
        try Self.hdiutil("detach", "-force", device)
        isPluggedIn = false
    }

    func folder(_ path: String) throws -> URL {
        let url = mountPoint.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    deinit {
        if isPluggedIn { try? Self.hdiutil("detach", "-force", mountPoint.path(percentEncoded: false)) }
        try? FileManager.default.removeItem(at: image.deletingLastPathComponent())
    }

    private static func hdiutil(_ arguments: String...) throws { try hdiutil(arguments) }
    private static func hdiutil(_ arguments: [String]) throws {
        // It fails now and then while the system still has a disk busy.
        for _ in 1...5 {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments + ["-quiet"]
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 { return }
            Thread.sleep(forTimeInterval: 1)
        }
        throw POSIXError(.EIO)
    }
}

/// Disk images standing in for drives, which Takeup otherwise takes for this Mac's own storage.
nonisolated func asDrive(_ url: URL) -> FolderPlace.Storage { .drive }

extension FolderStore {
    init(drive place: FolderPlace) { self.init(place: place, storage: asDrive) }
}

@Suite(.serialized)
struct DriveTests {
    let bench = FolderBench()

    @Test(arguments: ["APFS", "HFS+", "ExFAT", "MS-DOS FAT32"])
    func unpluggedPluggedBackInAndMistakenForAnother(fileSystem: String) async throws {
        let drive = try TestDrive(fileSystem)
        let place = try FolderPlace(choosing: try drive.folder("Photos"), card: nil, storage: asDrive)
        #expect(place.storage == .drive)
        #expect(place.volume != nil)
        #expect(Destination(kind: .folder, folder: place).summary.contains("/Photos"))
        let store = FolderStore(drive: place)
        #expect(!store.copiesStayHere)
        let file = try bench.file("A.RAF", Bench.bytes(1))
        try await store.send(file, to: "2026/11/A.RAF")
        #expect(try await store.hash(of: "2026/11/A.RAF") == FileTransfer.hash(of: file))

        // Out: nothing is written where it was, even into a folder left there.
        for leaving in [false, true] {
            try drive.unplug(leavingMountPoint: leaving)
            if leaving { _ = try drive.folder("Photos") }
            #expect(!store.isConnected)
            await #expect(throws: UploadProblem.NotConnected.self) { try await store.send(file, to: "2026/11/B.RAF") }
            #expect(filesLeft(in: drive.mountPoint).isEmpty)
            #expect(drive.mountPoint.fileExists == leaving)
            if leaving { try FileManager.default.removeItem(at: drive.mountPoint) }
            try drive.plugIn()
            #expect(store.isConnected)
        }

        // Another drive of the same name, with the same folder, in its place.
        try drive.unplug()
        let other = try TestDrive(fileSystem)
        try other.unplug()
        try other.plugIn(at: drive.mountPoint)
        let lookalike = try other.folder("Photos")
        #expect(!store.isConnected)
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.send(file, to: "2026/11/B.RAF") }
        #expect(filesLeft(in: lookalike).isEmpty)
        #expect(try FolderPlace(choosing: lookalike, card: nil, storage: asDrive).key != place.key)
        try other.unplug()

        // Back, mounted somewhere else.
        try drive.plugIn(at: drive.mountPoint.deletingLastPathComponent().appending(path: "mount 1", directoryHint: .isDirectory))
        #expect(store.isConnected)
        #expect(try await store.item(at: "2026/11/A.RAF")?.size == 1_000_000)
        #expect(try FolderPlace(choosing: try drive.folder("Photos"), card: nil, storage: asDrive).key == place.key)
    }

    /// The other is given the first's device number, and its folders the same inodes.
    @Test(arguments: ["APFS", "HFS+", "ExFAT", "MS-DOS FAT32"])
    func swappedForAnotherAsACopyBeginsWritesNothingToIt(fileSystem: String) async throws {
        let drive = try TestDrive(fileSystem), other = try TestDrive(fileSystem)
        let year = try drive.folder("Photos/2026")
        _ = try other.folder("Photos/2026")
        try other.unplug()
        let store = FolderStore(drive: try FolderPlace(choosing: try drive.folder("Photos"), card: nil, storage: asDrive))

        // Opening a pipe to read it waits for someone to write to it, which holds the upload between
        // making sure of the drive and making the copy.
        let contents = Bench.bytes(1).prefix(1000)
        let hash = try FileTransfer.hash(of: try bench.file("A.RAF", Data(contents)))
        let pipe = try bench.folder("files").appending(path: "pipe")
        try #require(mkfifo(pipe.path(percentEncoded: false), 0o600) == 0)
        let leftover = year.appending(path: ".A.RAF.\(UUID().uuidString).part")
        try Data([1]).write(to: leftover)
        let written = Mutex<Int64>(0)
        let upload = Task { try await store.upload(pipe, to: "2026/A.RAF", hash: hash) { count in written.withLock { $0 += count } } }
        for _ in 0..<1000 where leftover.fileExists { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!leftover.fileExists)
        try await Task.sleep(for: .milliseconds(200))

        try drive.unplug()
        try other.plugIn(at: drive.mountPoint)
        let writer = open(pipe.path(percentEncoded: false), O_WRONLY | O_NONBLOCK)
        try #require(writer >= 0)
        _ = fcntl(writer, F_SETNOSIGPIPE, 1)
        _ = contents.withUnsafeBytes { write(writer, $0.baseAddress, $0.count) }
        close(writer)

        await #expect(throws: UploadProblem.NotConnected.self) { try await upload.value }
        #expect(written.withLock { $0 } == 0)
        #expect(filesLeft(in: try other.folder("Photos")).isEmpty)
        try other.unplug()
    }

    /// Its file may be on this Mac's own disk, with the copies staged here.
    // One with volume UUIDs and one without.
    @Test(arguments: ["APFS", "MS-DOS FAT32"])
    func aDiskImageCountsAsThisMac(fileSystem: String) throws {
        let image = try TestDrive(fileSystem)
        let place = try FolderPlace(choosing: try image.folder("Photos"), card: nil)
        #expect(place.storage == .device)
        // One chosen before Takeup knew.
        let before = try FolderPlace(choosing: try image.folder("Photos"), card: nil, storage: asDrive)
        #expect(FolderStore(place: before).copiesStayHere)
        #expect(before.key == place.key)
        // Still known from another, and waited for.
        try image.unplug()
        #expect(!FolderStore(place: place).isConnected)
        let other = try TestDrive(fileSystem)
        #expect(!place.isAt(try other.folder("Photos")))
    }

    /// As on an iPad, where every drive is on one volume.
    @Test func aDriveWithNoVolumeToTellItByIsMarked() async throws {
        let drive = try TestDrive("ExFAT"), other = try TestDrive("ExFAT")
        let place = try FolderPlace(choosing: try drive.folder("Photos"), card: nil, trustsVolumes: false, storage: asDrive)
        #expect(place.volume == nil)
        #expect(try FolderPlace(choosing: try drive.folder("Photos"), card: nil, trustsVolumes: false, storage: asDrive).key == place.key)
        #expect(place.isAt(try drive.folder("Photos")))
        #expect(!place.isAt(try other.folder("Photos")))
        #expect(try FolderPlace(choosing: try other.folder("Photos"), card: nil, trustsVolumes: false, storage: asDrive).key != place.key)
        // The marker isn't taken for a shot.
        let (folders, _) = await NASIndex.update([:], from: "", in: FolderStore(place: place))
        #expect(folders[""]?.files.isEmpty == true)
    }

    @Test(arguments: ["ExFAT", "MS-DOS FAT32"])
    func cameraFormatsKeepNamesApartAndNeverReplace(fileSystem: String) async throws {
        let drive = try TestDrive(fileSystem)
        let root = try drive.folder("Photos")
        let store = FolderStore(place: try FolderPlace(choosing: root, card: nil, storage: asDrive))
        try await store.send(try bench.file("a", Bench.bytes(1)), to: "DSCF0001.JPG")
        // The same name to this drive.
        await #expect(throws: FileTransfer.Failure.self) { try await store.send(try bench.file("b", Bench.bytes(2)), to: "dscf0001.jpg") }
        let partial = root.appending(path: "partial")
        try Data([1]).write(to: partial)
        #expect(throws: FileTransfer.Failure.self) { try FolderStore.rename(partial, to: root.appending(path: "DSCF0001.JPG")) }
        try FileManager.default.removeItem(at: partial)
        #expect(try Data(contentsOf: root.appending(path: "DSCF0001.JPG")) == Bench.bytes(1))
        #expect(filesLeft(in: root).filter { !$0.hasPrefix("._") } == ["DSCF0001.JPG"])

        // Both date folders too coarsely, or not at all, to show what was added.
        let (first, _) = await NASIndex.update([:], from: "", in: store)
        try await store.send(try bench.file("c", Bench.bytes(3)), to: "DSCF0002.JPG")
        let (second, _) = await NASIndex.update(first, from: "", in: store)
        #expect(second[""]?.files.count == 2)
    }

    @Test func aFileTooBigForFAT32IsRefusedBeforeItIsCopied() async throws {
        let drive = try TestDrive("MS-DOS FAT32")
        let store = FolderStore(place: try FolderPlace(choosing: try drive.folder("Photos"), card: nil, storage: asDrive))
        #expect(store.room?.largestFile == 4_294_967_295)
        // Takes no room: nothing is written to it.
        let clip = try bench.file("clip.MOV", Data())
        try FileHandle(forWritingTo: clip).truncate(atOffset: 4_300_000_000)
        await #expect(throws: FolderStore.TooBig.self) { try await store.upload(clip, to: "clip.MOV", hash: "") { _ in } }
        #expect(filesLeft(in: try drive.folder("Photos")).isEmpty)
        #expect(FolderStore(place: try bench.place()).room?.largestFile == nil)
    }

    @Test func aFullDriveAndALockedOneSayWhatToDo() async throws {
        let drive = try TestDrive("ExFAT", size: "20m")
        let place = try FolderPlace(choosing: try drive.folder("Photos"), card: nil, storage: asDrive)
        let store = FolderStore(place: place)
        let target = NAS.Target(destination: Destination(kind: .folder, folder: place), key: place.key, store: store)
        func problem(_ data: Data) async throws -> UploadProblem? {
            do { try await store.send(try bench.file("A.MOV", data), to: "A.MOV") } catch { return await .classify(error, at: target) }
            return nil
        }
        #expect(try await problem(Data(count: 30_000_000)) == .needsAttention(target.destination.fullMessage))
        #expect(filesLeft(in: try drive.folder("Photos")).isEmpty)
        try drive.unplug()
        try drive.plugIn(readOnly: true)
        #expect(try await problem(Data(count: 1000)) == .needsAttention(target.destination.notAllowedMessage))
    }

    @Test func aCardIsKnownWithNoneOpen() throws {
        let card = try TestDrive("ExFAT", name: "SANDCARD9")
        let photos = try card.folder("Photos")
        _ = try FolderPlace(choosing: photos, card: nil, storage: asDrive)
        _ = try card.folder("DCIM/100_FUJI")
        #expect(throws: FolderPlace.Refusal.onCard) { try FolderPlace(choosing: photos, card: nil, storage: asDrive) }
        #expect(throws: FolderPlace.Refusal.onCard) { try FolderPlace(choosing: card.mountPoint, card: nil, storage: asDrive) }
    }
}

extension ImporterEraseTests {
    private func destination(on drive: TestDrive) throws -> Destination {
        Destination(kind: .folder, folder: try FolderPlace(choosing: try drive.folder("Photos"), card: nil, storage: asDrive), layout: ImportLayout(levels: []))
    }

    /// Unplugged before the upload, with another of the same name plugged in, then back.
    @Test func afterUploadWaitsForTheRightDrive() async throws {
        let drive = try TestDrive("ExFAT")
        let destination = try destination(on: drive)
        let importer = Importer(seesCards: true, target: {
            let target = NAS.target(for: $0)
            return NAS.Target(destination: target.destination, key: target.key, store: target.destination.folder.map(FolderStore.init(drive:)) ?? target.store)
        }, eraseSetting: { .afterUpload }, notify: { _, _ in })
        try await copyCard(importer, .afterUpload, to: destination)
        #expect(importer.eraseMode == .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try drive.unplug()
        let other = try TestDrive("ExFAT")
        try other.unplug()
        try other.plugIn(at: drive.mountPoint)
        _ = try other.folder("Photos")

        importer.startWorking()
        try await until("uploads wait") { if case .stopped = importer.activity { true } else { false } }
        #expect(importer.activity == .stopped(.waiting(for: destination)))
        #expect(left == [1, 2, 3])
        #expect(filesLeft(in: try other.folder("Photos")).isEmpty)

        try other.unplug()
        try drive.plugIn()
        importer.nudge()
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(importer.history.first?.card == .erased)
        #expect(left == [])
        #expect(try Data(contentsOf: try drive.folder("Photos").appending(path: "DSCF0001.JPG")) == Bench.bytes(1))
    }

    /// The whole card, not only the folder that's open.
    @Test func importingToTheDriveTheCardIsOnIsRefused() async throws {
        let drive = try TestDrive("ExFAT", name: "SANDCARD9")
        let destination = try destination(on: drive)
        let source = try drive.folder("DCIM/100_FUJI")
        try Bench.bytes(1).write(to: source.appending(path: "DSCF0001.JPG"))
        let session = CardSession(library: NASIndex(), rejects: rejects, target: { NAS.target(for: destination) })
        await session.open(source)
        let plan = ImportPlan(session: session, target: NAS.target(for: destination))
        #expect(plan.destinationProblem == FolderPlace.Refusal.onCard.errorDescription)
        let importer = importer()
        importer.start(plan, eraseMode: .now)
        #expect(importer.jobs.isEmpty)
        #expect(source.appending(path: "DSCF0001.JPG").fileExists)
    }
}
#endif
