// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Each shot's date, shape and length, remembered by file path and size, so a past import whose
/// shots sit on the NAS opens without reading every one of them again. Only for as long as the file's
/// modification date stays the same: cameras use names again, and some files are always of one size.
nonisolated final class ShotMetadata: Sendable {
    static var shared: ShotMetadata { perPlace.value }
    private static let perPlace = PerPlace { ShotMetadata() }

    struct Entry: Codable {
        let modified: Date
        /// Nil for a shot that goes by its file's date. Kept as the camera wrote it, as a point in
        /// time would fall on another day once the device's time zone changes.
        let exifDate: String?
        var exifSubsecond: String?
        var drive: DriveMode?
        let aspectRatio: Double
        var duration: Double?
        /// Entries from before a reading's details were kept have none, and are read again.
        var revision: Int?
    }

    static let revision = 2

    private let fileURL: URL
    private let entries: Mutex<[String: Entry]>

    /// A file saved before modification dates were kept doesn't decode, so its shots are read again.
    init(fileURL: URL = AppPaths.support.appending(path: "shot-metadata.json")) {
        self.fileURL = fileURL
        entries = Mutex(JSONFile.read([String: Entry].self, from: fileURL) ?? [:])
    }

    func entry(for file: CardFile) -> Entry? {
        guard let entry = entries.withLock({ $0[Self.key(file)] }), entry.modified == file.modified, entry.revision == Self.revision else { return nil }
        return entry
    }

    func remember(_ item: MediaItem) {
        guard let modified = item.displayFile.modified else { return }
        let entry = Entry(modified: modified, exifDate: item.exifDate, exifSubsecond: item.exifSubsecond, drive: item.drive,
                          aspectRatio: item.aspectRatio, duration: item.duration, revision: Self.revision)
        entries.withLock { $0[Self.key(item.displayFile)] = entry }
    }

    func save() {
        let snapshot = entries.withLock { $0 }
        try? JSONFile.write(snapshot, to: fileURL)
    }

    private static func key(_ file: CardFile) -> String { "\(file.url.path(percentEncoded: false))|\(file.size)" }
}
