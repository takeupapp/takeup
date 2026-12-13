// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct JustifiedLayoutTests {
    private func item(_ id: String, aspect: Double) -> MediaItem {
        let file = CardFile(url: URL(filePath: "/card/\(id).HIF"), size: 1)
        return MediaItem(id: id, stem: id, files: [file], kind: .photo, captureDate: .now, displayFile: file, aspectRatio: aspect)
    }

    @Test func fullRowsFillTheWidthExactly() throws {
        let items = (0..<7).map { item("p\($0)", aspect: $0 == 2 ? 2.0 / 3 : 1.5) }
        let layout = JustifiedLayout(items: items, width: 1000, rowHeight: 200, spacing: 10)

        let first = try #require(layout.rows.first)
        let right = try #require(first.frames.last).maxX
        #expect(abs(right - 1000) < 0.001)
        #expect(first.frames.allSatisfy { $0.height == first.frames[0].height })
    }

    @Test func squaresFillThePhonesWidthWhateverTheShotsShape() throws {
        let items = (0..<7).map { item("p\($0)", aspect: $0 == 2 ? 2.0 / 3 : 1.5) }
        // A 369 pt wide grid fits three 120 pt squares with 6 pt between them, 119 pt each.
        let layout = JustifiedLayout(squares: items, width: 369, side: 120, spacing: 6)

        #expect(layout.rows.map(\.items.count) == [3, 3, 1])
        let tall = try #require(layout.frame(of: "p2"))
        #expect(tall.width == 119 && tall.height == 119)
        #expect(abs(tall.maxX - 369) < 0.001)
        #expect(layout.frame(of: "p6")?.origin == CGPoint(x: 0, y: 250))
        #expect(layout.height == 369)
    }

    @Test func squaresGrowInNumberOnALandscapePhone() {
        let layout = JustifiedLayout(squares: (0..<20).map { item("p\($0)", aspect: 1.5) }, width: 800, side: 120, spacing: 6)
        #expect(layout.rows.first?.items.count == 6)
    }

    @Test func portraitShotsKeepTheirShape() throws {
        let layout = JustifiedLayout(items: [item("tall", aspect: 2.0 / 3), item("wide", aspect: 1.5)], width: 2000, rowHeight: 200, spacing: 10)
        let tall = try #require(layout.frame(of: "tall"))
        #expect(abs(tall.width / tall.height - 2.0 / 3) < 0.001)
    }

    @Test func breaksWhereTheRowStaysNearestTheTargetHeight() throws {
        // Three 300 pt shots stretch to 222 pt to fill 1000 pt; with a fourth they'd shrink to 167 pt.
        let items = (0..<4).map { item("p\($0)", aspect: 1.5) } + [item("tall", aspect: 2.0 / 3)]
        let layout = JustifiedLayout(items: items, width: 1000, rowHeight: 200, spacing: 0)
        let first = try #require(layout.rows.first)
        #expect(first.items.map(\.id) == ["p0", "p1", "p2"])
        #expect(abs(first.frames[0].height - 1000.0 / 4.5) < 0.001)
    }

    @Test func lastPartialRowIsNotStretched() throws {
        // Three 300 pt shots fill a 1000 pt row; the other two are left over.
        let items = (0..<5).map { item("p\($0)", aspect: 1.5) }
        let layout = JustifiedLayout(items: items, width: 1000, rowHeight: 200, spacing: 10)
        #expect(layout.rows.count == 2)
        let last = try #require(layout.rows.last)
        #expect(last.frames[0].height == 200)
        #expect(try #require(last.frames.last).maxX < 1000)
    }

    @Test func nearestPicksTheClosestCentreInTheNextRow() throws {
        // Two identical rows of four: p0–p3 above p4–p7.
        let items = (0..<8).map { item("p\($0)", aspect: 1.5) }
        let layout = JustifiedLayout(items: items, width: 1230, rowHeight: 200, spacing: 10)
        let x = try #require(layout.frame(of: "p2")).midX
        #expect(layout.nearest(toX: x, inRow: 1)?.id == "p6")
    }
}
