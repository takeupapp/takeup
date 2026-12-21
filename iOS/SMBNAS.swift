// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AMSMB2
import CryptoKit
import Foundation
import Synchronization

/// The share reached over SMB, as an iPad can't mount it. Tries the NAS's addresses in the order
/// `addresses` gives when connecting. Signs in with the password kept in the Keychain (see
/// `NASPasswords`).
///
/// The work is done off the caller's actor, usually the main one: an upload hashes a whole file, and
/// letting go of a connection says goodbye to the NAS, which waits out `stallLimit` if it's stalled.
nonisolated final class SMBNAS: NASStore {
    let addresses: @Sendable () async -> [String]
    let share: String
    let user: String
    /// Relative to the share. A server without it isn't the NAS, as another machine can answer at the
    /// same address away from home, with a share of the same name and letting anyone in.
    let importFolder: String
    /// Signs in with this rather than the saved password, as when checking a password before
    /// it's saved.
    private let password: String?
    let savedPassword: @Sendable () -> String?
    private let stallLimit: Duration
    private let network: Network

    /// What connecting asks of the network, for tests to stand in for.
    struct Network: Sendable {
        var isReachable: @Sendable (_ address: String) async -> Bool = { await NAS.isReachable($0) }
        var signIn: @Sendable (_ manager: SMB2Manager, _ share: String, _ address: String) async throws -> Void = { manager, share, _ in
            try await manager.connectShare(name: share)
        }
        var echo: @Sendable (SMB2Manager) async throws -> Void = { try await $0.echo() }
        var hasFolder: @Sendable (_ manager: SMB2Manager, _ folder: String, _ address: String) async throws -> Bool = { manager, folder, _ in
            do {
                return SMBNAS.item(try await manager.attributesOfItem(atPath: folder), name: folder).isDirectory
            } catch let error as POSIXError where error.code == .ENOENT {
                return false
            }
        }
        var names: @Sendable (_ manager: SMB2Manager, _ folder: String, _ address: String) async throws -> [String] = { manager, folder, _ in
            try await manager.contentsOfDirectory(atPath: folder).compactMap { $0[.nameKey] as? String }
        }
    }

    private struct Connection {
        var manager: SMB2Manager?
        var host: String?
        /// The last attempt to connect, if it failed.
        var failure: (error: any Error, at: ContinuousClock.Instant)?
    }

    private let connection = Mutex(Connection())
    private let leftovers = Leftovers<String>(lostConnection: SMBNAS.lostConnection)
    /// Refused sign-ins, by address and password, which aren't sent again by themselves: uploads keep
    /// trying to connect, and some NASes block a device after a few wrong passwords.
    private let refused = Mutex<[[String]: (error: any Error, until: ContinuousClock.Instant?)]>([:])
    /// A wrong password reads the same as a connection that dropped (see `SMBShares.signInRefused`), and a
    /// share can be opened to the user at any time, so only a plain refusal of the password lasts.
    private static let unclearRefusalStands: Duration = .seconds(120)
    /// One connection attempt at a time; the index, the check and the uploads all ask at once.
    private let connecting = AsyncSemaphore(limit: 1)
    /// How long a failed attempt to connect stands for the requests that follow it.
    private static let failureStands: Duration = .seconds(5)

    init(addresses: @escaping @Sendable () async -> [String], share: String, user: String, importFolder: String = "", password: String? = nil,
         savedPassword: @escaping @Sendable () -> String? = { nil }, stallLimit: Duration = NAS.stallLimit, network: Network = Network()) {
        self.addresses = addresses
        self.share = share
        self.user = user
        self.importFolder = importFolder
        self.password = password
        self.savedPassword = savedPassword
        self.stallLimit = stallLimit
        self.network = network
    }

    var isConnected: Bool { connection.withLock { $0.manager != nil } }

    deinit { disconnect() }

    /// Work begins with this, after however long with nothing asked of the NAS, so a connection made
    /// earlier is tried first. The NAS closes idle ones, as does the iPad when Takeup is suspended, and
    /// only a request finds out.
    func connect() async throws {
        try await connect(unlessFailedSince: .now, tryingIt: true)
    }

    /// Throws the last attempt's error if it failed after `cutoff`. Otherwise the requests waiting
    /// on a stalled NAS would each sign in and wait out `stallLimit`, one after another.
    @concurrent
    private func connect(unlessFailedSince cutoff: ContinuousClock.Instant, tryingIt: Bool = false) async throws {
        try await connecting.run {
            if tryingIt { await forgetIfClosed() }
            if isConnected { return }
            if let failure = connection.withLock({ $0.failure }), failure.at >= cutoff { throw failure.error }
            do {
                try await signIn()
            } catch {
                connection.withLock { $0.failure = (error, .now) }
                throw error
            }
        }
    }

    private func forgetIfClosed() async {
        guard let manager = connection.withLock({ $0.manager }) else { return }
        do {
            try await network.echo(manager)
        } catch {
            connection.withLock { if $0.manager === manager { $0 = Connection() } }
            ActivityLog.note("nas", "The connection to the NAS had closed: \(localized: error)")
        }
    }

    private func signIn() async throws {
        guard let password = password ?? savedPassword() else { throw NotSignedIn() }
        var problem: (any Error)?
        for host in await addresses() {
            let attempt = [host, password]
            if let refusal = refused.withLock({ $0[attempt] }), refusal.until.map({ $0 > .now }) ?? true {
                problem = refusal.error
                continue
            }
            guard await network.isReachable(host), let manager = SMB2Manager(address: host, user: user, password: password) else { continue }
            manager.timeout = stallLimit.seconds
            do {
                try await ActivityLog.timed("nas", "Signing in to \(share) on \(host)", expected: .seconds(10)) {
                    try await network.signIn(manager, share, host)
                }
            } catch {
                ActivityLog.problem("nas", "Couldn't sign in to \(share) on \(host) as \(user): \(error)")
                // Away from home, another machine can answer at the home address.
                let found = Self.problem(signingInTo: share, error)
                if found is SignInFailed {
                    let isUnclear = (error as? POSIXError)?.code != .ECONNREFUSED
                    refused.withLock { $0[attempt] = (found, isUnclear ? .now + Self.unclearRefusalStands : nil) }
                }
                if problem == nil || problem is UploadProblem.NotConnected || found is SignInFailed { problem = found }
                continue
            }
            do {
                try await requireImportFolder(manager, on: host)
            } catch {
                ActivityLog.problem("nas", "Couldn't find \(importFolder) in \(share) on \(host): \(localized: error)")
                if problem == nil || problem is UploadProblem.NotConnected { problem = error }
                continue
            }
            connection.withLock { $0 = Connection(manager: manager, host: host) }
            ActivityLog.note("nas", "Connected to \(share) on \(host)")
            return
        }
        throw problem ?? UploadProblem.NotConnected()
    }

    private func requireImportFolder(_ manager: SMB2Manager, on host: String) async throws {
        guard !importFolder.isEmpty else { return }
        do {
            if try await network.hasFolder(manager, importFolder, host) { return }
        } catch let error as POSIXError where Self.lostConnection.contains(error.code) {
            throw UploadProblem.NotConnected()
        }
        throw await MissingImportFolder.look(for: importFolder, in: share) { try await network.names(manager, $0, host) }
            ?? UploadProblem.NotConnected()
    }

    static func problem(signingInTo share: String, _ error: any Error) -> any Error {
        guard let code = (error as? POSIXError)?.code else { return CouldNotOpen(share: share, underlying: error) }
        if SMBShares.signInRefused.contains(code) { return SignInFailed(underlying: error) }
        if lostConnection.contains(code) { return UploadProblem.NotConnected() }
        return CouldNotOpen(share: share, underlying: error)
    }

    func connectForReading() async {
        try? await connect()
    }

    /// Forgets the connection and any refusals, as after the password changes or the user connects by
    /// hand. Requests under way finish on it first.
    func disconnect() {
        refused.withLock { $0 = [:] }
        let manager = connection.withLock { state in
            defer { state = Connection() }
            return state.manager.map(Unmanaged.passRetained)
        }
        guard let manager else { return }
        // Released by hand so that this thread, often the main one, never holds the last reference.
        DispatchQueue.global(qos: .utility).async { manager.release() }
    }

    func item(at path: String) async throws -> NASItem? {
        do {
            return try await perform { manager in
                let attributes = try await manager.attributesOfItem(atPath: path)
                return Self.item(attributes, name: (path as NSString).lastPathComponent)
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
    }

    func contents(of folder: String) async throws -> [NASItem] {
        try await perform { manager in
            try await manager.contentsOfDirectory(atPath: folder).compactMap { entry -> NASItem? in
                guard let name = entry[.nameKey] as? String, !name.hasPrefix(".") else { return nil }
                return Self.item(entry, name: name)
            }
        }
    }

    func fingerprint(of path: String) async throws -> String {
        guard let item = try await item(at: path) else { throw POSIXError(.ENOENT) }
        var pieces: [Data] = []
        for piece in FileTransfer.samplePieces(size: UInt64(item.size)) {
            pieces.append(try await perform { try await $0.contents(atPath: path, range: piece) })
        }
        return FileTransfer.sampleHash(of: pieces)
    }

    /// Mirrors `FileTransfer.copyVerified`: written under a hidden name, read back whole and
    /// checked, and only then renamed into place, so Immich never sees a partial file.
    @concurrent
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        guard try await item(at: path) == nil else { throw FileTransfer.Failure.alreadyExists(name) }
        await removeLeftovers()
        try await makeFolders(folder)
        let partial = NASPath.join(folder, ".\(name).\(UUID().uuidString).part")
        do {
            let sent = Mutex<Int64>(0)
            // Alongside the send, as hashing first would hold it back for a whole read of the file.
            async let sourceHash = Self.hashOfSource(file)
            let started = ContinuousClock.now
            try await step("Sending \(path)") {
                try await perform { manager in
                    // Not `write(stream:)`: its `AsyncInputStream` fails or ends early whenever the send catches up with the
                    // read (amosavian/AMSMB2 at 8d8e19e).
                    try await manager.uploadItem(at: file, toPath: partial) { total in
                        let delta = sent.withLock { sent in
                            defer { sent = total }
                            return total - sent
                        }
                        progress(delta)
                        return true
                    }
                }
            }
            // The file changed since it was hashed, so the copy can't be checked against that.
            let sending = ContinuousClock.now - started
            guard try await sourceHash == hash else { throw FileTransfer.Failure.mismatch(file.lastPathComponent) }
            let readingBack = ContinuousClock.now
            let copied = try await step("Reading back \(path)") { try await self.hash(of: partial) }
            guard copied == hash else { throw FileTransfer.Failure.mismatch(name) }
            // Each part waits for the NAS's answer to the last, so these show how promptly the app is
            // run, which iPadOS slows in the background.
            Self.noteSpeed(of: sent.withLock { $0 }, sending: sending, readingBack: ContinuousClock.now - readingBack)
            try await step("Naming \(path)") { try await perform { try await $0.moveItem(atPath: partial, toPath: path) } }
        } catch {
            leftovers.add(partial)
            await removeLeftovers()
            throw error
        }
    }

    private static func noteSpeed(of bytes: Int64, sending: Duration, readingBack: Duration) {
        func rate(_ time: Duration) -> String {
            let seconds = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
            return Int64(Double(bytes) / max(seconds, 0.001)).formatted(.byteCount(style: .file)) + "/s"
        }
        let size = bytes.formatted(.byteCount(style: .file))
        ActivityLog.note("upload", "Sent \(public: size) at \(public: rate(sending)), read back at \(public: rate(readingBack))")
    }

    @concurrent
    private static func hashOfSource(_ file: URL) async throws -> String {
        try FileTransfer.hash(of: file, isSource: true, checkIn: { try Task.checkCancellation() })
    }

    private func removeLeftovers() async {
        await leftovers.remove { path in try await self.perform { try await $0.removeFile(atPath: path) } }
    }

    /// Runs one step of an upload, saying which one failed in the log.
    private func step<T>(_ name: LogMessage, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            ActivityLog.problem("nas", "\(name) failed: \(localized: error)")
            throw error
        }
    }

    func fileURL(of path: String) -> URL? { nil }

    func hash(of path: String) async throws -> String {
        try await perform { manager in
            let hasher = Mutex(SHA256())
            // Not the `AsyncThrowingStream` `contents(atPath:range:)`: it ends before the file is closed, so renaming the
            // file next can fail with a sharing violation (amosavian/AMSMB2 at 8d8e19e). This one closes it first.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                manager.contents(
                    atPath: path,
                    fetchedData: { _, _, chunk in
                        hasher.withLock { $0.update(data: chunk) }
                        return true
                    },
                    completionHandler: { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    })
            }
            return FileTransfer.hex(hasher.withLock { $0.finalize() })
        }
    }

    // MARK: Helpers

    /// Runs `body` on the connection, connecting first if needed. A lost connection is
    /// forgotten, so the next request connects again.
    @concurrent
    func perform<T: Sendable>(_ body: @Sendable (SMB2Manager) async throws -> T) async throws -> T {
        try await connect(unlessFailedSince: .now - Self.failureStands)
        guard let manager = connection.withLock({ $0.manager }) else { throw UploadProblem.NotConnected() }
        do {
            return try await body(manager)
        } catch let error as POSIXError where Self.lostConnection.contains(error.code) {
            connection.withLock { if $0.manager === manager { $0 = Connection() } }
            ActivityLog.note("nas", "Lost the connection to the NAS: \(localized: error)")
            throw error
        }
    }

    /// `EPERM` is libsmb2 finding the connection closed (see `SMBShares.signInRefused`), and `ENETRESET`
    /// the NAS having dropped the share or the sign-in with the connection left open.
    static let lostConnection: Set<POSIXErrorCode> = [
        .EPERM, .ENOTCONN, .ECONNRESET, .ECONNABORTED, .ETIMEDOUT, .EPIPE, .ENETDOWN, .ENETRESET, .ENETUNREACH, .EHOSTUNREACH, .EHOSTDOWN,
    ]

    /// Makes the folders the layout asks for, in the import folder but not the import folder itself.
    private func makeFolders(_ folder: String) async throws {
        var path = ""
        for component in folder.split(separator: "/") {
            path = path.isEmpty ? String(component) : "\(path)/\(component)"
            if try await item(at: path) != nil { continue }
            guard Self.mayMake(path, importFolder: importFolder) else {
                // Connecting again finds out whether it's gone.
                disconnect()
                throw UploadProblem.NotConnected()
            }
            do {
                try await perform { [path] in try await $0.createDirectory(atPath: path) }
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
    }

    static func mayMake(_ folder: String, importFolder: String) -> Bool {
        !"\(importFolder)/".lowercased().hasPrefix("\(folder)/".lowercased())
    }

    static func item(_ attributes: [URLResourceKey: Any], name: String) -> NASItem {
        NASItem(
            name: name,
            isDirectory: (attributes[.fileResourceTypeKey] as? URLFileResourceType) == .directory,
            size: (attributes[.fileSizeKey] as? Int64) ?? 0,
            modified: (attributes[.contentModificationDateKey] as? Date) ?? .distantPast
        )
    }

    struct NotSignedIn: NeedsUser {
        var errorDescription: String? { "Enter the NAS password in Settings" }
    }

    /// The server let the user in, but not to the share, as when it's been renamed.
    struct CouldNotOpen: NeedsUser {
        let share: String
        let underlying: any Error
        var errorDescription: String? { "The NAS couldn't open the share “\(share)”: \(underlying.localizedDescription)" }
    }

    struct SignInFailed: NeedsUser {
        let underlying: any Error
        var errorDescription: String? { "The NAS didn't accept the user name and password: \(underlying.localizedDescription)" }
    }
}
