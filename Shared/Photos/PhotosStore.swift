// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// The Photos library as a destination's store. Takeup may only add to it, so nothing there can be
/// read or listed. What it lists instead is what Takeup's own imports added, from their records, so
/// that a card opened again finds those shots already there. Each shot is a folder of its own, of
/// the files that went into its asset, matched to the card's by name and size alone.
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

    /// Stands in for a fingerprint of a file here: name and size are all that's known.
    private static let added = "added by Takeup"

    private final class Cache: Sendable {
        let folders = Mutex<[String: [NASItem]]?>(nil)
    }

    var isConnected: Bool { true }
    func connect() async throws {}
    func connectForReading() async {}

    func item(at path: String) async throws -> NASItem? {
        let folders = path.isEmpty ? ["": []] : folders(fresh: false)
        if folders[path] != nil {
            return NASItem(name: (path as NSString).lastPathComponent, isDirectory: true, size: 0, modified: .distantPast)
        }
        return folders[(path as NSString).deletingLastPathComponent]?.first { $0.name == (path as NSString).lastPathComponent }
    }

    /// Listing the top looks at the records again, as an index refresh starts there.
    func contents(of folder: String) async throws -> [NASItem] {
        folders(fresh: folder.isEmpty)[folder] ?? []
    }

    func fingerprint(of path: String) async throws -> String {
        guard try await item(at: path) != nil else { throw AddOnly() }
        return Self.added
    }

    func localFingerprint(of file: URL) throws -> String { Self.added }

    func hash(of path: String) async throws -> String { throw AddOnly() }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        throw AddOnly()
    }

    func fileURL(of path: String) -> URL? { nil }

    var copiesStayHere: Bool { true }
    var canReadBack: Bool { false }
    var datesFolders: Bool { false }

    private func folders(fresh: Bool) -> [String: [NASItem]] {
        if !fresh, let known = cache.folders.withLock({ $0 }) { return known }
        let folders = Self.folders(addedBy: records(), testMode: testMode)
        cache.folders.withLock { $0 = folders }
        return folders
    }

    /// Items by folder, the top being the empty path: a folder for each shot added, holding the files
    /// that went into its asset.
    static func folders(addedBy records: [ImportRecord], testMode: Bool) -> [String: [NASItem]] {
        var folders: [String: [NASItem]] = ["": []]
        for record in records {
            guard let photos = record.photos else { continue }
            for (number, shot) in photos.added.keys.sorted().enumerated() {
                guard let id = photos.added[shot], id.hasPrefix(PhotosRequest.testPrefix) == testMode,
                      let names = record.addedFiles(of: shot, includesRaw: photos.includesRaw)
                else { continue }
                let folder = "\(record.id.uuidString)-\(number)"
                folders[""]?.append(NASItem(name: folder, isDirectory: true, size: 0, modified: .distantPast))
                folders[folder] = record.entries.filter { $0.shot == shot && names.contains($0.originalName) }.map {
                    NASItem(name: $0.originalName, isDirectory: false, size: $0.size, modified: .distantPast)
                }
            }
        }
        return folders
    }
}

nonisolated extension ImportRecord {
    /// The names of the files of `shot` that went into its asset in Photos.
    func addedFiles(of shot: String, includesRaw: Bool) -> Set<String>? {
        let files = entries.filter { $0.shot == shot }.map { ($0.originalName, URL(filePath: $0.originalName)) }
        return PhotosAsset(files: files, includesRaw: includesRaw).map { Set($0.resources.map(\.name)) }
    }
}
