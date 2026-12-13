// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct FileTransferTests {
    nonisolated private final class Autoreleased: NSObject {}

    /// Autoreleases an object at each check-in, and counts how many from earlier ones are still
    /// held. What was read with them is held just as long. The process's memory would say it more
    /// directly, but other tests use it too.
    nonisolated private final class Pool {
        private var objects: [() -> Autoreleased?] = []
        private(set) var mostHeld = 0

        func checkIn() {
            mostHeld = max(mostHeld, objects.count { $0() != nil })
            let object = Autoreleased()
            objects.append { [weak object] in object }
            _ = Unmanaged.passRetained(object).autorelease()
        }

        var checkIns: Int { objects.count }
    }

    /// A clip of several GB was held twice over while it was copied, which iPadOS ends an app for.
    @Test func aFileBeingCopiedOrHashedIsNotHeldInMemory() throws {
        let folder = URL.testFolder.appending(path: "transfer-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "A.MOV")
        try Data(repeating: 7, count: 18_000_000).write(to: source)

        let copying = Pool()
        let hash = try FileTransfer.copyVerified(source, to: folder.appending(path: "B.MOV"), checkIn: copying.checkIn)
        #expect(copying.checkIns > 8)
        #expect(copying.mostHeld == 0)

        let hashing = Pool()
        #expect(try FileTransfer.hash(of: source, checkIn: hashing.checkIn) == hash)
        #expect(hashing.checkIns > 4)
        #expect(hashing.mostHeld == 0)
    }

    /// What watches a destination, and the NAS fingerprints, go by when a file arrived.
    @Test func onlyACopyAskedToKeepsItsDate() async throws {
        let base = URL.testFolder.appending(path: "dates-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let card = base.appending(path: "CARD", directoryHint: .isDirectory)
        let source = card.appending(path: "DCIM/A.MOV")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: source)
        let filmed = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: filmed], ofItemAtPath: source.path(percentEncoded: false))

        let sent = base.appending(path: "sent.MOV"), kept = base.appending(path: "kept.MOV"), taken = base.appending(path: "taken.MOV")
        try FileTransfer.copyVerified(source, to: sent)
        #expect(try CardCopies.modificationDate(of: sent) != filmed)
        try FileTransfer.copyVerified(source, to: kept, keepsDate: true)
        #expect(try CardCopies.modificationDate(of: kept) == filmed)

        let copies = CardCopies(card: card, key: "card", root: base.appending(path: "Copied Ahead", directoryHint: .isDirectory))
        let file = CardFile(url: source, size: 1000)
        try await CopyAhead.copy(file, into: copies, stopping: Flag())
        #expect(copies.take(file, to: taken) != nil)
        #expect(try CardCopies.modificationDate(of: taken) == filmed)
    }

    /// What the iPad sends to the NAS: hashed as it's read, so its hash is known without reading it first.
    @Test func chunksReadForSendingAreHashedAsTheyGo() async throws {
        let folder = URL.testFolder.appending(path: "chunks-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "A.MOV")
        let contents = Data.counting(9_000_000)
        try contents.write(to: source)

        let chunks = try FileTransfer.HashingChunks(of: source)
        var sent = Data()
        var count = 0
        for try await chunk in chunks {
            sent.append(chunk)
            count += 1
        }
        #expect(sent == contents)
        #expect(count > 1)
        #expect(chunks.hash == (try FileTransfer.hash(of: source)))

        #expect(throws: FileTransfer.Unreadable.self) { try FileTransfer.HashingChunks(of: folder.appending(path: "gone.MOV")) }
    }
}
