// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ImageIO

/// Opens a photo for its metadata and previews, whatever this device makes of its format. A photo
/// it can't show is still imported.
nonisolated enum PhotoSource {
    /// Nil if there's nothing in it to show.
    static func open(_ url: URL) -> CGImageSource? {
        if url.pathExtension.lowercased() == "x3f" {
            return x3fPreview(at: url).flatMap { CGImageSourceCreateWithData($0 as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) }
        }
        return CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            .flatMap { CGImageSourceGetCount($0) > 0 ? $0 : nil }
    }

    /// ImageIO doesn't know Sigma's X3F at all, but each file holds the camera's own JPEG, with its
    /// metadata. The last four bytes say where the list of sections is, and a JPEG is an image
    /// section (`SECi`) of format 18, after a 28-byte header:
    /// https://libopenraw.freedesktop.org/formats/x3f/
    private static func x3fPreview(at url: URL) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ offset: UInt64, _ count: Int) -> Data? {
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return data
        }
        func number(_ data: Data, _ offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(data[data.startIndex + offset + $1]) << (8 * UInt32($1)) }
        }
        guard read(0, 4) == Data("FOVb".utf8), let size = try? file.seekToEnd(), size > 12, let end = read(size - 4, 4),
              let list = read(UInt64(number(end, 0)), 12), list.prefix(4) == Data("SECd".utf8)
        else { return nil }
        let header = 28
        var largest: (offset: UInt64, count: Int)?
        for index in 0..<min(number(list, 8), 100) {
            guard let entry = read(UInt64(number(end, 0)) + 12 + UInt64(index) * 12, 12) else { break }
            let offset = UInt64(number(entry, 0)), count = Int(number(entry, 4)) - header
            guard count > largest?.count ?? 0, offset + UInt64(header + count) <= size, let section = read(offset, header),
                  section.prefix(4) == Data("SECi".utf8), number(section, 12) == 18
            else { continue }
            largest = (offset + UInt64(header), count)
        }
        return largest.flatMap { read($0.offset, $0.count) }
    }
}
