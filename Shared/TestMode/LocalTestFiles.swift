// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import CryptoKit
import Foundation

/// Takes test files away from a folder this device reaches directly. Every step is taken from folders held
/// open, never by a path looked up again, so nothing put in a folder's place meanwhile can be reached.
nonisolated struct LocalTestFiles {
    let root: URL
    /// Whether `root` is still certainly the destination.
    let isThere: () -> Bool
    let what: String

    private final class Handle {
        let descriptor: Int32
        init?(_ descriptor: Int32) {
            guard descriptor >= 0 else { return nil }
            self.descriptor = descriptor
        }
        deinit { close(descriptor) }

        var info: stat? {
            var info = stat()
            return fstat(descriptor, &info) == 0 ? info : nil
        }
    }

    private static func error(_ code: Int32 = errno) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }

    private func openRoot() throws -> Handle {
        guard let root = Handle(open(root.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)), isThere() else { throw UploadProblem.NotConnected(what: what) }
        return root
    }

    /// Nil if there's no such folder. Throws `ELOOP` if there's a link anywhere on the way, and `EXDEV` if another
    /// volume is mounted there.
    private func openFolder(_ path: String, in root: Handle) throws -> Handle? {
        guard path.isEmpty || TestArea.isPlain(path) else { throw TestArea.Outside(path: path) }
        guard let folder = Handle(openat(root.descriptor, path.isEmpty ? "." : path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)) else {
            let code = errno
            if code == ENOENT, isThere() { return nil }
            throw Self.error(code)
        }
        guard let volume = root.info?.st_dev, folder.info?.st_dev == volume else { throw POSIXError(.EXDEV) }
        return folder
    }

    func requirePlain(_ path: String) throws {
        let root = try openRoot()
        var path = path
        while !path.isEmpty {
            do {
                if try openFolder(path, in: root) != nil { return }
            } catch let error as POSIXError where [.ELOOP, .ENOTDIR, .EXDEV].contains(error.code) {
                throw NotPlain(folder: path)
            }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    struct NotPlain: NeedsUser {
        let folder: String
        var errorDescription: String? { "Test Mode can't use “\(folder)”, as it's a link to somewhere else. Delete the link, or turn off Test Mode." }
    }

    private static func entry(_ name: String, in folder: Handle) throws -> stat? {
        var info = stat()
        if fstatat(folder.descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw error()
    }

    private static func isFile(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFREG }

    private static func isSame(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
            && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
    }

    private struct MarkerOnlineOnly: LocalizedError {
        var errorDescription: String? { "The folder is online only" }
    }

    private static func holds(_ marker: TestMarker, _ folder: Handle) throws -> Bool {
        guard let info = try entry(marker.name, in: folder), isFile(info), info.st_size == marker.contents.count else { return false }
        if info.st_flags & UInt32(SF_DATALESS) != 0 { throw MarkerOnlineOnly() }
        guard let file = Handle(openat(folder.descriptor, marker.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)) else { throw error() }
        return try FileHandle(fileDescriptor: file.descriptor, closeOnDealloc: false).readToEnd() == marker.contents
    }

    func remove(_ file: TestLedger.File, in marker: TestMarker, checkIn: () throws -> Void) throws -> TestRemoval {
        try TestFiles.requireTestMode()
        guard file.folder == marker.folder, TestArea.isPlain(file.path) else { throw TestArea.Outside(path: file.path) }
        let root = try openRoot()
        let folder: Handle
        do {
            guard let found = try openFolder(marker.folder, in: root) else { return .missing }
            folder = found
        } catch let error as POSIXError where [.ELOOP, .ENOTDIR, .EXDEV].contains(error.code) {
            return .elsewhere
        }
        do {
            guard try Self.holds(marker, folder) else { return .elsewhere }
        } catch is MarkerOnlineOnly {
            return .onlineOnly
        }
        guard let before = try Self.entry(file.name, in: folder) else {
            guard isThere() else { throw UploadProblem.NotConnected(what: what) }
            return .missing
        }
        guard Self.isFile(before), before.st_size == file.size else { return .changed }
        guard before.st_flags & UInt32(SF_DATALESS) == 0 else { return .onlineOnly }
        guard let open = Handle(openat(folder.descriptor, file.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)) else { throw Self.error() }
        guard let opened = open.info, Self.isSame(opened, before) else { return .changed }
        guard try Self.hash(open, checkIn: checkIn) == file.hash else { return .changed }
        guard let after = try Self.entry(file.name, in: folder), Self.isSame(after, before) else { return .changed }
        guard isThere() else { throw UploadProblem.NotConnected(what: what) }
        try checkIn()
        guard unlinkat(folder.descriptor, file.name, 0) == 0 else { throw Self.error() }
        return .removed
    }

    private static func hash(_ file: Handle, checkIn: () throws -> Void) throws -> String {
        _ = fcntl(file.descriptor, F_NOCACHE, 1)
        let reader = FileHandle(fileDescriptor: file.descriptor, closeOnDealloc: false)
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            guard let chunk = try reader.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            try checkIn()
            return true
        }) {}
        return FileTransfer.hex(hasher.finalize())
    }

    func removeCutOffCopies(of file: TestLedger.File, in marker: TestMarker, checkIn: () throws -> Void) throws {
        try TestFiles.requireTestMode()
        let root = try openRoot()
        guard let folder = try openFolder(marker.folder, in: root), try Self.holds(marker, folder) else { return }
        try removeCutOffCopies(of: file.name, upTo: file.size, in: folder, checkIn: checkIn)
    }

    private func removeCutOffCopies(of file: String, upTo size: Int64, in folder: Handle, checkIn: () throws -> Void) throws {
        for name in try Self.names(in: folder) where TestFiles.isCutOffCopy(name, of: file) {
            try checkIn()
            guard let info = try Self.entry(name, in: folder), Self.isFile(info), info.st_size <= size, isThere() else { continue }
            guard unlinkat(folder.descriptor, name, 0) == 0 else { throw Self.error() }
        }
    }

    private static func names(in folder: Handle) throws -> [String] {
        // Its own descriptor, as `closedir` closes it.
        let descriptor = openat(folder.descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw error() }
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            throw error()
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    func removeFolder(_ marker: TestMarker, isOurs: Bool, isClosing: Bool, checkIn: () throws -> Void) throws -> Bool {
        try TestFiles.requireTestMode()
        let root = try openRoot()
        let folder: Handle
        do {
            guard let found = try openFolder(marker.folder, in: root) else { return true }
            folder = found
        } catch let error as POSIXError where [.ELOOP, .ENOTDIR, .EXDEV].contains(error.code) {
            return false
        }
        if try Self.holds(marker, folder) {
            guard isThere() else { throw UploadProblem.NotConnected(what: what) }
            try checkIn()
            guard unlinkat(folder.descriptor, marker.name, 0) == 0 else { throw Self.error() }
        } else if try !isClosing || Self.entry(marker.name, in: folder) != nil {
            return false
        }
        try removeCutOffCopies(of: marker.name, upTo: Int64(marker.contents.count), in: folder, checkIn: checkIn)
        guard isOurs, !marker.folder.isEmpty else { return false }
        let name = (marker.folder as NSString).lastPathComponent
        guard let parent = try openFolder((marker.folder as NSString).deletingLastPathComponent, in: root),
              let held = folder.info, let entry = try Self.entry(name, in: parent), entry.st_dev == held.st_dev, entry.st_ino == held.st_ino, isThere()
        else { return false }
        // The system refuses if there's anything in it.
        if unlinkat(parent.descriptor, name, AT_REMOVEDIR) == 0 { return true }
        let code = errno
        if code == ENOTEMPTY || code == EEXIST { return false }
        throw Self.error(code)
    }
}

nonisolated extension MountedNAS: TestFilesStore {
    private var testFiles: LocalTestFiles { LocalTestFiles(root: root, isThere: { isConnected }, what: "The NAS share") }

    func requirePlain(_ folder: String) async throws {
        try await Concurrently.asking { _ in try testFiles.requirePlain(folder) }
    }
    func removeTestFile(_ file: TestLedger.File, in marker: TestMarker) async throws -> TestRemoval {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { try testFiles.remove(file, in: marker, checkIn: $0) }
    }
    func removeCutOffCopies(of file: TestLedger.File, in marker: TestMarker) async throws {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { try testFiles.removeCutOffCopies(of: file, in: marker, checkIn: $0) }
    }
    func removeTestFolder(_ marker: TestMarker, isOurs: Bool, isClosing: Bool) async throws -> Bool {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { try testFiles.removeFolder(marker, isOurs: isOurs, isClosing: isClosing, checkIn: $0) }
    }
}

nonisolated extension FolderStore: TestFilesStore {
    private func testFiles() throws -> LocalTestFiles {
        let root = try open()
        return LocalTestFiles(root: root, isThere: { place.isAt(root) }, what: place.phrase)
    }

    func requirePlain(_ folder: String) async throws {
        try await Concurrently.asking { _ in try testFiles().requirePlain(folder) }
    }
    func removeTestFile(_ file: TestLedger.File, in marker: TestMarker) async throws -> TestRemoval {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            let files = try testFiles()
            return try Self.coordinating(files.root.appending(path: file.path), on: place, options: .forDeleting) { _ in
                try files.remove(file, in: marker, checkIn: checkIn)
            }
        }
    }
    func removeCutOffCopies(of file: TestLedger.File, in marker: TestMarker) async throws {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { try testFiles().removeCutOffCopies(of: file, in: marker, checkIn: $0) }
    }
    func removeTestFolder(_ marker: TestMarker, isOurs: Bool, isClosing: Bool) async throws -> Bool {
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            let files = try testFiles()
            return try Self.coordinating(files.root.appending(path: marker.folder), on: place, options: .forDeleting) { _ in
                try files.removeFolder(marker, isOurs: isOurs, isClosing: isClosing, checkIn: checkIn)
            }
        }
    }
}

#if os(macOS)
nonisolated extension MountedShare: TestFilesStore {
    func requirePlain(_ folder: String) async throws { try await connected().requirePlain(folder) }
    func removeTestFile(_ file: TestLedger.File, in marker: TestMarker) async throws -> TestRemoval {
        let volume = try connected()
        let outcome = try await volume.removeTestFile(file, in: marker)
        // Gone from the share, rather than with it.
        if outcome == .missing, try connected().root != volume.root { throw UploadProblem.NotConnected() }
        return outcome
    }
    func removeCutOffCopies(of file: TestLedger.File, in marker: TestMarker) async throws {
        try await connected().removeCutOffCopies(of: file, in: marker)
    }
    func removeTestFolder(_ marker: TestMarker, isOurs: Bool, isClosing: Bool) async throws -> Bool {
        try await connected().removeTestFolder(marker, isOurs: isOurs, isClosing: isClosing)
    }
}
#endif
#endif
