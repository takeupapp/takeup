// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// What each version of Takeup saved, kept in `TakeupTests/Fixtures`, is read by every version after
/// it. The files of a version are written once, by the build that ships as it:
///
///     TEST_RUNNER_TAKEUP_FIXTURES=$PWD/build/fixtures Tools/test.sh mac SavedFormatTests
///
/// and moved into `TakeupTests/Fixtures`, never changed afterwards. A new version adds its own
/// files and a test of them, and leaves the older ones as they are.
struct SavedFormatTests {
    private final class InBundle {}

    private static func fixture(_ name: String) throws -> URL {
        try #require(Bundle(for: InBundle.self).url(forResource: name, withExtension: "json"), "No fixture named \(name).json")
    }

    private static func read<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: fixture(name)))
    }

    // MARK: What 0.1.1 saves

    private static let card = URL(filePath: "/Volumes/XT5_CARD1", directoryHint: .isDirectory)
    private static let started = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private static var nas: Destination {
        var settings = NASSettings()
        settings.homeNetwork = "Home"
        settings.homeAddress = "studio-nas.local"
        settings.awayAddress = "studio-nas.example.ts.net"
        settings.share = "Photos"
        settings.user = "anna"
        settings.importFolder = "Camera"
        return Destination(kind: .smb, name: "Studio NAS", smb: settings, layout: .standard)
    }

    /// Made as a chosen folder is saved, there being no way to choose one in a test that gives the same each time.
    private static func folder(_ storage: FolderPlace.Storage, service: String? = nil, name: String, named: FolderPlace.Named) -> Destination {
        let place: [String: Any?] = ["bookmark": Data("bookmark".utf8).base64EncodedString(), "path": "Photos/Imports", "volume": "6E5C2F0A-0000-4000-8000-000000000001",
                                     "marker": "marker-1", "storage": storage.rawValue, "service": service.map { ["name": $0] }, "name": name, "named": named.rawValue,
                                     "place": "\(name)/Photos/Imports"]
        let data = try! JSONSerialization.data(withJSONObject: place.compactMapValues(\.self))
        return Destination(kind: .folder, folder: try! JSONDecoder().decode(FolderPlace.self, from: data))
    }

    private static func entry(_ name: String, state: ImportRecord.State, sentTo: Int? = nil) -> ImportRecord.Entry {
        var entry = ImportRecord.Entry(shot: "/Volumes/XT5_CARD1/DCIM/100_FUJI/\((name as NSString).deletingPathExtension)", folder: "Camera/2026/12",
                                       originalName: name, size: 26_214_400, hash: "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08", state: state)
        entry.day = DateComponents(year: 2026, month: 12, day: 21)
        entry.sample = "sample-\(name)"
        if state == .uploaded {
            entry.nasName = name
            entry.checkedWhole = true
        }
        entry.sentTo = sentTo
        return entry
    }

    /// Halfway through its upload, waiting to erase its card, with every basis a card file can have.
    private static var waitingRecord: ImportRecord {
        var record = ImportRecord(id: UUID(uuidString: "0A000000-0000-4000-8000-000000000001")!, started: started, cardName: "XT5_CARD1", shots: 3, rejectedShots: 1,
                                  entries: [entry("DSCF0001.RAF", state: .uploaded), entry("DSCF0001.JPG", state: .uploaded), entry("DSCF0002.JPG", state: .staged)])
        record.entries[2].stagedName = "DSCF0002_1.JPG"
        record.entries[2].stagedFolder = "Camera/2026/12"
        record.entries[1].beside = "Camera/2026/12/DSCF0001.RAF"
        record.unread = ["DCIM/100_FUJI/DSCF0009.JPG"]
        let files = ["DSCF0001.RAF", "DSCF0001.JPG", "DSCF0002.JPG", "DSCF0003.JPG", "DSCF0004.JPG", "DSCF0005.JPG"]
            .map { CardFile(url: card.appending(path: "DCIM/100_FUJI/\($0)"), size: 26_214_400) }
        let bases: [CardErase.Basis] = [.imported(entry: 0), .imported(entry: 1), .imported(entry: 2), .atDestination("Camera/2026/12/DSCF0003.JPG"), .rejected, .nowhere]
        record.pendingErase = CardErase(card: card, volume: "6E5C2F0A-0000-4000-8000-0000000000C1", mode: .afterUpload, destination: nas,
                                        shots: [[files[0], files[1]], [files[2]], [files[3]], [files[4]], [files[5]]]) { bases[files.firstIndex(of: $0)!] }
        record.volume = "6E5C2F0A-0000-4000-8000-0000000000C1"
        record.rejectFolder = "2026-12-21 14.05 XT5_CARD1"
        var others = OtherFiles()
        others.note(card.appending(path: "DCIM/100_FUJI/DSCF0001.CTG"))
        others.note(card.appending(path: "MISC/AUTPRINT.MRK"))
        record.otherFiles = others
        record.rememberedRejects = [ImportRecord.RememberedReject(key: "2|DCIM/100_FUJI|2026:12:21 14:01:02|DSCF0004", files: ["DCIM/100_FUJI/DSCF0004.JPG"])]
        record.destination = nas
        record.photos = PhotosRequest(waiting: ["/Volumes/XT5_CARD1/DCIM/100_FUJI/DSCF0002"], includesRaw: true,
                                      added: ["/Volumes/XT5_CARD1/DCIM/100_FUJI/DSCF0001": "ED7AC36B-A150-4C38-BB8C-B6D696F4F2ED/L0/001"],
                                      failed: ["/Volumes/XT5_CARD1/DCIM/100_FUJI/DSCF0007": "Photos doesn't take DSCF0007 as it was imported."])
        return record
    }

    /// Finished, partly erased, and sent on to a folder in a cloud service after some of it reached the NAS.
    private static var finishedRecord: ImportRecord {
        var record = ImportRecord(id: UUID(uuidString: "0A000000-0000-4000-8000-000000000002")!, started: started.addingTimeInterval(3600), cardName: "EOS_DIGITAL", shots: 2,
                                  rejectedShots: 0, entries: [entry("IMG_0001.CR3", state: .uploaded, sentTo: 0), entry("IMG_0002.CR3", state: .uploaded)])
        record.card = .partlyErased
        record.keptOnCard = 7
        record.eraseStarted = true
        record.notErased = .cardRemoved
        let reasons: [KeepReason] = [.noCopy, .notUploaded, .copyMissing, .copyDiffers, .copyOnlineOnly, .changedOnCard, .unreadableOnCard]
        record.eraseReport = EraseReport(erasedShots: 1, kept: reasons.enumerated().map { KeptShot(shot: "DCIM/100CANON/IMG_001\($0.offset)", reason: $0.element) },
                                         failed: ["DCIM/100CANON/IMG_0002.CR3"], interrupted: true)
        record.finished = started.addingTimeInterval(7200)
        record.destination = folder(.cloud, service: "Dropbox", name: "Dropbox", named: .service)
        record.earlierDestinations = [nas]
        record.recoveredFrom = UUID(uuidString: "0A000000-0000-4000-8000-000000000001")!
        record.recoveredFiles = ["2026-12-21 14.05 XT5_CARD1/DCIM/100CANON/IMG_0001.CR3"]
        return record
    }

    /// Uploading straight from its card to Photos.
    private static var photosRecord: ImportRecord {
        var record = ImportRecord(id: UUID(uuidString: "0A000000-0000-4000-8000-000000000003")!, started: started.addingTimeInterval(7200), cardName: "XT5_CARD1", shots: 1,
                                  rejectedShots: 0, entries: [entry("DSCF0010.JPG", state: .staged)])
        record.card = .notErased
        record.notErased = .sentElsewhere
        record.destination = Destination(kind: .photos)
        record.readsCard = card
        return record
    }

    private static let rejects: Set<String> = ["2|DCIM/100_FUJI|2026:12:21 14:01:02|DSCF0004", "2|DCIM/100_FUJI|2026:12:21 14:03:10.52|DSCF0006"]
    private static let photosPicks = ["2|DCIM/100_FUJI|2026:12:21 14:01:02|DSCF0001": true, "2|DCIM/100_FUJI|2026:12:21 14:02:00|DSCF0002": false]

    private static var copies: [String: CardCopies.Entry] {
        ["DCIM/100_FUJI/DSCF0001.RAF": CardCopies.Entry(size: 26_214_400, modified: started, hash: "9f86d081884c7d65", used: started.addingTimeInterval(60)),
         "DCIM/100_FUJI/DSCF0001.JPG": CardCopies.Entry(size: 8_388_608, modified: nil, hash: "2c26b46b68ffc68f", used: nil)]
    }

    private static var metadata: [String: ShotMetadata.Entry] {
        ["DSCF0001.RAF|26214400": ShotMetadata.Entry(modified: started, exifDate: "2026:12:21 14:01:02", exifSubsecond: "52", drive: .continuous, aspectRatio: 1.5, duration: nil,
                                                    revision: ShotMetadata.revision),
         "IMG_0001.HEIC|2097152": ShotMetadata.Entry(modified: started, exifDate: nil, exifSubsecond: nil, drive: .burst("B1"), aspectRatio: 0.75, duration: nil, revision: ShotMetadata.revision),
         "DSCF0003.MOV|52428800": ShotMetadata.Entry(modified: started, exifDate: nil, exifSubsecond: nil, drive: .single, aspectRatio: 1.78, duration: 5.2, revision: ShotMetadata.revision)]
    }

    private static var samples: [String: [String: SampleCache.Entry]] {
        ["smb://studio-nas.local/photos/camera": ["Camera/2026/12/DSCF0001.RAF": SampleCache.Entry(stamp: NASCheck.Stamp(size: 26_214_400, modified: started), fingerprint: "sample-1")]]
    }

    private static var supportAsk: SupportAsk.State {
        SupportAsk.State(imports: 4, askedUnder: UUID(uuidString: "0A000000-0000-4000-8000-000000000002")!, asked: started, askedVersion: "0.1.1",
                         tipped: started.addingTimeInterval(60), ratingVersion: "0.1.1", wantsRating: true)
    }

    private static var sharedNAS: SharedNAS {
        SharedNAS(id: UUID(uuidString: "0A000000-0000-4000-8000-0000000000AA")!, changedOn: "Mac", nas: nas, password: "not-a-real-password")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKEUP_FIXTURES"] != nil))
    func `writes what this version saves, when asked`() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["TAKEUP_FIXTURES"]), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ value: some Encodable, _ name: String) throws {
            try JSONFile.write(value, to: folder.appending(path: "\(AppVersion.version)-\(name).json"))
        }
        try write(Self.waitingRecord, "import-waiting-to-erase")
        try write(Self.finishedRecord, "import-partly-erased")
        try write(Self.photosRecord, "import-to-photos")
        try write(Self.nas, "destination-nas")
        try write(Self.folder(.drive, name: "Samsung T7", named: .drive), "destination-drive")
        try write(Self.nas.smb, "nas-settings")
        try write(Self.sharedNAS, "shared-nas")
        try write(Self.rejects, "rejects")
        try write(Self.photosPicks, "photos-picks")
        try write(Self.copies, "card-copies-manifest")
        try write(CardCopies.Mark(card: "XT5_CARD1", date: Self.started), "card-copies-kept")
        try write(Self.metadata, "shot-metadata")
        try write(Self.samples, "nas-samples")
        try write(Self.supportAsk, "support-ask")
    }

    // MARK: 0.1.1

    @Test func `an import 0.1.1 left waiting to erase its card is read whole`() throws {
        let record = try Self.read(ImportRecord.self, "0.1.1-import-waiting-to-erase")
        #expect(record.id == UUID(uuidString: "0A000000-0000-4000-8000-000000000001"))
        #expect(record.started == Self.started)
        #expect(record.cardName == "XT5_CARD1")
        #expect(record.shots == 3)
        #expect(record.rejectedShots == 1)
        #expect(record.entries.map(\.originalName) == ["DSCF0001.RAF", "DSCF0001.JPG", "DSCF0002.JPG"])
        #expect(record.entries.map(\.state) == [.uploaded, .uploaded, .staged])
        #expect(record.entries[0].nasPath == "Camera/2026/12/DSCF0001.RAF")
        #expect(record.entries[0].checkedWhole == true)
        #expect(record.entries[0].size == 26_214_400)
        #expect(record.entries[0].hash.hasPrefix("9f86d081"))
        #expect(record.entries[0].day == DateComponents(year: 2026, month: 12, day: 21))
        #expect(record.entries[0].sample == "sample-DSCF0001.RAF")
        #expect(record.entries[1].beside == "Camera/2026/12/DSCF0001.RAF")
        #expect(record.entries[2].stagedPath == "Camera/2026/12/DSCF0002_1.JPG")
        #expect(record.unread == ["DCIM/100_FUJI/DSCF0009.JPG"])
        #expect(record.card == nil)
        #expect(record.erasesWhenUploaded)
        #expect(record.hasStaged)
        #expect(record.volume == "6E5C2F0A-0000-4000-8000-0000000000C1")
        #expect(record.rejectFolder == "2026-12-21 14.05 XT5_CARD1")
        #expect(record.otherFiles?.count == 2)
        #expect(record.rememberedRejects?.map(\.key) == ["2|DCIM/100_FUJI|2026:12:21 14:01:02|DSCF0004"])
        #expect(record.destination == Self.nas)
        #expect(record.photos == Self.waitingRecord.photos)

        let erase = try #require(record.pendingErase)
        #expect(erase.card.path(percentEncoded: false).hasPrefix("/Volumes/XT5_CARD1"))
        #expect(erase.volume == "6E5C2F0A-0000-4000-8000-0000000000C1")
        #expect(erase.mode == .afterUpload)
        #expect(erase.destination == Self.nas)
        #expect(erase.shots.map { $0.map(\.path) } == [["DCIM/100_FUJI/DSCF0001.RAF", "DCIM/100_FUJI/DSCF0001.JPG"], ["DCIM/100_FUJI/DSCF0002.JPG"],
                                                      ["DCIM/100_FUJI/DSCF0003.JPG"], ["DCIM/100_FUJI/DSCF0004.JPG"], ["DCIM/100_FUJI/DSCF0005.JPG"]])
        #expect(erase.shots.joined().map(\.basis) == [.imported(entry: 0), .imported(entry: 1), .imported(entry: 2),
                                                     .atDestination("Camera/2026/12/DSCF0003.JPG"), .rejected, .nowhere])
    }

    @Test func `an import 0.1.1 finished and partly erased is read whole`() throws {
        let record = try Self.read(ImportRecord.self, "0.1.1-import-partly-erased")
        #expect(record.card == .partlyErased)
        #expect(record.mayHaveErased)
        #expect(record.keptOnCard == 7)
        #expect(record.eraseStarted == true)
        #expect(record.notErased == .cardRemoved)
        #expect(record.finished == Self.started.addingTimeInterval(7200))
        #expect(record.eraseReport?.erasedShots == 1)
        #expect(record.eraseReport?.kept.map(\.reason) == [.noCopy, .notUploaded, .copyMissing, .copyDiffers, .copyOnlineOnly, .changedOnCard, .unreadableOnCard])
        #expect(record.eraseReport?.failed == ["DCIM/100CANON/IMG_0002.CR3"])
        #expect(record.eraseReport?.interrupted == true)
        #expect(record.entries.map(\.sentTo) == [0, nil])
        #expect(record.earlierDestinations == [Self.nas])
        let folder = try #require(record.destination?.folder)
        #expect(record.destination?.kind == .folder)
        #expect(folder.storage == .cloud)
        #expect(folder.service == CloudService(name: "Dropbox"))
        #expect(folder.named == .service)
        #expect(folder.bookmark == Data("bookmark".utf8))
        #expect(folder.key == "folder://6E5C2F0A-0000-4000-8000-000000000001/marker-1/Photos/Imports")
        #expect(record.recoveredFrom == UUID(uuidString: "0A000000-0000-4000-8000-000000000001"))
        #expect(record.recoveredFiles == ["2026-12-21 14.05 XT5_CARD1/DCIM/100CANON/IMG_0001.CR3"])
    }

    @Test func `an import 0.1.1 was sending to Photos from its card is read whole`() throws {
        let record = try Self.read(ImportRecord.self, "0.1.1-import-to-photos")
        #expect(record.destination == Destination(kind: .photos))
        #expect(record.readsCard?.path(percentEncoded: false).hasPrefix("/Volumes/XT5_CARD1") == true)
        #expect(record.card == .notErased)
        #expect(record.notErased == .sentElsewhere)
        #expect(record.hasStaged)
    }

    @Test func `destinations and NAS settings 0.1.1 saved are read`() throws {
        #expect(try Self.read(Destination.self, "0.1.1-destination-nas") == Self.nas)
        #expect(try Self.read(Destination.self, "0.1.1-destination-drive") == Self.folder(.drive, name: "Samsung T7", named: .drive))
        #expect(try Self.read(NASSettings.self, "0.1.1-nas-settings") == Self.nas.smb)
        let shared = try SharedNASStores.decode(Data(contentsOf: Self.fixture("0.1.1-shared-nas")))
        #expect(shared.version == 1)
        #expect(shared.id == UUID(uuidString: "0A000000-0000-4000-8000-0000000000AA"))
        #expect(shared.changedOn == "Mac")
        #expect(shared.nas == Self.nas)
        #expect(shared.password == "not-a-real-password")
    }

    @MainActor @Test func `rejects and Photos choices 0.1.1 remembered are kept`() throws {
        #expect(RejectMemory(fileURL: try Self.fixture("0.1.1-rejects")).keys == Self.rejects)
        #expect(PhotosPicks(fileURL: try Self.fixture("0.1.1-photos-picks")).decisions == Self.photosPicks)
    }

    @Test func `what 0.1.1 kept beside its copies and in its caches is read`() throws {
        let copies = try Self.read([String: CardCopies.Entry].self, "0.1.1-card-copies-manifest")
        #expect(copies.count == 2)
        #expect(copies["DCIM/100_FUJI/DSCF0001.RAF"]?.size == 26_214_400)
        #expect(copies["DCIM/100_FUJI/DSCF0001.RAF"]?.modified == Self.started)
        #expect(copies["DCIM/100_FUJI/DSCF0001.RAF"]?.hash == "9f86d081884c7d65")
        #expect(copies["DCIM/100_FUJI/DSCF0001.RAF"]?.used == Self.started.addingTimeInterval(60))
        #expect(copies["DCIM/100_FUJI/DSCF0001.JPG"]?.modified == nil)
        let mark = try Self.read(CardCopies.Mark.self, "0.1.1-card-copies-kept")
        #expect(mark.card == "XT5_CARD1")
        #expect(mark.date == Self.started)

        let metadata = try Self.read([String: ShotMetadata.Entry].self, "0.1.1-shot-metadata")
        #expect(metadata["DSCF0001.RAF|26214400"]?.exifDate == "2026:12:21 14:01:02")
        #expect(metadata["DSCF0001.RAF|26214400"]?.exifSubsecond == "52")
        #expect(metadata["DSCF0001.RAF|26214400"]?.drive == .continuous)
        #expect(metadata["DSCF0001.RAF|26214400"]?.revision == 2)
        #expect(metadata["IMG_0001.HEIC|2097152"]?.drive == .burst("B1"))
        #expect(metadata["DSCF0003.MOV|52428800"]?.drive == .single)
        #expect(metadata["DSCF0003.MOV|52428800"]?.duration == 5.2)

        let samples = try Self.read([String: [String: SampleCache.Entry]].self, "0.1.1-nas-samples")
        let sample = try #require(samples["smb://studio-nas.local/photos/camera"]?["Camera/2026/12/DSCF0001.RAF"])
        #expect(sample.fingerprint == "sample-1")
        #expect(sample.stamp == NASCheck.Stamp(size: 26_214_400, modified: Self.started))

        #expect(try Self.read(SupportAsk.State.self, "0.1.1-support-ask") == Self.supportAsk)
    }

    // MARK: What a later version might save

    private static func changing(_ name: String, _ old: String, to new: String) throws -> Data {
        let text = try String(contentsOf: fixture(name), encoding: .utf8)
        try #require(text.contains(old), "\(name) has no \(old)")
        return Data(text.replacing(old, with: new).utf8)
    }

    @Test func `an outcome this version doesn't know never lets a card be erased`() throws {
        // As if a later version had settled the card some new way, with the erase still recorded.
        let data = try Self.changing("0.1.1-import-waiting-to-erase", #""cardName""#, to: #""card":"erasedAndReformatted","cardName""#)
        let record = try JSONDecoder().decode(ImportRecord.self, from: data)
        #expect(record.card == .unknown)
        #expect(record.pendingErase != nil)
        #expect(!record.erasesWhenUploaded)
        // Its copies here may be the only ones.
        #expect(record.mayHaveErased)
        #expect(record.hasStaged)
        #expect(record.entries.count == 3)

        let known = try JSONDecoder().decode(ImportRecord.self, from: Self.changing("0.1.1-import-partly-erased", #""partlyErased""#, to: #""erased""#))
        #expect(known.card == .erased)
    }

    @Test func `a reason this version doesn't know doesn't offer the erase again`() throws {
        let record = try JSONDecoder().decode(ImportRecord.self, from: Self.changing("0.1.1-import-partly-erased", #""cardRemoved""#, to: #""cardOnFire""#))
        #expect(record.notErased == .unknown)
        #expect(record.notErased?.asksAgain == false)
        #expect(record.entries.count == 2)
    }

    @Test func `a shot kept for a reason this version doesn't know is still listed as kept`() throws {
        let record = try JSONDecoder().decode(ImportRecord.self, from: Self.changing("0.1.1-import-partly-erased", #""copyOnlineOnly""#, to: #""copyEncrypted""#))
        #expect(record.eraseReport?.kept.count == 7)
        #expect(record.eraseReport?.kept[4].reason == .unknown)
        #expect(record.eraseReport?.kept[4].shot == "DCIM/100CANON/IMG_0014")
    }

    @Test func `a card file whose copy is somewhere this version doesn't know has no copy, so its shot stays`() throws {
        let data = try Self.changing("0.1.1-import-waiting-to-erase", #"{"rejected":{}}"#, to: #"{"inTheCloud":{"bucket":"b"}}"#)
        let erase = try #require(try JSONDecoder().decode(ImportRecord.self, from: data).pendingErase)
        #expect(erase.shots.joined().map(\.basis) == [.imported(entry: 0), .imported(entry: 1), .imported(entry: 2),
                                                     .atDestination("Camera/2026/12/DSCF0003.JPG"), .nowhere, .nowhere])
        #expect(erase.fileCount == 6)

        // One this version knows by name, holding what it can't read, is no better.
        let odd = try Self.changing("0.1.1-import-waiting-to-erase", #"{"imported":{"entry":2}}"#, to: #"{"imported":{"file":"DSCF0002.JPG"}}"#)
        let other = try #require(try JSONDecoder().decode(ImportRecord.self, from: odd).pendingErase)
        #expect(other.shots[1].map(\.basis) == [.nowhere])
    }

    @Test func `a cloud service this version has never heard of is still a cloud service`() throws {
        let record = try JSONDecoder().decode(ImportRecord.self, from: Self.changing("0.1.1-import-partly-erased", #""Dropbox""#, to: #""Proton Drive""#))
        #expect(record.destination?.cloudService?.uploader == "the Proton Drive app")
        #expect(record.destination?.copiesStayHere == true)
    }
}
