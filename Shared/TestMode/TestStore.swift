// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import CryptoKit
import Foundation

/// A destination in Test Mode: the one that's set up, reached as ever, with everything kept to its
/// `TestArea` and noted in the ledger before it's written.
nonisolated struct TestStore: NASStore {
    let base: any TestFilesStore
    let area: TestArea
    let ledger: TestLedger

    init(_ base: any TestFilesStore, for destination: Destination, ledgers: TestLedgers = .shared) {
        self.base = base
        area = TestArea(destination, device: ledgers.device)
        ledger = ledgers.ledger(for: destination)
    }

    var isConnected: Bool { !TestFaults.isAway && base.isConnected }
    func connect() async throws {
        try TestFaults.asking()
        try await base.connect()
    }
    func connectForReading() async { await base.connectForReading() }
    func disconnect() { base.disconnect() }
    var copiesStayHere: Bool { base.copiesStayHere }
    var datesFolders: Bool { base.datesFolders }
    var probed: String? { base.probed }
    var folder: FolderStore? { base.folder }

    func item(at path: String) async throws -> NASItem? { try await base.item(at: place(of: path)) }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: place(of: folder)) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: place(of: path)) }
    func isSame(_ there: String, as here: String) -> Bool { base.isSame(there, as: here) }
    func hash(of path: String) async throws -> String { try await base.hash(of: place(of: path)) }
    func fileURL(of path: String) -> URL? { (try? area.path(for: path)).flatMap(base.fileURL) }

    private func place(of path: String) throws -> String {
        try TestFaults.asking()
        return try area.path(for: path)
    }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let path = try area.path(for: path)
        let name = (path as NSString).lastPathComponent
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
        let progress = try await TestFaults.sending(name, size: size, progress: progress)
        try await prepare((path as NSString).deletingLastPathComponent)
        // Anything there is something else's, and isn't to be noted as Test Mode's.
        guard try await base.item(at: path) == nil else { throw FileTransfer.Failure.alreadyExists(name) }
        let isKnown = ledger.file(path) != nil
        try ledger.sending(path, size: size, hash: hash)
        do {
            try await base.upload(file, to: path, hash: hash, progress: progress)
        } catch let error as FileTransfer.Failure {
            // Unless it's an earlier try of this one that got there after all.
            if case .alreadyExists = error, !isKnown { try? ledger.gone(path) }
            throw error
        }
        do {
            try ledger.arrived(path)
        } catch {
            // It's known of from before it was sent.
            ActivityLog.problem("test", "Couldn't note that \(path) arrived: \(error)")
        }
    }

    /// Makes the folders down to `folder`, leaving a marker in each so that it's known again.
    private func prepare(_ folder: String) async throws {
        try await base.requirePlain(folder)
        if let known = ledger.folder(folder), known.isMarked, try await holdsMarker(known) { return }
        for path in area.folders(to: folder) {
            var entry: TestLedger.Folder
            var replacing: TestLedger.Folder?
            if let known = ledger.folder(path), !known.isMarked {
                // Cut off before it was marked, so nothing has been put in it.
                if try await holdsMarker(known) {
                    try ledger.marked(path)
                    continue
                }
                entry = known
            } else {
                if let known = ledger.folder(path), try await holdsMarker(known) { continue }
                // New, or no longer the folder it was: what's in it now isn't Test Mode's.
                entry = TestLedger.Folder(path: path, id: UUID().uuidString, isMade: try await base.item(at: path) == nil)
                replacing = ledger.folder(path)
                try ledger.add(entry)
            }
            let marker = TestMarker(entry, device: area.device)
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).marker")
            try marker.contents.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            var isPlaced = false
            defer { if !isPlaced, let replacing { try? ledger.add(replacing) } }
            do {
                try await base.upload(file, to: marker.path, hash: marker.hash) { _ in }
            } catch FileTransfer.Failure.alreadyExists {
                // One of this device's from a ledger that has been lost, or a copy of a whole folder. It can't
                // be told apart from this one, so nothing put here could be taken away again.
                throw Unmarkable(folder: path, marker: marker.name)
            } catch let error as any NeedsUser {
                throw error
            } catch {
                // Some servers refuse every name that starts with a dot.
                guard path == area.own, (path as NSString).lastPathComponent == Destination.hiddenTestFolder, await base.checkConnected() else { throw error }
                if let code = UploadProblem.posixCode(in: error as NSError), [.ENOSPC, .EDQUOT, .EROFS].contains(code) { throw error }
                throw HiddenRefused(reason: error.localizedDescription)
            }
            isPlaced = true
            try ledger.marked(path)
        }
    }

    struct Unmarkable: NeedsUser {
        let folder: String
        let marker: String
        var errorDescription: String? { "Test Mode can't use the folder “\(folder)”, as it has a file “\(marker)” from earlier tests that Takeup has no record of. Delete that folder, or turn off Test Mode." }
    }

    struct OnlineOnly: NeedsUser {
        let folder: String
        var errorDescription: String? { "Test Mode's folder “\(folder)” is online only. Download it, or turn off Test Mode." }
    }

    struct HiddenRefused: NeedsUser {
        let reason: String
        var errorDescription: String? { "Test Mode couldn't make its hidden folder there. In Settings → Testing, turn off “Hide the folder” and try again. (\(reason))" }
    }

    private func holdsMarker(_ folder: TestLedger.Folder) async throws -> Bool {
        let marker = TestMarker(folder, device: area.device)
        guard let item = try await base.item(at: marker.path), !item.isDirectory, item.size == Int64(marker.contents.count) else { return false }
        if item.isOnlineOnly { throw OnlineOnly(folder: folder.path) }
        return try await base.hash(of: marker.path) == marker.hash
    }
}

/// The hidden file Test Mode leaves in each folder it writes to. Whatever has become of the path since,
/// a folder that doesn't hold it isn't one whose files Test Mode may delete.
nonisolated struct TestMarker: Sendable {
    let folder: String
    let name: String
    let id: String

    init(_ folder: TestLedger.Folder, device: String) {
        self.folder = folder.path
        // Two devices can share a folder on a test share.
        name = ".takeup-test-files-\(device)"
        id = folder.id
    }

    var path: String { NASPath.join(folder, name) }
    var contents: Data { Data("Takeup put this here in Test Mode, to know this folder again. \(id)\n".utf8) }
    var hash: String { FileTransfer.hex(SHA256.hash(data: contents)) }
}

/// What became of a file Test Mode was to delete.
nonisolated enum TestRemoval: Equatable, Sendable {
    case removed
    case missing
    /// It isn't what Test Mode put there, so it was left.
    case changed
    /// Its folder isn't the one Test Mode wrote to, so nothing in it was touched.
    case elsewhere
    /// With a cloud service, so it can't be compared without downloading it.
    case onlineOnly
}

/// What Test Mode needs of a store to take its files away again. Each call makes sure for itself that the
/// folder is the one that was marked, and that the file is the one that was written.
nonisolated protocol TestFilesStore: NASStore {
    /// Throws if a link stands anywhere in `folder`, through which files would land somewhere else.
    func requirePlain(_ folder: String) async throws
    /// Deletes the file if it's still the one in the ledger, read in full.
    func removeTestFile(_ file: TestLedger.File, in marker: TestMarker) async throws -> TestRemoval
    /// Deletes what's left of copies of `file` that were cut off.
    func removeCutOffCopies(of file: TestLedger.File, in marker: TestMarker) async throws
    /// Takes the marker away, with any part of one that was cut off, then the folder too if it's `isOurs` and has nothing else in it. `isClosing` if
    /// the marker may be gone already. False if the folder stays.
    func removeTestFolder(_ marker: TestMarker, isOurs: Bool, isClosing: Bool) async throws -> Bool
}

nonisolated extension TestFilesStore {
    func requirePlain(_ folder: String) async throws {}
}

nonisolated enum TestFiles {
    /// Whether anything may be deleted at a destination: only in Test Mode itself, and by its tests.
    static var mayBeRemoved: Bool { Sandbox.launchedInTestMode || ProcessInfo.isRunningTests }

    struct NotInTestMode: Error {}

    static func requireTestMode() throws {
        guard mayBeRemoved else { throw NotInTestMode() }
    }

    /// Whether `name` is what an upload of `file` goes by until it's whole; see `FileTransfer.copyVerified`.
    static func isCutOffCopy(_ name: String, of file: String) -> Bool {
        guard name.hasPrefix(".\(file)."), name.hasSuffix(".part") else { return false }
        return UUID(uuidString: String(name.dropFirst(file.count + 2).dropLast(5))) != nil
    }
}
#endif
