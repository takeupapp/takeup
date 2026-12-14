// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Observation

/// Whether each tile has some state, such as being highlighted, as a value of its own for the
/// tile to watch, so a change redraws the tiles it leaves and reaches rather than every tile in
/// view, each of which would read the whole set.
@MainActor
final class TileFlags {
    @Observable
    fileprivate final class Flag {
        var isOn: Bool
        init(_ isOn: Bool) { self.isOn = isOn }
    }

    private var flags: [MediaItem.ID: Flag] = [:]
    private var shown: Set<MediaItem.ID> = []

    func isOn(_ id: MediaItem.ID) -> Bool {
        if let flag = flags[id] { return flag.isOn }
        let flag = Flag(shown.contains(id))
        flags[id] = flag
        return flag.isOn
    }

    func show(_ ids: Set<MediaItem.ID>) {
        for id in shown.symmetricDifference(ids) {
            flags[id]?.isOn = ids.contains(id)
        }
        shown = ids
    }

    /// Lets go of every tile's flag, as when another card opens, whose tiles are all new.
    func forgetTiles() {
        flags = [:]
    }
}
