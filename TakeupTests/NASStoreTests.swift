import Foundation
import Synchronization
import Testing
@testable import Takeup

struct ShowInFinderTests {
    @Test func onlyTheDestinationInUseIsKnownToBeAway() {
        func destination(_ address: String) -> Destination {
            var settings = NASSettings()
            settings.homeAddress = address
            settings.share = "Photos"
            return Destination(smb: settings)
        }
        let inUse = destination("new.invalid"), old = destination("old.invalid")
        #expect(ImportsPanel.isKnownAway(inUse, inUse: inUse, .notConnected))
        #expect(!ImportsPanel.isKnownAway(inUse, inUse: inUse, .ready))
        #expect(!ImportsPanel.isKnownAway(inUse, inUse: inUse, .refreshing))
        #expect(!ImportsPanel.isKnownAway(old, inUse: inUse, .notConnected))
        #expect(!ImportsPanel.isKnownAway(inUse, inUse: inUse, nil))
    }
}

struct NASStoreTests {
    private func share() throws -> MountedNAS {
        let root = URL.testFolder.appending(path: "nas-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "Camera"), withIntermediateDirectories: true)
        return MountedNAS(root: root)
    }

    private func file(_ bytes: Int, in folder: URL) throws -> URL {
        let url = folder.appending(path: "source-\(UUID().uuidString).RAF")
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }

    @Test func anUploadMakesItsFoldersAndArrivesWhole() async throws {
        let nas = try share()
        let source = try file(1_000_000, in: nas.root)
        let hash = try FileTransfer.hash(of: source)
        try await nas.upload(source, to: "Camera/2026/11/DSCF0001.RAF", hash: hash) { _ in }

        let item = try #require(try await nas.item(at: "Camera/2026/11/DSCF0001.RAF"))
        #expect(item.size == 1_000_000)
        #expect(try await nas.contents(of: "Camera/2026/11").map(\.name) == ["DSCF0001.RAF"])
    }

    @Test func anUploadNeverReplacesAFile() async throws {
        let nas = try share()
        let source = try file(1000, in: nas.root)
        let hash = try FileTransfer.hash(of: source)
        try await nas.upload(source, to: "Camera/a.RAF", hash: hash) { _ in }
        let other = try file(2000, in: nas.root)
        let otherHash = try FileTransfer.hash(of: other)
        await #expect(throws: FileTransfer.Failure.self) {
            try await nas.upload(other, to: "Camera/a.RAF", hash: otherHash) { _ in }
        }
        #expect(try await nas.hash(of: "Camera/a.RAF") == hash)
    }

    @Test func aFileThatDoesNotMatchItsHashIsNotUploaded() async throws {
        let nas = try share()
        let source = try file(1000, in: nas.root)
        await #expect(throws: FileTransfer.Failure.self) {
            try await nas.upload(source, to: "Camera/a.RAF", hash: "not its hash") { _ in }
        }
        #expect(try await nas.item(at: "Camera/a.RAF") == nil)
    }

    @Test func listingsLeaveOutHiddenFilesAndSayWhatIsAFolder() async throws {
        let nas = try share()
        try Data([1]).write(to: nas.root.appending(path: "Camera/.DS_Store"))
        try Data([1, 2]).write(to: nas.root.appending(path: "Camera/a.HIF"))
        let listed = try await nas.contents(of: "Camera")
        #expect(listed.map(\.name) == ["a.HIF"])
        #expect(try await nas.contents(of: "").first { $0.name == "Camera" }?.isDirectory == true)
    }

    /// A folder that can't be looked in stands for a share that fails for a moment.
    @Test func onlyWhatIsCertainlyNotThereIsMissing() async throws {
        let nas = try share()
        try Data([1]).write(to: nas.root.appending(path: "Camera/a.HIF"))
        #expect(try await nas.item(at: "Camera/b.HIF") == nil)
        #expect(try await nas.item(at: "Elsewhere/a.HIF") == nil)
        #expect(try await nas.item(at: "Camera/a.HIF/b.HIF") == nil)

        let folder = nas.root.appending(path: "Camera").path(percentEncoded: false)
        let store = FolderStore(place: try FolderPlace(choosing: nas.root, card: nil))
        chmod(folder, 0)
        defer { chmod(folder, 0o755) }
        for path in ["Camera/a.HIF", "Camera/b.HIF"] {
            await #expect(throws: POSIXError(.EACCES)) { _ = try await nas.item(at: path) }
            await #expect(throws: POSIXError(.EACCES)) { _ = try await store.item(at: path) }
        }
    }

    @Test func everyListingIsAFreshOne() async throws {
        let nas = try share()
        let file = nas.root.appending(path: "Camera/a.HIF")
        try Data([1, 2]).write(to: file)
        #expect(try await nas.contents(of: "Camera").map(\.size) == [2])
        try Data([1, 2, 3]).write(to: file)
        #expect(try await nas.contents(of: "Camera").map(\.size) == [3])
        #expect(try await nas.item(at: "Camera/a.HIF")?.size == 3)
    }

    /// The iPad samples NAS files piece by piece over SMB, so the pieces must hash as the Mac's
    /// whole-file sample does.
    @Test func samplingByPiecesMatchesTheSample() throws {
        let folder = URL.testFolder
        for size in [100, 500_000] {
            let url = try file(size, in: folder)
            let data = try Data(contentsOf: url)
            let pieces = FileTransfer.samplePieces(size: UInt64(size)).map { data[Int($0.lowerBound)..<Int($0.upperBound)] }
            #expect(FileTransfer.sampleHash(of: pieces.map { Data($0) }) == (try FileTransfer.sample(of: url)))
        }
    }
}

struct NASIndexTests {
    /// Records every path asked about, to show nothing outside the import folder is.
    nonisolated private final class Spy: NASStore, Sendable {
        let base: MountedNAS
        let asked = Mutex<[String]>([])
        init(_ base: MountedNAS) { self.base = base }

        var isConnected: Bool { base.isConnected }
        func connect() async throws {}
        func connectForReading() async {}
        func item(at path: String) async throws -> NASItem? {
            asked.withLock { $0.append(path) }
            return try await base.item(at: path)
        }
        func contents(of folder: String) async throws -> [NASItem] {
            asked.withLock { $0.append(folder) }
            return try await base.contents(of: folder)
        }
        func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
        func hash(of path: String) async throws -> String { try await base.hash(of: path) }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
        func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
    }

    @Test func theIndexListsOnlyTheImportFolder() async throws {
        let root = URL.testFolder.appending(path: "nas-\(UUID().uuidString)", directoryHint: .isDirectory)
        for path in ["Photos/Imports/2026/11/DSCF0001.RAF", "Photos/Elsewhere/DSCF0002.RAF", "Other/DSCF0003.RAF"] {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: url)
        }
        let store = Spy(MountedNAS(root: root, importFolder: "Photos/Imports"))

        let (folders, listed) = await NASIndex.update([:], from: "Photos/Imports", in: store)

        #expect(Set(folders.keys) == ["Photos/Imports", "Photos/Imports/2026", "Photos/Imports/2026/11"])
        #expect(listed == 3)
        #expect(store.asked.withLock { $0 }.allSatisfy { $0 == "Photos/Imports" || $0.hasPrefix("Photos/Imports/") })
        let byKey = NASIndex.byKey(folders)
        #expect(byKey.values.flatMap { $0 } == ["Photos/Imports/2026/11/DSCF0001.RAF"])
    }
}

struct NASCheckTests {
    /// Says where it was asked from.
    nonisolated private final class Asked: NASStore {
        let askedOnMain = Mutex<[Bool]>([])
        private func note() { askedOnMain.withLock { $0.append(Thread.isMainThread) } }
        var isConnected: Bool { note(); return true }
        func connect() async throws { note() }
        func connectForReading() async { note() }
        func item(at path: String) async throws -> NASItem? { note(); return nil }
        func contents(of folder: String) async throws -> [NASItem] { note(); return [NASItem(name: "A.RAF", isDirectory: false, size: 3, modified: .now)] }
        func fingerprint(of path: String) async throws -> String { note(); return "asked" }
        func localFingerprint(of file: URL) throws -> String { note(); return "asked" }
        func hash(of path: String) async throws -> String { "" }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
        func fileURL(of path: String) -> URL? { nil }
    }

    /// A share whose server has gone can take many seconds to answer.
    @Test @MainActor func theWindowNeverWaitsForACheck() async {
        let store = Asked()
        let target = NAS.Target(destination: Destination(), key: "asked-\(UUID().uuidString)", store: store)
        let file = CardFile(url: URL(filePath: "/card/A.RAF"), size: 3)
        let shot = NASCheck.Shot(item: MediaItem(id: "A", stem: "A", files: [file], kind: .photo, captureDate: .now, displayFile: file, aspectRatio: 1.5), candidates: [file.url: ["A.RAF"]])
        #expect(await NASCheck.run([NASCheck.Request(file: file, candidates: ["A.RAF"])], at: target) == [file.url: "A.RAF"])
        #expect(await NASCheck.run([shot], at: target) == [file.url: "A.RAF"])
        let asked = store.askedOnMain.withLock { $0 }
        #expect(!asked.isEmpty && !asked.contains(true))
    }
}

struct SampleCacheTests {
    private func url() -> URL {
        URL.testFolder.appending(path: "samples-\(UUID().uuidString).json")
    }

    @Test func fingerprintsAreKeptApartByDestination() {
        let url = url()
        let cache = SampleCache(url: url)
        let entry = SampleCache.Entry(stamp: NASCheck.Stamp(size: 3, modified: .distantPast), fingerprint: "abc")
        cache.set("Camera/a.RAF", at: "smb://one/media/camera", entry)
        cache.save()

        let read = SampleCache(url: url)
        #expect(read.get("Camera/a.RAF", at: "smb://one/media/camera")?.fingerprint == "abc")
        #expect(read.get("Camera/a.RAF", at: "smb://two/media/camera") == nil)
    }

    @Test func itIsWrittenOnlyWhenItHasChanged() throws {
        let url = url()
        let cache = SampleCache(url: url)
        let entry = SampleCache.Entry(stamp: NASCheck.Stamp(size: 3, modified: .distantPast), fingerprint: "abc")
        cache.save()
        #expect(!url.fileExists)
        cache.set("a.RAF", at: "nas", entry)
        cache.save()
        #expect(url.fileExists)
        try FileManager.default.removeItem(at: url)
        cache.save()
        #expect(!url.fileExists)
        cache.set("b.RAF", at: "nas", entry)
        cache.save()
        #expect(SampleCache(url: url).get("a.RAF", at: "nas") != nil)
    }

    /// Which share an old cache's samples came from can't be told, so none is trusted.
    @Test func aCacheSavedBeforeDestinationsIsNotRead() throws {
        let url = url()
        let old = #"{"Camera/a.RAF":{"stamp":{"size":3,"modified":0},"sample":"abc"}}"#
        try Data(old.utf8).write(to: url)
        #expect(SampleCache(url: url).get("Camera/a.RAF", at: "smb://one/media/camera") == nil)
    }
}
