// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Takeup

/// A store that answers as `base` does, but for what a fake changes. What `NASStore` itself gives an
/// answer for is left at that answer, `probed` above all: a fake waiting on its base's probe would
/// share another test's stall.
nonisolated protocol ForwardingNAS: NASStore {
    associatedtype Base: NASStore
    var base: Base { get }
}

nonisolated extension ForwardingNAS {
    var isConnected: Bool { base.isConnected }
    func connect() async throws { try await base.connect() }
    func connectForReading() async { await base.connectForReading() }
    func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func isSame(_ there: String, as here: String) -> Bool { base.isSame(there, as: here) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await base.upload(file, to: path, hash: hash, progress: progress)
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}
