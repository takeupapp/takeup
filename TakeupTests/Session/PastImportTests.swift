// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct PastImportTests {
    @Test func rejectsStillInTheBinAreRejectedAndRecoveredOnesAreNot() async throws {
        let bin = URL.testFolder.appending(path: "bin-\(UUID().uuidString)/2026-11-20 11.22 CARD", directoryHint: .isDirectory)
        let folder = bin.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["DSCF0001.RAF", "DSCF0002.RAF"] {
            try Data(repeating: 1, count: 1000).write(to: folder.appending(path: name))
        }
        let job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 0, rejectedShots: 2, entries: [])
        var recovery = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: [
            ImportRecord.Entry(shot: folder.appending(path: "DSCF0002").path(percentEncoded: false), folder: "Camera/2026/11",
                               originalName: "DSCF0002.RAF", size: 1000, hash: "x", state: .staged),
        ])
        recovery.recoveredFrom = job.id

        let (past, shots) = await PastImport.load(job, bin: bin, recoveries: [recovery], metadata: Self.scratchMetadata())

        #expect(shots.count == 2)
        let rejected = shots.filter { past.rejected.contains($0.id) }.map(\.stem)
        #expect(rejected == ["DSCF0001"])
        let recovered = try #require(shots.first { $0.stem == "DSCF0002" })
        #expect(past.notes[recovered.id] == "Recovered · Uploading")
    }

    @Test func rejectsAnEarlierImportAlreadyKeptBelongToThatImport() async throws {
        let root = URL.testFolder.appending(path: "bins-\(UUID().uuidString)", directoryHint: .isDirectory)
        let earlier = root.appending(path: "2026-11-20 11.22 CARD", directoryHint: .isDirectory)
        let later = root.appending(path: "2026-11-23 17.47 CARD", directoryHint: .isDirectory)
        for (bin, names) in [(earlier, ["DSCF0001.RAF"]), (later, ["DSCF0001.RAF", "DSCF0002.RAF"])] {
            let folder = bin.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names { try Data(repeating: 1, count: 1000).write(to: folder.appending(path: name)) }
        }
        let job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 0, rejectedShots: 2, entries: [])

        let (past, shots) = await PastImport.load(job, bin: later, recoveries: [], earlierBins: [earlier], metadata: Self.scratchMetadata())

        #expect(shots.map(\.stem) == ["DSCF0002"])
        #expect(past.rejected.count == 1)
    }

    /// A reject listed twice, as one recovered while the bin was emptied was, would have two tiles of
    /// one identity.
    @Test func aShotListedTwiceIsShownOnce() {
        func shot(_ id: String, _ stem: String) -> MediaItem {
            let file = CardFile(url: URL(filePath: "/bin/DCIM/100_FUJI/\(stem).RAF"), size: 1000)
            return MediaItem(id: id, stem: stem, files: [file], kind: .photo, captureDate: .now, displayFile: file, aspectRatio: 1.5)
        }
        let shots = PastImport.distinct([shot("a", "DSCF0001"), shot("b", "DSCF0002"), shot("a", "DSCF0003")])
        #expect(shots.map(\.stem) == ["DSCF0001", "DSCF0002"])
    }

    private static func scratchMetadata() -> ShotMetadata {
        ShotMetadata(fileURL: URL.testFolder.appending(path: "metadata-\(UUID().uuidString).json"))
    }

    /// Two cards of one name, numbered alike, with files of one size.
    @Test func aRejectThatOnlyLooksLikeAnEarlierImportsIsShown() async throws {
        let root = URL.testFolder.appending(path: "bins-\(UUID().uuidString)", directoryHint: .isDirectory)
        let earlier = root.appending(path: "2026-11-20 11.22 CARD", directoryHint: .isDirectory)
        let later = root.appending(path: "2026-11-23 17.47 CARD", directoryHint: .isDirectory)
        for (bin, byte) in [(earlier, UInt8(1)), (later, 2)] {
            let folder = bin.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: byte, count: 1000).write(to: folder.appending(path: "DSCF0001.RAF"))
        }
        let job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 0, rejectedShots: 1, entries: [])

        let (past, shots) = await PastImport.load(job, bin: later, recoveries: [], earlierBins: [earlier], metadata: Self.scratchMetadata())

        #expect(shots.map(\.stem) == ["DSCF0001"])
        #expect(past.rejected.count == 1)
    }
}
