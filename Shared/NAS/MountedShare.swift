import Foundation

/// An SMB share mounted on this Mac.
nonisolated struct SMBMount: Equatable, Sendable {
    /// e.g. `/Volumes/Media`, or `/Volumes/Media-1` when another `Media` was mounted first.
    let mountPoint: URL
    /// What it was mounted from, e.g. `smb://Anna@annasnas.local/Media`.
    let remote: URL

    /// Where `share` of the server reached at any of `addresses` is mounted, whichever of them it was
    /// mounted through; one mounted as `user` if there are several. Nil when no mount is certainly it:
    /// a share of the same name on another server holds other files.
    static func mountPoint(of share: String, at addresses: [String], user: String, among mounts: [SMBMount]) -> URL? {
        let servers = addresses.compactMap(Server.init(address:))
        let matching = mounts.filter { mount in
            guard let server = Server(mount.remote) else { return false }
            return servers.contains(server) && mount.isShare(named: share)
        }
        let own = matching.first { $0.remote.user(percentEncoded: false)?.caseInsensitiveCompare(user) == .orderedSame }
        return (own ?? matching.first)?.mountPoint
    }

    /// Whether it was mounted from the server at `address`.
    func isFrom(_ address: String) -> Bool {
        guard let server = Server(remote) else { return false }
        return server == Server(address: address)
    }

    /// The share's name, as the server spells it.
    var share: String { remote.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    /// Whether it's the whole of a share of that name, on any server. SMB ignores the case of names.
    func isShare(named share: String) -> Bool {
        func clean(_ path: String) -> String { path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() }
        return !clean(share).isEmpty && clean(remote.path(percentEncoded: false)) == clean(share)
    }

    struct Server: Equatable {
        let host: String
        let port: Int

        /// `address` as it's written in a URL, where IPv6 goes in brackets.
        static func inURL(_ address: String) -> String {
            let isBareIPv6 = address.count { $0 == ":" } > 1 && !address.hasPrefix("[")
            return isBareIPv6 ? "[\(address)]" : address
        }

        /// The server at `address`: a host or `host:port`, where IPv6 may go without brackets. Nil for
        /// anything else, such as an address half typed.
        static func url(address: String) -> URL? {
            guard let url = URL(string: "smb://\(inURL(address))"), let host = url.host(), !host.isEmpty,
                  url.user() == nil, url.path().isEmpty, url.query() == nil, url.fragment() == nil
            else { return nil }
            return url
        }

        init?(address: String) {
            guard let url = Self.url(address: address) else { return nil }
            self.init(url)
        }

        init?(_ url: URL) {
            guard url.scheme?.lowercased() == "smb", var host = url.host(percentEncoded: false)?.lowercased() else { return nil }
            if host.hasSuffix(".") { host.removeLast() }
            // Finder's sidebar mounts by Bonjour service, whose name is the server's `.local` name,
            // except that only the service's can have spaces.
            let service = "._smb._tcp.local"
            if host.hasSuffix(service) { host = host.dropLast(service.count).replacingOccurrences(of: " ", with: "-") + ".local" }
            guard !host.isEmpty else { return nil }
            self.host = host
            port = url.port ?? 445
        }
    }
}

#if os(macOS)
nonisolated extension SMBMount {
    /// Asked of the system's own table, without waiting on any server, as it's asked for every file:
    /// about 0.1 ms, against 1.7 ms for `FileManager.mountedVolumeURLs`.
    static func current() -> [SMBMount] {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        defer { free(table) }
        guard let table, count > 0 else { return [] }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return (0..<Int(count)).compactMap { index in
            guard text(table[index].f_fstypename) == "smbfs" else { return nil }
            let volume = URL(filePath: text(table[index].f_mntonname), directoryHint: .isDirectory)
            guard let remote = try? volume.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting else { return nil }
            return SMBMount(mountPoint: volume, remote: remote)
        }
    }
}

/// A share mounted as a volume, wherever macOS put it. Found afresh each time it's used, as it can
/// be unmounted, and another server's share of the same name mounted in its place.
nonisolated struct MountedShare: NASStore {
    let share: String
    /// Every address of the NAS, at home and away.
    let addresses: [String]
    let user: String
    /// Relative to the share, which counts as connected while it's there.
    let importFolder: String
    /// The addresses to try mounting from now, best first.
    let addressesToTry: @Sendable () async -> [String]
    /// Mounts the share from an address.
    let mount: @Sendable (String) async throws -> Void
    var isReachable: @Sendable (String) async -> Bool = { await NAS.isReachable($0) }
    var mounts: @Sendable () -> [SMBMount] = SMBMount.current

    /// A share of the same name is mounted, and after trying to mount the NAS's own it's still the only one.
    struct OtherServer: NeedsUser {
        let share: String
        let host: String
        var errorDescription: String? {
            "The “\(share)” share connected to this Mac is from \(host), which doesn't match the NAS in Settings. Eject it in Finder, and Takeup will connect to yours."
        }
    }

    private func missingFolder() async -> MissingImportFolder? {
        guard let volume else { return nil }
        return await MissingImportFolder.look(for: importFolder, in: share) { folder in
            let path = volume.root.appending(path: folder).path(percentEncoded: false)
            return try await Concurrently.probing(volume.probed) { try FileManager.default.contentsOfDirectory(atPath: path) }
        }
    }

    private var volume: MountedNAS? {
        SMBMount.mountPoint(of: share, at: addresses, user: user, among: mounts())
            .map { MountedNAS(root: $0, importFolder: importFolder) }
    }

    func connected() throws -> MountedNAS {
        guard let volume else { throw UploadProblem.NotConnected() }
        return volume
    }

    var isConnected: Bool { volume?.isConnected == true }
    var probed: String? { volume?.probed }

    func connect() async throws {
        if try await askConnected() { return }
        if let missing = await missingFolder() { throw missing }
        var wasMounted = false
        var problem: (any Error)?
        for address in await addressesToTry() where await isReachable(address) {
            do {
                try await mount(address)
            } catch {
                // Away from home, another machine can answer at the home address.
                if problem == nil || problem is UploadProblem.NotConnected { problem = error }
                continue
            }
            wasMounted = true
            if try await askConnected() { return }
            if let missing = await missingFolder() { throw missing }
        }
        if wasMounted, volume == nil, let other = mounts().first(where: { $0.isShare(named: share) }) {
            throw OtherServer(share: share, host: other.remote.host(percentEncoded: false) ?? "another server")
        }
        throw problem ?? UploadProblem.NotConnected()
    }

    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? {
        let volume = try connected()
        if let item = try await volume.item(at: path) { return item }
        // Gone from the share, rather than with it.
        guard try connected().root == volume.root, try await volume.askConnected() else { throw UploadProblem.NotConnected() }
        return nil
    }
    func contents(of folder: String) async throws -> [NASItem] { try await connected().contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await connected().fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await connected().hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await connected().upload(file, to: path, hash: hash, progress: progress)
    }
    func fileURL(of path: String) -> URL? { volume?.fileURL(of: path) }
}
#endif
