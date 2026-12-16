// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Against a real server, set up as for `TestModeServerTests`.
@Suite(.timeLimit(.minutes(2)), .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] != nil))
struct SMBUploadTests {
    let bench = FolderBench()
    let nas = SMBNAS(addresses: { [ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] ?? ""] }, share: "Photos", user: "test", password: "test")

    @Test func aFileArrivesWholeAndHashed() async throws {
        let contents = Data.counting(50_000_000, from: 7)
        let file = try bench.file("A.MOV", contents)
        let folder = "upload-\(UUID().uuidString)"
        defer { Task { [nas] in try? await nas.perform { try await $0.removeDirectory(atPath: folder, recursive: true) } } }

        let sent = Mutex<Int64>(0)
        try await nas.upload(file, to: "\(folder)/A.MOV", hash: try FileTransfer.hash(of: file)) { delta in sent.withLock { $0 += delta } }

        #expect(try await nas.item(at: "\(folder)/A.MOV")?.size == Int64(contents.count))
        #expect(try await nas.hash(of: "\(folder)/A.MOV") == (try FileTransfer.hash(of: file)))
        #expect(sent.withLock { $0 } == Int64(contents.count))
    }

    @Test func aFileThatDoesNotMatchItsHashIsNotNamed() async throws {
        let file = try bench.file("B.JPG", Bench.bytes(3))
        let folder = "upload-\(UUID().uuidString)"
        defer { Task { [nas] in try? await nas.perform { try await $0.removeDirectory(atPath: folder, recursive: true) } } }

        await #expect(throws: FileTransfer.Failure.self) { try await nas.upload(file, to: "\(folder)/B.JPG", hash: "0") { _ in } }
        #expect(try await nas.item(at: "\(folder)/B.JPG") == nil)
        #expect(try await nas.contents(of: folder).isEmpty)
    }
}
#endif
