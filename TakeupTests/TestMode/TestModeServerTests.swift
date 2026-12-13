// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Testing
@testable import Takeup

/// Against a real server with a share "Photos" holding `Camera/2026/Mine.JPG`, for the user "test" with that
/// password, when `TAKEUP_TEST_SMB` gives its `host:port`:
///
///     docker run -d --rm --name takeup-samba -p 127.0.0.1:1445:445 dperson/samba -p -u "test;test" -s "Photos;/share;yes;no;no;test"
///     TEST_RUNNER_TAKEUP_TEST_SMB=127.0.0.1:1445 Tools/test.sh ipad TakeupTests/TestModeServerTests
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)), .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] != nil))
struct TestModeServerTests {
    let bench = FolderBench()
    let nas = SMBNAS(addresses: { [ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] ?? ""] }, share: "Photos", user: "test", importFolder: "Camera", password: "test")

    func destination(visibly: Bool = false) -> Destination {
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Photos"
        settings.importFolder = "Camera"
        var destination = Destination(smb: settings)
        destination.testsVisibly = visibly
        return destination
    }

    func make(_ destination: Destination) -> (TestStore, TestCleaner, TestLedgers) {
        let ledgers = TestLedgers(folder: bench.root.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        let store = TestStore(nas, for: destination, ledgers: ledgers)
        let target = NAS.Target(destination: destination, key: destination.key(testMode: true), store: store)
        return (store, TestCleaner(ledgers: ledgers, target: { _ in target }, keeps: { false }), ledgers)
    }

    @Test(arguments: [false, true])
    func `test files come and go`(visibly: Bool) async throws {
        let (store, cleaner, _) = make(destination(visibly: visibly))
        for n in 1...3 { try await store.send(try bench.file("\(n)", Bench.bytes(UInt8(n))), to: "Camera/2026/1\(n)/\(n).JPG") }
        #expect(try await nas.item(at: "\(store.area.root)/2026/12/2.JPG")?.size == 1_000_000)
        #expect(try await store.contents(of: "Camera/2026").map(\.name).sorted() == ["11", "12", "13"])
        let (seen, _) = await NASIndex.update([:], from: "Camera", in: nas)
        #expect(seen.keys.sorted() == ["Camera", "Camera/2026"])
        #expect(await cleaner.tidy { _ in true } == nil)
        #expect(cleaner.reports.map(\.files) == [3])
        #expect(cleaner.reports.allSatisfy { $0.notes.isEmpty })
        #expect(try await nas.item(at: store.area.own) == nil)
        #expect(try await nas.item(at: "Camera/2026/Mine.JPG") != nil)
    }

    @Test func `what isn't as it was left stays`() async throws {
        let (store, cleaner, ledgers) = make(destination())
        let root = store.area.root
        for path in ["Changed", "Good", "Swapped/Photo"] { try await store.send(try bench.file(UUID().uuidString, Bench.bytes(1)), to: "Camera/\(path).JPG") }
        // The same length, under the same name.
        try await nas.perform { try await $0.removeFile(atPath: "\(root)/Changed.JPG") }
        try await nas.send(try bench.file("changed", Bench.bytes(1, differingBetweenSamples: true)), to: "\(root)/Changed.JPG")
        // Another folder, with the same photo in it.
        try await nas.perform { try await $0.moveItem(atPath: "\(root)/Swapped", toPath: "\(root)/Aside") }
        try await nas.send(try bench.file("photo", Bench.bytes(1)), to: "\(root)/Swapped/Photo.JPG")
        // Cut off, and never sent again.
        let ledger = try #require(ledgers.all.first)
        try ledger.sending("\(root)/Cut.JPG", size: 1_000_000, hash: FileTransfer.hash(of: try bench.file("cut", Bench.bytes(4))))
        let part = "\(root)/.Cut.JPG.\(UUID().uuidString).part"
        try await nas.perform { try await $0.write(data: Data([1, 2, 3]), toPath: part, progress: nil) }

        _ = await cleaner.tidy { _ in true }
        #expect(try await nas.item(at: "\(root)/Good.JPG") == nil)
        #expect(try await nas.item(at: part) == nil)
        for path in ["Changed.JPG", "Swapped/Photo.JPG", "Aside/Photo.JPG"] { #expect(try await nas.item(at: "\(root)/\(path)") != nil) }
        #expect(cleaner.reports.first?.files == 1)
        #expect(cleaner.reports.first?.left.count == 2)
        try await nas.perform { try await $0.removeDirectory(atPath: store.area.own, recursive: true) }
    }
}
#endif
