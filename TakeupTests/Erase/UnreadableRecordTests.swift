// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Imports found at launch whose records are damaged or missing.
extension ImporterEraseTests {
    enum Damage: CaseIterable { case fromANewerVersion, unreadable }

    /// The card is erased and nothing is uploaded, so the staged copies are the only ones.
    @Test(arguments: Damage.allCases)
    func stagedCopiesOutliveARecordThatCannotBeRead(damage: Damage) async throws {
        let first = importer()
        try await copyCard(first, .now, rejecting: false)
        first.finish(.eraseNow)
        try await until("the card is erased") { first.step == .idle }
        #expect(left == [])
        let job = try #require(first.jobs.first)
        let file = ImportRecord.folder.appending(path: "\(job.id.uuidString).json")
        switch damage {
        case .fromANewerVersion:
            let json = try String(contentsOf: file, encoding: .utf8)
            let newer = json.replacingOccurrences(of: #""kind":"smb""#, with: #""kind":"dropbox""#)
            try #require(newer != json)
            try Data(newer.utf8).write(to: file)
        case .unreadable:
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        }

        importer().startWorking()
        #expect(job.entries.allSatisfy { job.stagedURL(of: $0).fileExists })
    }

    @Test(arguments: Damage.allCases)
    func anImportThatCannotBeReadIsToldOfAndItsRecordKept(damage: Damage) async throws {
        let first = importer()
        try await copyCard(first, .never, rejecting: false)
        let job = try #require(first.jobs.first)
        let file = ImportRecord.folder.appending(path: "\(job.id.uuidString).json")
        switch damage {
        case .fromANewerVersion:
            let json = try String(contentsOf: file, encoding: .utf8)
            try Data(json.replacingOccurrences(of: #""kind":"smb""#, with: #""kind":"dropbox""#).utf8).write(to: file)
        case .unreadable:
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        }
        let again = importer()
        again.startWorking()
        #expect(again.unreadableImports == [job.id])
        #expect(again.jobs.isEmpty)
        #expect(file.fileExists)
    }

    @Test func stagedCopiesWithNoRecordAreKeptAtLaunch() throws {
        try FileManager.default.createDirectory(at: ImportRecord.folder, withIntermediateDirectories: true)
        func staged(_ name: String) throws -> ImportRecord {
            let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
            try record.beginStaging()
            try Data([1]).write(to: record.stagingFolder.appending(path: name))
            return record
        }
        let copying = try staged("A.JPG")
        // As left by versions that didn't mark what they were copying.
        let midFile = try staged(".B.JPG.\(UUID().uuidString).part")
        try midFile.finishStaging()
        let lostItsRecord = try staged("C.JPG")
        try lostItsRecord.finishStaging()

        let importer = importer()
        importer.startWorking()
        // Not copied ahead, so it may be the only one.
        #expect(copying.stagingFolder.appending(path: "A.JPG").fileExists)
        #expect(!midFile.stagingFolder.fileExists)
        #expect(lostItsRecord.stagingFolder.appending(path: "C.JPG").fileExists)
        #expect(importer.unreadableImports == [copying.id, lostItsRecord.id])
    }

    @Test func nothingIsRemovedWhenTheRecordsCannotBeListed() throws {
        let record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        try record.beginStaging()
        try FileManager.default.createDirectory(at: ImportRecord.folder, withIntermediateDirectories: true)
        let path = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        importer().startWorking()
        #expect(record.stagingFolder.fileExists)
    }
}
