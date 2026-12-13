// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

@Suite(.serialized, .timeLimit(.minutes(2)))
struct TestCardsTests {
    private let root = URL.testFolder.appending(path: "Test Cards \(UUID().uuidString)", directoryHint: .isDirectory)

    private func shots(on card: URL) -> [MediaItem] { CardScanner.items(in: CardScanner.list(volume: card)) }

    @Test(arguments: TestCardContents.allCases.filter { $0 != .large })
    func everyFileBelongsToAShotAndNoTwoAreTheSame(contents: TestCardContents) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await contents.fill(root)
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path(percentEncoded: false))
            .map { root.appending(path: $0) }.filter { !$0.hasDirectoryPath && !$0.pathExtension.isEmpty }
        let listed = CardScanner.list(volume: root).groups.values.flatMap(\.self)
        #expect(listed.count == files.count)
        let hashes = try files.filter { !["xmp", "wav", "thm", "raf"].contains($0.pathExtension.lowercased()) }.map { try FileTransfer.hash(of: $0) }
        #expect(Set(hashes).count == hashes.count)
        let shots = shots(on: root)
        #expect(!shots.isEmpty)
        // A camera that dates frames only to the second gives a burst's frames the same date.
        if contents != .bursts { #expect(Set(shots.map(\.captureDate)).count == shots.count) }
        #expect(shots.allSatisfy { $0.captureDate < .now && $0.captureDate > .now.addingTimeInterval(-30 * 86400) })
    }

    @Test func theMixHasEveryKindOfShot() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await TestCardContents.mixed.fill(root)
        let groups = CardScanner.list(volume: root).groups.values.map { Set($0.map(\.ext)) }
        #expect(groups.contains(["jpg"]))
        #expect(groups.contains(["raf", "jpg"]))
        #expect(groups.contains(["mov", "lrv", "thm"]))
        #expect(groups.contains(["raf", "jpg", "xmp"]))
        #expect(groups.contains(["jpg", "wav"]))
        let names = CardScanner.list(volume: root).groups.keys.map { URL(filePath: $0).lastPathComponent }
        #expect(Set(names).count < names.count)
    }

    @Test func theBurstsCardHasEachSortOfRun() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await TestCardContents.bursts.fill(root)
        // A stall doesn't split the long one, and shots taken one at a time aren't one.
        #expect(Bursts.group(shots(on: root)).map(\.count) == [6, 10, 40, 6])
    }

    @Test func nothingOnACardIsReplaced() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = root.appending(path: "DCIM/100TAKUP/TST_0001.JPG")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)
        await #expect(throws: (any Error).self) { try await TestCardContents.repeated.fill(root) }
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
    }

    @Test func aCardIsMadePulledOutPutInAndDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mounts = root.appending(path: "Mounts", directoryHint: .isDirectory)
        let cards = TestCards(folder: root.appending(path: "Cards"), mounts: mounts)
        var opened: [URL] = []
        cards.open = { opened.append($0) }
        await cards.make(.repeated)
        #expect(cards.problem == nil)
        let card = try #require(cards.cards.first?.url)
        #expect(cards.cards.map(\.contents) == [.repeated])
        #expect(card.lastPathComponent == "SANDCARDDUP")
        #expect(opened.map(\.lastPathComponent) == ["SANDCARDDUP"])
        #expect(shots(on: card).count == 12)

        // With a file open, as while it's being copied.
        let open = try FileHandle(forReadingFrom: card.appending(path: "DCIM/100TAKUP/TST_0001.JPG"))
        await cards.pull(.repeated)
        try? open.close()
        #expect(cards.problem == nil)
        #expect(cards.cards == [.init(contents: .repeated, url: nil)])
        #expect(!card.appending(path: "DCIM").fileExists)

        await cards.insert(.repeated)
        #expect(cards.cards.first?.url != nil)
        #expect(shots(on: card).count == 12)

        try FileManager.default.removeItem(at: card.appending(path: "DCIM/101TAKUP"))
        await cards.make(.repeated)
        #expect(shots(on: card).count == 12)

        await cards.deleteAll()
        #expect(cards.problem == nil)
        #expect(cards.cards.isEmpty)
        #expect(!card.appending(path: "DCIM").fileExists)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Cards").path(percentEncoded: false)).isEmpty)
    }

    #if os(macOS)
    @Test func aDiskImageOrFolderIsNoSpareCard() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "SANDCARD9", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(folder) }
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(URL(filePath: "/")) }

        let cards = TestCards(folder: root.appending(path: "Cards"), mounts: root.appending(path: "Mounts", directoryHint: .isDirectory))
        await cards.make(.repeated)
        let card = try #require(cards.cards.first?.url)
        // Even once it's empty.
        try FileManager.default.removeItem(at: card.appending(path: "DCIM"))
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(card) }
        await cards.deleteAll()
    }

    private static let rules = SpareCard.Rules(prefix: "TKFORMAT", allowsDiskImages: true)

    /// Not named as a test card, as it's mounted in `/Volumes` once it's erased.
    private func spareDrive(_ fileSystem: String = "ExFAT") async throws -> TestDrive {
        let drive = try await TestDrive(fileSystem, name: "TKFORMAT", size: "1200m")
        try Data("old".utf8).write(to: drive.folder("DCIM/100CANON").appending(path: "IMG_0001.JPG"))
        try Data("older".utf8).write(to: drive.mountPoint.appending(path: "notes.txt"))
        return drive
    }

    @Test(arguments: ["ExFAT", "MS-DOS FAT32"])
    func aRealCardIsErasedAndFilled(fileSystem: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = try await spareDrive(fileSystem)
        let card = try SpareCard(drive.mountPoint, rules: Self.rules)
        let type = FileSystem(at: drive.mountPoint)?.type
        let holding = await card.contents()
        #expect(holding.files == 2)
        #expect(holding.bytes == 8)
        let cards = TestCards(folder: root.appending(path: "Cards"), mounts: root)
        var opened: [URL] = []
        cards.open = { opened.append($0) }
        await cards.format(card, with: .repeated)
        #expect(cards.problem == nil)
        let now = try #require(opened.first)
        #expect(FileSystem(at: now)?.source == card.device)
        #expect(FileSystem(at: now)?.type == type)
        #expect(try SpareCard(now, rules: Self.rules).name == "TKFORMAT")
        #expect(!now.appending(path: "notes.txt").fileExists)
        #expect(!now.appending(path: "DCIM/100CANON").fileExists)
        #expect(shots(on: now).count == 12)
    }

    @Test func aCardInUseOrSwappedIsNotErased() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = try await spareDrive()
        let card = try SpareCard(drive.mountPoint, rules: Self.rules)
        let cards = TestCards(folder: root.appending(path: "Cards"), mounts: root)
        cards.letGo = { _ in false }
        await cards.format(card, with: .repeated)
        #expect(cards.problem == SpareCard.Refusal.inUse.errorDescription)
        #expect(await card.contents().files == 2)

        cards.letGo = { _ in true }
        try await drive.unplug()
        let other = try await spareDrive()
        try await other.unplug()
        try await other.plugIn(at: drive.mountPoint)
        await cards.format(card, with: .repeated)
        #expect(cards.problem == SpareCard.Refusal.changed.errorDescription)
        #expect(try await SpareCard(other.mountPoint, rules: Self.rules).contents().files == 2)

        try await other.unplug()
        try await other.plugIn(readOnly: true)
        let locked = try SpareCard(other.mountPoint, rules: Self.rules)
        #expect(locked.isLocked)
        await cards.format(locked, with: .repeated)
        #expect(cards.problem == SpareCard.Refusal.locked.errorDescription)
        #expect(await locked.contents().files == 2)
    }

    @Test func onlyARemovableCardOfTheRightNameAndFormatCanBeErased() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = try await spareDrive()
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(drive.mountPoint) }
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(drive.mountPoint, rules: .init(prefix: "TKFORMAT")) }
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(drive.mountPoint, rules: .init(prefix: "SANDCARD", allowsDiskImages: true)) }
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(drive.folder("DCIM"), rules: Self.rules) }
        let mac = try await TestDrive("HFS+", name: "TKFORMAT", size: "1200m")
        #expect(throws: SpareCard.Refusal.self) { try SpareCard(mac.mountPoint, rules: Self.rules) }
    }
    #endif
}
