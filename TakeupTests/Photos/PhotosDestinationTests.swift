// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

struct PhotosDestinationTests {
    private let photos = Destination(kind: .photos)
    private var nas: Destination {
        var settings = NASSettings()
        settings.homeAddress = "nas.local"
        settings.share = "Photos"
        return Destination(smb: settings)
    }

    @Test func photosNeedsNothingSetUpAndIsSavedAsItIs() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(photos.isConfigured)
        photos.save(to: defaults)
        let read = Destination.saved(in: defaults)
        #expect(read.kind == .photos)
        #expect(read.key(testMode: false) == "photos://")
        #expect(read.importFolder == "")
        #expect(NAS.makeStore(for: read, testMode: false) is PhotosStore)
    }

    @Test func changingToPhotosIsCheckedButNothingAboutItIs() {
        #expect(photos.needsCheck(replacing: nas, testMode: false))
        var renamed = photos
        renamed.layout = ImportLayout(levels: [.year])
        #expect(!renamed.needsCheck(replacing: photos, testMode: false))
        #expect(ConnectionCheck.Step.steps(for: .photos) == [.allowPhotos])
        #expect(OnboardingFlow.Step.steps(for: .photos) == [.welcome, .kind, .check])
    }

    @Test func itsWordingSaysAdding() {
        #expect(photos.displayName == "Photos")
        #expect(photos.located == "in Photos")
        #expect(photos.sending == "Adding to Photos")
        #expect(photos.sent == "Added to Photos")
        #expect(photos.summary == "Photos")
        #expect(photos.copiesStayHere)
        #expect(EraseMode.afterUpload.explanation(at: photos).contains("only copy is then in Photos"))
    }

    @Test func shotsAreAddedAsWellOnlyAsChosen() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(PhotosOption.shots(to: nas, in: defaults) == nil)
        defaults.set(true, forKey: PhotosOption.key)
        #expect(PhotosOption.shots(to: nas, in: defaults) == .marked)
        defaults.set(true, forKey: PhotosOption.everyKey)
        #expect(PhotosOption.shots(to: nas, in: defaults) == .every)
        // Photos as the destination has every keeper already.
        #expect(PhotosOption.shots(to: photos, in: defaults) == nil)
    }

    @Test func rawFilesGoToPhotosUnlessTurnedOff() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(PhotosOption.includesRaw(in: defaults))
        defaults.set(false, forKey: PhotosOption.rawKey)
        #expect(!PhotosOption.includesRaw(in: defaults))
    }

    @Test func theStoreListsOnlyWhatTakeupAddedAndNeverConfirmsIt() async throws {
        func entry(_ name: String, _ size: Int64) -> ImportRecord.Entry {
            ImportRecord.Entry(shot: "/CARD/DCIM/100_FUJI/\((name as NSString).deletingPathExtension)", folder: "", originalName: name, size: size, hash: "", state: .uploaded)
        }
        var record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 2, rejectedShots: 0,
                                  entries: [entry("DSCF0001.JPG", 10), entry("DSCF0001.RAF", 20), entry("DSCF0002.JPG", 30), entry("DSCF0003.JPG", 40)])
        record.photos = PhotosRequest(waiting: [], includesRaw: false,
                                      added: ["/CARD/DCIM/100_FUJI/DSCF0001": "a", "/CARD/DCIM/100_FUJI/DSCF0002": PhotosRequest.testPrefix + "b"])
        let records = [record]
        let store = PhotosStore(records: { records })
        let top = try await store.contents(of: "")
        #expect(top.count == 1)
        let shot = try #require(top.first)
        let files = try await store.contents(of: shot.name)
        // Its RAW didn't go, and Test Mode's stand-in isn't Photos.
        #expect(files.map(\.name) == ["DSCF0001.JPG"])
        #expect(files.first?.size == 10)
        #expect(try await store.item(at: "\(shot.name)/DSCF0001.JPG")?.size == 10)
        #expect(try await PhotosStore(testMode: true, records: { records }).contents(of: "").count == 1)

        #expect(!store.canReadBack)
        await #expect(throws: PhotosStore.AddOnly.self) { try await store.hash(of: "\(shot.name)/DSCF0001.JPG") }
    }

    /// A camera that numbers from 1 again gives another shot the name, and often the size, of one added before.
    @Test(arguments: [true, false])
    func aShotOfTheSameNameAndSizeIsToldApartByItsSample(sampled: Bool) async throws {
        let bench = try Bench()
        let added = try bench.cardFile("DSCF0001.JPG", Bench.bytes(7))
        let other = CardFile(url: try bench.write(Bench.bytes(8), to: "DCIM/101_FUJI/DSCF0001.JPG", in: bench.card), size: added.size)
        var entry = try bench.entry(added, state: .uploaded)
        // As in an import from before samples were taken, which goes by name and size.
        if sampled { entry.sample = try FileTransfer.sample(of: added.url) }
        var record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: [entry])
        record.photos = PhotosRequest(waiting: [], includesRaw: false, added: [entry.shot: "a"])
        let records = [record]
        let target = NAS.Target(destination: photos, key: photos.key(testMode: false), store: PhotosStore(records: { records }))
        let path = "\(record.id.uuidString)-0/DSCF0001.JPG"

        #expect(await NASCheck.run([NASCheck.Request(file: added, candidates: [path])], at: target) == [added.url: path])
        #expect(await NASCheck.run([NASCheck.Request(file: other, candidates: [path])], at: target).isEmpty == sampled)
    }

    @Test func aShotKeepsItsPlaceInTheListingAsOthersAreAdded() async throws {
        func entry(_ name: String) -> ImportRecord.Entry {
            ImportRecord.Entry(shot: "/CARD/DCIM/100_FUJI/\((name as NSString).deletingPathExtension)", folder: "", originalName: name, size: 10, hash: "", state: .uploaded, sample: name)
        }
        var record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 2, rejectedShots: 0, entries: [entry("DSCF0001.JPG"), entry("DSCF0002.JPG")])
        record.photos = PhotosRequest(waiting: [], includesRaw: false, added: ["/CARD/DCIM/100_FUJI/DSCF0002": "b"])
        let path = "\(record.id.uuidString)-1/DSCF0002.JPG"
        #expect(PhotosStore.listing(addedBy: [record], testMode: false).samples == [path: "DSCF0002.JPG"])
        record.photos?.added["/CARD/DCIM/100_FUJI/DSCF0001"] = "a"
        #expect(PhotosStore.listing(addedBy: [record], testMode: false).samples[path] == "DSCF0002.JPG")
    }
}

/// Erasing a card imported to Photos, which can't be read back.
struct PhotosEraseTests {
    let bench: Bench

    init() throws { bench = try Bench() }

    /// A shot added to Photos, with the import's own copy here.
    private func added(_ name: String, staged: Bool = true) throws -> (CardFile, ImportRecord.Entry) {
        let data = Bench.bytes(7)
        let file = try bench.cardFile(name, data)
        var entry = try bench.entry(file, state: .uploaded)
        entry.nasName = nil
        if staged { try bench.write(data, to: entry.stagedPath, in: bench.staging) }
        return (file, entry)
    }

    @Test func aShotAddedToPhotosIsErasedOnlyWithItsCopyHere() async throws {
        let (kept, keptEntry) = try added("DSCF0001.JPG")
        let (gone, goneEntry) = try added("DSCF0002.JPG", staged: false)
        let verdict = await bench.check([[kept], [gone]], .afterUpload, entries: [keptEntry, goneEntry], rereads: true, store: PhotosStore(records: { [] }),
                                        basis: [kept.url: .imported(entry: 0), gone.url: .imported(entry: 1)])
        #expect(verdict.erasable == [[kept.url]])
        #expect(verdict.kept.map(\.reason) == [.copyMissing])
        #expect(!verdict.lostDestination)
    }

    @Test func aCopyHereThatChangedIsntReliedOn() async throws {
        let (file, entry) = try added("DSCF0001.JPG")
        try Bench.bytes(8).write(to: bench.staging.appending(path: entry.stagedPath))
        let verdict = await bench.check([[file]], .afterUpload, entries: [entry], rereads: true, store: PhotosStore(records: { [] }),
                                        basis: [file.url: .imported(entry: 0)])
        #expect(verdict.erasable.isEmpty)
    }

    @Test func aShotAddedByAnEarlierImportStaysOnTheCard() async throws {
        let file = try bench.cardFile("DSCF0001.JPG", Bench.bytes(7))
        let verdict = await bench.check([[file]], .afterUpload, store: PhotosStore(records: { [] }), basis: [file.url: .atDestination("earlier/DSCF0001.JPG")])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.copyMissing])
    }
}

/// The names of each asset added, in tests.
nonisolated final class AddedAssets: Sendable {
    private let assets = Mutex<[[String]]>([])
    func append(_ asset: PhotosAsset) { assets.withLock { $0.append(asset.resources.map(\.name)) } }
    var sorted: [[String]] { assets.withLock { $0 }.sorted { $0[0] < $1[0] } }
}

/// Imports to Photos as the destination, and every keeper added as well as uploaded.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)), .restoringDefaults(PhotosOption.key, PhotosOption.rawKey, PhotosOption.everyKey))
struct PhotosDestinationImportTests {
    let base: URL
    let card: URL
    let rejects: RejectMemory
    let target: NAS.Target

    init() throws {
        _ = try #require(Sandbox.root)
        try #require(!Sandbox.isTestMode)
        for folder in [ImportRecord.folder, ImportRecord.staging, RejectedBin.root] where folder.fileExists {
            try FileManager.default.removeItem(at: folder)
        }
        base = URL.testFolder.appending(path: "photos-destination-\(UUID().uuidString)", directoryHint: .isDirectory)
        card = base.appending(path: "SANDCARD", directoryHint: .isDirectory)
        rejects = RejectMemory(fileURL: base.appending(path: "rejects.json"))
        let folder = card.appending(path: "DCIM/100_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...2 {
            try Bench.bytes(UInt8(n)).write(to: folder.appending(path: "DSCF000\(n).JPG"))
            try Bench.bytes(UInt8(n + 10)).write(to: folder.appending(path: "DSCF000\(n).RAF"))
        }
        let photos = Destination(kind: .photos)
        target = NAS.Target(destination: photos, key: photos.key(testMode: false), store: PhotosStore())
    }

    private func session(library: NASIndex = NASIndex()) async -> CardSession {
        let target = target
        let session = CardSession(library: library, rejects: rejects, target: { target })
        await session.open(card)
        return session
    }

    private func importer(eraseSetting: EraseMode = .never, added: AddedAssets, failing: Bool = false) -> Importer {
        let target = target
        return Importer(target: { _ in target }, retryDelay: .milliseconds(20), eraseSetting: { eraseSetting }, notify: { _, _ in }, addToPhotos: { asset in
            if failing { throw CocoaError(.fileWriteUnknown) }
            #expect(asset.resources.allSatisfy { $0.url.fileExists })
            added.append(asset)
            return UUID().uuidString
        })
    }

    @Test func withoutRawFilesEachShotIsItsPictureAndTheRawStaysOnTheCard() async throws {
        Sandbox.defaults.set(false, forKey: PhotosOption.rawKey)
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.rawKey) }
        var plan = ImportPlan(session: await session(), target: target)
        plan.macFreeBytes = 100_000_000_000
        #expect(plan.transfers.map(\.file.url.lastPathComponent).sorted() == ["DSCF0001.JPG", "DSCF0002.JPG"])
        #expect(plan.leftOut.map(\.url.lastPathComponent).sorted() == ["DSCF0001.RAF", "DSCF0002.RAF"])
        #expect(plan.photosShots.isEmpty)

        let added = AddedAssets()
        let importer = importer(eraseSetting: .afterUpload, added: added)
        importer.start(plan, eraseMode: .afterUpload, asks: false)
        try await until("the card is copied") { importer.step == .choosing || importer.step == .idle }
        // Their RAW files have no copy anywhere.
        #expect(importer.shotsStaying == 2)
        importer.startWorking()
        try await until("the card is checked") { importer.history.first?.card != nil }

        #expect(added.sorted == [["DSCF0001.JPG"], ["DSCF0002.JPG"]])
        let job = try #require(importer.history.first)
        #expect(job.isFinished)
        #expect(job.entries.allSatisfy { $0.state == .uploaded && $0.nasName == nil })
        #expect(try job.entries.allSatisfy { try $0.sample == FileTransfer.sample(of: card.appending(path: "DCIM/100_FUJI/\($0.originalName)")) })
        #expect(job.photos?.added.count == 2)
        #expect(job.photosNote == nil)
        #expect(job.located == "in Photos")
        #expect(job.card == .notErased)
        #expect(filesLeft(in: card).count == 4)
    }

    @Test func withRawFilesEachShotIsAPairAndTheCardIsErasedOnTheStrengthOfTheCopiesHere() async throws {
        Sandbox.defaults.set(true, forKey: PhotosOption.rawKey)
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.rawKey) }
        var plan = ImportPlan(session: await session(), target: target)
        plan.macFreeBytes = 100_000_000_000
        #expect(plan.leftOut.isEmpty)

        let added = AddedAssets()
        let importer = importer(eraseSetting: .afterUpload, added: added)
        importer.start(plan, eraseMode: .afterUpload, asks: false)
        try await until("the card is copied") { importer.step == .idle }
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card != nil }

        #expect(added.sorted == [["DSCF0001.JPG", "DSCF0001.RAF"], ["DSCF0002.JPG", "DSCF0002.RAF"]])
        #expect(importer.history.first?.card == .erased)
        #expect(filesLeft(in: card).isEmpty)
    }

    @Test func aShotThatFailsIsTriedAgainAndKeepsTheImportOpen() async throws {
        Sandbox.defaults.set(true, forKey: PhotosOption.rawKey)
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.rawKey) }
        var plan = ImportPlan(session: await session(), target: target)
        plan.macFreeBytes = 100_000_000_000
        let added = AddedAssets()
        let importer = importer(added: added, failing: true)
        importer.start(plan, eraseMode: .never, asks: false)
        // Import was the go-ahead to leave the card, so it's done with once copied.
        try await until("the card is copied") { importer.step == .idle && !importer.jobs.isEmpty }
        importer.startWorking()
        try await until("adding stops") { if case .stopped = importer.activity { true } else { false } }

        let job = try #require(importer.pendingJobs.first)
        #expect(job.entries.allSatisfy { $0.state == .staged })
        guard case .stopped(let problem) = importer.activity else { return }
        #expect(problem.message.contains("haven't reached Photos"))
    }

    @Test func aCardOpenedAgainFindsWhatTakeupAddedAndAddsNothingTwice() async throws {
        Sandbox.defaults.set(true, forKey: PhotosOption.rawKey)
        defer { Sandbox.defaults.removeObject(forKey: PhotosOption.rawKey) }
        var plan = ImportPlan(session: await session(), target: target)
        plan.macFreeBytes = 100_000_000_000
        let added = AddedAssets()
        let importer = importer(added: added)
        importer.start(plan, eraseMode: .never, asks: false)
        // Import was the go-ahead to leave the card, so it's done with once copied.
        try await until("the card is copied") { importer.step == .idle && !importer.jobs.isEmpty }
        importer.startWorking()
        try await until("the import finishes") { importer.history.first?.isFinished == true }

        let photos = target.destination
        let live = LiveDestination(photos, testMode: false) { _ in PhotosStore() }
        let library = NASIndex(live: live, cacheURL: base.appending(path: "index.json"))
        await library.refresh()
        let again = CardSession(library: library, rejects: rejects, target: { live.current })
        await again.open(card)
        #expect(again.allShots(in: .onNAS).count == 2)
        #expect(ImportPlan(session: again, target: live.current).shots == 0)
    }

    @Test func everyKeeperCanBeAddedAsWellAsUploaded() async throws {
        let nas = try #require(Sandbox.root).appending(path: "NAS", directoryHint: .isDirectory)
        if nas.fileExists { try FileManager.default.removeItem(at: nas) }
        try FileManager.default.createDirectory(at: nas.appending(path: NAS.importFolder), withIntermediateDirectories: true)
        Sandbox.defaults.set(true, forKey: PhotosOption.key)
        Sandbox.defaults.set(true, forKey: PhotosOption.everyKey)
        Sandbox.defaults.set(false, forKey: PhotosOption.rawKey)
        defer {
            Sandbox.defaults.removeObject(forKey: PhotosOption.key)
            Sandbox.defaults.removeObject(forKey: PhotosOption.everyKey)
        }
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        // Every keeper goes unless it's taken off.
        #expect(PhotosOption.shots() == .every)
        #expect(session.items.allSatisfy(session.isForPhotos))
        rejects.set(session.items.filter { $0.stem == "DSCF0002" }, rejected: true)
        var plan = ImportPlan(session: session)
        plan.macFreeBytes = 100_000_000_000
        #expect(plan.photosTakesEvery)
        #expect(plan.photosShots.map { ($0 as NSString).lastPathComponent } == ["DSCF0001"])

        let added = AddedAssets()
        let importer = Importer(retryDelay: .milliseconds(20), eraseSetting: { .never }, notify: { _, _ in }, addToPhotos: { asset in
            added.append(asset)
            return "asset-1"
        })
        importer.start(plan, eraseMode: .never, asks: false)
        // Import was the go-ahead to leave the card, so it's done with once copied.
        try await until("the card is copied") { importer.step == .idle && !importer.jobs.isEmpty }
        importer.startWorking()
        try await until("the import finishes") { importer.history.first?.isFinished == true }
        #expect(added.sorted == [["DSCF0001.JPG"]])
        #expect(importer.history.first?.photosNote == "1 added to Photos.")
    }
}
