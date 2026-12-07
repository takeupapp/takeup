import Foundation
import Synchronization
import Testing
@testable import Takeup

private nonisolated extension NASSettings {
    static func at(_ address: String, folder: String) -> NASSettings {
        var settings = NASSettings()
        settings.homeAddress = address
        settings.share = "Photos"
        settings.importFolder = folder
        return settings
    }
}

/// Two NASes as folders, one in use at a time.
private struct TwoPlaces {
    let root: URL
    let live: LiveDestination
    let old: Destination
    let new: Destination

    /// `wrapping` stands in for the old one.
    init(root: URL, wrapping: @escaping @Sendable (MountedNAS) -> any NASStore = { $0 }) throws {
        func destination(_ name: String, _ layout: ImportLayout) -> Destination {
            Destination(smb: .at("\(name).invalid", folder: "Camera"), layout: layout)
        }
        old = destination("old", ImportLayout(levels: []))
        new = destination("new", .standard)
        self.root = root
        for name in ["old", "new"] {
            try FileManager.default.createDirectory(at: root.appending(path: "\(name).invalid/Camera"), withIntermediateDirectories: true)
        }
        live = LiveDestination(old, testMode: false) { destination in
            let store = MountedNAS(root: root.appending(path: destination.smb.homeAddress), importFolder: destination.importFolder)
            return destination.smb.homeAddress == "old.invalid" ? wrapping(store) : store
        }
    }

    func folder(_ destination: Destination) -> URL { root.appending(path: destination.smb.homeAddress, directoryHint: .isDirectory) }

    @MainActor
    func importer(notify: @escaping (String, String) -> Void = { _, _ in }) -> Importer {
        Importer(seesCards: true, target: { [live] in live.target(for: $0) }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: notify)
    }

    @MainActor
    func use(_ destination: Destination, _ importer: Importer) {
        live.set(destination)
        importer.destinationChanged()
    }
}

/// Holds each upload until it's let go.
nonisolated private struct SlowNAS: NASStore {
    let base: MountedNAS
    let started: Flag, release: Flag
    var isConnected: Bool { base.isConnected }
    func connect() async throws { try await base.connect() }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        started.set(true)
        while !release.isSet { try await Task.sleep(for: .milliseconds(5)) }
        try await base.upload(file, to: path, hash: hash, progress: progress)
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}

extension ImporterEraseTests {
    private func isStopped(_ importer: Importer) -> Bool { if case .stopped = importer.activity { true } else { false } }
    private var base: URL { card.deletingLastPathComponent() }

    /// The card waiting to be erased, two shots sent, and the third never getting there.
    private func stuck(_ places: TwoPlaces) async throws -> (Importer, ImportRecord.ID) {
        let importer = places.importer()
        try await copyCard(importer, .afterUpload, rejecting: false, to: places.old)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("uploads stop") { isStopped(importer) }
        return (importer, try #require(importer.jobs.first?.id))
    }

    @Test func whatHasNotArrivedCanBeSentElsewhere() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (importer, id) = try await stuck(places)
        #expect(importer.alternative(for: importer.jobs[0]) == nil)
        places.use(places.new, importer)
        #expect(importer.alternative(for: importer.jobs[0]) == places.new)
        #expect(importer.waitsToErase)

        try await importer.redirect(id, to: places.new)
        #expect(!importer.waitsToErase)
        try await until("the rest is sent") { importer.history.count == 1 }

        let job = try #require(importer.history.first)
        #expect(filesLeft(in: places.folder(places.old)) == ["DSCF0001.JPG", "DSCF0003.JPG"])
        #expect(filesLeft(in: places.folder(places.new)) == ["DSCF0002.JPG"])
        for entry in job.entries {
            let destination = try #require(job.destination(of: entry))
            let copy = places.folder(destination).appending(path: try #require(entry.nasPath))
            #expect(try FileTransfer.hash(of: copy) == entry.hash)
            #expect(job.stagedURL(of: entry).fileExists)
        }
        // Filed as the new one is.
        let moved = try #require(job.entries.first { $0.originalName == "DSCF0002.JPG" })
        #expect(moved.folder.wholeMatch(of: /Camera\/\d{4}\/\d\d/) != nil)
        // The card is kept, and said to be.
        #expect(job.card == .notErased)
        #expect(job.notErased == .sentElsewhere)
        #expect(left == [1, 2, 3])
        #expect(job.earlierNote == "2 files went to the NAS at old.invalid")
        // The record on disk says the same.
        let saved = try #require(ImportRecord.all().first)
        #expect(saved.entries.filter { $0.sentTo != nil }.count == 2)
        #expect(saved.pendingErase == nil)
        #expect(saved.destination == places.new)
    }

    /// Quit right after sending it elsewhere: there's one record, headed to one place.
    @Test func aQuitAfterSendingElsewhereChangesNothing() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (first, id) = try await stuck(places)
        places.live.set(places.new)
        let aside = base.appending(path: "away")
        try FileManager.default.moveItem(at: places.folder(places.new), to: aside)
        first.destinationChanged()
        try await first.redirect(id, to: places.new)
        await first.retire()
        #expect(ImportRecord.all().count == 1)

        try FileManager.default.moveItem(at: aside, to: places.folder(places.new))
        let second = places.importer()
        second.startWorking()
        try await until("the rest is sent") { second.history.count == 1 && second.activity == .idle }
        #expect(filesLeft(in: places.folder(places.new)) == ["DSCF0002.JPG"])
        #expect(left == [1, 2, 3])
    }

    @Test func aChangeThatCannotBeSavedIsNotMade() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (importer, id) = try await stuck(places)
        places.use(places.new, importer)
        try await until("uploads stop") { isStopped(importer) }
        let folder = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        await #expect(throws: (any Error).self) { try await importer.redirect(id, to: places.new) }
        #expect(importer.jobs.first?.destination == places.old)
        #expect(importer.waitsToErase)
        #expect(ImportRecord.all().first?.destination == places.old)
    }

    /// The file in hand finishes where it was going, and is recorded there.
    @Test func sendingElsewhereDuringAnUploadLosesTrackOfNothing() async throws {
        let started = Flag(), release = Flag()
        let places = try TwoPlaces(root: base) { SlowNAS(base: $0, started: started, release: release) }
        let importer = places.importer()
        try await copyCard(importer, .afterUpload, rejecting: false, to: places.old)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the first file is being sent") { started.isSet }
        places.use(places.new, importer)
        try await importer.redirect(try #require(importer.jobs.first?.id), to: places.new)
        release.set(true)
        try await until("everything is sent") { importer.history.count == 1 && importer.activity == .idle }

        #expect(filesLeft(in: places.folder(places.old)) == ["DSCF0001.JPG"])
        #expect(filesLeft(in: places.folder(places.new)) == ["DSCF0002.JPG", "DSCF0003.JPG"])
        let job = try #require(importer.history.first)
        for entry in job.entries {
            let copy = places.folder(try #require(job.destination(of: entry))).appending(path: try #require(entry.nasPath))
            #expect(try FileTransfer.hash(of: copy) == entry.hash)
        }
        #expect(left == [1, 2, 3])
    }

    @Test func sendingElsewhereIsOnlyOfferedWhereItCanGo() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (importer, id) = try await stuck(places)
        func offered() -> Destination? { importer.alternative(for: importer.jobs[0]) }
        // The same place, reached differently.
        var same = places.old
        same.smb.awayAddress = "old.tailnet"
        same.layout = ImportLayout(levels: [.date])
        places.use(same, importer)
        #expect(offered() == nil)
        places.use(Destination(), importer)
        #expect(offered() == nil)

        // The card, however it came to be the destination.
        let onCard = Destination(kind: .folder, folder: try FolderPlace(choosing: card.appending(path: "DCIM"), card: nil))
        places.use(onCard, importer)
        await #expect(throws: FolderPlace.Refusal.onCard) { try await importer.redirect(id, to: onCard) }
        // Chosen when it was asked, but not now.
        await #expect(throws: Importer.CannotRedirect.self) { try await importer.redirect(id, to: places.new) }
        #expect(importer.jobs.first?.destination == places.old)
        #expect(importer.waitsToErase)
        await importer.retire()
        #expect(offered() == nil)
    }

    /// While its card is being decided on, what's erased depends on where it's headed.
    @Test func anImportWhoseCardIsBeingDecidedOnStaysPut() async throws {
        let places = try TwoPlaces(root: base)
        let importer = places.importer()
        try await copyCard(importer, .now, to: places.old)
        places.use(places.new, importer)
        #expect(importer.alternative(for: importer.jobs[0]) == nil)
        importer.finish(.leave)
        #expect(importer.alternative(for: importer.jobs[0]) == places.new)
    }

    @Test func aPastImportFindsItsShotsWhereverTheyWent() async throws {
        let one = try bench(holding: 1), two = try bench(holding: 2)
        func folder(_ url: URL) throws -> Destination { Destination(kind: .folder, folder: try FolderPlace(choosing: url, card: nil)) }
        let old = try folder(one), new = try folder(two)
        var job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 2, rejectedShots: 0, entries: (1...2).map { n in
            var entry = ImportRecord.Entry(shot: "/CARD/DSCF000\(n)", folder: "", originalName: "DSCF000\(n).JPG", size: 1_000_000, hash: "x", state: n == 1 ? .uploaded : .staged)
            entry.nasName = entry.originalName
            return entry
        })
        job.destination = old
        job.redirect(from: old, to: new)
        job.entries[1].state = .uploaded
        job.entries[1].folder = ""
        let (past, shots) = await PastImport.load(job, bin: nil, recoveries: [], metadata: ShotMetadata(fileURL: base.appending(path: "metadata.json")))
        #expect(past.hiddenShots == 0)
        #expect(Set(shots.map { $0.displayFile.url.deletingLastPathComponent().lastPathComponent }) == ["Place 1", "Place 2"])
        #expect(past.located == "in the “Place 1” folder or in the “Place 2” folder")
    }

    private func bench(holding n: Int) throws -> URL {
        let url = base.appending(path: "Place \(n)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Bench.bytes(UInt8(n)).write(to: url.appending(path: "DSCF000\(n).JPG"))
        return url
    }

    // MARK: Exporting

    private func exportFolder() throws -> URL {
        let url = base.appending(path: "Rescued", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func exportingCopiesEverythingHereAndChangesNothing() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        // Exported into the folders it would have had, so in this layout's.
        var dated = places.old
        dated.layout = .standard
        places.live.set(dated)
        let importer = places.importer()
        try await copyCard(importer, .afterUpload, rejecting: false, to: dated)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("uploads stop") { isStopped(importer) }
        let job = try #require(importer.jobs.first)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(job.entries)

        let folder = try exportFolder()
        let subfolder = try #require(job.entries.first?.folder.dropFirst("Camera/".count))
        let taken = folder.appending(path: "\(subfolder)/DSCF0001.JPG")
        try FileManager.default.createDirectory(at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([9]).write(to: taken)
        for _ in 1...2 {
            let exported = try await importer.export([job.id], to: folder)
            #expect(exported == Importer.Exported(copied: 3, total: 3, problem: nil, folder: "the “Rescued” folder"))
            #expect(filesLeft(in: folder) == ["DSCF0001.JPG", "DSCF0001_1.JPG", "DSCF0002.JPG", "DSCF0003.JPG"])
        }
        #expect(try Data(contentsOf: taken) == Data([9]))
        #expect(try Data(contentsOf: taken.deletingLastPathComponent().appending(path: "DSCF0001_1.JPG")) == Bench.bytes(1))
        #expect(importer.export == nil)
        #expect(try encoder.encode(importer.jobs[0].entries) == before)
        #expect(importer.jobs[0].hasStaged && importer.waitsToErase)
        #expect(left == [1, 2, 3])
        await importer.retire()
    }

    @Test func exportingToTheCardOrTakeupsOwnFoldersIsRefused() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (importer, id) = try await stuck(places)
        // It isn't open, but waits to be erased.
        await #expect(throws: FolderPlace.Refusal.onCard) { try await importer.export([id], to: card.appending(path: "DCIM")) }
        await #expect(throws: FolderPlace.Refusal.insideTakeup) { try await importer.export([id], to: ImportRecord.staging) }
        #expect(importer.export == nil)
        await importer.retire()
    }

    @Test func aDamagedCopyIsReportedAndTheRestExported() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (importer, id) = try await stuck(places)
        let job = importer.jobs[0]
        let damaged = try #require(job.entries.first { $0.originalName == "DSCF0001.JPG" })
        try Bench.bytes(1, differingBetweenSamples: true).write(to: job.stagedURL(of: damaged))
        let folder = try exportFolder()
        let exported = try await importer.export([id], to: folder)
        #expect(exported.copied == 2)
        #expect(exported.total == 3)
        #expect(exported.problem?.contains("DSCF0001.JPG") == true)
        #expect(filesLeft(in: folder) == ["DSCF0002.JPG", "DSCF0003.JPG"])
        await importer.retire()
    }

    /// The card is erased, so on the iPad there'd be no other way to them.
    @Test func copiesWithoutAReadableRecordCanBeExported() async throws {
        let first = importer()
        try await copyCard(first, .now, rejecting: false)
        first.finish(.eraseNow)
        try await until("the card is erased") { first.step == .idle }
        let job = try #require(first.jobs.first)
        try Data("not a record".utf8).write(to: ImportRecord.folder.appending(path: "\(job.id.uuidString).json"))

        let second = importer()
        second.startWorking()
        #expect(second.unreadableImports == [job.id])
        let folder = try exportFolder()
        let exported = try await second.export(second.unreadableImports, to: folder)
        #expect(exported.copied == 3)
        for (n, entry) in zip(1..., job.entries.sorted { $0.originalName < $1.originalName }) {
            #expect(try Data(contentsOf: folder.appending(path: entry.stagedPath)) == Bench.bytes(UInt8(n)))
            #expect(job.stagedURL(of: entry).fileExists)
        }
        await second.retire()
    }

    // MARK: Removing

    @Test func anUnfinishedImportCanBeGivenUpOn() async throws {
        let places = try TwoPlaces(root: base) { PickyNAS($0, failing: ["DSCF0002.JPG": .EIO]) }
        let (importer, id) = try await stuck(places)
        let job = importer.jobs[0]
        #expect(importer.canRemove(job))
        importer.remove(id)
        #expect(importer.jobs.isEmpty)
        #expect(ImportRecord.all().isEmpty)
        #expect(!job.stagingFolder.fileExists)
        #expect(!importer.waitsToErase)
        try await until("nothing is left to do") { importer.activity == .idle }
        // What had arrived, and the card, are as they were.
        #expect(filesLeft(in: places.folder(places.old)) == ["DSCF0001.JPG", "DSCF0003.JPG"])
        #expect(left == [1, 2, 3])
        await importer.retire()
    }

    @Test func anImportWhoseCardIsBeingDecidedOnIsNotRemoved() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload, rejecting: false)
        #expect(!importer.canRemove(importer.jobs[0]))
        importer.remove(importer.jobs[0].id)
        #expect(importer.jobs.count == 1)
        #expect(importer.jobs[0].stagingFolder.fileExists)
    }

    @Test func importsWithUnreadableRecordsCanBeRemoved() async throws {
        let id = UUID()
        let record = ImportRecord.folder.appending(path: "\(id.uuidString).json")
        let copy = ImportRecord.stagingFolder(of: id).appending(path: "A.JPG")
        for (url, data) in [(record, Data("not a record".utf8)), (copy, Data([1]))] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let importer = importer()
        importer.startWorking()
        #expect(importer.unreadableImports == [id])
        importer.removeUnreadable([id, UUID()])
        #expect(importer.unreadableImports.isEmpty)
        #expect(!record.fileExists && !copy.fileExists)
        await importer.retire()
    }
}

struct RedirectTests {
    private func record(_ entries: [ImportRecord.Entry], _ destination: Destination) -> ImportRecord {
        var record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: entries)
        record.destination = destination
        return record
    }

    private func destination(_ address: String, _ folder: String, _ layout: ImportLayout) -> Destination {
        Destination(smb: .at(address, folder: folder), layout: layout)
    }

    @Test func foldersFollowTheNewLayoutAndTheStagedCopiesStay() throws {
        let a = destination("a", "Camera", .standard), b = destination("b", "In", ImportLayout(levels: [.date])), c = destination("c", "", ImportLayout(levels: [.year]))
        var dated = ImportRecord.Entry(shot: "A", folder: "Camera/2026/11", originalName: "A.JPG", size: 1, hash: "x", state: .staged)
        dated.day = DateComponents(year: 2026, month: 11, day: 7)
        // From before days were recorded, so it keeps the folders it has.
        let undated = ImportRecord.Entry(shot: "B", folder: "Camera/2026/11", originalName: "B.JPG", size: 1, hash: "x", state: .staged)
        var sent = dated
        sent.state = .uploaded
        sent.nasName = "A_1.JPG"
        var job = record([dated, undated, sent], a)

        job.redirect(from: a, to: b)
        #expect(job.entries.map(\.folder) == ["In/2026-11-07", "In/2026/11", "Camera/2026/11"])
        job.entries[0].state = .uploaded
        job.entries[0].nasName = "A.JPG"
        job.redirect(from: b, to: c)
        #expect(job.entries.map(\.folder) == ["In/2026-11-07", "2026/11", "Camera/2026/11"])
        #expect(job.entries.allSatisfy { $0.stagedPath.hasPrefix("Camera/2026/11/") })
        #expect(job.entries.map { job.destination(of: $0)?.smb.homeAddress } == ["b", "c", "a"])
        #expect(job.entries.map(job.subfolder(of:)) == ["2026-11-07", "2026/11", "2026/11"])
        #expect(job.earlierNote == "1 file went to the NAS at a and 1 file went to the NAS at b")

        let read = try JSONDecoder().decode(ImportRecord.self, from: JSONEncoder().encode(job))
        #expect(read.entries[0].day == dated.day)
        #expect(read.entries.map(\.folder) == job.entries.map(\.folder))
        #expect(read.earlierDestinations == [a, b])
    }

    /// Even if one were ever asked to be erased.
    @Test func aCopyAtAnEarlierDestinationErasesNothing() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try bench.write(Bench.bytes(1), to: "Camera/A.RAF", in: bench.nas)
        var entry = try bench.entry(file, state: .uploaded, checkedWhole: true)
        for (sentTo, erasable) in [(nil, 1), (0, 0)] as [(Int?, Int)] {
            entry.sentTo = sentTo
            for mode in [EraseMode.now, .afterUpload] {
                let verdict = await bench.check([[file]], mode, entries: [entry], basis: [file.url: .imported(entry: 0)])
                #expect(verdict.erasable.count == erasable)
            }
        }
    }
}

/// There, but won't take a file. Held at one of the points where the importer waits for it: the first
/// lookup of a name, or the given time it's asked whether it's there.
nonisolated private final class RefusingNAS: NASStore {
    let base: MountedNAS
    let heldCheck: Int?
    let isHeld = Flag(), release = Flag()
    private let checks = Mutex(0)

    init(_ base: MountedNAS, heldCheck: Int?) {
        self.base = base
        self.heldCheck = heldCheck
    }

    var isConnected: Bool {
        if Thread.isMainThread { return true }
        if checks.withLock({ $0 += 1; return $0 }) == heldCheck {
            isHeld.set(true)
            while !release.isSet { Thread.sleep(forTimeInterval: 0.005) }
        }
        return true
    }
    func connect() async throws {}
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? {
        if heldCheck == nil, !isHeld.isSet {
            isHeld.set(true)
            while !release.isSet { try await Task.sleep(for: .milliseconds(5)) }
            throw POSIXError(.EPERM)
        }
        return try await base.item(at: path)
    }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        throw POSIXError(.EPERM)
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}

extension ImporterEraseTests {
    /// While its names are looked up, twice before going on without the first file, and once the third
    /// has failed too, while working out what went wrong.
    @Test(arguments: [nil, 1, 2, 5])
    func sendingElsewhereWhileTheOldPlaceIsAskedSendsEverythingThere(heldCheck: Int?) async throws {
        let oldFolder = base.appending(path: "Old", directoryHint: .isDirectory), newFolder = base.appending(path: "New", directoryHint: .isDirectory)
        for folder in [oldFolder, newFolder.appending(path: "Camera")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Only a folder is asked whether it's there to tell what went wrong.
        let old = Destination(kind: .folder, folder: try FolderPlace(choosing: oldFolder, card: nil), layout: ImportLayout(levels: []))
        let new = Destination(smb: .at("new.invalid", folder: "Camera"), layout: ImportLayout(levels: []))
        let refusing = RefusingNAS(MountedNAS(root: oldFolder), heldCheck: heldCheck)
        let live = LiveDestination(old, testMode: false) { destination in
            if destination.kind == .folder { refusing } else { MountedNAS(root: newFolder, importFolder: "Camera") }
        }
        var told: [String] = []
        let importer = Importer(seesCards: true, target: { live.target(for: $0) }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { title, _ in told.append(title) })
        try await copyCard(importer, .afterUpload, rejecting: false, to: old)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("the old place is asked") { refusing.isHeld.isSet }
        live.set(new)
        importer.destinationChanged()
        try await importer.redirect(try #require(importer.jobs.first?.id), to: new)
        refusing.release.set(true)
        try await until("everything is sent") { importer.history.count == 1 && importer.activity == .idle }

        let job = try #require(importer.history.first)
        #expect(filesLeft(in: oldFolder).filter { !$0.hasPrefix(".") }.isEmpty)
        #expect(job.entries.count == 3)
        for entry in job.entries {
            #expect(entry.sentTo == nil)
            #expect(try FileTransfer.hash(of: newFolder.appending(path: try #require(entry.nasPath))) == entry.hash)
        }
        #expect(!told.contains("Uploads have stopped"))
        #expect(left == [1, 2, 3])
        #expect(job.notErased == .sentElsewhere)
        await importer.retire()
    }
}
