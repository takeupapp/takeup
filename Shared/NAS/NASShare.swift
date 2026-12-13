// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A share offered by an SMB server.
nonisolated struct NASShare: Hashable, Identifiable, Sendable {
    let name: String
    /// The server's description of the share, often empty.
    let comment: String

    var id: String { name }

    /// The shares worth offering, by name. Names ending in `$` are hidden or administrative,
    /// such as `IPC$`, `ADMIN$`, `C$` and `print$`.
    static func choosable(_ shares: [NASShare]) -> [NASShare] {
        var seen: Set<String> = []
        return shares
            .filter { !$0.name.isEmpty && !$0.name.hasSuffix("$") && seen.insert($0.name.lowercased()).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
