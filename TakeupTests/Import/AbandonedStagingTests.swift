// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Copies left by an import that was quit while copying, before it had a record.
extension ImporterEraseTests {
    @Test func theFirstImportEverLeavesNothingBehindWhenQuitWhileCopying() async throws {
        try #require(!ImportRecord.folder.fileExists)
        #expect(ImportRecord.saved().known == [])
        let quit = ImportRecord.stagingFolder(of: UUID())
        try FileManager.default.createDirectory(at: quit, withIntermediateDirectories: true)
        try Data().write(to: quit.appending(path: ".copying.part"))
        try #require(ImportRecord.isIncomplete(quit))

        let importer = importer()
        importer.startWorking()
        #expect(!quit.fileExists)
        #expect(importer.unreadableImports.isEmpty)
        await importer.retire()
    }
}
