// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TestStoreTests {
    @Test(arguments: [Destination.Kind.folder, .smb])
    func `only the test folder is written to and seen`(kind: Destination.Kind) async throws {
        let bench = try TestModeBench(kind)
        let top = bench.destination.importFolder
        let mine = try bench.bench.folder("Photos/\(top)/2026/11").appending(path: "A.JPG")
        try Bench.bytes(1).write(to: mine)
        #expect(try await bench.store.item(at: NASPath.join(top, "2026/11/A.JPG")) == nil)
        let (empty, _) = await NASIndex.update([:], from: top, in: bench.store)
        #expect(empty.isEmpty)

        let sent = try await bench.send(Bench.bytes(1), to: "2026/11/A.JPG")
        #expect(sent.fileExists && sent.path(percentEncoded: false).contains("/.takeup-test/"))
        let (listed, _) = await NASIndex.update([:], from: top, in: bench.store)
        #expect(listed[NASPath.join(top, "2026/11")]?.files == ["A.JPG": 1_000_000])
        #expect(listed.values.flatMap(\.files.keys) == ["A.JPG"])
        #expect(try await bench.store.hash(of: NASPath.join(top, "2026/11/A.JPG")) == FileTransfer.hash(of: mine))
        // The real library, in turn, doesn't see the test folder.
        let (outside, _) = await NASIndex.update([:], from: top, in: bench.base)
        #expect(outside.keys.allSatisfy { !$0.contains("takeup") })
    }

    @Test func `a visible test folder isn't taken for the real library's`() async throws {
        let bench = try TestModeBench(visibly: true)
        try await bench.send(Bench.bytes(1), to: "A.JPG")
        #expect(try bench.contents().contains("Takeup Test"))
        let (outside, _) = await NASIndex.update([:], from: "", in: bench.base)
        #expect(outside.keys.sorted() == [""])
    }

    /// Through a link in place of one of its folders, test files would land among the real ones.
    @Test(arguments: [".takeup-test", "area", "area/2026"])
    func `nothing is written through a link`(link: String) async throws {
        let bench = try TestModeBench()
        let elsewhere = try bench.bench.folder("Elsewhere")
        let path = link.hasPrefix("area") ? link.replacing("area", with: bench.store.area.root) : link
        let url = bench.real.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: elsewhere)
        await #expect(throws: LocalTestFiles.NotPlain.self) { try await bench.send(Bench.bytes(1), to: "2026/A.JPG") }
        #expect(filesLeft(in: elsewhere).isEmpty)
        #expect(bench.ledgers.all.flatMap(\.files).isEmpty)
    }
}
