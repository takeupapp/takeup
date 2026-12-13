import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Where pieces of an import meet: destinations set up late, shots sharing a name, folders that
/// hold what was deleted.
extension ImporterEraseTests {
    /// The old app's built-in settings were never saved unless changed, so after updating it can have
    /// an import to finish and no destination.
    @Test func anOldImportWaitsForADestinationToBeSetUp() async throws {
        let first = importer()
        try await copyCard(first, .never, rejecting: false)
        first.finish(.leave)
        var record = try #require(ImportRecord.all().first)
        record.destination = nil
        try record.save()

        let share = card.deletingLastPathComponent().appending(path: "Share", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
        let live = LiveDestination(Destination(), testMode: false) { destination in
            if destination.isConfigured { MountedNAS(root: share) } else { UnsetNAS() }
        }
        let importer = Importer(seesCards: true, target: { live.target(for: $0) }, eraseSetting: { .never }) { _, _ in }
        importer.startWorking()
        try await until("uploads wait") { if case .stopped = importer.activity { true } else { false } }

        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Photos"
        live.set(Destination(smb: settings))
        importer.nudge()
        try await until("the old import is done") { importer.history.count == 1 }
        #expect(filesLeft(in: share) == ["DSCF0001.JPG", "DSCF0002.JPG", "DSCF0003.JPG"])
        #expect(ImportRecord.all().first?.destination?.smb.share == "Photos")
    }

    /// Cameras that number each folder from 1 again, and any camera past 9999.
    @Test(arguments: [EraseMode.afterUpload, .now])
    func shotsOfOneNameInTwoFoldersAreBothImported(mode: EraseMode) async throws {
        let twin = card.appending(path: "DCIM/101_FUJI/DSCF0001.JPG")
        try FileManager.default.createDirectory(at: twin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Bench.bytes(44).write(to: twin)
        try connectNAS()
        let importer = importer(setting: { mode })
        try await copyCard(importer, mode, rejecting: false)
        importer.finish(mode == .now ? .eraseNow : .eraseWhenUploaded)
        importer.startWorking()
        try await until("the card is erased") { importer.step == .idle && importer.history.first?.card != nil }
        #expect(importer.history.first?.card == .erased)
        #expect(left == [])
        #expect(!twin.fileExists)
        let names = filesLeft(in: nas)
        #expect(names == ["DSCF0001.JPG", "DSCF0001_1.JPG", "DSCF0002.JPG", "DSCF0003.JPG"])
        let job = try #require(importer.history.first)
        for seed in [UInt8(1), 44] {
            let copies = job.entries.compactMap(\.nasPath).map { nas.appending(path: $0) }
            #expect(copies.contains { (try? Data(contentsOf: $0)) == Bench.bytes(seed) })
            #expect(job.entries.contains { (try? Data(contentsOf: job.stagedURL(of: $0))) == Bench.bytes(seed) })
        }
    }
}

struct DeletedFilesTests {
    /// Windows leaves one at the top of every drive it has deleted from.
    @Test func whatIsInAWindowsRecycleBinIsNotAlreadyThere() async throws {
        let bench = FolderBench()
        let store = FolderStore(place: try bench.place())
        try Bench.bytes(1).write(to: try bench.folder("Photos/$RECYCLE.BIN/S-1-5-21/$RABCDEF").appending(path: "A.RAF"))
        try Bench.bytes(2).write(to: try bench.folder("Photos/2026").appending(path: "B.RAF"))
        let (folders, _) = await NASIndex.update([:], from: "", in: store)
        #expect(NASIndex.byKey(folders).values.joined().sorted() == ["2026/B.RAF"])
    }

    /// It's deleted whenever sample shots are left or the app opens.
    @Test func sampleShotsFolderIsRefused() throws {
        let inside = SampleShots.folder.appending(path: "Mine", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: SampleShots.folder) }
        #expect(throws: FolderPlace.Refusal.insideTakeup) { try FolderPlace(choosing: inside, card: nil) }
    }
}

#if os(iOS)
struct FolderAccessTests {
    /// A drive's contents copied to another, the mark included: each is reached by its own bookmark.
    @Test func aFolderChosenSinceIsNotTakenForTheOneItWasCopiedFrom() throws {
        let bench = FolderBench()
        let mark = Data(UUID().uuidString.utf8)
        func place(_ name: String) throws -> FolderPlace {
            let url = try bench.folder(name)
            try mark.write(to: url.appending(path: FolderPlace.markerName))
            var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(FolderPlace(choosing: url, card: nil))) as? [String: Any])
            saved["storage"] = "drive"
            saved["path"] = "Photos"
            saved["marker"] = String(decoding: mark, as: UTF8.self)
            saved["volume"] = nil
            return try JSONDecoder().decode(FolderPlace.self, from: JSONSerialization.data(withJSONObject: saved))
        }
        let first = try place("First"), copy = try place("Copy")
        #expect(first.key == copy.key)
        // Moved, so that its bookmark is renewed.
        let moved = bench.root.appending(path: "Moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: bench.root.appending(path: "First"), to: moved)
        #expect(FolderAccess.open(first)?.lastPathComponent == "Moved")
        #expect(FolderAccess.open(copy)?.lastPathComponent == "Copy")
    }
}
#endif

extension ImporterEraseTests {
    /// Says where it was asked from.
    nonisolated final class Asked: NASStore {
        let onMain = Flag()
        private func note() { if Thread.isMainThread { onMain.set(true) } }
        var isConnected: Bool { note(); return false }
        func connect() async throws { note(); throw UploadProblem.NotConnected() }
        func connectForReading() async { note() }
        func item(at path: String) async throws -> NASItem? { nil }
        func contents(of folder: String) async throws -> [NASItem] { [] }
        func fingerprint(of path: String) async throws -> String { "" }
        func hash(of path: String) async throws -> String { "" }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
        func fileURL(of path: String) -> URL? { nil }
    }

    /// A drive spinning up, or a share whose server has gone, can take many seconds to answer.
    @Test func theWindowNeverWaitsForAStoreToAnswer() async throws {
        let store = Asked()
        #expect(await !store.checkConnected())
        var record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        record.entries = [ImportRecord.Entry(shot: "A", folder: "", originalName: "A.JPG", size: 1, hash: "x", state: .staged)]
        try record.save()
        defer { record.discard() }
        let importer = Importer(seesCards: true, target: { NAS.Target(destination: $0 ?? Destination(), key: "asked", store: store) }, eraseSetting: { .never }) { _, _ in }
        importer.startWorking()
        for _ in 0..<500 where importer.activity == .idle { try await Task.sleep(for: .milliseconds(20)) }
        #expect(importer.activity == .stopped(.waiting(for: Destination())))
        #expect(!store.onMain.isSet)
        await importer.retire()
    }
}

extension ImporterEraseTests {
    /// Connects only once it's let.
    nonisolated struct SlowToConnect: NASStore {
        let base: MountedNAS
        let connecting = Flag(), release = Flag()
        var isConnected: Bool { base.isConnected }
        func connect() async throws {
            connecting.set(true)
            while !release.isSet { try await Task.sleep(for: .milliseconds(5)) }
            try await base.connect()
        }
        func connectForReading() async {}
        func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
        func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
        func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
        func hash(of path: String) async throws -> String { try await base.hash(of: path) }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
            try await base.upload(file, to: path, hash: hash, progress: progress)
        }
        func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
    }

    private func importer(at store: any NASStore, _ mode: EraseMode) -> Importer {
        Importer(seesCards: true, target: {
            let target = NAS.target(for: $0)
            return NAS.Target(destination: target.destination, key: target.key, store: store)
        }, eraseSetting: { mode }) { _, _ in }
    }

    /// iPadOS suspends the app once it's told there's nothing left to do.
    @Test func thereIsWorkLeftWhileConnectingBeforeAnUpload() async throws {
        try connectNAS()
        let store = SlowToConnect(base: MountedNAS(root: nas, importFolder: NAS.importFolder))
        let importer = importer(at: store, .afterUpload)
        importer.startWorking()
        #expect(!importer.hasWorkLeft)
        try await copyCard(importer, .afterUpload)
        try await until("the destination is connected to") { store.connecting.isSet }
        #expect(importer.step == .choosing)
        #expect(importer.activity == .idle)
        #expect(importer.hasWorkLeft)
        #if os(macOS)
        #expect(importer.headline == NAS.destination.sending)
        #endif

        store.release.set(true)
        try await until("the upload finishes") { importer.history.count == 1 && importer.activity == .idle }
        #if os(macOS)
        #expect(importer.headline == "Uploads finished")
        #endif
        // All that's left is for the user to choose.
        #expect(!importer.hasWorkLeft)

        // The same again before the card is erased.
        store.connecting.set(false)
        store.release.set(false)
        importer.finish(.eraseWhenUploaded)
        try await until("the destination is connected to again") { store.connecting.isSet }
        #expect(importer.activity == .idle)
        #expect(importer.hasWorkLeft)
        store.release.set(true)
        try await until("the card is erased") { importer.history.first?.card == .erased && importer.activity == .idle }
        #expect(!importer.hasWorkLeft)
        await importer.retire()
    }
}

extension ImporterEraseTests {
    /// A clip has no date but its file's.
    @Test func aClipRecoveredFromTheRejectedBinGoesWhereItWouldHave() async throws {
        let filmed = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 60 * 86_400).rounded())
        let clip = shot(3).deletingPathExtension().appendingPathExtension("MOV")
        try FileManager.default.moveItem(at: shot(3), to: clip)
        for file in [shot(1), clip] {
            try FileManager.default.setAttributes([.modificationDate: filmed], ofItemAtPath: file.path(percentEncoded: false))
        }
        let importer = importer()
        try await copyCard(importer, .never)
        importer.finish(.leave)
        let job = try #require(importer.jobs.first)
        let staged = job.stagedURL(of: try #require(job.entries.first { $0.originalName == "DSCF0001.JPG" }))
        #expect(try CardCopies.modificationDate(of: staged) == filmed)

        let bin = try #require(RejectedBin.folder(of: job))
        let (past, shots) = await PastImport.load(job, bin: bin, recoveries: [], earlierBins: [])
        let reject = try #require(shots.first { past.rejected.contains($0.id) })
        #expect(reject.files.map(\.url.lastPathComponent) == ["DSCF0003.MOV"])
        try await importer.recover([reject], from: job, bin: bin)
        #expect(importer.jobs.first?.entries.map(\.folder) == [NAS.destination.importFolder(for: filmed)])
        await importer.retire()
    }
}

extension ImporterEraseTests {
    /// A share that closed the connection while it was idle, as the first request finds.
    nonisolated final class Idled: NASStore {
        let base: MountedNAS
        let hasFailed = Flag()
        init(_ base: MountedNAS) { self.base = base }

        var isConnected: Bool { base.isConnected }
        func connect() async throws { try await base.connect() }
        func connectForReading() async {}
        func item(at path: String) async throws -> NASItem? {
            if !hasFailed.isSet {
                hasFailed.set(true)
                throw POSIXError(.EPERM)
            }
            return try await base.item(at: path)
        }
        func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
        func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
        func hash(of path: String) async throws -> String { try await base.hash(of: path) }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
            try await base.upload(file, to: path, hash: hash, progress: progress)
        }
        func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
    }

    @Test func aConnectionClosedWhileIdleIsNotAProblemToTellOf() async throws {
        try connectNAS()
        let store = Idled(MountedNAS(root: nas, importFolder: NAS.importFolder))
        let told = Mutex<[String]>([])
        let importer = Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, retryDelay: .milliseconds(20), eraseSetting: { .never }, notify: { title, _ in told.withLock { $0.append(title) } })
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        importer.startWorking()
        try await until("the upload finishes") { importer.history.count == 1 }
        #expect(store.hasFailed.isSet)
        #expect(!told.withLock { $0 }.contains { $0.hasPrefix("Uploads have stopped") })
        #expect(filesLeft(in: nas) == ["DSCF0001.JPG", "DSCF0002.JPG", "DSCF0003.JPG"])
        await importer.retire()
    }
}

extension ImporterEraseTests {
    /// Goes quiet during an upload.
    nonisolated final class Dropped: NASStore {
        let onMain = Flag()
        var isConnected: Bool {
            if Thread.isMainThread { onMain.set(true) }
            return false
        }
        func connect() async throws {}
        func connectForReading() async {}
        func item(at path: String) async throws -> NASItem? { nil }
        func contents(of folder: String) async throws -> [NASItem] { [] }
        func fingerprint(of path: String) async throws -> String { "" }
        func hash(of path: String) async throws -> String { "" }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
            throw Concurrently.Stalled(limit: .seconds(60))
        }
        func fileURL(of path: String) -> URL? { nil }
    }

    private func uploading(to destination: Destination, _ store: any NASStore) async throws {
        var record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        record.entries = [ImportRecord.Entry(shot: "A", folder: "", originalName: "A.JPG", size: 1, hash: "x", state: .staged)]
        record.destination = destination
        try record.save()
        defer { record.discard() }
        let importer = Importer(seesCards: true, target: { NAS.Target(destination: $0 ?? destination, key: "lost", store: store) }, eraseSetting: { .never }) { _, _ in }
        importer.startWorking()
        try await until("uploads wait") { importer.activity == .stopped(.waiting(for: destination)) }
        await importer.retire()
    }

    @Test func theWindowNeverWaitsForAStoreLostDuringAnUpload() async throws {
        let store = Dropped()
        try await uploading(to: NAS.destination, store)
        #expect(!store.onMain.isSet)
    }

    @Test func theWindowNeverWaitsForAFolderThatIsGone() async throws {
        let store = Asked()
        try await uploading(to: Destination(kind: .folder, folder: try FolderBench().place()), store)
        #expect(!store.onMain.isSet)
    }

    @Test func theWindowNeverWaitsForAStoreWhenPlanningAnImport() async throws {
        let store = Asked()
        let place = await ImportPlan.Place.ask(NAS.Target(destination: Destination(), key: "asked", store: store), card: card)
        #expect(!place.isConnected)
        #expect(!store.onMain.isSet)
    }

    /// However long it takes, or an import could go to the card it came from.
    @Test func aFolderOnTheCardIsRefusedHoweverSlowItIs() async throws {
        let inside = card.appending(path: "Photos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let target = NAS.Target(destination: Destination(kind: .folder, folder: try FolderPlace(choosing: inside, card: nil)), key: "card", store: MountedNAS(root: inside))
        let place = await ImportPlan.Place.ask(target, card: card, limit: .zero)
        #expect(place.refusal == .onCard)
    }
}
