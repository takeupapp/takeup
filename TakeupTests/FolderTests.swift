import Foundation
import Testing
@testable import Takeup

nonisolated extension FolderPlace {
    /// The folder as it would be kept if it were somewhere else, as tests only have this device's disk.
    func stored(_ storage: Storage, service: CloudService? = nil, name: String? = nil, named: Named? = nil, volume: String? = nil) throws -> FolderPlace {
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any])
        saved["storage"] = storage.rawValue
        if let service { saved["service"] = ["name": service.name] }
        if let name { saved["name"] = name }
        if let named { saved["named"] = named.rawValue }
        if let volume { saved["volume"] = volume }
        return try JSONDecoder().decode(FolderPlace.self, from: JSONSerialization.data(withJSONObject: saved))
    }
}

/// A folder to import to, beside a card's and this device's copies.
struct FolderBench {
    let root = URL.testFolder.appending(path: "folder-\(UUID().uuidString)", directoryHint: .isDirectory)

    func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func place(_ path: String = "Photos") throws -> FolderPlace {
        try FolderPlace(choosing: try folder(path), card: nil)
    }

    func file(_ name: String, _ data: Data) throws -> URL {
        let url = try folder("files").appending(path: name)
        try data.write(to: url)
        return url
    }
}

extension NASStore {
    func send(_ file: URL, to path: String) async throws {
        try await upload(file, to: path, hash: try FileTransfer.hash(of: file)) { _ in }
    }
}

func filesLeft(in folder: URL) -> Set<String> {
    Set((FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { !$0.hasDirectoryPath }.map(\.lastPathComponent))
}

struct FolderPlaceTests {
    let bench = FolderBench()

    @Test func aFolderIsSavedAndFoundAgain() throws {
        let defaults = try UserDefaults.forTesting()
        let destination = Destination(kind: .folder, folder: try bench.place())
        #expect(destination.isConfigured)
        destination.save(to: defaults)
        let read = Destination.saved(in: defaults)
        #expect(read == destination)
        #expect(read.key(testMode: false) == destination.key(testMode: false))
        #expect(NAS.makeStore(for: read).isConnected)
        #expect(read.importFolder == "")
        #expect(try #require(read.folder).path.hasSuffix("\(bench.root.lastPathComponent)/Photos"))
    }

    @Test func aDestinationSavedBeforeFoldersIsStillANAS() throws {
        let old = #"{"kind":"smb","name":"Synology","smb":{"homeAddress":"nas.local","share":"Photos"},"layout":{"levels":["year"]}}"#
        let read = try JSONDecoder().decode(Destination.self, from: Data(old.utf8))
        #expect(read.kind == .smb)
        #expect(read.folder == nil)
        #expect(read.key(testMode: false) == "smb://nas.local/photos/")
    }

    @Test func eachFolderHasAKeyOfItsOwnAndKeepsIt() throws {
        let one = try bench.place("One"), two = try bench.place("Two")
        #expect(one.key != two.key)
        #expect(try bench.place("One").key == one.key)
        #expect(try bench.place("One/Photos").key != bench.place("Two/Photos").key)
        #expect(try one.stored(.drive, volume: "another drive").key != one.key)
        #expect(Destination(kind: .folder, folder: one).needsCheck(replacing: Destination(kind: .folder, folder: two), testMode: false))
        #expect(Destination(kind: .folder, folder: one).needsCheck(replacing: Destination(), testMode: false))
    }

    @Test func onMyDeviceIsNamedAsInFiles() throws {
        #expect(try bench.place("File Provider Storage").name == "On My \(Device.name)")
        #expect(try bench.place("File Provider Storage/Photos").name == "Photos")
    }

    @Test func takeupsOwnFoldersAreRefused() throws {
        try FileManager.default.createDirectory(at: ImportRecord.staging, withIntermediateDirectories: true)
        #expect(throws: FolderPlace.Refusal.insideTakeup) { try FolderPlace(choosing: ImportRecord.staging, card: nil) }
        #expect(throws: FolderPlace.Refusal.insideTakeup) { try FolderPlace(choosing: AppPaths.support, card: nil) }
        #expect(throws: FolderPlace.Refusal.aroundTakeup) { try FolderPlace(choosing: AppPaths.support.deletingLastPathComponent(), card: nil) }
        // However it's reached.
        let link = try bench.folder("links").appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ImportRecord.staging)
        #expect(throws: FolderPlace.Refusal.insideTakeup) { try FolderPlace(choosing: link, card: nil) }
    }

    @Test func theOpenCardIsRefused() throws {
        let card = try bench.folder("CARD")
        _ = try bench.folder("CARD/DCIM/100_FUJI")
        #expect(throws: FolderPlace.Refusal.onCard) { try FolderPlace(choosing: card, card: card) }
        #expect(throws: FolderPlace.Refusal.onCard) { try FolderPlace(choosing: card.appending(path: "DCIM"), card: card) }
        #expect(throws: FolderPlace.Refusal.holdsCard) { try FolderPlace(choosing: bench.root, card: card) }
        _ = try FolderPlace(choosing: try bench.folder("Photos"), card: card)
    }

    @MainActor
    @Test func theDestinationCannotBeMovedToTheOpenCard() throws {
        let place = try bench.place("CARD")
        let destinations = Destinations(live: LiveDestination(Destination(), testMode: false) { NAS.makeStore(for: $0) }, defaults: try .forTesting())
        destinations.openCard = { [bench] in bench.root.appending(path: "CARD", directoryHint: .isDirectory) }
        #expect(throws: Destinations.Refusal.self) { try destinations.apply(Destination(kind: .folder, folder: place)) }
        #expect(destinations.current == Destination())
        destinations.openCard = { nil }
        try destinations.apply(Destination(kind: .folder, folder: place))
        #expect(destinations.current.folder == place)
    }

    @Test(arguments: [
        ("/Users/a/Library/CloudStorage/Dropbox/Camera", "Dropbox", "Camera"),
        ("/Users/a/Library/CloudStorage/GoogleDrive-a@example.com/My Drive/Camera", "Google Drive", "My Drive/Camera"),
        ("/Users/a/Library/CloudStorage/OneDrive-Personal", "OneDrive", ""),
        ("/Users/a/Library/Mobile Documents/com~apple~CloudDocs/Photos", "iCloud Drive", "Photos"),
        ("/Users/a/Dropbox/Camera", "Dropbox", "Camera"),
        ("/Users/a/Dropbox (Personal)", "Dropbox", ""),
        ("/Volumes/T7/Dropbox/Camera", "Dropbox", "Camera"),
        ("/Users/a/Google Drive/Camera", "Google Drive", "Camera"),
        ("/Users/a/Nextcloud/Photos", "Nextcloud", "Photos"),
    ])
    func cloudFoldersAreKnownByWhereTheyAre(path: String, name: String, inside: String) throws {
        let found = try #require(CloudService.find(in: path, home: "/Users/a", isUbiquitous: false))
        #expect(found.service.name == name)
        #expect(found.inside == inside)
    }

    @Test func otherFoldersAreCloudOnesOnlyIfTheSystemSaysSo() {
        #expect(CloudService.find(in: "/Users/a/Pictures", home: "/Users/a", isUbiquitous: false) == nil)
        #expect(CloudService.find(in: "/Volumes/T7/Photos", home: "/Users/a", isUbiquitous: false) == nil)
        #expect(CloudService.find(in: "/Users/a/Documents/Photos", home: "/Users/a", isUbiquitous: true)?.service == .iCloud)
        #expect(CloudService.find(in: "/Users/a/Odd", home: "/Users/a", isUbiquitous: true)?.service.name == nil)
    }

    @Test func aFolderCloudServicesKeepCountsAsOnThisDevice() throws {
        let place = try bench.place("Dropbox/Camera")
        #expect(place.storage == .cloud)
        #expect(place.copiesStayHere)
        let destination = Destination(kind: .folder, folder: place)
        #expect(destination.summary == "Dropbox/Camera (through the Dropbox app)")
        #expect(FolderStore(place: place).copiesStayHere)
    }
}

struct FolderStoreTests {
    let bench = FolderBench()

    @Test func anUploadIsWholeAndLeavesNothingElse() async throws {
        for path in ["Photos", "Dropbox"] {
            let store = FolderStore(place: try bench.place(path))
            let file = try bench.file("A.RAF", Bench.bytes(1))
            try await store.send(file, to: "2026/11/A.RAF")
            let root = try bench.folder(path)
            #expect(filesLeft(in: root) == ["A.RAF"])
            #expect(try FileTransfer.hash(of: root.appending(path: "2026/11/A.RAF")) == FileTransfer.hash(of: file))
            #expect(try await store.item(at: "2026/11/A.RAF")?.size == 1_000_000)
            #expect(try await store.item(at: "2026/11/B.RAF") == nil)
        }
    }

    @Test func aFileAlreadyThereIsNeverReplaced() async throws {
        let store = FolderStore(place: try bench.place())
        let there = try bench.folder("Photos").appending(path: "A.RAF")
        try Data([1, 2, 3]).write(to: there)
        await #expect(throws: FileTransfer.Failure.self) { try await store.send(try bench.file("A.RAF", Bench.bytes(1)), to: "A.RAF") }
        #expect(try Data(contentsOf: there) == Data([1, 2, 3]))
        // Nor by one that got there since the name was found free.
        let partial = try bench.file("partial", Data([4]))
        #expect(throws: FileTransfer.Failure.self) { try FolderStore.rename(partial, to: there) }
        #expect(try Data(contentsOf: there) == Data([1, 2, 3]))
    }

    @Test func aMissingFolderIsNeverMadeAgain() async throws {
        let store = FolderStore(place: try bench.place())
        let folder = try bench.folder("Photos")
        #expect(store.isConnected)
        try FileManager.default.removeItem(at: folder)

        #expect(!store.isConnected)
        #expect(store.fileURL(of: "A.RAF") == nil)
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.connect() }
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.send(try bench.file("A.RAF", Bench.bytes(1)), to: "2026/A.RAF") }
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.item(at: "A.RAF") }
        #expect(!folder.fileExists)
    }

    /// A missing folder fails each call at once, so without leaving the main actor nothing else gets a turn on it.
    @MainActor
    @Test func theFolderIsNeverLookedForOnTheMainActor() async throws {
        let store = FolderStore(place: try bench.place())
        let file = try bench.file("A.RAF", Bench.bytes(1))
        try FileManager.default.removeItem(at: try bench.folder("Photos"))
        func letsOthersRun(_ call: () async throws -> Void) async -> Bool {
            var ran = false
            Task { ran = true }
            do { try await call() } catch { return ran }
            return false
        }
        #expect(await letsOthersRun { try await store.connect() })
        #expect(await letsOthersRun { _ = try await store.item(at: "A.RAF") })
        #expect(await letsOthersRun { _ = try await store.contents(of: "") })
        #expect(await letsOthersRun { _ = try await store.fingerprint(of: "A.RAF") })
        #expect(await letsOthersRun { _ = try await store.hash(of: "A.RAF") })
        #expect(await letsOthersRun { try await store.upload(file, to: "A.RAF", hash: "") { _ in } })
    }

    /// The mount point of an unplugged drive, left behind as a folder on this device's own disk.
    @Test func aFolderOnAnotherVolumeIsNotTheOneChosen() async throws {
        let place = try bench.place().stored(.drive, volume: UUID().uuidString)
        let store = FolderStore(place: place)
        #expect(!store.isConnected)
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.send(try bench.file("A.RAF", Bench.bytes(1)), to: "A.RAF") }
        #expect(filesLeft(in: try bench.folder("Photos")).isEmpty)
        let target = NAS.Target(destination: Destination(kind: .folder, folder: place), key: place.key, store: store)
        #expect(await UploadProblem.classify(POSIXError(.EIO), at: target) == .waiting(for: target.destination))
    }

    @Test func aMovedFolderIsFollowedButNotIntoTheTrash() throws {
        let store = FolderStore(place: try bench.place())
        let moved = try bench.folder("Elsewhere").appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: try bench.folder("Photos"), to: moved)
        #expect(store.isConnected)
        #expect(store.fileURL(of: "")?.lastPathComponent == "Renamed")
        try FileManager.default.moveItem(at: moved, to: try bench.folder(".Trash").appending(path: "Renamed"))
        #expect(!store.isConnected)
    }

    @Test func onlineOnlyFilesAreListedButNeverRead() async throws {
        let folder = try bench.folder("Dropbox/Camera")
        try Bench.bytes(1).write(to: folder.appending(path: "A.RAF"))
        try Bench.bytes(2).write(to: folder.appending(path: "B.RAF"))
        // So that reading it would fail, rather than only not be noticed.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.appending(path: "A.RAF").path(percentEncoded: false))
        let store = FolderStore(place: try bench.place("Dropbox/Camera"), isOnlineOnly: { $0.lastPathComponent == "A.RAF" })

        let (folders, _) = await NASIndex.update([:], from: "", in: store)
        #expect(folders[""]?.files == ["A.RAF": 1_000_000, "B.RAF": 1_000_000])
        #expect(try await store.item(at: "A.RAF")?.isOnlineOnly == true)
        #expect(try await store.item(at: "B.RAF")?.isOnlineOnly == false)
        await #expect(throws: FolderStore.OnlineOnly.self) { try await store.fingerprint(of: "A.RAF") }
        await #expect(throws: FolderStore.OnlineOnly.self) { try await store.hash(of: "A.RAF") }

        let card = try Bench()
        let a = try card.cardFile("A.RAF", Bench.bytes(1)), b = try card.cardFile("B.RAF", Bench.bytes(2))
        let target = NAS.Target(destination: Destination(kind: .folder, folder: store.place), key: store.place.key, store: store)
        let found = await NASCheck.run([.init(file: a, candidates: ["A.RAF"]), .init(file: b, candidates: ["B.RAF"])], at: target)
        #expect(found == [b.url: "B.RAF"])
    }

    @Test func aMatchInOneFolderIsNeverUsedForAnother() async throws {
        let card = try Bench()
        let file = try card.cardFile("A.RAF", Bench.bytes(1))
        func found(_ path: String, holding data: Data) async throws -> Bool {
            let url = try bench.folder(path).appending(path: "A.RAF")
            try data.write(to: url)
            // As alike as the index and the sample cache can see.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path(percentEncoded: false))
            let destination = Destination(kind: .folder, folder: try bench.place(path))
            return await !NASCheck.run([.init(file: file, candidates: ["A.RAF"])], at: NAS.target(for: destination)).isEmpty
        }
        #expect(try await found("One", holding: Bench.bytes(1)))
        #expect(try await !found("Two", holding: Bench.bytes(9)))
    }

    @MainActor
    @Test func theCheckFindsWhatIsWrong() async throws {
        let place = try bench.place()
        let check = ConnectionCheck()
        #expect(await check.run(DestinationProbe(Destination(kind: .folder, folder: place)), for: .folder))
        #expect(check.steps == [.openFolder, .write, .space])
        #expect(filesLeft(in: try bench.folder("Photos")).isEmpty)

        let path = try bench.folder("Photos").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        #expect(await !check.run(DestinationProbe(Destination(kind: .folder, folder: place)), for: .folder))
        if case .failed(let fix) = check.status(of: .write) { #expect(!fix.contains("NAS")) } else { Issue.record("Writing should fail") }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)

        try FileManager.default.removeItem(atPath: path)
        #expect(await !check.run(DestinationProbe(Destination(kind: .folder, folder: place)), for: .folder))
        if case .failed = check.status(of: .openFolder) {} else { Issue.record("Opening should fail") }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    /// A missing folder fails at once, so without leaving the main actor nothing else gets a turn on it.
    @MainActor
    @Test func theCheckNeverLooksForTheFolderOnTheMainActor() async throws {
        let probe = DestinationProbe(Destination(kind: .folder, folder: try bench.place()))
        try FileManager.default.removeItem(at: try bench.folder("Photos"))
        var ran = false
        Task { ran = true }
        do {
            _ = try await probe.run(.openFolder)
            Issue.record("Opening should fail")
        } catch {
            #expect(ran)
        }
    }

    /// Looking at it again would find the card now open inside it, and could wait for its drive.
    @MainActor
    @Test func renamingTheFolderInUseDoesNotLookAtItAgain() throws {
        let place = try bench.place()
        var destination = Destination(kind: .folder, folder: place)
        let live = LiveDestination(Destination(), testMode: false) { _ in UnsetNAS() }
        let destinations = Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting(), unfinished: { [] })
        let card = try bench.folder("Photos/Card")
        destinations.openCard = { card }
        #expect(throws: Destinations.Refusal.self) { try destinations.apply(destination) }
        destinations.openCard = { nil }
        try destinations.apply(destination)
        destinations.openCard = { card }
        destination.name = "Attic"
        try destinations.apply(destination)
        #expect(destinations.current.name == "Attic")
    }
}

struct FolderWordingTests {
    @Test(arguments: [FolderPlace.Storage.drive, .network, .device, .cloud])
    func nothingSaysNASOfAFolder(storage: FolderPlace.Storage) throws {
        let bench = FolderBench()
        let cloud = storage == .cloud
        let place = try bench.place().stored(storage, service: cloud ? CloudService(name: "Dropbox") : nil, name: cloud ? "Dropbox" : "T7", named: cloud ? .service : .drive)
        let destination = Destination(kind: .folder, folder: place)
        var said = [
            destination.displayName, destination.phrase, destination.located, destination.locatedShort, destination.summary,
            destination.waitingMessage, destination.damagedMessage, destination.fullMessage, destination.notAllowedMessage,
            destination.sending, destination.sent, destination.onlyHereNote, place.note ?? "", UploadProblem.waiting(for: destination).title,
        ]
        said += EraseMode.allCases.map { $0.explanation(at: destination) }
        said += ConnectionCheck.Step.steps(for: .folder).map(\.title)
        for code in [POSIXErrorCode.ENOSPC, .EACCES, .EROFS, .ENXIO, .ENOTCONN] {
            said.append(UploadProblem.classify(POSIXError(code), at: destination).message)
        }
        said.append(UploadProblem.classify(FileTransfer.Failure.mismatch("A.RAF"), at: destination).message)
        for text in said {
            #expect(!text.contains(/\b(NAS|server|share|network cable)\b/), "\(text)")
        }
    }

    @Test func erasingSaysWhenTheOnlyCopiesWouldBeHere() throws {
        let place = try FolderBench().place()
        func said(_ mode: EraseMode, _ storage: FolderPlace.Storage) throws -> Bool {
            mode.explanation(at: Destination(kind: .folder, folder: try place.stored(storage))).contains("The only copy is then on this")
        }
        for mode in [EraseMode.afterUpload, .now] {
            #expect(try said(mode, .device) && said(mode, .cloud))
        }
        #expect(try !said(.afterUpload, .drive) && !said(.afterUpload, .network))
    }
}

/// Erasing a card whose copies are in a folder.
struct FolderEraseTests {
    let bench: Bench
    let place: FolderPlace

    init() throws {
        bench = try Bench()
        place = try FolderPlace(choosing: bench.nas, card: nil)
    }

    private func drive() throws -> FolderStore { FolderStore(place: try place.stored(.drive), storage: { _ in .drive }) }

    @Test func aDriveCountsAsANASDoes() async throws {
        let sent = try bench.cardFile("A.RAF", Bench.bytes(1)), there = try bench.cardFile("B.RAF", Bench.bytes(2))
        let differs = try bench.cardFile("C.RAF", Bench.bytes(3))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        try bench.write(Bench.bytes(2), to: "Camera/B.RAF", in: bench.nas)
        try bench.write(Bench.bytes(3, differingBetweenSamples: true), to: "Camera/C.RAF", in: bench.nas)
        let basis: [URL: CardErase.Basis] = [sent.url: .imported(entry: 0), there.url: .atDestination("Camera/B.RAF"), differs.url: .atDestination("Camera/C.RAF")]
        let entries = [try bench.entry(sent, state: .uploaded, checkedWhole: true)]
        for mode in [EraseMode.afterUpload, .now] {
            let verdict = await bench.check([[sent], [there], [differs]], mode, entries: entries, store: try drive(), basis: basis)
            #expect(verdict.erasable == [[sent.url], [there.url]])
            #expect(verdict.kept.map(\.reason) == [.copyDiffers])
        }
        let never = await bench.check([[sent], [there]], .never, entries: entries, store: try drive(), basis: basis)
        #expect(never.erasable.isEmpty)
    }

    @Test(arguments: [FolderPlace.Storage.cloud, .device], [EraseMode.afterUpload, .now])
    func copiesOnThisDeviceCountOnceCompared(storage: FolderPlace.Storage, mode: EraseMode) async throws {
        let sent = try bench.cardFile("A.RAF", Bench.bytes(1)), there = try bench.cardFile("B.RAF", Bench.bytes(2))
        let waiting = try bench.cardFile("C.RAF", Bench.bytes(3))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        try bench.write(Bench.bytes(2), to: "Camera/B.RAF", in: bench.nas)
        let basis: [URL: CardErase.Basis] = [sent.url: .imported(entry: 0), there.url: .atDestination("Camera/B.RAF"), waiting.url: .imported(entry: 1)]
        let entries = [try bench.entry(sent, state: .uploaded, checkedWhole: true), try bench.entry(waiting, state: .staged)]
        let store = FolderStore(place: try place.stored(storage), storage: { _ in storage })
        let verdict = await bench.check([[sent], [there], [waiting]], mode, entries: entries, store: store, basis: basis)
        #expect(verdict.erasable == [[sent.url], [there.url]])
    }

    @Test(arguments: [EraseMode.afterUpload, .now])
    func aCloudCopyIsReadAgainBeforeErasing(mode: EraseMode) async throws {
        let changed = try bench.cardFile("A.RAF", Bench.bytes(1)), gone = try bench.cardFile("B.RAF", Bench.bytes(2))
        let evicted = try bench.cardFile("C.RAF", Bench.bytes(3)), evictedBefore = try bench.cardFile("D.RAF", Bench.bytes(4))
        // The same size and the same where it's sampled.
        try bench.write(Bench.bytes(1, differingBetweenSamples: true), to: "Camera/A.RAF", in: bench.nas)
        try bench.write(Bench.bytes(3), to: "Camera/C.RAF", in: bench.nas)
        try bench.write(Bench.bytes(4), to: "Camera/D.RAF", in: bench.nas)
        let files = [changed, gone, evicted]
        var basis = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1.url, CardErase.Basis.imported(entry: $0)) })
        basis[evictedBefore.url] = .atDestination("Camera/D.RAF")
        let store = FolderStore(place: try place.stored(.cloud), isOnlineOnly: { ["C.RAF", "D.RAF"].contains($0.lastPathComponent) }, storage: { _ in .cloud })

        let verdict = await bench.check((files + [evictedBefore]).map { [$0] }, mode, entries: try files.map { try bench.entry($0, state: .uploaded, checkedWhole: true) }, store: store, basis: basis)

        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.copyDiffers, .copyMissing, .copyOnlineOnly, .copyOnlineOnly])
    }

    @Test func anUnpluggedDriveConfirmsNothing() async throws {
        let sent = try bench.cardFile("A.RAF", Bench.bytes(1))
        let store = try drive()
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        try FileManager.default.removeItem(at: bench.nas)
        let verdict = await bench.check([[sent]], .afterUpload, entries: [try bench.entry(sent, state: .uploaded, checkedWhole: true)], store: store, basis: [sent.url: .imported(entry: 0)])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.copyMissing])
    }
}

/// The importer itself, importing to folders.
extension ImporterEraseTests {
    private func folder(_ name: String) throws -> (url: URL, destination: Destination) {
        let url = card.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return (url, Destination(kind: .folder, folder: try FolderPlace(choosing: url, card: nil), layout: ImportLayout(levels: [])))
    }

    @Test(arguments: ["Photos", "Dropbox"])
    func afterUploadErasesACardCopiedToThisDevice(name: String) async throws {
        let (url, destination) = try folder(name)
        let importer = importer()
        try await copyCard(importer, .afterUpload, to: destination)
        #expect(importer.eraseMode == .afterUpload)
        importer.finish(.eraseWhenUploaded)
        #expect(left == [1, 2, 3])
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card == .erased }
        #expect(filesLeft(in: url) == ["DSCF0001.JPG", "DSCF0002.JPG"])
        #expect(left == [])
    }

    @Test func nowErasesOnceStagedAndSaysTheOnlyCopyIsHere() async throws {
        let (_, destination) = try folder("Dropbox")
        let importer = importer()
        try await copyCard(importer, .now, to: destination)
        #expect(importer.shotsOnlyHere == 2)
        importer.finish(.eraseNow)
        try await until("the card is erased") { importer.step == .idle }
        #expect(left == [])
    }

    /// The record is all there is to go by: Settings have another destination by then.
    @Test func anImportStillReachesItsFolderAfterSettingsChange() async throws {
        let (old, destination) = try folder("Old")
        let first = importer()
        try await copyCard(first, .never, to: destination)
        first.finish(.leave)
        let record = try #require(ImportRecord.all().first)
        #expect(record.destination == destination)
        // Moved meanwhile too.
        let moved = old.deletingLastPathComponent().appending(path: "Moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: old, to: moved)

        let second = importer()
        second.startWorking()
        try await until("the upload is done") { second.history.count == 1 }
        #expect(filesLeft(in: moved) == ["DSCF0001.JPG", "DSCF0002.JPG"])
        #expect(!old.fileExists)
        #expect(!nas.fileExists)
    }

    @Test func aMissingFolderIsWaitedForAndHoldsUpNoOther() async throws {
        let (missing, gone) = try folder("Gone"), (there, other) = try folder("There")
        let aside = missing.deletingLastPathComponent().appending(path: ".Trash/Gone", directoryHint: .isDirectory)
        let importer = importer()
        try await copyCard(importer, .never, to: gone)
        importer.finish(.leave)
        try await copyCard(importer, .never, to: other)
        importer.finish(.leave)
        try FileManager.default.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: missing, to: aside)

        importer.startWorking()
        try await until("the other import is done") { importer.history.count == 1 }
        try await until("uploads wait") { if case .stopped = importer.activity { true } else { false } }
        #expect(importer.activity == .stopped(.waiting(for: gone)))
        #expect(filesLeft(in: there) == ["DSCF0001.JPG", "DSCF0002.JPG"])
        #expect(!missing.fileExists)

        try FileManager.default.moveItem(at: aside, to: missing)
        importer.nudge()
        try await until("the first import is done") { importer.history.count == 2 }
        #expect(filesLeft(in: missing) == ["DSCF0001.JPG", "DSCF0002.JPG"])
    }

    @Test func aShotAlreadyInTheFolderIsNumberedOrSkippedNeverReplaced() async throws {
        let (url, destination) = try folder("Photos")
        let same = url.appending(path: "DSCF0001.JPG"), other = url.appending(path: "DSCF0002.JPG")
        try Bench.bytes(1).write(to: same)
        try Bench.bytes(77).write(to: other)
        let importer = importer()
        try await copyCard(importer, .never, to: destination)
        importer.finish(.leave)
        importer.startWorking()
        try await until("the upload is done") { importer.history.count == 1 }
        #expect(try Data(contentsOf: same) == Bench.bytes(1))
        #expect(try Data(contentsOf: other) == Bench.bytes(77))
        #expect(filesLeft(in: url) == ["DSCF0001.JPG", "DSCF0002.JPG", "DSCF0002_1.JPG"])
        #expect(try Data(contentsOf: url.appending(path: "DSCF0002_1.JPG")) == Bench.bytes(2))
    }

    @Test func importingToTheCardItselfIsRefused() async throws {
        // Chosen while the card wasn't open.
        let inside = card.appending(path: "Backup", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let destination = Destination(kind: .folder, folder: try FolderPlace(choosing: inside, card: nil))
        let session = CardSession(library: NASIndex(), rejects: rejects, target: { NAS.target(for: destination) })
        await session.open(card)
        let plan = ImportPlan(session: session, target: NAS.target(for: destination))
        #expect(plan.destinationProblem == FolderPlace.Refusal.onCard.errorDescription)
        let importer = importer()
        importer.start(plan, eraseMode: .now)
        guard case .failed = importer.step else { Issue.record("Expected a refusal, got \(importer.step)"); return }
        #expect(importer.jobs.isEmpty)
        #expect(left == [1, 2, 3])
    }
}
