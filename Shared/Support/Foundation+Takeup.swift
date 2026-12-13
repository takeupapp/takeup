// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import OSLog

nonisolated extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }

    /// e.g. "1.25 sec", as the activity log gives timings.
    var formattedSeconds: String {
        formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2)))
    }
}

nonisolated extension URL {
    /// Where the file sits within `folder`, e.g. `DCIM/100_FUJI/DSCF0001.RAF`, or its name if it
    /// isn't in it. Compared as given, then with symlinks resolved: a folder listing can return
    /// the resolved form (`/private/tmp`) of a folder named through a link (`/tmp`). Resolving asks
    /// the file system about both, so it's only done if it's needed.
    func path(within folder: URL) -> String {
        written(within: folder) ?? resolvingSymlinksInPath().written(within: folder.resolvingSymlinksInPath()) ?? lastPathComponent
    }

    private func written(within folder: URL) -> String? {
        let base = folder.path(percentEncoded: false)
        let path = path(percentEncoded: false)
        if path == base { return "" }
        // Up to a whole folder name: `/Volumes/CARD2` isn't in `/Volumes/CARD`.
        let root = base.hasSuffix("/") ? base : base + "/"
        guard path.hasPrefix(root) else { return nil }
        return String(path.dropFirst(root.count))
    }

    var fileExists: Bool { FileManager.default.fileExists(atPath: path(percentEncoded: false)) }

    /// Nil if there's no file there, or it can't be read.
    var fileSize: Int64? { (try? resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }

    /// Read from the file system each time: a `URL` keeps the values it has read, so the same one
    /// would miss a change.
    func freshValues(forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        var url = self
        url.removeAllCachedResourceValues()
        return try url.resourceValues(forKeys: keys)
    }
}

nonisolated extension URL {
    /// Whether this and `other` are the same card's folder, however each was written.
    func isSameCard(as other: URL) -> Bool {
        func key(_ url: URL) -> URL { URL(filePath: url.path(percentEncoded: false), directoryHint: .isDirectory).standardizedFileURL }
        return key(self) == key(other)
    }

    func isOnVolume(_ volume: URL) -> Bool {
        let root = volume.standardizedFileURL.path(percentEncoded: false)
        return isSameCard(as: volume) || standardizedFileURL.path(percentEncoded: false).hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
}

/// Small JSON files the app keeps in `AppPaths.support`.
nonisolated enum JSONFile {
    /// Nil if the file is missing or doesn't decode.
    static func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write(_ value: some Encodable, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

nonisolated extension ProcessInfo {
    /// Tests run inside the app, whose made-up cards mustn't reach the log or be copied ahead.
    static let isRunningTests = processInfo.environment["XCTestConfigurationFilePath"] != nil
}

nonisolated extension Logger {
    static let subsystem = "com.keeganjones.Takeup"

    init(category: String) {
        self.init(subsystem: Self.subsystem, category: category)
    }
}
