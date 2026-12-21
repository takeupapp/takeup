// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Testing
@testable import Takeup

struct BackgroundProgressTests {
    /// One asked for as Erase Now is confirmed, with everything uploaded.
    @Test func erasingAloneTakesTheWholeBar() {
        var progress = BackgroundProgress()
        progress.erased(0, sendingLeft: false)
        #expect(progress.fraction == 0)
        progress.erased(0.5, sendingLeft: false)
        #expect(progress.fraction == 0.5)
        progress.erased(1, sendingLeft: false)
        #expect(progress.fraction == 1)
    }

    @Test func erasingAfterAnUploadStillMoves() {
        var progress = BackgroundProgress()
        progress.moved(1, erasesNext: true)
        let uploaded = progress.fraction
        #expect(uploaded < 1)
        progress.erased(0, sendingLeft: false)
        #expect(progress.fraction == uploaded)
        progress.erased(0.5, sendingLeft: false)
        #expect(progress.fraction > uploaded && progress.fraction < 1)
        progress.erased(1, sendingLeft: false)
        #expect(progress.fraction == 1)
    }

    /// A card copied to this device and erased once copied, before its upload.
    @Test func erasingBeforeTheUploadLeavesItRoomToMove() {
        var progress = BackgroundProgress()
        progress.moved(0.05, erasesNext: true)
        progress.erased(0, sendingLeft: true)
        progress.erased(1, sendingLeft: true)
        let erased = progress.fraction
        #expect(erased < 0.2)
        progress.moved(0.5, erasesNext: false)
        #expect(progress.fraction > erased && progress.fraction < 1)
        progress.moved(1, erasesNext: false)
        #expect(progress.fraction == 1)
    }

    @Test func itNeverGoesBackwards() {
        var progress = BackgroundProgress()
        progress.moved(0.5, erasesNext: false)
        progress.moved(0.2, erasesNext: true)
        #expect(progress.fraction == 0.5)
        progress.moved(1, erasesNext: false)
        #expect(progress.fraction == 1)
    }
}

extension ImporterEraseTests {
    @Test func roomIsLeftForErasingOnlyWhileItMayHappen() async throws {
        let importer = importer()
        #expect(!importer.mayErase)
        try await copyCard(importer, .afterUpload)
        #expect(importer.mayErase)
        importer.finish(.leave)
        #expect(!importer.mayErase)
    }

    /// One sent to the old place, with another in use since.
    @Test func theNextUploadIsNamedForWhereItGoes() async throws {
        var settings = NASSettings()
        settings.homeAddress = "old.invalid"
        settings.share = "Photos"
        var old = Destination(smb: settings)
        old.name = "Old NAS"
        let importer = importer()
        try await copyCard(importer, .never, to: old)
        importer.finish(.leave)
        #expect(importer.nextDestination == old)
        #expect(importer.destination != old)
    }
}
#endif
