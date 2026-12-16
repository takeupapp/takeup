// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A folder the user chose: on a drive, on this device, on a mounted share, or kept by a cloud
/// service's app. Found afresh each time it's used, as its drive can be unplugged and another put
/// in its place. The folder itself is never made: a missing one is a drive that isn't there.
///
/// Each call finds the folder on a thread of its own, as a drive spinning up can take many seconds to
/// answer, and a share whose server has gone may never.
nonisolated struct FolderStore: NASStore {
    let place: FolderPlace
    var isOnlineOnly: @Sendable (URL) -> Bool = FolderStore.isOnlineOnly
    var storage: @Sendable (URL) -> FolderPlace.Storage = FolderPlace.storage

    /// Reading the file would download it, which is left to the user.
    struct OnlineOnly: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) is online only" }
    }

    /// The drive's format has no room for a file this big, as FAT32's 4 GB.
    struct TooBig: NeedsUser {
        let file: String
        let limit: Int64
        let place: String
        var errorDescription: String? {
            "\(file) is too big for \(place), whose format can't hold files over \(limit.formatted(.byteCount(style: .binary))). It's safe on this \(Device.name)."
        }
    }

    /// The folder, if it's certainly the one chosen.
    func open() throws -> URL {
        guard let url = FolderAccess.open(place), place.isAt(url) else { throw UploadProblem.NotConnected(what: place.phrase) }
        return url
    }

    private func url(of path: String, in root: URL) -> URL { path.isEmpty ? root : root.appending(path: path) }

    var isConnected: Bool { (try? open()) != nil }
    var probed: String? { place.key }
    var folder: FolderStore? { self }
    func connect() async throws { try await Concurrently.probing(probed) { _ = try open() } }
    func connectForReading() async {}

    var copiesStayHere: Bool {
        if place.copiesStayHere { return true }
        guard let root = try? open() else { return false }
        return [.device, .cloud].contains(storage(root))
    }

    /// Measured on macOS 26: the top of an exFAT drive keeps the same date whatever is added to it.
    var datesFolders: Bool {
        guard let root = try? open(), let system = FileSystem(at: root) else { return false }
        return system.type == "apfs" || system.type == "hfs"
    }

    func item(at path: String) async throws -> NASItem? {
        try await Concurrently.asking { checkIn in
            let url = url(of: path, in: try open())
            try checkIn()
            guard var item = try MountedNAS.lookUp(url) else {
                // Gone from the folder, rather than with it.
                _ = try open()
                return nil
            }
            item.isOnlineOnly = !item.isDirectory && isOnlineOnly(url)
            return item
        }
    }

    func contents(of folder: String) async throws -> [NASItem] {
        // A cloud service may have to be asked what's in a folder not opened lately.
        try await Concurrently.asking { checkIn in
            let url = url(of: folder, in: try open())
            try checkIn()
            return try MountedNAS.contents(of: url, checkIn: checkIn).map { item in
                try checkIn()
                var item = item
                item.isOnlineOnly = !item.isDirectory && isOnlineOnly(url.appending(path: item.name))
                return item
            }
        }
    }

    func fingerprint(of path: String) async throws -> String {
        try await Concurrently.asking { checkIn in
            let url = try readable(path)
            try checkIn()
            return try FileTransfer.sample(of: url, checkIn: checkIn)
        }
    }

    func hash(of path: String) async throws -> String {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            let url = try readable(path)
            try checkIn()
            return try FileTransfer.hash(of: url, checkIn: checkIn)
        }
    }

    private func readable(_ path: String) throws -> URL {
        let url = url(of: path, in: try open())
        if isOnlineOnly(url) { throw OnlineOnly(name: url.lastPathComponent) }
        return url
    }

    func fileURL(of path: String) -> URL? { (try? open()).map { url(of: path, in: $0) } }

    // MARK: Uploading

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let root = try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            let root = try open()
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
            if let limit = room?.largestFile, size > limit {
                throw TooBig(file: (path as NSString).lastPathComponent, limit: limit, place: place.phrase)
            }
            try checkIn()
            let held = try HeldFolder(root)
            // Held before it's checked, so what's checked is what's written to.
            guard place.isAt(root), held.isAt(root) else { throw UploadProblem.NotConnected(what: place.phrase) }
            let destination = root.appending(path: path)
            let folder = (path as NSString).deletingLastPathComponent
            // A cloud service's app would upload the hidden copy as it grows, and again once renamed.
            let elsewhere = place.storage == .cloud ? try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: root, create: true) : nil
            defer { if let elsewhere { try? FileManager.default.removeItem(at: elsewhere) } }
            try FileTransfer.copyVerified(file, to: destination, expectedHash: hash, site: FileTransfer.Site(
                prepare: { url in
                    try held.makeFolders(folder)
                    guard held.isAt(root) else { throw UploadProblem.NotConnected(what: place.phrase) }
                    if let elsewhere, held.sharesVolume(with: elsewhere) { return elsewhere }
                    if place.storage == .drive {
                        // Once this is given up on, what is there may be the next try's.
                        try checkIn()
                        Self.removePartials(of: destination.lastPathComponent, in: url)
                    }
                    return url
                },
                check: { writer in
                    guard held.sharesVolume(with: writer) else { throw UploadProblem.NotConnected(what: place.phrase) }
                },
                rename: { partial, destination in
                    guard place.isAt(root), held.isAt(root) else { throw UploadProblem.NotConnected(what: place.phrase) }
                    try Self.coordinating(destination, on: place) { try Self.rename(partial, to: $0) }
                    // The new name has to reach the drive too before it can be unplugged.
                    if let renamed = try? FileHandle(forReadingFrom: destination) { _ = fcntl(renamed.fileDescriptor, F_FULLFSYNC) }
                },
                isRemovable: true
            ), progress: progress, checkIn: checkIn)
            return root
        }
        FileTransfer.removeLeftoversInBackground(under: root)
    }

    /// Copies cut off when the drive was last unplugged. Only a drive has no other device writing to it.
    private static func removePartials(of name: String, in folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(".\(name).") && file.pathExtension == "part" {
            guard UUID(uuidString: file.deletingPathExtension().pathExtension) != nil else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Renames without ever replacing a file or copying to another volume.
    static func rename(_ partial: URL, to destination: URL) throws {
        let from = partial.path(percentEncoded: false), to = destination.path(percentEncoded: false)
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        var code = errno
        // exFAT has no exclusive renaming.
        if code == ENOTSUP || code == EINVAL {
            var info = stat()
            if lstat(to, &info) == 0 {
                code = EEXIST
            } else if errno != ENOENT {
                code = errno
            } else if Darwin.rename(from, to) == 0 {
                return
            } else {
                code = errno
            }
        }
        if code == EEXIST { throw FileTransfer.Failure.alreadyExists(destination.lastPathComponent) }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// On the iPad, some cloud services' apps only learn of a file written through coordination.
    static func coordinating<T>(_ url: URL, on place: FolderPlace, options: NSFileCoordinator.WritingOptions = [], _ write: (URL) throws -> T) throws -> T {
        #if os(iOS)
        guard place.storage != .drive else { return try write(url) }
        var problem: NSError?
        var result: Result<T, any Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &problem) { url in
            result = Result { try write(url) }
        }
        if let problem { throw problem }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
        #else
        return try write(url)
        #endif
    }

    /// The folder kept open, so that what's made in it goes on the same volume whatever is mounted
    /// at its path meanwhile. A drive plugged in after another was pulled out is given the same device
    /// number, and its folder often has the same inode (measured for FAT32, exFAT, HFS+ and APFS), so
    /// they're only worth comparing while the folder is still open: it's lost with its drive.
    private final class HeldFolder: Sendable {
        private let descriptor: Int32
        private let device: dev_t
        private let inode: ino_t

        init(_ url: URL) throws {
            descriptor = Darwin.open(url.path(percentEncoded: false), O_RDONLY | O_DIRECTORY)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else {
                close(descriptor)
                throw POSIXError(.EIO)
            }
            device = info.st_dev
            inode = info.st_ino
        }

        deinit { close(descriptor) }

        /// Asked after looking at anything to compare with it, so its drive was there when that was looked at.
        private var isStillOpen: Bool {
            var info = stat()
            return fstat(descriptor, &info) == 0 && info.st_dev == device && info.st_ino == inode
        }

        func isAt(_ url: URL) -> Bool {
            var info = stat()
            return stat(url.path(percentEncoded: false), &info) == 0 && info.st_dev == device && info.st_ino == inode && isStillOpen
        }

        func sharesVolume(with url: URL) -> Bool {
            var info = stat()
            return stat(url.path(percentEncoded: false), &info) == 0 && info.st_dev == device && isStillOpen
        }

        func sharesVolume(with file: FileHandle) -> Bool {
            var info = stat()
            return fstat(file.fileDescriptor, &info) == 0 && info.st_dev == device && isStillOpen
        }

        func makeFolders(_ path: String) throws {
            var made = ""
            for part in path.split(separator: "/") {
                made = NASPath.join(made, String(part))
                guard mkdirat(descriptor, made, 0o777) != 0, errno != EEXIST else { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    // MARK: Asking about it

    struct Room {
        let free: Int64
        /// Nil when there's no limit worth mentioning.
        let largestFile: Int64?
    }

    /// What the folder's volume has room for; nil while it isn't there.
    var room: Room? {
        guard let root = try? open() else { return nil }
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeMaximumFileSizeKey]
        guard let values = try? root.freshValues(forKeys: keys), let free = values.volumeAvailableCapacity else { return nil }
        // Important usage counts what the system would clear to make room, and is 0 for other drives.
        let limit = values.volumeMaximumFileSize.map(Int64.init).flatMap { $0 < 1 << 40 ? $0 : nil }
        return Room(free: max(Int64(free), values.volumeAvailableCapacityForImportantUsage ?? 0), largestFile: limit)
    }

    /// Whether the file's contents aren't on this device. Looking this up downloads nothing.
    static func isOnlineOnly(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }
}
