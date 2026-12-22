// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Which shots the user has said go to Photos or not, remembered across sessions as rejects are, so
/// a card closed and opened again before it's imported keeps them. A shot with no say of its own
/// follows Settings → Destination → Photos.
@Observable
final class PhotosPicks {
    /// Whether each shot goes, by `MediaItem.memoryKey`.
    private(set) var decisions: [String: Bool] = [:]
    private let fileURL: URL

    init(fileURL: URL = AppPaths.support.appending(path: "photos-picks.json")) {
        self.fileURL = fileURL
        if let decisions = JSONFile.read([String: Bool].self, from: fileURL) {
            self.decisions = decisions
        } else if let picked = JSONFile.read(Set<String>.self, from: fileURL) {
            // Saved before a shot could be kept out of Photos: only those marked to go.
            decisions = Dictionary(uniqueKeysWithValues: picked.map { ($0, true) })
        }
        // As `RejectMemory` does: such a shot follows the setting again.
        decisions = decisions.filter { $0.key.hasPrefix(MediaItem.memoryKeyPrefix) }
    }

    /// What the user said about `item`, or nil if nothing.
    func decision(for item: MediaItem) -> Bool? { decisions[item.memoryKey] }

    /// Sets what was said about each shot; nil forgets it, so it follows the setting again.
    func set(_ items: some Sequence<MediaItem>, to decision: Bool?) {
        var decisions = decisions
        for item in items { decisions[item.memoryKey] = decision }
        save(decisions)
    }

    /// Puts back what was said about each shot before, by `memoryKey`.
    func restore(_ before: [String: Bool?]) {
        var decisions = decisions
        for (key, decision) in before { decisions[key] = decision }
        save(decisions)
    }

    private func save(_ decisions: [String: Bool]) {
        guard decisions != self.decisions else { return }
        self.decisions = decisions
        do {
            try JSONFile.write(decisions, to: fileURL)
        } catch {
            ActivityLog.problem("card", "Couldn't save which shots go to Photos: \(error)")
        }
    }
}
