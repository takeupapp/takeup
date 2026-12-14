// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation
import Testing
@testable import Takeup

@MainActor
struct TileFlagsTests {
    @Test func aTileBuiltLaterStartsWithTheHighlightShown() {
        let highlights = TileFlags()
        highlights.show(["a", "b"])
        #expect(highlights.isOn("a"))
        #expect(highlights.isOn("b"))
        #expect(!highlights.isOn("c"))
    }

    @Test func movingTheHighlightChangesOnlyTheTilesItLeavesAndReaches() {
        let highlights = TileFlags()
        highlights.show(["a"])
        let changed = Changed()
        for id in ["a", "b", "c"] {
            withObservationTracking {
                _ = highlights.isOn(id)
            } onChange: {
                changed.ids.insert(id)
            }
        }
        highlights.show(["b"])
        #expect(changed.ids == ["a", "b"])
        #expect(!highlights.isOn("a"))
        #expect(highlights.isOn("b"))
        #expect(!highlights.isOn("c"))
    }
}

/// Told synchronously, on the main actor, as the tiles' highlights change.
nonisolated private final class Changed: @unchecked Sendable {
    var ids: Set<String> = []
}
