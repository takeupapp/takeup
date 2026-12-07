import Foundation
import Testing
@testable import Takeup

struct CardScannerTests {
    private func makeCard(_ files: [String: Int]) throws -> URL {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        for (path, size) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: size).write(to: url)
        }
        return root
    }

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
