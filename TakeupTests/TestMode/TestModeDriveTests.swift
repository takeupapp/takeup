// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import Foundation
import Testing
@testable import Takeup

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TestModeDriveTests {
    /// On a share mounted from the server `TestModeServerTests` describes, when `TAKEUP_TEST_MOUNT` says where.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKEUP_TEST_MOUNT"] != nil), arguments: [false, true])
    func `a mounted share is cleaned`(visibly: Bool) async throws {
        let bench = FolderBench()
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment["TAKEUP_TEST_MOUNT"]), directoryHint: .isDirectory)
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Photos"
        settings.importFolder = "Camera"
        var destination = Destination(smb: settings)
        destination.testsVisibly = visibly
        let ledgers = TestLedgers(folder: bench.root.appending(path: "Test Files", directoryHint: .isDirectory))
        let store = TestStore(MountedNAS(root: root, importFolder: "Camera"), for: destination, ledgers: ledgers)
        let cleaner = TestCleaner(ledgers: ledgers, target: { _ in NAS.Target(destination: destination, key: destination.key(testMode: true), store: store) }, keeps: { false })
        for n in 1...3 { try await store.send(try bench.file("\(n)", Bench.bytes(UInt8(n))), to: "Camera/2026/1\(n)/\(n).JPG") }
        let changed = root.appending(path: "\(store.area.root)/2026/11/1.JPG")
        try Bench.bytes(1, differingBetweenSamples: true).write(to: changed)
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(cleaner.reports.map(\.files) == [2])
        #expect(filesLeft(in: root.appending(path: store.area.own)) == ["1.JPG"])
        #expect(root.appending(path: "Camera/2026/Mine.JPG").fileExists)
        try FileManager.default.removeItem(at: root.appending(path: store.area.own))
    }

    // One with volume UUIDs and one without; `DriveTests` covers the rest.
    @Test(arguments: ["APFS", "MS-DOS FAT32"])
    func `a drive is cleaned, but not another in its place`(fileSystem: String) async throws {
        let bench = FolderBench()
        let drive = try await TestDrive(fileSystem), other = try await TestDrive(fileSystem)
        let photos = try drive.folder("Photos")
        try Bench.bytes(1).write(to: photos.appending(path: "Mine.JPG"))
        let destination = Destination(kind: .folder, folder: try FolderPlace(choosing: photos, card: nil, storage: asDrive))
        let ledgers = TestLedgers(folder: bench.root.appending(path: "Test Files", directoryHint: .isDirectory))
        let store = TestStore(FolderStore(drive: try #require(destination.folder)), for: destination, ledgers: ledgers)
        let cleaner = TestCleaner(ledgers: ledgers, target: { _ in NAS.Target(destination: destination, key: destination.key(testMode: true), store: store) }, keeps: { false })
        try await store.send(try bench.file("A", Bench.bytes(1)), to: "2026/A.JPG")
        try await store.send(try bench.file("B", Bench.bytes(2)), to: "2026/B.JPG")

        // A copy of it, to the last file, in its place.
        try await other.unplug()
        try await other.plugIn(at: other.mountPoint)
        try FileManager.default.copyItem(at: photos, to: other.mountPoint.appending(path: "Photos"))
        try await drive.unplug()
        try await other.unplug()
        try await other.plugIn(at: drive.mountPoint)
        let there = filesLeft(in: other.mountPoint).sorted()
        #expect(there.count { $0.hasSuffix(".JPG") } == 3)
        #expect(await cleaner.tidy { _ in true } != nil)
        #expect(filesLeft(in: other.mountPoint).sorted() == there)
        try await other.unplug()
        #expect(await cleaner.tidy { _ in true } != nil)

        try await drive.plugIn()
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(cleaner.reports.map(\.files) == [2])
        #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path(percentEncoded: false)).filter { !$0.hasPrefix("._") } == ["Mine.JPG"])
    }
}
#endif
