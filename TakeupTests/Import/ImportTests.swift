// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct ImportTests {
    private func folder() throws -> URL {
        let url = URL.testFolder.appending(path: "import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func importsThatWaitedForImmichStillLoad() throws {
        let json = #"{"shot":"DSCF0001","folder":"Camera/2026/11","originalName":"DSCF0001.HIF","size":1,"hash":"x","nasName":"DSCF0001.HIF","state":"inLibrary"}"#
        let entry = try JSONDecoder().decode(ImportRecord.Entry.self, from: Data(json.utf8))
        #expect(entry.state == .uploaded)
    }

    @Test func importsFromBeforeDestinationsWereRecordedStillLoad() throws {
        let json = #"{"id":"6F1B2C3D-0000-4000-8000-000000000001","started":0,"cardName":"CARD","shots":1,"rejectedShots":0,"entries":[{"shot":"DSCF0001","folder":"Camera/2026/11","originalName":"DSCF0001.HIF","size":1,"hash":"x","state":"staged"}]}"#
        let record = try JSONDecoder().decode(ImportRecord.self, from: Data(json.utf8))
        #expect(record.destination == nil)
        #expect(record.hasStaged)
        #expect(NAS.target(for: record.destination).key == NAS.target(for: nil).key)
    }

    @Test func anImportKeepsItsDestination() throws {
        var settings = NASSettings()
        settings.homeAddress = "other.local"
        settings.share = "Archive"
        settings.importFolder = "Imports"
        let destination = Destination(smb: settings)
        var record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 0, rejectedShots: 0, entries: [])
        record.destination = destination

        let read = try JSONDecoder().decode(ImportRecord.self, from: JSONEncoder().encode(record))
        #expect(read.destination == destination)
        let target = NAS.target(for: read.destination)
        #expect(target.destination == destination)
        #expect(target.key != NAS.target(for: nil).key)
    }

    @Test func aVerifiedCopyMatchesItsSourceAndLeavesNoPartialFile() throws {
        let root = try folder()
        let source = root.appending(path: "DSCF0001.RAF")
        try Data.counting(10_000_000).write(to: source)
        let destination = root.appending(path: "Camera/2026/11/DSCF0001.RAF")

        var reported: Int64 = 0
        let hash = try FileTransfer.copyVerified(source, to: destination) { reported += $0 }

        #expect(try Data(contentsOf: destination) == Data(contentsOf: source))
        #expect(hash == (try FileTransfer.hash(of: source)))
        #expect(reported == 10_000_000)
        let left = try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path(percentEncoded: false))
        #expect(left == ["DSCF0001.RAF"])
    }

    @Test func aCopyNeverOverwrites() throws {
        let root = try folder()
        let source = root.appending(path: "a.HIF")
        let destination = root.appending(path: "b.HIF")
        try Data([1, 2, 3]).write(to: source)
        try Data([9]).write(to: destination)
        #expect(throws: FileTransfer.Failure.self) { try FileTransfer.copyVerified(source, to: destination) }
        #expect(try Data(contentsOf: destination) == Data([9]))
    }

    @Test func aSourceThatChangedSinceStagingIsRefused() throws {
        let root = try folder()
        let source = root.appending(path: "a.HIF")
        try Data([1, 2, 3]).write(to: source)
        let destination = root.appending(path: "out/a.HIF")
        #expect(throws: FileTransfer.Failure.self) {
            try FileTransfer.copyVerified(source, to: destination, expectedHash: "not-the-hash")
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "out").path(percentEncoded: false)).isEmpty)
    }

    @Test func aCopyDamagedBeforeItIsReadBackIsRefused() throws {
        let root = try folder()
        let source = root.appending(path: "a.HIF"), out = root.appending(path: "out", directoryHint: .isDirectory)
        try Data([1, 2, 3]).write(to: source)
        var damaged = false
        let failure = #expect(throws: FileTransfer.Failure.self) {
            // First called once the file's only chunk is written, before any of it is read back.
            try FileTransfer.copyVerified(source, to: out.appending(path: "a.HIF"), checkIn: {
                guard !damaged else { return }
                let partial = try #require(try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first)
                try #require(try Data(contentsOf: partial) == Data([1, 2, 3]))
                let handle = try FileHandle(forWritingTo: partial)
                try handle.write(contentsOf: Data([9]))
                try handle.close()
                damaged = true
            })
        }
        #expect(damaged)
        guard case .mismatch = failure else { Issue.record("Expected a mismatch, got \(String(describing: failure))"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path(percentEncoded: false)).isEmpty)
    }

    @Test func aCardFileIsFoundAmongWhatItsImportCopied() {
        let card = URL(filePath: "/Volumes/CARD", directoryHint: .isDirectory)
        let file = CardFile(url: card.appending(path: "DCIM/100_FUJI/DSCF0001.RAF"), size: 42)
        let entry = ImportRecord.Entry(
            shot: file.url.deletingPathExtension().path(percentEncoded: false), folder: "Camera/2026/11",
            originalName: "DSCF0001.RAF", size: 42, hash: "x", state: .staged
        )
        let record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: [entry])
        #expect(record.fileKeys.contains(ImportRecord.fileKey(file)))
        #expect(!record.fileKeys.contains(ImportRecord.fileKey(CardFile(url: file.url, size: 43))))
    }

    @Test func aRejectSetAsideEarlierIsFoundInItsBin() throws {
        let root = try folder()
        let card = root.appending(path: "CARD", directoryHint: .isDirectory)
        let bin = root.appending(path: "2026-11-19 14.05 CARD", directoryHint: .isDirectory)
        for base in [card, bin] {
            try FileManager.default.createDirectory(at: base.appending(path: "DCIM/100_FUJI"), withIntermediateDirectories: true)
            try Data(count: 100).write(to: base.appending(path: "DCIM/100_FUJI/DSCF0001.RAF"))
        }
        let file = CardFile(url: card.appending(path: "DCIM/100_FUJI/DSCF0001.RAF"), size: 100)
        #expect(RejectedBin.holdsCopy(of: file, from: card, in: [bin]))
        #expect(RejectedBin.fileKeys(in: [bin]).contains(RejectedBin.fileKey(file, in: card)))
        let resized = CardFile(url: file.url, size: 101)
        #expect(!RejectedBin.holdsCopy(of: resized, from: card, in: [bin]))
        #expect(!RejectedBin.fileKeys(in: [bin]).contains(RejectedBin.fileKey(resized, in: card)))
    }

    @Test func aClashingShotTakesTheFirstSuffixFreeForAllItsFiles() {
        let taken: Set = ["DSCF0412.RAF", "DSCF0412_1.HIF"]
        let names = Importer.suffixed(["DSCF0412.HIF", "DSCF0412.RAF"]) { taken.contains($0) }
        #expect(names == ["DSCF0412_2.HIF", "DSCF0412_2.RAF"])
    }
}

struct EraseTests {
    private func file(_ name: String) -> CardFile { CardFile(url: URL(filePath: "/Volumes/CARD/DCIM/\(name)"), size: 10) }

    @Test func aShotIsErasedOnlyIfEveryFileItReliesOnTheNASForIsConfirmed() {
        let copied = [file("A.HIF"), file("A.RAF")]
        let confirmed = [file("B.HIF"), file("B.RAF")]
        let half = [file("C.HIF"), file("C.RAF")]
        let needing = (confirmed + [half[0]]).map { NASCheck.Request(file: $0, candidates: ["iCloud/\($0.url.lastPathComponent)"]) }
        let found = Dictionary(uniqueKeysWithValues: confirmed.map { ($0.url, "x") })

        #expect([copied, confirmed, half].map { Importer.staying([$0], needing: needing, confirmed: found) } == [0, 0, 1])
        #expect(Importer.staying([copied, confirmed, half], needing: needing, confirmed: found) == 1)
    }

    @Test func nothingReliesOnTheNASWhenItIsUnreachable() {
        let shot = [file("D.HIF")]
        #expect(Importer.staying([shot], needing: [NASCheck.Request(file: shot[0], candidates: ["Camera/D.HIF"])], confirmed: [:]) == 1)
    }
}

struct ImportLayoutTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private var date: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 7))! }

    @Test func eachLevelIsOneFolder() {
        #expect(ImportLayout(levels: [.year, .month]).subfolder(for: date, calendar: calendar) == "2026/11")
        #expect(ImportLayout(levels: [.year, .month, .day]).subfolder(for: date, calendar: calendar) == "2026/11/07")
        #expect(ImportLayout(levels: []).subfolder(for: date, calendar: calendar) == "")
    }

    @Test func theSummaryDescribesTheLevels() {
        #expect(ImportLayout(levels: [.year, .month]).summary(example: date, calendar: calendar) == "Sorted into year and month folders, like 2026/11")
        #expect(ImportLayout(levels: [.year]).summary(example: nil) == "Sorted into year folders")
        #expect(ImportLayout(levels: [.year, .month, .day]).summary(example: nil) == "Sorted into year, month, and day folders")
        #expect(ImportLayout(levels: []).summary(example: date) == "All in that one folder")
    }

    @MainActor
    @Test func progressReportedFromManyThreadsAddsUpExactly() async {
        var total: Int64 = 0
        var deliveries = 0
        let progress = ProgressBatch { total += $0; deliveries += 1 }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { @concurrent in for n in 1...1_000 { progress.add(Int64(n)) } }
            }
        }
        progress.flush()
        #expect(total == 8 * 500_500)
        #expect(deliveries < 8_000)
    }
}
