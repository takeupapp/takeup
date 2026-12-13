// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// What's chosen for a card that an earlier choice still waits on.
extension ImporterEraseTests {
    /// Called off only in memory, it would come back at the next launch.
    @Test func aChoiceThatCannotBeSavedIsSaidAndSavedOnceItCan() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await copyCard(importer, .afterUpload)
        let folder = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        importer.finish(.leave)
        guard case .failed = importer.step else { Issue.record("Expected a failure, got \(importer.step)"); return }
        #expect(!importer.waitsToErase)

        importer.dismiss()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        try await copyCard(importer, .afterUpload)
        importer.finish(.leave)
        #expect(importer.step == .idle)
        #expect(ImportRecord.all().filter(\.erasesWhenUploaded).isEmpty)
    }

    @Test func aLaterChoiceToEraseReplacesAnEarlierOne() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        #expect(importer.jobs.map(\.erasesWhenUploaded) == [true, false])
        #expect(importer.jobs.last?.notErased == .cancelled)
        #expect(ImportRecord.all().filter(\.erasesWhenUploaded).map(\.id) == [importer.jobs[0].id])
    }

    /// The card stays in the reader on the iPad, so it can be imported again while it waits.
    @Test func leavingACardCallsOffAnEarlierChoiceToEraseIt() async throws {
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        try await copyCard(importer, .afterUpload)
        importer.finish(.leave)
        #expect(importer.jobs.first?.card == .left)

        try connectNAS()
        // The uploads are run by the app opened again, as the first importer has no worker.
        let again = self.importer()
        again.startWorking()
        try await until("the uploads finish") { again.pendingJobs.isEmpty && !again.waitsToErase && again.activity == .idle }
        #expect(left == [1, 2, 3])
    }
}
