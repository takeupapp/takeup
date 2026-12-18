// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Hidden copies cut off when a share or drive went partway, removed once it's back. A folder stands in
/// for the share, and moving the one being written to away stands in for the share going.
struct LeftoverTests {
    let bench = FolderBench()

    /// Two chunks, so the folder can go between them.
    private func clip() throws -> URL {
        try bench.file("clip-\(UUID().uuidString).MOV", .counting(5_000_000))
    }

    /// Uploads `file` to `folder`/`name` in `root`, taking the folder away after the first chunk, and
    /// returns the hidden copy left behind, which comes back with the folder.
    private func cutOff(_ store: some NASStore, root: URL, folder: String, file: URL) async throws -> URL {
        let there = root.appending(path: folder, directoryHint: .isDirectory)
        let away = root.appending(path: "away-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        let moved = Mutex(false)
        await #expect(throws: (any Error).self) {
            try await store.upload(file, to: "\(folder)/clip.MOV", hash: try FileTransfer.hash(of: file)) { _ in
                moved.withLock { moved in
                    guard !moved else { return }
                    moved = (try? FileManager.default.moveItem(at: there, to: away)) != nil
                }
            }
        }
        #expect(moved.withLock { $0 })
        try FileManager.default.moveItem(at: away, to: there)
        let partial = try #require(FileTransfer.leftovers.all.first { $0.path().hasPrefix(there.path()) })
        #expect(partial.lastPathComponent.hasPrefix(".clip.MOV."))
        #expect(partial.fileExists)
        return partial
    }

    private func isRemembered(_ url: URL) -> Bool { FileTransfer.leftovers.all.contains(url) }

    @Test func aCopyCutOffOnAShareIsRemovedOnceTheShareIsBack() async throws {
        let root = try bench.folder("Share")
        let nas = MountedNAS(root: root)
        let partial = try await cutOff(nas, root: root, folder: "Camera/2026", file: try clip())
        // As a share without extended attributes keeps them.
        let appleDouble = partial.deletingLastPathComponent().appending(path: "._\(partial.lastPathComponent)")
        try Data("attributes".utf8).write(to: appleDouble)
        // Someone else's that looks like one, which was never this app's.
        let lookalike = partial.deletingLastPathComponent().appending(path: ".clip.MOV.\(UUID().uuidString).part")
        try Data("theirs".utf8).write(to: lookalike)

        try await nas.send(try clip(), to: "Camera/2026/next.MOV")
        try await until("The hidden copy was removed and forgotten") { !partial.fileExists && !appleDouble.fileExists && !isRemembered(partial) }
        #expect(lookalike.fileExists)
        #expect(root.appending(path: "Camera/2026/next.MOV").fileExists)
    }

    @Test func aCopyCutOffInAFolderIsRemovedOnceTheFolderIsBack() async throws {
        let place = try bench.place()
        let store = FolderStore(place: place)
        let root = try store.open()
        let partial = try await cutOff(store, root: root, folder: "2026", file: try clip())

        try await store.send(try clip(), to: "2026/next.MOV")
        // It's forgotten just after it's removed.
        try await until("The hidden copy was removed and forgotten") { !partial.fileExists && !isRemembered(partial) }
    }

    @Test func onlyThoseInTheShareThatIsBackAreRemoved() async throws {
        let here = try bench.folder("Here"), elsewhere = try bench.folder("Elsewhere")
        let mine = here.appending(path: ".a.MOV.\(UUID().uuidString).part")
        let other = elsewhere.appending(path: ".a.MOV.\(UUID().uuidString).part")
        for url in [mine, other] {
            try Data().write(to: url)
            FileTransfer.leftovers.add(url)
        }
        await FileTransfer.removeLeftovers(under: here)
        #expect(!mine.fileExists && !isRemembered(mine))
        #expect(other.fileExists && isRemembered(other))
        await FileTransfer.removeLeftovers(under: elsewhere)
        #expect(!other.fileExists && !isRemembered(other))
    }

    @Test func aShareStillAwayKeepsItsCopiesRemembered() async throws {
        let root = try bench.folder("Away")
        let partial = root.appending(path: "Camera/.a.MOV.\(UUID().uuidString).part")
        FileTransfer.leftovers.add(partial)
        await FileTransfer.removeLeftovers(under: root)
        #expect(isRemembered(partial))
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        await FileTransfer.removeLeftovers(under: root)
        #expect(!isRemembered(partial))
    }

    @Test func whatIsThereInsteadOfAPlainFileIsLeftAlone() async throws {
        let root = try bench.folder("Links")
        let target = try bench.file("target.MOV", Data("keep".utf8))
        let link = root.appending(path: ".a.MOV.\(UUID().uuidString).part")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let folder = root.appending(path: ".b.MOV.\(UUID().uuidString).part", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        FileTransfer.leftovers.add(link)
        FileTransfer.leftovers.add(folder)

        await FileTransfer.removeLeftovers(under: root)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))) != nil)
        #expect(target.fileExists)
        #expect(folder.fileExists)
        #expect(!isRemembered(link) && !isRemembered(folder))
    }

    @Test func aCopyThatCantBeRemovedNeverFailsAnUpload() async throws {
        let root = try bench.folder("Locked")
        let locked = try bench.folder("Locked/Old")
        let partial = locked.appending(path: ".a.MOV.\(UUID().uuidString).part")
        try Data().write(to: partial)
        FileTransfer.leftovers.add(partial)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false)) }

        let nas = MountedNAS(root: root)
        try await nas.send(try clip(), to: "New/clip.MOV")
        #expect(root.appending(path: "New/clip.MOV").fileExists)
        await FileTransfer.removeLeftovers(under: root)
        #expect(partial.fileExists && isRemembered(partial))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false))
        await FileTransfer.removeLeftovers(under: root)
        #expect(!partial.fileExists && !isRemembered(partial))
    }

    @Test func aFinishedCopyIsNeverRemembered() async throws {
        let root = try bench.folder("Finished")
        try await MountedNAS(root: root).send(try clip(), to: "clip.MOV")
        #expect(!FileTransfer.leftovers.all.contains { $0.path().hasPrefix(root.path()) })
        #expect(filesLeft(in: root) == ["clip.MOV"])
    }
}
