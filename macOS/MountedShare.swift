// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated extension SMBMount {
    /// Asked of the system's own table, without waiting on any server, as it's asked for every file:
    /// about 0.1 ms, against 1.7 ms for `FileManager.mountedVolumeURLs`.
    static func current() -> [SMBMount] {
        FileSystem.mounted().compactMap { system in
            guard system.type == "smbfs" else { return nil }
            let volume = URL(filePath: system.mountPoint, directoryHint: .isDirectory)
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

nonisolated extension MountedNAS {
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
        // Handed over as an argument, so nothing in the address is ever read as script.
        script.arguments = ["-e", "on run argv", "-e", "mount volume (item 1 of argv)", "-e", "end run", "--", shareURL]
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            script.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try script.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        if status == 0 {
            ActivityLog.note("import", "Mounted \(shareURL)")
        } else {
            ActivityLog.problem("import", "Couldn't mount \(shareURL), or it was cancelled: status \(public: status)")
        }
    }
}
