// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The files on a card that are no shot's, so an import leaves them and erasing does too: a
/// camera's database, its thumbnails of clips, firmware, or anything else kept there. Hidden files
/// aren't counted.
nonisolated struct OtherFiles: Codable, Equatable, Sendable {
    private(set) var count = 0
    /// How many there are of each extension, in capitals. A file without one is under "".
    private(set) var kinds: [String: Int] = [:]
    /// There are more than were counted.
    private(set) var isCapped = false

    /// A drive with a DCIM folder among much else isn't walked to the end to count it.
    static let limit = 10_000

    var isEmpty: Bool { count == 0 }

    mutating func note(_ file: URL) {
        guard count < Self.limit else {
            isCapped = true
            return
        }
        count += 1
        kinds[file.pathExtension.uppercased(), default: 0] += 1
    }

    /// Every file in `folder` and the folders in it, but for those of its own folders named in `skipping`.
    mutating func note(filesIn folder: URL, skipping: Set<String> = []) {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        for case let url as URL in walker {
            guard !isCapped else { return }
            if walker.level == 1, skipping.contains(url.lastPathComponent) {
                walker.skipDescendants()
            } else if (try? url.resourceValues(forKeys: Set(keys)).isRegularFile) == true {
                note(url)
            }
        }
    }

    // MARK: What's said of them

    private var isOne: Bool { count == 1 && !isCapped }
    private var amount: String { "\(isCapped ? "Over " : "")\(count.formatted())" }

    /// e.g. "3 other files stay on the card".
    var staying: String { "\(amount) other \(isOne ? "file stays" : "files stay") on the card" }

    /// e.g. "3 other files are still on it", of a card that's been erased.
    var left: String { "\(amount) other \(isOne ? "file is" : "files are") still on it" }

    /// e.g. "3 other files", after "as do".
    var counted: String { "\(amount.lowercased()) other \(isOne ? "file" : "files")" }

    /// e.g. "Takeup doesn't import them: CTG, BIN, and XML", the commonest kinds first.
    var explanation: String {
        let named = kinds.filter { !$0.key.isEmpty }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        guard !named.isEmpty else { return "Takeup doesn't import \(isOne ? "it" : "them")" }
        let shown = Array(named.prefix(Self.kindsShown)) + (named.count > Self.kindsShown ? ["others"] : [])
        return "Takeup doesn't import \(isOne ? "it" : "them"): \(shown.formatted(.list(type: .and)))"
    }

    private static let kindsShown = 3
}
