// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

extension UserDefaults {
    /// Empty defaults of their own. Named by a path, as a plain name leaves a file in the real
    /// `~/Library/Preferences` for every test.
    static func forTesting() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: URL.testFolder.appending(path: "defaults-\(UUID().uuidString)").path(percentEncoded: false)))
    }
}

/// Puts the sandbox's settings under `keys` back as they were once a test ends, however it ends:
/// left set, they'd decide how whichever test runs next comes out.
nonisolated struct RestoringDefaults: SuiteTrait, TestTrait, TestScoping {
    let keys: [String]
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void) async throws {
        let defaults = Sandbox.defaults
        let before = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { defaults.set(value, forKey: key) } }
        try await function()
    }
}

extension Trait where Self == RestoringDefaults {
    static func restoringDefaults(_ keys: String...) -> Self { Self(keys: keys) }
}
