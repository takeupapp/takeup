// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing
@testable import Takeup

/// Whether `condition` came true within `timeout`, asked every `interval`, or as often as other work
/// lets it be with an interval of zero.
func comesTrue(within timeout: Duration, every interval: Duration, _ condition: () async -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while await !condition() {
        guard ContinuousClock.now < deadline else { return false }
        if interval == .zero {
            try Task.checkCancellation()
            await Task.yield()
        } else {
            try await Task.sleep(for: interval)
        }
    }
    return true
}

/// Waits for `condition`, and fails the test at the caller's line if it hasn't come true in time.
func until(
    _ what: Comment, timeout: Duration = .seconds(30), every interval: Duration = .milliseconds(10),
    sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
) async throws {
    try #require(try await comesTrue(within: timeout, every: interval, condition), what, sourceLocation: sourceLocation)
}

nonisolated extension Flag {
    /// Waits for the flag whatever becomes of the task, as a call stuck on a share does.
    func waitUntilSet() async {
        while !isSet { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
