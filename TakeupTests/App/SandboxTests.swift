// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Tests and the sandbox must never open a real card, as they can erase one.
struct SandboxTests {
    @Test func `the sandbox opens only its own cards`() throws {
        let root = try #require(Sandbox.launchRoot)
        #expect(root.path(percentEncoded: false).hasPrefix("/tmp/"))
        #expect(Sandbox.allows(root.appending(path: "SANDCARD1", directoryHint: .isDirectory)))
        #expect(!Sandbox.allows(root.appending(path: "EOS_DIGITAL", directoryHint: .isDirectory)))
        #expect(!Sandbox.allows(URL(filePath: "/Volumes/SANDCARD1", directoryHint: .isDirectory)))
        #expect(!Sandbox.allowsPicked(URL(filePath: "/Volumes/SANDCARD1", directoryHint: .isDirectory)))
    }
}
