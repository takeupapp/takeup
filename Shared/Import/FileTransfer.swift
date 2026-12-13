// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import Synchronization

/// Copies that are only trusted once read back: every copy is checked against the source's
/// SHA-256 with caching off, so the check reads what reached the disk (or the NAS), not what
/// is still sitting in memory.
nonisolated enum FileTransfer {
    /// How a copy gets its place, where that takes more than making the folder and renaming.
    struct Site {
        /// Makes `folder` ready and returns the folder to write the hidden copy in.
        var prepare: (_ folder: URL) throws -> URL = { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        /// Checks the hidden copy, just made, is where it should be.
        var check: (_ writer: FileHandle) throws -> Void = { _ in }
        var rename: (_ partial: URL, _ destination: URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
        /// The drive may be unplugged at any time, so the copy is written straight through to it.
        var isRemovable = false
    }

    enum Failure: LocalizedError {
        case mismatch(String)
        case alreadyExists(String)

        var errorDescription: String? {
            switch self {
            case .mismatch(let name): "\(name) didn't match the original after copying"
            case .alreadyExists(let name): "\(name) already exists at the destination"
            }
        }
    }

    /// The file being copied couldn't be read, so nothing is wrong with where it was going. Otherwise the
    /// same as the error underneath.
    struct Unreadable: LocalizedError, CustomNSError {
        let underlying: any Error

        var errorDescription: String? { underlying.localizedDescription }
        var errorUserInfo: [String: Any] { [NSUnderlyingErrorKey: underlying as NSError] }

        static func telling<T>(_ read: () throws -> T) throws -> T {
            do { return try read() } catch { throw Unreadable(underlying: error) }
        }
    }

    private static let chunkSize = 4 << 20

    /// Copies `source` to `destination`, which must not exist yet, and returns the content's
    /// hash. The copy is written under a hidden name and only renamed into place once it has
    /// been verified, so nothing watching the folder (Immich) ever sees a partial file.
    /// `expectedHash` is the hash the source is known to have, when copying a staged file on.
    /// `checkIn` is called after every chunk read or written, and before the rename; throwing
    /// from it stops the copy. `keepsDate` gives the copy the source's modification date, which is
    /// the only date a clip has.
    @discardableResult
    static func copyVerified(
        _ source: URL,
        to destination: URL,
        expectedHash: String? = nil,
        keepsDate: Bool = false,
        site: Site = Site(),
        progress: (Int64) -> Void = { _ in },
        checkIn: () throws -> Void = {}
    ) throws -> String {
        let manager = FileManager.default
        guard !destination.fileExists else {
            throw Failure.alreadyExists(destination.lastPathComponent)
        }
        let folder = try site.prepare(destination.deletingLastPathComponent())
        let partial = folder.appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString).part")
        defer { try? manager.removeItem(at: partial) }

        let reader = try Unreadable.telling { try uncachedReader(for: source) }
        defer { try? reader.close() }
        // Unlike `createFile`, says why it couldn't.
        try Data().write(to: partial, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: partial)
        var hasher = SHA256()
        do {
            try site.check(writer)
            // Nothing is then left in memory for the check to read in place of the drive's own.
            if site.isRemovable { _ = fcntl(writer.fileDescriptor, F_NOCACHE, 1) }
            try readChunks(of: reader, isSource: true) { chunk in
                hasher.update(data: chunk)
                try writer.write(contentsOf: chunk)
                progress(Int64(chunk.count))
                try checkIn()
            }
            try writer.synchronize()
            if site.isRemovable { _ = fcntl(writer.fileDescriptor, F_FULLFSYNC) }
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }

        let sourceHash = hex(hasher.finalize())
        if let expectedHash, expectedHash != sourceHash {
            throw Failure.mismatch(source.lastPathComponent)
        }
        guard try hash(of: partial, checkIn: checkIn) == sourceHash else {
            throw Failure.mismatch(destination.lastPathComponent)
        }
        try checkIn()
        // A whole copy dated today is still a whole copy.
        if keepsDate, let date = try? manager.attributesOfItem(atPath: source.path(percentEncoded: false))[.modificationDate] {
            try? manager.setAttributes([.modificationDate: date], ofItemAtPath: partial.path(percentEncoded: false))
        }
        try site.rename(partial, destination)
        return sourceHash
    }

    /// With `isSource`, a file that can't be read throws `Unreadable`, as when copying it.
    static func hash(of url: URL, isSource: Bool = false, progress: (Int64) -> Void = { _ in }, checkIn: () throws -> Void = {}) throws -> String {
        let reader = try isSource ? Unreadable.telling { try uncachedReader(for: url) } : uncachedReader(for: url)
        defer { try? reader.close() }
        var hasher = SHA256()
        try readChunks(of: reader, isSource: isSource) { chunk in
            hasher.update(data: chunk)
            progress(Int64(chunk.count))
            try checkIn()
        }
        return hex(hasher.finalize())
    }

    /// `FileHandle` autoreleases what it reads, so without a pool for each chunk the whole file
    /// would stay in memory until the thread's own pool is emptied.
    private static func readChunks(of reader: FileHandle, isSource: Bool = false, _ body: (Data) throws -> Void) throws {
        while try autoreleasepool(invoking: {
            let read = { try reader.read(upToCount: chunkSize) }
            guard let chunk = try isSource ? Unreadable.telling(read) : read(), !chunk.isEmpty else { return false }
            try body(chunk)
            return true
        }) {}
    }

    /// A file read once, uncached, in chunks for a sender that takes a stream, and hashed as it's
    /// read: what was sent is then known without reading it beforehand. A file that can't be read
    /// throws `Unreadable`, as when copying it.
    final class HashingChunks: AsyncSequence, Sendable {
        typealias Element = Data

        private let reader: FileHandle
        private let hasher = Mutex(SHA256())

        init(of url: URL) throws {
            reader = try Unreadable.telling { try uncachedReader(for: url) }
        }

        deinit { try? reader.close() }

        /// The hash of what has been read so far: the whole file's once the stream has ended.
        var hash: String { hasher.withLock { hex($0.finalize()) } }

        struct AsyncIterator: AsyncIteratorProtocol {
            let chunks: HashingChunks
            func next() async throws -> Data? { try chunks.next() }
        }

        func makeAsyncIterator() -> AsyncIterator { AsyncIterator(chunks: self) }

        private func next() throws -> Data? {
            try autoreleasepool {
                guard let chunk = try Unreadable.telling({ try reader.read(upToCount: chunkSize) }), !chunk.isEmpty else { return nil }
                hasher.withLock { $0.update(data: chunk) }
                return chunk
            }
        }
    }

    /// A hash of three 64 KB pieces, at the start, middle and end of the file, for telling copies
    /// apart without reading them whole. Measured over the NAS's SMB share: about 55–65 ms a file
    /// with several read at once, against seconds for a full read of a RAW.
    static func sample(of url: URL, checkIn: () throws -> Void = {}) throws -> String {
        let reader = try uncachedReader(for: url)
        defer { try? reader.close() }
        let size = try reader.seekToEnd()
        var hasher = SHA256()
        for piece in samplePieces(size: size) {
            try autoreleasepool {
                try reader.seek(toOffset: piece.lowerBound)
                if let chunk = try reader.read(upToCount: Int(piece.count)) {
                    hasher.update(data: chunk)
                }
            }
            try checkIn()
        }
        return hex(hasher.finalize())
    }

    /// Where `sample(of:)` reads, so a copy read some other way (over SMB) hashes the same.
    static func samplePieces(size: UInt64) -> [Range<UInt64>] {
        let piece: UInt64 = 64 << 10
        guard size > piece * 3 else { return [0..<size] }
        return [0, size / 2 - piece / 2, size - piece].map { $0..<($0 + piece) }
    }

    /// Hashes pieces read by `sample(of:)`'s rules elsewhere.
    static func sampleHash(of pieces: [Data]) -> String {
        var hasher = SHA256()
        for piece in pieces { hasher.update(data: piece) }
        return hex(hasher.finalize())
    }

    private static func uncachedReader(for url: URL) throws -> FileHandle {
        let handle = try FileHandle(forReadingFrom: url)
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        return handle
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
