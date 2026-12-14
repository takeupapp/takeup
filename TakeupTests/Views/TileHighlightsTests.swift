// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation
import Testing
@testable import Takeup

@MainActor
struct TileHighlightsTests {
    @Test func aTileBuiltLaterStartsWithTheHighlightShown() {
        let highlights = TileHighlights()
        highlights.show(["a", "b"])
        #expect(highlights.isHighlighted("a"))
        #expect(highlights.isHighlighted("b"))
        #expect(!highlights.isHighlighted("c"))
    }

    @Test func movingTheHighlightChangesOnlyTheTilesItLeavesAndReaches() {
        let highlights = TileHighlights()
        highlights.show(["a"])
        let changed = Changed()
        for id in ["a", "b", "c"] {
            withObservationTracking {
                _ = highlights.isHighlighted(id)
            } onChange: {
                changed.ids.insert(id)
            }
        }
        highlights.show(["b"])
        #expect(changed.ids == ["a", "b"])
        #expect(!highlights.isHighlighted("a"))
        #expect(highlights.isHighlighted("b"))
        #expect(!highlights.isHighlighted("c"))
    }
}

/// Told synchronously, on the main actor, as the tiles' highlights change.
nonisolated private final class Changed: @unchecked Sendable {
    var ids: Set<String> = []
}
