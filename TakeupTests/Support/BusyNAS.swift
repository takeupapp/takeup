// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Takeup

/// A share that other things happen to while it's being used.
nonisolated struct BusyNAS: ForwardingNAS {
    let base: MountedNAS
    /// Called with each path once it's been looked up, and before the answer is given.
    var onItem: @Sendable (String) -> Void = { _ in }
    var onList: @Sendable () async -> Void = {}
    /// Called before a file is read whole.
    var onHash: @Sendable () async -> Void = {}

    func item(at path: String) async throws -> NASItem? {
        let item = try await base.item(at: path)
        onItem(path)
        return item
    }
    func contents(of folder: String) async throws -> [NASItem] {
        await onList()
        return try await base.contents(of: folder)
    }
    func hash(of path: String) async throws -> String {
        await onHash()
        return try await base.hash(of: path)
    }
}
