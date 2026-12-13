// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How the grid orders a card's shots, as Finder's and Photos' sort menus do. Kept per device.
nonisolated struct ShotOrder: Equatable, Sendable, RawRepresentable {
    enum Key: String, CaseIterable, Identifiable, Sendable {
        case captureDate, fileName, fileType, fileSize
        var id: Self { self }

        var title: String {
            switch self {
            case .captureDate: "Capture Date"
            case .fileName: "File Name"
            case .fileType: "File Type"
            case .fileSize: "File Size"
            }
        }
    }

    static let storageKey = "shotOrder"

    var key: Key = .captureDate
    var ascending = false

    init(key: Key = .captureDate, ascending: Bool = false) {
        self.key = key
        self.ascending = ascending
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ".")
        guard parts.count == 2, let key = Key(rawValue: String(parts[0])) else { return nil }
        self.init(key: key, ascending: parts[1] == "ascending")
    }

    var rawValue: String { "\(key.rawValue).\(ascending ? "ascending" : "descending")" }

    /// Descending reverses the whole order, ties included, so the default is newest first as it
    /// always was.
    func sorted(_ items: [MediaItem]) -> [MediaItem] {
        items.sorted { ascending ? Self.precedes($0, $1, by: key) : Self.precedes($1, $0, by: key) }
    }

    /// Ties are broken by capture date, then name; the id only tells apart two shots of one name
    /// taken at once in different folders.
    private static func precedes(_ a: MediaItem, _ b: MediaItem, by key: Key) -> Bool {
        switch key {
        case .captureDate:
            break
        case .fileName:
            let order = a.stem.localizedStandardCompare(b.stem)
            if order != .orderedSame { return order == .orderedAscending }
        case .fileType:
            // Photos before clips, then by their formats.
            if a.kind != b.kind { return a.kind == .photo }
            let order = a.label.localizedStandardCompare(b.label)
            if order != .orderedSame { return order == .orderedAscending }
        case .fileSize:
            if a.totalSize != b.totalSize { return a.totalSize < b.totalSize }
        }
        return (a.captureDate, a.stem, a.id) < (b.captureDate, b.stem, b.id)
    }
}
