import Foundation
import Testing
@testable import Takeup

struct CardReportTests {
    private func makeCard(_ files: [String: Int]) throws -> URL {
        let card = URL.testFolder.appending(path: "annas-card-\(UUID().uuidString)", directoryHint: .isDirectory)
        for (path, size) in files {
            let url = card.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: size).write(to: url)
        }
        return card
    }

    private func lines(_ card: URL, limits: CardReport.Limits = .init()) async -> [String] {
        await CardReport.make(of: card, limits: limits).text.split(separator: "\n").map(String.init)
    }

    @Test func saysWhatHappensToEachFile() async throws {
        let card = try makeCard([
            "DCIM/100GOPRO/GX010001.MP4": 3000,
            "DCIM/100GOPRO/GL010001.LRV": 200,
            "DCIM/100GOPRO/GL010009.LRV": 100,
            "DCIM/101_FUJI/DSCF0001.RAF": 4000,
            "DCIM/101_FUJI/DSCF0001.xmp": 10,
            "PRIVATE/M4ROOT/SUB/C0282S03.MP4": 500,
            "MISC/AUTPRINT.MRK": 7,
            "readme": 1,
            ".Trashes/secret.jpg": 9,
        ])
        defer { try? FileManager.default.removeItem(at: card) }
        let report = await lines(card)

        #expect(report.contains("  GX010001.MP4  3 kB  import"))
        #expect(report.contains("  GL010001.LRV  200 bytes  side file"))
        // Its clip isn't on the card.
        #expect(report.contains("  GL010009.LRV  100 bytes  leave"))
        #expect(report.contains("  DSCF0001.RAF  4 kB  import"))
        #expect(report.contains("  DSCF0001.xmp  10 bytes  side file"))
        #expect(report.contains("  C0282S03.MP4  500 bytes  leave"))
        #expect(report.contains("  AUTPRINT.MRK  7 bytes  leave"))
        #expect(report.contains("  readme  1 byte  leave"))
        #expect(report.contains("DCIM/101_FUJI/ (2 files, 4 kB)"))
        #expect(report.contains("8 files in 7 folders, 8 kB"))
        #expect(report.contains("  import (photos and videos): 2, 7 kB"))
        #expect(report.contains("  .LRV (side file): 1, 200 bytes"))
        #expect(report.contains("  no extension (leave): 1, 1 byte"))
        #expect(!report.joined().contains("secret"))
    }

    /// A folder that isn't a camera card is scanned from its top.
    @Test func agreesWithTheScannerAboutAPlainFolder() async throws {
        let card = try makeCard(["Holiday/IMG_1.JPG": 10])
        defer { try? FileManager.default.removeItem(at: card) }
        #expect(await lines(card).contains("  IMG_1.JPG  10 bytes  import"))
    }

    @Test func namesNothingOutsideTheCard() async throws {
        let card = try makeCard(["DCIM/100/A.JPG": 1])
        defer { try? FileManager.default.removeItem(at: card) }
        let text = await CardReport.make(of: card).text
        #expect(!text.contains(card.lastPathComponent))
        #expect(!text.contains(card.deletingLastPathComponent().lastPathComponent + "/"))
        #expect(!text.contains(NSUserName()))
        #expect(!text.contains("/Users"))
        #expect(!text.contains("/private"))
    }

    @Test func staysShortForABigCard() async throws {
        var files: [String: Int] = [:]
        for number in 1...200 { files["DCIM/100/IMG_\(1000 + number).JPG"] = 10 }
        files["DCIM/100/NOTES.TXT"] = 5
        for number in 1...20 { files["DCIM/\(200 + number)/A.JPG"] = 1 }
        let card = try makeCard(files)
        defer { try? FileManager.default.removeItem(at: card) }
        let report = await lines(card, limits: .init(filesPerFolder: 50, ofEachKind: 3, folders: 10))

        #expect(report.contains("  IMG_1003.JPG  10 bytes  import"))
        #expect(!report.contains("  IMG_1004.JPG  10 bytes  import"))
        #expect(report.contains("  … and 197 more .JPG to IMG_1200.JPG, 2 kB (import)"))
        #expect(report.contains("  NOTES.TXT  5 bytes  leave"))
        // The totals still cover everything.
        #expect(report.contains("  .JPG (import): 220, 2 kB"))
        #expect(report.last == "… and 13 more folders")
    }

    @Test func stopsAtTheFileLimitAndSaysSo() async throws {
        let card = try makeCard(["DCIM/A.JPG": 1, "DCIM/B.JPG": 1, "DCIM/C.JPG": 1])
        defer { try? FileManager.default.removeItem(at: card) }
        let report = await lines(card, limits: .init(files: 2))
        #expect(report.contains("2 files in 1 folder, 2 bytes"))
        #expect(report.contains("There are more files than that; the rest weren't looked at."))
    }
}
