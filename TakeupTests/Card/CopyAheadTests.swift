// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

extension CardCopies {
    /// Makes what `folder` lists, and when it was saved, `days` older.
    static func age(_ folder: URL, days: Double) throws {
        let manifest = folder.appending(path: manifestName), saved = try #require(try modificationDate(of: manifest))
        var entries = try #require(JSONFile.read([String: Entry].self, from: manifest))
        for path in entries.keys { entries[path]?.used?.addTimeInterval(-days * 86_400) }
        try JSONFile.write(entries, to: manifest)
        try FileManager.default.setAttributes([.modificationDate: saved.addingTimeInterval(-days * 86_400)], ofItemAtPath: manifest.path(percentEncoded: false))
    }
}

@Suite(.timeLimit(.minutes(2)))
struct CopyAheadTests {
    func makeCard() throws -> (card: URL, root: URL, file: CardFile) {
        let base = URL.testFolder.appending(path: "copyahead-\(UUID().uuidString)", directoryHint: .isDirectory)
        let card = base.appending(path: "CARD", directoryHint: .isDirectory)
        let url = card.appending(path: "DCIM/100_FUJI/DSCF0001.RAF")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 300_000).write(to: url)
        return (card, base.appending(path: "Copied Ahead", directoryHint: .isDirectory), CardFile(url: url, size: 300_000))
    }

    func copy(_ file: CardFile, into store: CardCopies) throws {
        let modified = try CardCopies.modificationDate(of: file.url)
        let hash = try FileTransfer.copyVerified(file.url, to: store.url(of: file))
        try store.add(store.url(of: file), of: file, modified: modified, hash: hash)
        try store.save()
    }

    @Test func aCopyIsRememberedAndPutInPlace() throws {
        let (card, root, file) = try makeCard()
        try copy(file, into: CardCopies(card: card, key: "card", root: root))

        // As after relaunching: the manifest on disk is all there is.
        let store = CardCopies(card: card, key: "card", root: root)
        #expect(store.has(file))
        let destination = root.deletingLastPathComponent().appending(path: "Staging/DSCF0001.RAF")
        let hash = store.take(file, to: destination)
        #expect(hash == (try FileTransfer.hash(of: file.url)))
        #expect(FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
        // Until the import is complete, when only its own is left.
        #expect(store.has(file))
        store.discard([(file: file, url: destination)])
        #expect(!store.folder.fileExists)
        #expect(try FileTransfer.hash(of: destination) == hash)
    }

    @Test func aFileChangedOnTheCardSinceItsCopyIsCopiedAgain() throws {
        let (card, root, file) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        try copy(file, into: store)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: file.url.path(percentEncoded: false))
        let destination = root.deletingLastPathComponent().appending(path: "Staging/DSCF0001.RAF")
        #expect(store.take(file, to: destination) == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
    }

    @Test func anotherCardsFileIsNeverTaken() throws {
        let (card, root, file) = try makeCard()
        try copy(file, into: CardCopies(card: card, key: "card", root: root))
        let other = CardCopies(card: card.deletingLastPathComponent().appending(path: "OTHER"), key: "card", root: root)
        #expect(other.take(file, to: root.appending(path: "x")) == nil)
    }

    @Test func copyingWaitsUntilPreviewsHaveStoppedReadingTheCard() async throws {
        let reads = CardReads()
        let stop = Flag()
        let begun = Flag()
        let readEnded = Mutex<ContinuousClock.Instant?>(nil)
        let reading = Task.detached {
            await reads.reading {
                begun.set(true)
                try? await Task.sleep(for: .milliseconds(300))
                readEnded.withLock { $0 = .now }
            }
        }
        try await until("the read begins") { begun.isSet }
        let resumed = try await Task.detached { try reads.waitUntilQuiet(unless: stop); return ContinuousClock.now }.value
        let ended = try #require(readEnded.withLock { $0 })
        // Not just after the read, but after the quiet time that follows it.
        #expect(ended.duration(to: resumed) >= .milliseconds(240))
        await reading.value
    }

    @Test func stoppingReleasesACopyThatIsWaiting() async throws {
        let reads = CardReads()
        let stop = Flag()
        let begun = Flag()
        let reading = Task.detached { await reads.reading { begun.set(true); try? await Task.sleep(for: .seconds(5)) } }
        try await until("the read begins") { begun.isSet }
        let waiting = Task.detached { try reads.waitUntilQuiet(unless: stop) }
        stop.set(true)
        await #expect(throws: CancellationError.self) { try await waiting.value }
        reading.cancel()
    }

    @Test func aFileListedThroughAResolvedLinkIsStillFoundInItsFolder() throws {
        // The temporary folder is under /var, a link to /private/var, as the sandbox's /tmp is.
        let folder = URL.testFolder.appending(path: "rel-\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "DCIM/DSCF0001.RAF")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: file)
        #expect(file.resolvingSymlinksInPath().path(within: folder) == "DCIM/DSCF0001.RAF")
    }

    @Test(arguments: [URL(filePath: "/Volumes/CARD", directoryHint: .isDirectory), URL(filePath: "/Volumes/CARD", directoryHint: .notDirectory)])
    func aFileOnACardWhoseNameStartsWithAnothersIsNotInThatOne(card: URL) {
        #expect(URL(filePath: "/Volumes/CARD/DCIM/DSCF0001.RAF").path(within: card) == "DCIM/DSCF0001.RAF")
        #expect(URL(filePath: "/Volumes/CARD", directoryHint: .isDirectory).path(within: card) == "")
        // Its name alone, as for any file that isn't in the folder.
        #expect(URL(filePath: "/Volumes/CARD2/DCIM/DSCF0001.RAF").path(within: card) == "DSCF0001.RAF")
    }

    /// Import takes thousands in a row on the main actor, so writing the whole manifest for each freezes the app.
    @Test func takingCopiesDoesNotRewriteTheManifestForEach() throws {
        let (card, root, first) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        var files = [first]
        for n in 2...6 {
            let url = first.url.deletingLastPathComponent().appending(path: "DSCF000\(n).RAF")
            try Data(repeating: UInt8(n), count: 1000).write(to: url)
            files.append(CardFile(url: url, size: 1000))
        }
        for file in files { try copy(file, into: store) }
        // Each write puts a new file in its place.
        let manifest = store.folder.appending(path: CardCopies.manifestName)
        var writes = 0, last = FileStamp(of: manifest)
        for (n, file) in files.enumerated() {
            #expect(store.take(file, to: root.deletingLastPathComponent().appending(path: "Staging/\(n).RAF")) != nil)
            let now = FileStamp(of: manifest)
            if now != last { writes += 1 }
            last = now
        }
        #expect(writes <= 1)
    }

    /// Quit between moving a copy into place and saying so.
    @Test func aCopyTheManifestNamesButIsGoneIsCopiedAgain() throws {
        let (card, root, file) = try makeCard()
        let store = CardCopies(card: card, key: "card", root: root)
        try copy(file, into: store)
        try FileManager.default.removeItem(at: store.url(of: file))
        let again = CardCopies(card: card, key: "card", root: root)
        #expect(!again.has(file))
        #expect(again.available().isEmpty)
    }
}
