// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Takeup

/// A reject is remembered for its own shot only: a camera uses a name again, and some of its files
/// are always one size.
@MainActor
struct RejectMemoryTests {
    let root = URL.testFolder.appending(path: "rejects-\(UUID().uuidString)", directoryHint: .isDirectory)
    var memoryFile: URL { root.appending(path: "rejects.json") }

    /// A photo the camera dated `taken`, padded to one size as uncompressed RAW files are.
    private static func photo(taken: String, grey: CGFloat) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: grey, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let exif = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]] as CFDictionary
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), exif)
        try #require(CGImageDestinationFinalize(destination))
        data.length = 20_000
        return data as Data
    }

    @discardableResult
    private func write(_ data: Data, to path: String, on card: String = "CARD", modified: Date = Date(timeIntervalSince1970: 1_700_000_000)) throws -> URL {
        let url = root.appending(path: "\(card)/\(path)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }

    /// The card as a launch finds it, with what was remembered read from disk.
    private func opened(_ card: String = "CARD") async -> CardSession {
        let session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: memoryFile))
        await session.open(root.appending(path: card, directoryHint: .isDirectory))
        return session
    }

    @Test func aRejectIsStillOneWhenItsCardIsOpenedAgain() async throws {
        try write(Self.photo(taken: "2026:11:20 10:00:00", grey: 0.3), to: "DCIM/100MSDCF/DSC00001.JPG")
        let session = await opened()
        session.rejects.set(session.items, rejected: true)

        // Read on another day, in another time zone: the file's date is what the device makes of it.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_003_600)],
                                              ofItemAtPath: root.appending(path: "CARD/DCIM/100MSDCF/DSC00001.JPG").path(percentEncoded: false))
        let again = await opened()
        #expect(again.allShots(in: .rejected).map(\.stem) == ["DSC00001"])
    }

    /// Reformatted in the camera, which numbers from 1 again.
    @Test func aNewShotWithARejectsNameAndSizeIsAKeeper() async throws {
        try write(Self.photo(taken: "2026:11:20 10:00:00", grey: 0.3), to: "DCIM/100MSDCF/DSC00001.JPG")
        let session = await opened()
        session.rejects.set(session.items, rejected: true)
        #expect(session.allShots(in: .rejected).count == 1)

        let reshot = try Self.photo(taken: "2026:12:02 16:30:00", grey: 0.7)
        try write(reshot, to: "DCIM/100MSDCF/DSC00001.JPG", modified: Date(timeIntervalSince1970: 1_701_000_000))
        let again = await opened()
        #expect(again.items.map(\.totalSize) == session.items.map(\.totalSize))
        #expect(again.allShots(in: .rejected).isEmpty)
        #expect(again.allShots(in: .selected).map(\.stem) == ["DSC00001"])

        // And on another card, from a second body.
        try write(reshot, to: "DCIM/100MSDCF/DSC00001.JPG", on: "OTHER", modified: Date(timeIntervalSince1970: 1_701_000_000))
        #expect(await opened("OTHER").allShots(in: .rejected).isEmpty)
    }

    /// A clip, or a RAW this device can't read, has only its file's date.
    @Test func shotsWithNoDateInsideAreToldApartByTheirFilesDate() async throws {
        try write(Data(count: 5000), to: "DCIM/100MSDCF/C0001.MP4")
        let session = await opened()
        session.rejects.set(session.items, rejected: true)
        #expect(await opened().allShots(in: .rejected).count == 1)

        try write(Data(count: 5000), to: "DCIM/100MSDCF/C0001.MP4", modified: Date(timeIntervalSince1970: 1_701_000_000))
        #expect(await opened().allShots(in: .rejected).isEmpty)
    }

    /// Two folders of one card, each numbered from 1.
    @Test func shotsOfOneNameSizeAndDateInTwoFoldersAreToldApart() async throws {
        for folder in ["100MSDCF", "101MSDCF"] { try write(Data(count: 5000), to: "DCIM/\(folder)/DSC00001.ARW") }
        let session = await opened()
        session.rejects.set(session.items.filter { $0.id.contains("100MSDCF") }, rejected: true)
        let again = await opened()
        #expect(again.allShots(in: .rejected).map(\.id) == session.items.filter { $0.id.contains("100MSDCF") }.map(\.id))
        #expect(again.allShots(in: .selected).count == 1)
    }

    /// Remembered by name and size alone, as before the folder and date were part of it: it could be
    /// another shot's, so the shot comes back as a keeper rather than being set aside unseen.
    @Test func aRejectRememberedByNameAndSizeAloneIsForgotten() async throws {
        try write(Data(count: 5000), to: "DCIM/100MSDCF/DSC00001.ARW")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONFile.write(Set(["DSC00001|5000"]), to: memoryFile)

        #expect(RejectMemory(fileURL: memoryFile).keys.isEmpty)
        let session = await opened()
        #expect(session.allShots(in: .rejected).isEmpty)
        #expect(session.allShots(in: .selected).count == 1)
    }

    @Test func whatWasSaidAboutPhotosByNameAndSizeAloneIsForgotten() async throws {
        try write(Data(count: 5000), to: "DCIM/100MSDCF/DSC00001.ARW")
        let file = root.appending(path: "photos-picks.json")
        let shot = try #require(await opened().items.first)
        try JSONFile.write(["DSC00001|5000": true, shot.memoryKey: true], to: file)

        let picks = PhotosPicks(fileURL: file)
        #expect(picks.decisions == [shot.memoryKey: true])
        #expect(picks.decision(for: shot) == true)
    }

    @Test func forgettingTakesOnlyTheShotsNamed() async throws {
        for n in 1...2 { try write(Data(count: 5000 + n), to: "DCIM/100MSDCF/DSC0000\(n).ARW") }
        let session = await opened()
        session.rejects.set(session.items, rejected: true)
        session.rejects.forget([session.items[0].memoryKey, "2|NEVER|SEEN"])
        #expect(RejectMemory(fileURL: memoryFile).keys == [session.items[1].memoryKey])
    }
}
