// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Counts the previews reading the card right now, which copying ahead gives way to.
nonisolated final class CardReads: Sendable {
    static let shared = CardReads()

    private struct State {
        var reading = 0
        var lastFinished = ContinuousClock.now
    }

    private let state = Mutex(State())
    /// Previews come in quick succession while the user steps through shots; waiting this long
    /// after one keeps the copy from starting a read just before the next.
    private static let quietTime: Duration = .milliseconds(250)

    func reading<T>(_ body: () async throws -> T) async rethrows -> T {
        state.withLock { $0.reading += 1 }
        defer { state.withLock { $0.reading -= 1; $0.lastFinished = .now } }
        return try await body()
    }

    /// Blocks until no preview has read the card for `quietTime`; throws if `flag` is set.
    func waitUntilQuiet(unless flag: Flag) throws {
        while true {
            if flag.isSet { throw CancellationError() }
            let wait: Duration = state.withLock { state in
                if state.reading > 0 { return Self.quietTime }
                let quiet = state.lastFinished.duration(to: .now)
                return quiet >= Self.quietTime ? .zero : Self.quietTime - quiet
            }
            if wait == .zero { return }
            Thread.sleep(forTimeInterval: wait.seconds)
        }
    }
}
