// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct CardScannerTests {
    @Test func groupsRawWithPreviewAndPrefersPreviewForDisplay() throws {
        let card = try makeCard([
            "DCIM/100_FUJI/DSCF0001.RAF": 40,
            "DCIM/100_FUJI/DSCF0001.HIF": 20,
            "DCIM/100_FUJI/DSCF0002.JPG": 10,
            "DCIM/100_FUJI/DSCF0002.xmp": 5,
            "PRIVATE/M4ROOT/CLIP/C0001.MP4": 99,
        ])
        let items = CardScanner.items(in: CardScanner.list(volume: card))

        #expect(items.count == 3)
        let pair = try #require(items.first { $0.stem == "DSCF0001" })
        #expect(pair.files.map(\.ext) == ["hif", "raf"])
        #expect(pair.displayFile.ext == "hif")
        #expect(pair.label == "HIF + RAF")
        #expect(pair.totalSize == 60)
        #expect(items.first { $0.stem == "C0001" }?.kind == .video)
    }

    @Test func leavesOutSonyThumbnailsAndProxies() throws {
        let card = try makeCard([
            "PRIVATE/M4ROOT/CLIP/C0282.MP4": 99,
            "PRIVATE/M4ROOT/THMBNL/C0282T01.JPG": 9,
            "PRIVATE/M4ROOT/SUB/C0282S03.MP4": 19,
        ])
        #expect(CardScanner.items(in: CardScanner.list(volume: card)).map(\.stem) == ["C0282"])
    }

    /// What an import leaves, and erasing does too, is counted for the user to be told of.
    @Test func countsTheFilesThatAreNoShots() throws {
        let card = try makeCard([
            "DCIM/100MSDCF/DSC00001.ARW": 40,
            "DCIM/100MSDCF/DSC00001.xmp": 5,
            // An edit and a proxy whose shots aren't on the card.
            "DCIM/100MSDCF/DSC00009.xmp": 5,
            "DCIM/100GOPRO/GL010001.LRV": 19,
            "DCIM/100_FUJI/DSCF0001.CTG": 1,
            "PRIVATE/M4ROOT/CLIP/C0282.MP4": 99,
            "PRIVATE/M4ROOT/CLIP/C0282M01.XML": 2,
            "PRIVATE/M4ROOT/THMBNL/C0282T01.JPG": 9,
            "PRIVATE/M4ROOT/SUB/C0282S03.MP4": 19,
            "PRIVATE/M4ROOT/MEDIAPRO.XML": 2,
            "AVF_INFO/AVIN0001.BNP": 3,
            "FIRMWARE.DAT": 7,
            "NOTES": 1,
            ".Spotlight-V100/store.db": 1,
            "DCIM/.DS_Store": 1,
        ])
        let listing = CardScanner.list(volume: card)
        #expect(CardScanner.items(in: listing).map(\.stem).sorted() == ["C0282", "DSC00001"])
        #expect(listing.others.count == 10)
        #expect(listing.others.kinds == ["XMP": 1, "LRV": 1, "CTG": 1, "XML": 2, "JPG": 1, "MP4": 1, "BNP": 1, "DAT": 1, "": 1])
        #expect(!listing.others.isCapped)
    }

    /// A folder opened in place of a card is walked once, for its shots and the rest alike.
    @Test func countsTheOtherFilesOfAFolderWithoutDCIM() throws {
        let card = try makeCard(["Shoot/A.JPG": 10, "Shoot/Notes.txt": 1, "Readme.pdf": 1])
        let listing = CardScanner.list(volume: card)
        #expect(listing.groups.count == 1)
        #expect(listing.others.kinds == ["TXT": 1, "PDF": 1])
    }

    @Test func otherFilesAreSaidInFewWords() {
        var one = OtherFiles()
        one.note(URL(filePath: "/CARD/DCIM/100_FUJI/DSCF0001.CTG"))
        #expect(one.staying == "1 other file stays on the card")
        #expect(one.left == "1 other file is still on it")
        #expect(one.counted == "1 other file")
        #expect(one.explanation == "Takeup doesn't import it: CTG")

        var many = one
        for name in ["A.XML", "B.XML", "C.XML", "D.BIN", "E.BIN", "F.DAT", "G.BNP", "NOTES"] { many.note(URL(filePath: "/CARD/\(name)")) }
        #expect(many.staying == "9 other files stay on the card")
        #expect(many.left == "9 other files are still on it")
        #expect(many.explanation == "Takeup doesn't import them: XML, BIN, BNP, and others")

        var unnamed = OtherFiles()
        unnamed.note(URL(filePath: "/CARD/NOTES"))
        #expect(unnamed.explanation == "Takeup doesn't import it")

        var capped = OtherFiles()
        for n in 0...OtherFiles.limit { capped.note(URL(filePath: "/DRIVE/\(n).txt")) }
        #expect(capped.isCapped)
        #expect(capped.staying == "Over 10,000 other files stay on the card")
        #expect(capped.counted == "over 10,000 other files")
    }

    @Test func keepsGoProProxiesAndThumbnailsWithTheirClip() throws {
        let card = try makeCard([
            "DCIM/100GOPRO/GX010001.MP4": 99,
            "DCIM/100GOPRO/GL010001.LRV": 19,
            "DCIM/100GOPRO/GX010001.THM": 9,
            "DCIM/100GOPRO/GH010002.MP4": 98,
            "DCIM/100GOPRO/GL010002.LRV": 18,
            "DCIM/100GOPRO/GH010002.THM": 8,
            "DCIM/100GOPRO/GOPR0003.MP4": 97,
            "DCIM/100GOPRO/GOPR0003.LRV": 17,
        ])
        let items = CardScanner.items(in: CardScanner.list(volume: card))

        #expect(items.map(\.stem).sorted() == ["GH010002", "GOPR0003", "GX010001"])
        let hevc = try #require(items.first { $0.stem == "GX010001" })
        #expect(hevc.files.map(\.url.lastPathComponent) == ["GX010001.MP4", "GL010001.LRV", "GX010001.THM"])
        #expect(hevc.displayFile.ext == "mp4")
        #expect(hevc.kind == .video)
        #expect(items.first { $0.stem == "GH010002" }?.files.map(\.ext).sorted() == ["lrv", "mp4", "thm"])
        #expect(items.first { $0.stem == "GOPR0003" }?.totalSize == 114)
    }

    @Test func keepsDJIProxiesWithTheirClip() throws {
        let card = try makeCard([
            "DCIM/100MEDIA/DJI_0001.MP4": 99,
            "DCIM/100MEDIA/DJI_0001.LRF": 19,
        ])
        let items = CardScanner.items(in: CardScanner.list(volume: card))

        #expect(items.count == 1)
        #expect(items.first?.files.map(\.ext) == ["mp4", "lrf"])
        #expect(items.first?.displayFile.ext == "mp4")
    }

    @Test func leavesOutExtrasWithoutTheirClip() throws {
        let card = try makeCard([
            "DCIM/100GOPRO/GL010001.LRV": 19,
            "DCIM/100GOPRO/GX010001.THM": 9,
            "DCIM/100MEDIA/DJI_0001.LRF": 19,
            "DCIM/100MEDIA/DJI_0002.JPG": 10,
        ])
        #expect(CardScanner.items(in: CardScanner.list(volume: card)).map(\.stem) == ["DJI_0002"])
    }

    @Test func secondReadUsesWhatWasRemembered() async throws {
        let card = try makeCard([
            "DCIM/100_FUJI/DSCF0001.HIF": 20,
            "DCIM/100_FUJI/DSCF0002.JPG": 10,
        ])
        let metadata = ShotMetadata(fileURL: URL.testFolder.appending(path: "metadata-\(UUID().uuidString).json"))
        let listing = CardScanner.list(volume: card)
        let first = await CardScanner.items(listing.groups, base: listing.base, remembering: metadata, width: 4)
        let second = await CardScanner.items(listing.groups, base: listing.base, remembering: metadata, width: 4)
        #expect(first.fresh == 2)
        #expect(second.fresh == 0)
        #expect(Set(second.read.map(\.item.id)) == Set(first.read.map(\.item.id)))
    }

    @Test func sameNameInDifferentFoldersStaysSeparate() throws {
        let card = try makeCard([
            "DCIM/100_FUJI/DSCF0001.HIF": 20,
            "DCIM/101_FUJI/DSCF0001.HIF": 21,
        ])
        #expect(CardScanner.items(in: CardScanner.list(volume: card)).count == 2)
    }

    @Test func matchKeyIgnoresExtensionAndCase() {
        let camera = CardFile(url: URL(filePath: "/card/DCIM/DSCF0318.HIF"), size: 17_160_704)
        #expect(camera.matchKey == MatchKey.make(stem: "dscf0318", size: 17_160_704))
        #expect(camera.matchKey != MatchKey.make(stem: "DSCF0318", size: 17_160_705))
    }
}
