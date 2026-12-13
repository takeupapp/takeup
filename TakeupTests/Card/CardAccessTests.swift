// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Testing
@testable import Takeup

/// The card picked last time is opened again when it's back, unless it was closed.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CardAccessTests {
    @Test func closingACardForgetsIt() async throws {
        defer { Sandbox.defaults.removeObject(forKey: CardAccess.bookmarkKey) }
        let folder = URL.testFolder.appending(path: "card-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Sandbox.defaults.set(try folder.bookmarkData(), forKey: CardAccess.bookmarkKey)
        let access = CardAccess()
        #expect(access.remembersCard)
        access.close()
        #expect(!access.remembersCard)
        #expect(await access.restore(quietly: true) == nil)
    }

    @Test func nothingPickedIsNothingToReopen() async {
        Sandbox.defaults.removeObject(forKey: CardAccess.bookmarkKey)
        let access = CardAccess()
        #expect(!access.remembersCard)
        #expect(await access.restore(quietly: true) == nil)
    }
}
#endif
