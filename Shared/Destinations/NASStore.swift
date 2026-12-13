import Foundation

/// A file or folder on the NAS share.
nonisolated struct NASItem: Sendable {
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date
    /// Its contents are with a cloud service, and reading it would download them.
    var isOnlineOnly = false
}

/// Where a destination's files are, however this device reaches them: a NAS's share, mounted as a
/// volume on the Mac or spoken to over SMB from the iPad, which can't mount shares; or a folder the
/// user chose (`FolderStore`). Paths are relative to the share or folder.
nonisolated protocol NASStore: Sendable {
    /// Whether the share can be used right now, without waiting on the network.
    var isConnected: Bool { get }
    /// Connects for uploading; throws `UploadProblem.NotConnected` when the NAS can't be reached.
    func connect() async throws
    /// Connects if that needs nothing from the user, before reading the share. A mounted share
    /// is left to the user, as mounting it can ask for a password.
    func connectForReading() async
    /// Nil only if nothing is there. A lookup that fails says nothing either way, so it throws.
    func item(at path: String) async throws -> NASItem?
    /// Hidden files left out.
    func contents(of folder: String) async throws -> [NASItem]
    /// A digest of the file at `path` that matches `localFingerprint(of:)` of a file here with
    /// the same contents, for telling whether the share already holds a card file.
    func fingerprint(of path: String) async throws -> String
    /// The same digest of a file on this device.
    func localFingerprint(of file: URL) throws -> String
    /// The SHA-256 of the whole file at `path`, read from the share itself, as nothing short of
    /// it may justify deleting a card file. Matches `FileTransfer.hash(of:)` of the same contents.
    func hash(of path: String) async throws -> String
    /// Copies a local file to `path`, which must not exist yet. The copy is checked against
    /// `hash` once it's there, and only then given its name. `progress` gets each batch of bytes
    /// as it's sent.
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws
    /// The file as a URL this device can read directly, where the share is mounted.
    func fileURL(of path: String) -> URL?
    /// Copies here are on this device, or only known to be, as with a cloud service's folder.
    var copiesStayHere: Bool { get }
    /// Whether a copy here can be read back, as confirming it for erasing a card needs. Not so in
    /// Photos, which Takeup may only add to.
    var canReadBack: Bool { get }
    /// Whether a folder's modification date changes whenever something in it does.
    var datesFolders: Bool { get }
    /// Names what `isConnected` waits on, the same for every store that reaches it. Nil if it never waits.
    var probed: String? { get }
    /// Lets go of a connection, so that the next request makes another.
    func disconnect()
    /// The folder the user chose, if that's what this is.
    var folder: FolderStore? { get }
}

/// Paths relative to the share, whose top is the empty path.
nonisolated enum NASPath {
    static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : name.isEmpty ? folder : "\(folder)/\(name)"
    }
}

nonisolated extension NASStore {
    /// A sample of the file's start, middle and end; see `FileTransfer.sample(of:)`.
    func localFingerprint(of file: URL) throws -> String {
        try FileTransfer.sample(of: file)
    }

    var copiesStayHere: Bool { false }
    var canReadBack: Bool { true }
    var datesFolders: Bool { true }
    var probed: String? { nil }
    func disconnect() {}
    var folder: FolderStore? { nil }

    /// `isConnected`, off the caller's thread: a drive spinning up, or a share whose server has gone,
    /// can take many seconds to answer. One that doesn't answer at all isn't connected.
    @concurrent
    func checkConnected() async -> Bool { (try? await askConnected()) ?? false }

    /// The same, but throws `Concurrently.Stalled` if it doesn't answer.
    @concurrent
    func askConnected() async throws -> Bool {
        try await Concurrently.probing(probed) { isConnected }
    }

    /// `connect()`, off the caller's actor.
    @concurrent
    func connectInBackground() async throws { try await connect() }
}

/// The NAS answers, but the import folder isn't where it was. It isn't made again, as the share may hold
/// it under a new name, or be another machine's that happens to answer at the NAS's address.
nonisolated struct MissingImportFolder: NeedsUser {
    let folder: String
    let share: String
    var errorDescription: String? { "There's no folder “\(folder)” in \(share). Choose another in Settings, or make it on the NAS." }

    /// Nil unless the share lists other things but not the folder. One that's slow, reconnecting or not
    /// yet ready on the NAS fails to list, lists nothing, or lists the folder still. `names` lists a
    /// folder of the share, whose top is the empty path.
    static func look(for folder: String, in share: String, names: (String) async throws -> [String]) async -> MissingImportFolder? {
        var parent = ""
        for name in folder.split(separator: "/") {
            guard let found = try? await names(parent), !found.allSatisfy({ $0.hasPrefix(".") }) else { return nil }
            guard found.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                return MissingImportFolder(folder: folder, share: share)
            }
            parent = NASPath.join(parent, String(name))
        }
        return nil
    }
}

/// Stands in until a destination is set up. An unset share would otherwise name `/Volumes` itself,
/// which is always there, and the whole Mac would be indexed and imported into.
nonisolated struct UnsetNAS: NASStore {
    var isConnected: Bool { false }
    func connect() async throws { throw UploadProblem.NotConnected() }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? { throw UploadProblem.NotConnected() }
    func contents(of folder: String) async throws -> [NASItem] { throw UploadProblem.NotConnected() }
    func fingerprint(of path: String) async throws -> String { throw UploadProblem.NotConnected() }
    func hash(of path: String) async throws -> String { throw UploadProblem.NotConnected() }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        throw UploadProblem.NotConnected()
    }
    func fileURL(of path: String) -> URL? { nil }
}

/// A plain folder: where `MountedShare` found the share mounted, or one standing in for it in the
/// sandbox.
nonisolated struct MountedNAS: NASStore {
    let root: URL
    /// Relative to `root`; the share counts as connected while it's there.
    var importFolder = ""

    var isConnected: Bool {
        root.appending(path: importFolder).fileExists
    }

    func connect() async throws {
        if try await !askConnected() { throw UploadProblem.NotConnected() }
    }

    var probed: String? { root.path(percentEncoded: false) }

    func connectForReading() async {}

    #if os(macOS)
    /// Mounts `smb://…` the way Finder does, asking for the password if the Keychain hasn't got it.
    /// With the password `user` shares between devices, macOS only asks if the NAS refuses that.
    static func mount(_ shareURL: String, user: String = "", sharedPassword: String? = nil) async throws {
        ActivityLog.note("import", "Mounting \(shareURL)")
        if let sharedPassword, !user.isEmpty {
            switch await QuietMount.mount(shareURL, user: user, password: sharedPassword) {
            case .mounted:
                ActivityLog.note("import", "Mounted \(shareURL) with the shared password")
                return
            case .refused:
                ActivityLog.note("import", "\(shareURL) refused the shared password; leaving it to macOS")
            case .failed(let status):
                ActivityLog.problem("import", "Couldn't mount \(shareURL) with the shared password: error \(public: status)")
                throw UploadProblem.NotConnected()
            }
        }
        let script = Process()
        script.executableURL = URL(filePath: "/usr/bin/osascript")
        script.arguments = ["-e", "mount volume \"\(shareURL)\""]
        try script.run()
        await Task.detached { script.waitUntilExit() }.value
        if script.terminationStatus == 0 {
            ActivityLog.note("import", "Mounted \(shareURL)")
        } else {
            ActivityLog.problem("import", "Couldn't mount \(shareURL), or it was cancelled: status \(public: script.terminationStatus)")
        }
    }
    #endif

    func item(at path: String) async throws -> NASItem? {
        let url = url(of: path)
        return try await Concurrently.asking { _ in try Self.lookUp(url) }
    }

    static func lookUp(_ url: URL) throws -> NASItem? {
        var info = stat()
        if lstat(url.path(percentEncoded: false), &info) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        var url = url
        // `root` lives as long as this does, and a URL keeps the values it was first asked for.
        url.removeAllCachedResourceValues()
        return try item(url)
    }

    func contents(of folder: String) async throws -> [NASItem] {
        let url = url(of: folder)
        return try await Concurrently.asking { try Self.contents(of: url, checkIn: $0) }
    }

    /// Enumerated, as `contentsOfDirectory` says nothing until it has the whole folder, which of a big
    /// one on a slow share would look like a stall.
    static func contents(of folder: URL, checkIn: () throws -> Void = {}) throws -> [NASItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        var problem: (any Error)?
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants], errorHandler: { _, error in
            problem = error
            return false
        }) else { throw CocoaError(.fileReadUnknown) }
        var items: [NASItem] = []
        while let url = files.nextObject() as? URL {
            try checkIn()
            if let item = try? item(url) { items.append(item) }
        }
        if let problem { throw problem }
        return items
    }

    func fingerprint(of path: String) async throws -> String {
        let url = url(of: path)
        return try await Concurrently.asking { try FileTransfer.sample(of: url, checkIn: $0) }
    }

    func hash(of path: String) async throws -> String {
        let url = url(of: path)
        return try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            try FileTransfer.hash(of: url, checkIn: checkIn)
        }
    }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let destination = url(of: path)
        _ = try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            try FileTransfer.copyVerified(file, to: destination, expectedHash: hash, progress: progress, checkIn: checkIn)
        }
    }

    func fileURL(of path: String) -> URL? { url(of: path) }

    private func url(of path: String) -> URL {
        path.isEmpty ? root : root.appending(path: path)
    }

    private static func item(_ url: URL) throws -> NASItem {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        return NASItem(
            name: url.lastPathComponent,
            isDirectory: values.isDirectory == true,
            size: Int64(values.fileSize ?? 0),
            modified: values.contentModificationDate ?? .distantPast
        )
    }
}
