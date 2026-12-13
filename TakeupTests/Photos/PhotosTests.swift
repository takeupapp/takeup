// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

struct PhotosAssetTests {
    private func asset(_ names: [String], includesRaw: Bool = false) -> [PhotosAsset.Resource]? {
        PhotosAsset(files: names.map { ($0, URL(filePath: "/staged/\($0)")) }, includesRaw: includesRaw)?.resources
    }

    @Test func aRawPairSendsItsPictureAndTheRawOnlyWhenAsked() {
        #expect(asset(["DSCF0001.RAF", "DSCF0001.HIF"])?.map(\.name) == ["DSCF0001.HIF"])
        let pair = asset(["DSCF0001.RAF", "DSCF0001.HIF"], includesRaw: true)
        #expect(pair?.map(\.name) == ["DSCF0001.HIF", "DSCF0001.RAF"])
        #expect(pair?.map(\.role) == [.photo, .alternatePhoto])
    }

    @Test func aRawAloneIsThePhoto() {
        #expect(asset(["IMG_0001.CR3"])?.map(\.role) == [.photo])
    }

    @Test func aClipLeavesItsExtrasBehind() {
        let clip = asset(["GX010003.MP4", "GL010003.LRV", "GX010003.WAV"])
        #expect(clip?.map(\.name) == ["GX010003.MP4"])
        #expect(clip?.map(\.role) == [.video])
    }

    @Test func editsAloneAreNothingPhotosTakes() {
        #expect(asset(["IMG_0001.xmp", "IMG_0001.WAV"]) == nil)
    }
}

/// Imports with shots marked for Photos, against the sandbox's NAS folder.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)), .restoringDefaults(PhotosOption.key, PhotosOption.rawKey, PhotosOption.everyKey))
struct PhotosImportTests {
    let base: URL
    let card: URL
    let nas: URL
    let rejects: RejectMemory
    let picks: PhotosPicks

    init() throws {
        let sandbox = try #require(Sandbox.root)
        try #require(!Sandbox.isTestMode)
        nas = sandbox.appending(path: "NAS", directoryHint: .isDirectory)
        for folder in [nas, ImportRecord.folder, ImportRecord.staging, RejectedBin.root] where folder.fileExists {
            try FileManager.default.removeItem(at: folder)
        }
        base = URL.testFolder.appending(path: "photos-\(UUID().uuidString)", directoryHint: .isDirectory)
        card = base.appending(path: "SANDCARD", directoryHint: .isDirectory)
        rejects = RejectMemory(fileURL: base.appending(path: "rejects.json"))
        picks = PhotosPicks(fileURL: base.appending(path: "photos-picks.json"))
        let folder = card.appending(path: "DCIM/100_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...3 {
            try Bench.bytes(UInt8(n)).write(to: folder.appending(path: "DSCF000\(n).JPG"))
            try Bench.bytes(UInt8(n + 10)).write(to: folder.appending(path: "DSCF000\(n).RAF"))
        }
        try FileManager.default.createDirectory(at: nas.appending(path: NAS.importFolder), withIntermediateDirectories: true)
        Sandbox.defaults.set(true, forKey: PhotosOption.key)
        Sandbox.defaults.set(true, forKey: PhotosOption.rawKey)
    }

    /// A plan with the first two shots marked for Photos and the second rejected, so only the first goes.
    func plan(free: Int64 = 100_000_000_000) async -> (ImportPlan, CardSession) {
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        let marked = session.items.filter { $0.stem != "DSCF0003" }
        session.send(marked.map(\.id), to: .destinationAndPhotos)
        rejects.set(session.items.filter { $0.stem == "DSCF0002" }, rejected: true)
        var plan = ImportPlan(session: session)
        plan.macFreeBytes = free
        return (plan, session)
    }

    @Test func onlyMarkedSelectedShotsAreAddedOnceUploaded() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let (plan, session) = await plan()
        #expect(plan.photosShots.map { ($0 as NSString).lastPathComponent } == ["DSCF0001"])
        #expect(session.items.filter(session.isForPhotos).map(\.stem) == ["DSCF0001"])

        let nas = self.nas
        let added = Mutex<[[String]]>([])
        let importer = Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: { .never }, notify: { _, _ in }, addToPhotos: { asset in
            // Each file is on the NAS before it's added.
            for resource in asset.resources {
                let uploaded = FileManager.default.enumerator(at: nas, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
                #expect(uploaded.contains { $0.lastPathComponent == resource.name })
                #expect(resource.url.fileExists)
            }
            added.withLock { $0.append(asset.resources.map(\.name)) }
            return "asset-1"
        })
        importer.start(plan, eraseMode: .never, asks: false)
        try await until("the card is copied") { importer.step == .idle }
        importer.startWorking()
        try await until("the import finishes") { importer.history.first?.isFinished == true }

        #expect(added.withLock { $0 } == [["DSCF0001.JPG", "DSCF0001.RAF"]])
        let job = try #require(importer.history.first)
        #expect(job.photos?.waiting.isEmpty == true)
        #expect(job.photos?.added.count == 1)
        #expect(job.photosNote == "1 added to Photos.")
    }

    @Test func refusedAccessGivesUpWithoutHoldingUpTheImport() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let (plan, _) = await plan()
        let importer = Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: { .never }, notify: { _, _ in }, addToPhotos: { _ in
            throw PhotosLibrary.NotAllowed()
        })
        importer.start(plan, eraseMode: .never, asks: false)
        try await until("the card is copied") { importer.step == .idle }
        importer.startWorking()
        try await until("the import finishes") { importer.history.first?.isFinished == true }

        let job = try #require(importer.history.first)
        #expect(job.photos?.failed.count == 1)
        #expect(job.photos?.added.isEmpty == true)
        #expect(job.entries.allSatisfy { $0.state == .uploaded })
    }

    @Test func anImportReadFromTheCardAddsFromTheCardBeforeErasingIt() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let (plan, _) = await plan(free: 3_000_000_000)
        #expect(plan.readsCard)
        let sources = Mutex<[URL]>([])
        let importer = Importer(seesCards: true, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { _, _ in }, addToPhotos: { asset in
            sources.withLock { $0 += asset.resources.map(\.url) }
            let present = asset.resources.allSatisfy { $0.url.fileExists }
            #expect(present)
            return "asset-1"
        })
        importer.start(plan, eraseMode: .afterUpload, asks: false)
        try await until("the card is read") { importer.step == .idle }
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }

        // From the card itself, as nothing was staged: `/tmp` may come back as `/private/tmp`.
        let cardFolder = "/\(card.lastPathComponent)/DCIM/"
        #expect(sources.withLock { $0 }.allSatisfy { $0.path(percentEncoded: false).contains(cardFolder) })
        #expect(sources.withLock { $0 }.count == 2)
        #expect(importer.history.first?.card == .erased)
    }

    @Test func nothingIsMarkedWhileTheSettingIsOff() async throws {
        Sandbox.defaults.removeObject(forKey: PhotosOption.key)
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        session.highlightAll()
        session.togglePhotos()
        #expect(picks.decisions.isEmpty)
        #expect(ImportPlan(session: session).photosShots.isEmpty)
    }

    @Test func photosOnARejectKeepsItAndSendsItThereAsWell() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        let first = try #require(session.items.first)
        session.mark([first.id], rejected: true)
        #expect(session.route(of: first) == .nowhere)
        session.togglePhotos([first.id])
        #expect(session.route(of: first) == .destinationAndPhotos)
        #expect(session.undoTitle == "Undo Add to Photos")
        session.undo()
        #expect(session.route(of: first) == .nowhere)
        #expect(picks.decision(for: first) == nil)
    }

    @Test func aRejectKeptAgainGoesBackWhereItWas() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        let first = try #require(session.items.first)
        session.send([first.id], to: .destinationAndPhotos)
        session.toggleRejected([first.id])
        #expect(session.route(of: first) == .nowhere)
        #expect(!session.isForPhotos(first))
        session.toggleRejected([first.id])
        #expect(session.route(of: first) == .destinationAndPhotos)
    }

    @Test func sendingSeveralIsOneStepToUndo() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        let shots = session.items
        session.send([shots[0].id], to: .nowhere)
        session.send([shots[1].id], to: .destinationAndPhotos)
        session.send(shots.map(\.id), to: .destination)
        #expect(shots.allSatisfy { session.route(of: $0) == .destination })
        #expect(session.undoTitle == "Undo Keep")
        session.undo()
        #expect(session.route(of: shots[0]) == .nowhere)
        #expect(session.route(of: shots[1]) == .destinationAndPhotos)
        #expect(session.route(of: shots[2]) == .destination)
        session.redo()
        #expect(shots.allSatisfy { session.route(of: $0) == .destination })
    }

    @Test func everyKeeperGoesUnlessTakenOff() async throws {
        defer {
            Sandbox.defaults.removeObject(forKey: PhotosOption.key)
            Sandbox.defaults.removeObject(forKey: PhotosOption.everyKey)
        }
        Sandbox.defaults.set(true, forKey: PhotosOption.everyKey)
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        let off = try #require(session.items.first { $0.stem == "DSCF0003" })
        #expect(session.items.allSatisfy(session.isForPhotos))
        session.togglePhotos([off.id])
        #expect(session.route(of: off) == .destination)
        let plan = ImportPlan(session: session)
        #expect(plan.photosShots.map { ($0 as NSString).lastPathComponent }.sorted() == ["DSCF0001", "DSCF0002"])
        #expect(!plan.photosTakesEvery)
    }

    @Test func thePhotosTabKeepsItsShotsUntilRefreshed() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        #expect(session.tabs.contains(.photos))
        let first = try #require(session.items.first)
        session.send([first.id], to: .destinationAndPhotos)
        session.tab = .photos
        #expect(session.displayOrder.map(\.id) == [first.id])
        session.togglePhotos([first.id])
        #expect(session.displayOrder.map(\.id) == [first.id])
        #expect(session.changedInTab == 1)
        session.refreshTab()
        #expect(session.displayOrder.isEmpty)
    }

    @Test func picksSavedBeforeDecisionsStillCount() async throws {
        let url = base.appending(path: "old-picks.json")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try JSONFile.write(Set(["a", "b"]), to: url)
        #expect(PhotosPicks(fileURL: url).decisions == ["a": true, "b": true])
    }

    @Test func markingIsUndone() async throws {
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.key) }
        let session = CardSession(library: NASIndex(), rejects: rejects, photos: picks)
        await session.open(card)
        let first = try #require(session.items.first)
        session.highlightOnly(first.id)
        session.togglePhotos()
        #expect(session.isForPhotos(first))
        #expect(session.undoTitle == "Undo Add to Photos")
        session.undo()
        #expect(!session.isForPhotos(first))
        session.redo()
        #expect(session.isForPhotos(first))
    }
}

/// Test Mode's stand-in for the Photos library.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TestPhotosTests {
    private func asset() throws -> PhotosAsset {
        let folder = URL.testFolder.appending(path: "test-photos-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["DSCF0001.HIF", "DSCF0001.RAF"] { try Data(name.utf8).write(to: folder.appending(path: name)) }
        let files = ["DSCF0001.RAF", "DSCF0001.HIF"].map { ($0, folder.appending(path: $0)) }
        return try #require(PhotosAsset(files: files, includesRaw: true))
    }

    @Test func aShotIsCopiedToTestModesOwnFolder() async throws {
        await TestPhotos.shared.empty()
        let id = try await TestPhotos.add(try asset())
        #expect(id.hasPrefix("test-"))
        let shot = TestPhotos.folder.appending(path: String(id.dropFirst(PhotosRequest.testPrefix.count)))
        let names = try FileManager.default.contentsOfDirectory(atPath: shot.path(percentEncoded: false)).sorted()
        #expect(names == ["DSCF0001.HIF", "RAW DSCF0001.RAF"])
        #expect(TestPhotos.shared.shots == 1)
        await TestPhotos.shared.empty()
        #expect(TestPhotos.shared.shots == 0)
    }

    @Test func refusedAccessCanBeMadeToHappen() async throws {
        TestFaults.shared.refusesPhotos = true
        defer { TestFaults.shared.clear() }
        await #expect(throws: PhotosLibrary.NotAllowed.self) { try await TestPhotos.add(try asset()) }
    }

    @Test func testsNeverReachTheRealLibrary() async throws {
        TestPhotos.shared.usesRealLibrary = true
        defer { TestPhotos.shared.usesRealLibrary = false }
        await #expect(throws: PhotosLibrary.Unavailable.self) { try await TestPhotos.add(try asset()) }
    }
}
