// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
@testable import Takeup

/// XCTest, as a model works on the imports every other test's model would find.
nonisolated final class AppModelTests: XCTestCase {
    @MainActor private func folder(_ name: String) throws -> URL {
        let root = URL.testFolder.appending(path: "model-\(UUID().uuidString)", directoryHint: .isDirectory)
        let card = root.appending(path: name, directoryHint: .isDirectory)
        let shots = card.appending(path: "DCIM/100CANON", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try Data(name.utf8).write(to: shots.appending(path: "IMG_0001.CR3"))
        return card
    }

    /// The Mac's window closed and opened again, as from the menu bar.
    @MainActor func testAWindowOpenedAgainKeepsItsCard() async throws {
        let model = AppModel()
        let first = try folder("FIRST"), second = try folder("SECOND")
        await model.startUp(opening: first)
        XCTAssertEqual(model.session.source, first)
        await model.open(second)
        await model.startUp(opening: first)
        XCTAssertEqual(model.session.source, second)
        model.session.close()
        await model.startUp(opening: first)
        XCTAssertEqual(model.session.source, first)
        await model.retire()
    }
}
