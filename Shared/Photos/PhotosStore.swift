// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// The Photos library as a destination's store. Takeup may only add to it, so nothing there can be
/// read or listed. What it lists instead is what Takeup's own imports added, from their records, so
/// that a card opened again finds those shots already there. Each shot is a folder of its own, of
/// the files that went into its asset, matched to the card's by name, size and the sample taken of
/// each when it was imported.
///
/// Erasing never counts on any of it: whether a shot is still in the library can't be told.
nonisolated struct PhotosStore: NASStore {
    /// Whether this is Test Mode's, which goes by what was added to Test Mode's stand-in for Photos.
    let testMode: Bool
    /// Every import, as `ImportRecord.all()`, except in tests.
    let records: @Sendable () -> [ImportRecord]
    private let cache = Cache()

    init(testMode: Bool = false, records: @escaping @Sendable () -> [ImportRecord] = { ImportRecord.all() }) {
        self.testMode = testMode
        self.records = records
    }

    /// Thrown for anything that would read the library or write to it as files.
    struct AddOnly: LocalizedError {
        var errorDescription: String? { "Takeup can only add shots to Photos, not read them back." }
    }

    /// Stands in for the sample of a file from an import that took none, which is matched by name
    /// and size alone.
    private static let unsampled = "added by Takeup"

    /// What the imports added: items by folder, the top being the empty path, and the sample of each
    /// file by its path.
    struct Listing: Sendable {
        var folders: [String: [NASItem]] = ["": []]
        var samples: [String: String] = [:]
    }

    private final class Cache: Sendable {
        let listing = Mutex<Listing?>(nil)
    }

    var isConnected: Bool { true }
    func connect() async throws {}
    func connectForReading() async {}

    func item(at path: String) async throws -> NASItem? {
        let folders = path.isEmpty ? ["": []] : listing(fresh: false).folders
        if folders[path] != nil {
            return NASItem(name: (path as NSString).lastPathComponent, isDirectory: true, size: 0, modified: .distantPast)
        }
        return folders[(path as NSString).deletingLastPathComponent]?.first { $0.name == (path as NSString).lastPathComponent }
    }

    /// Listing the top looks at the records again, as an index refresh starts there.
    func contents(of folder: String) async throws -> [NASItem] {
        listing(fresh: folder.isEmpty).folders[folder] ?? []
    }

    func fingerprint(of path: String) async throws -> String {
        guard try await item(at: path) != nil else { throw AddOnly() }
        return listing(fresh: false).samples[path] ?? Self.unsampled
    }

    func isSame(_ there: String, as here: String) -> Bool { there == here || there == Self.unsampled }

    func hash(of path: String) async throws -> String { throw AddOnly() }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        throw AddOnly()
    }

    func fileURL(of path: String) -> URL? { nil }

    var copiesStayHere: Bool { true }
    var canReadBack: Bool { false }
    var datesFolders: Bool { false }

    private func listing(fresh: Bool) -> Listing {
        if !fresh, let known = cache.listing.withLock({ $0 }) { return known }
        let listing = Self.listing(addedBy: records(), testMode: testMode)
        cache.listing.withLock { $0 = listing }
        return listing
    }

    /// A folder for each shot added, holding the files that went into its asset.
    static func listing(addedBy records: [ImportRecord], testMode: Bool) -> Listing {
        var listing = Listing()
        for record in records {
            guard let photos = record.photos else { continue }
            // Numbered among all the import's shots, so one keeps its path as others are added.
            var numbers: [String: Int] = [:]
            for entry in record.entries where numbers[entry.shot] == nil { numbers[entry.shot] = numbers.count }
            for shot in photos.added.keys.sorted() {
                guard let id = photos.added[shot], id.hasPrefix(PhotosRequest.testPrefix) == testMode, let number = numbers[shot],
                      let names = record.addedFiles(of: shot, includesRaw: photos.includesRaw)
                else { continue }
                let folder = "\(record.id.uuidString)-\(number)"
                listing.folders[""]?.append(NASItem(name: folder, isDirectory: true, size: 0, modified: .distantPast))
                let files = record.entries.filter { $0.shot == shot && names.contains($0.originalName) }
                listing.folders[folder] = files.map { NASItem(name: $0.originalName, isDirectory: false, size: $0.size, modified: .distantPast) }
                for file in files { listing.samples[NASPath.join(folder, file.originalName)] = file.sample }
            }
        }
        return listing
    }
}

nonisolated extension ImportRecord {
    /// The names of the files of `shot` that went into its asset in Photos.
    func addedFiles(of shot: String, includesRaw: Bool) -> Set<String>? {
        let files = entries.filter { $0.shot == shot }.map { ($0.originalName, URL(filePath: $0.originalName)) }
        return PhotosAsset(files: files, includesRaw: includesRaw).map { Set($0.resources.map(\.name)) }
    }
}
