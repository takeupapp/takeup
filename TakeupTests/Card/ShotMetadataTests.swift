// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import XCTest
@testable import Takeup

/// Cards of made-up photos, with the camera's date in each.
private struct PhotoCard {
    let root = URL.testFolder.appending(path: "photos-\(UUID().uuidString)", directoryHint: .isDirectory)
    var card: URL { root.appending(path: "CARD", directoryHint: .isDirectory) }
    /// What's remembered, as a launch finds it.
    var metadata: ShotMetadata { ShotMetadata(fileURL: root.appending(path: "metadata.json")) }

    /// Portrait. Padded to `size`, as some cameras' RAW files always are.
    static func photo(taken: String?, grey: CGFloat = 0.5, size: Int = 20_000) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 60, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: grey, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let exif = taken.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: $0]] as CFDictionary }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), exif)
        try #require(CGImageDestinationFinalize(destination))
        data.length = size
        return data as Data
    }

    @discardableResult
    func write(_ data: Data, _ name: String, modified: Date = Date(timeIntervalSince1970: 1_700_000_000)) throws -> URL {
        let url = card.appending(path: "DCIM/100MSDCF/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }

    func read(_ listing: CardScanner.Listing? = nil) async -> (shots: [MediaItem], fresh: Int) {
        let listing = listing ?? CardScanner.list(volume: card)
        let (read, fresh) = await CardScanner.items(listing.groups, base: listing.base, remembering: metadata, width: 4)
        return (read.map(\.item).sorted { $0.stem < $1.stem }, fresh)
    }
}

private func local(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return "\(parts.year!)-\(parts.month!)-\(parts.day!) \(parts.hour!):\(parts.minute!)"
}

struct ShotMetadataTests {
    @Test func whatCannotBeReadIsNotRemembered() async throws {
        let card = PhotoCard()
        try card.write(PhotoCard.photo(taken: "2026:11:01 12:00:00"), "DSC00001.JPG")
        let listing = CardScanner.list(volume: card.card)
        let pulled = card.root.appending(path: "PULLED")
        try FileManager.default.moveItem(at: card.card, to: pulled)
        #expect(await card.read(listing).fresh == 1)

        try FileManager.default.moveItem(at: pulled, to: card.card)
        let back = await card.read()
        #expect(back.fresh == 1)
        let shot = try #require(back.shots.first)
        #expect(shot.aspectRatio < 0.7)
        #expect(local(shot.captureDate) == "2026-11-1 12:0")
        #expect(await card.read().fresh == 0)
    }

    @Test func aPhotoThatCannotBeDecodedIsRemembered() async throws {
        let card = PhotoCard()
        let modified = Date(timeIntervalSince1970: 1_750_000_000)
        try card.write(Data(repeating: 7, count: 5000), "DSC00001.ARW", modified: modified)
        #expect(await card.read().fresh == 1)
        let again = await card.read()
        #expect(again.fresh == 0)
        #expect(again.shots.first?.captureDate == modified)
    }

    /// A camera numbering from 1 again after a format, whose files are all of one size.
    @Test func anotherShotOfTheSameNameAndSizeIsReadAfresh() async throws {
        let card = PhotoCard()
        try card.write(PhotoCard.photo(taken: "2026:06:10 10:00:00"), "DSC00001.ARW", modified: Date(timeIntervalSince1970: 1_781_000_000))
        #expect(local(try #require(await card.read().shots.first).captureDate) == "2026-6-10 10:0")
        try card.write(PhotoCard.photo(taken: "2026:12:01 09:00:00"), "DSC00001.ARW", modified: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(local(try #require(await card.read().shots.first).captureDate) == "2026-12-1 9:0")
        #expect(await card.read().fresh == 0)
    }

    /// As saved before the files' dates were kept, when a stand-in could be among them.
    @Test func whatEarlierVersionsRememberedIsReadAgain() async throws {
        let card = PhotoCard()
        try card.write(PhotoCard.photo(taken: "2026:11:01 12:00:00"), "DSC00001.JPG")
        // As listed, which can differ from the path it was written to by a symlink.
        let url = try #require(CardScanner.list(volume: card.card).groups.values.first?.first).url
        let old = ["\(url.path(percentEncoded: false))|20000": ["date": 0, "aspectRatio": 1.5]]
        try JSONEncoder().encode(old).write(to: card.root.appending(path: "metadata.json"))
        #expect(await card.read().fresh == 1)
    }

    private func shade(_ image: CGImage?) throws -> UInt8 {
        var pixel: [UInt8] = [0, 0, 0, 0]
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(try #require(image), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0]
    }

    @Test func thumbnailsAreSharedByCopiesButNotByOtherShots() async throws {
        let name = "DSC\(UInt32.random(in: 0...UInt32.max)).JPG"
        let june = PhotoCard(), december = PhotoCard(), staged = PhotoCard()
        let photo = try PhotoCard.photo(taken: "2026:06:10 10:00:00", grey: 0.1)
        try june.write(photo, name)
        try staged.write(photo, name, modified: .now)
        try december.write(PhotoCard.photo(taken: "2026:12:01 09:00:00", grey: 0.9), name)
        let thumbnails = Thumbnails()
        let original = try #require(await june.read().shots.first)
        #expect(try shade(await thumbnails.image(for: original, maxPixelSize: 800)) < 80)
        let other = try #require(await december.read().shots.first)
        #expect(try shade(await thumbnails.image(for: other, maxPixelSize: 800)) > 170)
        let copy = try #require(await staged.read().shots.first)
        #expect(thumbnails.cached(for: copy, maxPixelSize: 800) != nil)
    }
}

/// XCTest, whose tests run one at a time and never beside Swift Testing's, as the time zone is the
/// whole process's.
nonisolated final class TravellingTests: XCTestCase {
    @MainActor func testDatesStayTheCamerasInAnotherTimeZone() async throws {
        let before = NSTimeZone.default
        defer { NSTimeZone.default = before }
        let card = PhotoCard()
        try card.write(PhotoCard.photo(taken: "2026:10:31 23:30:00"), "DSC00001.JPG")
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var shots = await card.read().shots
        XCTAssertEqual(shots.map { local($0.captureDate) }, ["2026-10-31 23:30"])
        let thumbnails = Thumbnails()
        _ = await thumbnails.image(for: shots[0], maxPixelSize: 800)

        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let read = await card.read()
        shots = read.shots
        XCTAssertEqual(read.fresh, 0)
        XCTAssertEqual(shots.map { local($0.captureDate) }, ["2026-10-31 23:30"])
        XCTAssertNotNil(thumbnails.cached(for: shots[0], maxPixelSize: 800))

        try card.write(PhotoCard.photo(taken: "2026:10:31 23:40:00"), "DSC00002.JPG")
        shots = await card.read().shots
        XCTAssertEqual(shots.map { local($0.captureDate) }, ["2026-10-31 23:30", "2026-10-31 23:40"])
    }
}
