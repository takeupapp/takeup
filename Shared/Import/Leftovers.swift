// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Partial copies from uploads that failed, kept until they're removed, as the destination is often
/// out of reach by then. Only names made for a single upload are ever among them, and only once that
/// upload has finished with them. Kept in memory, so a quit forgets them.
nonisolated final class Leftovers<Path: Equatable & Sendable>: Sendable {
    private let paths = Mutex<[Path]>([])
    /// Errors that say the destination has gone again, when there's no point trying the rest.
    private let lostConnection: Set<POSIXErrorCode>

    init(lostConnection: Set<POSIXErrorCode>) {
        self.lostConnection = lostConnection
    }

    var all: [Path] { paths.withLock { $0 } }

    func add(_ path: Path) { paths.withLock { if !$0.contains(path) { $0.append(path) } } }

    /// Those that can't be removed now are tried again next time.
    func remove(where included: (Path) -> Bool = { _ in true }, _ remove: (Path) async throws -> Void) async {
        for path in paths.withLock({ $0 }) where included(path) {
            do {
                try await remove(path)
            } catch let error as POSIXError where error.code == .ENOENT {
                // It was never made, or went after all.
            } catch let error as POSIXError where !lostConnection.contains(error.code) {
                // The destination may hold it open a while, which says nothing of the others.
                continue
            } catch {
                return
            }
            paths.withLock { $0.removeAll { $0 == path } }
        }
    }
}
