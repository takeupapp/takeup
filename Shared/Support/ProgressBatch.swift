// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Synchronization

/// Adds up the bytes a transfer reports, chunk by chunk from its own thread, and passes them to
/// the main actor at most ten times a second, as each change redraws the progress shown.
nonisolated final class ProgressBatch: Sendable {
    private struct State {
        var pending: Int64 = 0
        var scheduled = false
    }

    private let state = Mutex(State())
    private let deliver: @MainActor @Sendable (Int64) -> Void
    private static let interval: Duration = .milliseconds(100)

    init(_ deliver: @escaping @MainActor @Sendable (Int64) -> Void) {
        self.deliver = deliver
    }

    @Sendable func add(_ count: Int64) {
        let schedule = state.withLock { state in
            state.pending += count
            defer { state.scheduled = true }
            return !state.scheduled
        }
        guard schedule else { return }
        Task { @MainActor in
            try? await Task.sleep(for: Self.interval)
            flush()
        }
    }

    /// Passes on whatever is pending now, as when the transfer ends, so totals are whole.
    @MainActor func flush() {
        let count = state.withLock { state in
            defer { state = State() }
            return state.pending
        }
        if count != 0 { deliver(count) }
    }
}
