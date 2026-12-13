// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct WriteCheckTests {
    private func folder() throws -> URL {
        let url = URL.testFolder.appending(path: "write-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aWritableFolderPassesAndIsLeftAsItWas() async throws {
        let folder = try folder()
        try Data([1]).write(to: folder.appending(path: "a.HIF"))
        try await WriteCheck.run(in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["a.HIF"])
    }

    @Test func aReadOnlyFolderFailsAtWriting() async throws {
        let folder = try folder()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        let error = await #expect(throws: WriteCheck.Failed.self) { try await WriteCheck.run(in: folder) }
        #expect(error?.step == .write)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
    }

    @Test func aMissingFolderFailsAtWriting() async throws {
        let missing = try folder().appending(path: "Missing", directoryHint: .isDirectory)
        let error = await #expect(throws: WriteCheck.Failed.self) { try await WriteCheck.run(in: missing) }
        #expect(error?.step == .write)
    }

    @Test func aMountedShareIsCheckedAtTheFolderGiven() async throws {
        let root = try folder()
        try FileManager.default.createDirectory(at: root.appending(path: "Photos/Imports"), withIntermediateDirectories: true)
        try await WriteCheck.run(on: MountedNAS(root: root), folder: "Photos/Imports")
        let error = await #expect(throws: WriteCheck.Failed.self) {
            try await WriteCheck.run(on: MountedNAS(root: root), folder: "Photos/Elsewhere")
        }
        #expect(error?.step == .write)
    }

    @Test func probesAreHiddenAndUnique() {
        let a = WriteCheck.Probe(), b = WriteCheck.Probe()
        #expect(a.name.hasPrefix("."))
        #expect(a.name != b.name)
    }
}
