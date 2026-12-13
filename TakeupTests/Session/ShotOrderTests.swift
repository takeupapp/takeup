// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct ShotOrderTests {
    private func shot(_ stem: String, _ extensions: [String], kind: MediaKind = .photo, minute: Double, size: Int64 = 1) -> MediaItem {
        let files = extensions.map { CardFile(url: URL(filePath: "/card/\(stem).\($0)"), size: size) }
        return MediaItem(id: "/card/\(stem)", stem: stem, files: files, kind: kind,
                         captureDate: Date(timeIntervalSince1970: minute * 60), displayFile: files[0], aspectRatio: 1.5)
    }

    private func stems(_ order: ShotOrder, _ shots: [MediaItem]) -> [String] {
        order.sorted(shots).map(\.stem)
    }

    @Test func theDefaultIsNewestFirstWithTiesByName() {
        let shots = [shot("B", ["JPG"], minute: 1), shot("A", ["JPG"], minute: 1), shot("C", ["JPG"], minute: 2)]
        #expect(ShotOrder() == ShotOrder(key: .captureDate, ascending: false))
        #expect(stems(ShotOrder(), shots) == ["C", "B", "A"])
        #expect(stems(ShotOrder(key: .captureDate, ascending: true), shots) == ["A", "B", "C"])
    }

    @Test func namesSortAsFinderDoes() {
        let shots = [shot("IMG_10", ["JPG"], minute: 1), shot("IMG_2", ["JPG"], minute: 2), shot("img_3", ["JPG"], minute: 3)]
        #expect(stems(ShotOrder(key: .fileName, ascending: true), shots) == ["IMG_2", "img_3", "IMG_10"])
        #expect(stems(ShotOrder(key: .fileName, ascending: false), shots) == ["IMG_10", "img_3", "IMG_2"])
    }

    @Test func typesPutPhotosBeforeClipsThenGoByFormat() {
        let shots = [
            shot("CLIP", ["MP4"], kind: .video, minute: 1),
            shot("RAW", ["RAF"], minute: 2),
            shot("BOTH", ["HIF", "RAF"], minute: 3),
            shot("JPEG", ["JPG"], minute: 4),
            shot("BOTH2", ["HIF", "RAF"], minute: 0),
        ]
        #expect(stems(ShotOrder(key: .fileType, ascending: true), shots) == ["BOTH2", "BOTH", "JPEG", "RAW", "CLIP"])
        #expect(stems(ShotOrder(key: .fileType, ascending: false), shots) == ["CLIP", "RAW", "JPEG", "BOTH", "BOTH2"])
    }

    @Test func sizesBreakTiesByCaptureDateThenName() {
        let shots = [
            shot("BIG", ["RAF"], minute: 1, size: 900),
            shot("B", ["JPG"], minute: 5, size: 10),
            shot("A", ["JPG"], minute: 5, size: 10),
            shot("OLD", ["JPG"], minute: 0, size: 10),
        ]
        #expect(stems(ShotOrder(key: .fileSize, ascending: true), shots) == ["OLD", "A", "B", "BIG"])
    }

    @Test(arguments: ShotOrder.Key.allCases, [true, false])
    func itIsRememberedAsText(key: ShotOrder.Key, ascending: Bool) {
        let order = ShotOrder(key: key, ascending: ascending)
        #expect(ShotOrder(rawValue: order.rawValue) == order)
    }

    @Test func textThatIsNoOrderIsNotTakenForOne() {
        #expect(ShotOrder(rawValue: "nonsense") == nil)
    }
}
