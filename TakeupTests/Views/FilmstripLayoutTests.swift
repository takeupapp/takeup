// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct FilmstripLayoutTests {
    /// Landscape, portrait, square, a panorama and a tall crop beyond the strip's limits, and a clip.
    private let layout = FilmstripLayout(aspectRatios: [1.5, 2.0 / 3, 1, 3, 0.25, 16.0 / 9], height: 72, spacing: 4)

    @Test func shotsSitSideBySideAtTheirShapesWithinLimits() {
        #expect(layout.widths == [108, 48, 72, 144, 36, 128])
        #expect(layout.starts == [0, 112, 164, 240, 388, 428])
        #expect(layout.length == 556)
        #expect(layout.centre(of: 0) == 54)
        #expect(layout.centre(of: 3) == 312)
        #expect(layout.centre(of: 5) == 492)
        #expect(layout.centre(of: 6) == nil)
        #expect(layout.centre(of: -1) == nil)
    }

    @Test func eachShotHoldsHalfTheGapOnEitherSide() {
        #expect(layout.index(at: -500) == 0)
        #expect(layout.index(at: 0) == 0)
        #expect(layout.index(at: 109.9) == 0)
        #expect(layout.index(at: 110) == 1)
        #expect(layout.index(at: 312) == 3)
        #expect(layout.index(at: 425.9) == 4)
        #expect(layout.index(at: 426) == 5)
        #expect(layout.index(at: 10_000) == 5)
        for index in 0..<layout.count {
            #expect(layout.index(at: layout.centre(of: index)!) == index)
        }
    }

    @Test func theShotsInAWindowAreThoseAnyPartOfWhichIsInIt() {
        #expect(layout.indices(from: -1000, to: 0) == 0..<0)
        #expect(layout.indices(from: -1000, to: 0.5) == 0..<1)
        #expect(layout.indices(from: 108, to: 112) == 1..<1)
        #expect(layout.indices(from: 107, to: 113) == 0..<2)
        #expect(layout.indices(from: 200, to: 400) == 2..<5)
        #expect(layout.indices(from: 555, to: 2000) == 5..<6)
        #expect(layout.indices(from: 556, to: 2000) == 6..<6)
        #expect(layout.indices(from: -1000, to: 2000) == 0..<6)
    }

    @Test func anEmptyStripHasNoShots() {
        let empty = FilmstripLayout(aspectRatios: [], height: 72, spacing: 4)
        #expect(empty.length == 0)
        #expect(empty.centre(of: 0) == nil)
        #expect(empty.index(at: 0) == nil)
        #expect(empty.indices(from: -100, to: 100).isEmpty)
    }

    @Test func aStripOfOneShot() {
        let one = FilmstripLayout(aspectRatios: [1.5], height: 72, spacing: 4)
        #expect(one.length == 108)
        #expect(one.centre(of: 0) == 54)
        #expect(one.index(at: -1000) == 0)
        #expect(one.index(at: 1000) == 0)
        #expect(one.indices(from: -200, to: 200) == 0..<1)
    }

    @Test func aLargeCardFindsItsShotsWithoutWalkingThem() {
        let ratios = (0..<3000).map { [1.5, 2.0 / 3, 1, 2.5][$0 % 4] }
        let large = FilmstripLayout(aspectRatios: ratios, height: 72, spacing: 4)
        // Each run of four is 108 + 48 + 72 + 144 wide, with a gap after each.
        #expect(abs(large.length - (750 * 388 - 4)) < 0.001)
        #expect(abs(large.starts[2999] - (749 * 388 + 240)) < 0.001)
        for index in [0, 1, 1499, 2998, 2999] {
            #expect(large.index(at: large.centre(of: index)!) == index)
        }
        let middle = large.centre(of: 1500)!
        let window = large.indices(from: middle - 390, to: middle + 390)
        #expect(window.contains(1500))
        #expect(window.count < 20)
        #expect(window.allSatisfy { large.starts[$0] < middle + 390 && large.starts[$0] + large.widths[$0] > middle - 390 })
        #expect(large.starts[window.lowerBound - 1] + large.widths[window.lowerBound - 1] <= middle - 390)
        #expect(large.starts[window.upperBound] >= middle + 390)
    }
}
