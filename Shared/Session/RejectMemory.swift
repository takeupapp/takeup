// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Shots the user has rejected, remembered across sessions so a card inserted again
/// doesn't offer them for import.
@Observable
final class RejectMemory {
    private(set) var keys: Set<String> = [] {
        didSet { revision += 1 }
    }
    /// Bumped on every change, so `CardSession` can tell when its sorting is stale without
    /// comparing every key.
    @ObservationIgnored private(set) var revision = 0
    private let fileURL: URL

    init(fileURL: URL = AppPaths.support.appending(path: "rejects.json")) {
        self.fileURL = fileURL
        // One remembered by name and size alone could be another shot's, which would then be set
        // aside and erased unseen, so it's forgotten: its shot comes back as a keeper.
        keys = (JSONFile.read(Set<String>.self, from: fileURL) ?? []).filter { $0.hasPrefix(MediaItem.memoryKeyPrefix) }
    }

    func contains(_ item: MediaItem) -> Bool { keys.contains(item.memoryKey) }

    func set(_ item: MediaItem, rejected: Bool) { set([item], rejected: rejected) }

    /// Writes the file once for the lot, still before returning, so it's current if the app quits.
    func set(_ items: some Sequence<MediaItem>, rejected: Bool) {
        var keys = keys
        for item in items {
            if rejected { keys.insert(item.memoryKey) } else { keys.remove(item.memoryKey) }
        }
        save(keys)
    }

    /// Forgets shots that are no longer on their card, by `MediaItem.memoryKey`.
    func forget(_ erased: some Sequence<String>) {
        let keys = keys.subtracting(erased)
        if keys != self.keys { save(keys) }
    }

    private func save(_ keys: Set<String>) {
        self.keys = keys
        do {
            try JSONFile.write(keys, to: fileURL)
        } catch {
            ActivityLog.problem("card", "Couldn't save which shots are rejected: \(error)")
        }
    }
}
