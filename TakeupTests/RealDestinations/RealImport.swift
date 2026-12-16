// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import Testing
@testable import Takeup

/// What `Tools/test-destinations.sh` sets up for the suites in this folder, each of which runs only
/// when its variable is set. Servers are only ever on this machine.
nonisolated enum RealDestinations {
    static func value(_ key: String) -> String? { ProcessInfo.processInfo.environment[key] }

    /// `host:port` from `key`, which must be on 127.0.0.1: nothing here may reach a real NAS.
    static func local(_ key: String) throws -> String {
        let address = try #require(value(key), "\(key) isn't set")
        try #require(address.hasPrefix("127.0.0.1:") && UInt16(address.dropFirst(10)) != nil, "\(key) must be 127.0.0.1:<port>, not \(address)")
        return address
    }

    static func folder(_ key: String) throws -> URL {
        let path = try #require(value(key), "\(key) isn't set")
        try #require(path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/"), "\(key) must be in /tmp")
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}

/// The proxy between the tests and the SMB server (`Tools/fault-proxy.py`), told what to do over its
/// control port.
nonisolated struct FaultProxy {
    let control: String

    init(_ key: String = "TAKEUP_TEST_FAULTS") throws { control = try RealDestinations.local(key) }

    @discardableResult
    @concurrent
    func send(_ command: String) async throws -> String {
        let answer = try Self.exchange(command, port: UInt16(control.dropFirst(10))!)
        try #require(!answer.hasPrefix("error"), "The proxy said \(answer) to \(command)")
        return answer
    }

    private static func exchange(_ command: String, port: UInt16) throws -> String {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED) }
        let line = Array("\(command)\n".utf8)
        guard write(socket, line, line.count) == line.count else { throw POSIXError(.EPIPE) }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(socket, &buffer, buffer.count)
            guard count > 0 else { break }
            answer.append(contentsOf: buffer[..<count])
        }
        return String(decoding: answer, as: UTF8.self)
    }

    func reset() async throws { try await send("reset") }

    /// Bytes the server has sent through the proxy since the last reset.
    func sentDown() async throws -> Int64 {
        let words = try await send("stats").split(separator: " ")
        return Int64(words[3]) ?? 0
    }

    /// Every file under the server's `folder`, as the server itself reads it.
    func files(in folder: String) async throws -> [ArrivedFile] {
        try await send("files \(folder)").split(separator: "\n").map { line in
            let parts = line.split(separator: " ", maxSplits: 2)
            return ArrivedFile(path: String(parts[2]), hash: String(parts[0]), size: Int64(parts[1]) ?? -1)
        }
    }
}

/// A file at the destination, hashed there without Takeup's help.
nonisolated struct ArrivedFile: Equatable, CustomStringConvertible {
    let path: String
    let hash: String
    let size: Int64

    var name: String { (path as NSString).lastPathComponent }
    /// A copy still being written or given up on, which only ever has a hidden name.
    var isPartial: Bool { name.hasPrefix(".") && name.hasSuffix(".part") }
    var isHidden: Bool { name.hasPrefix(".") }
    var description: String { "\(path) (\(size) bytes)" }

    /// Every file in `folder`, read and hashed directly.
    static func all(in folder: URL, includingHidden: Bool = true) throws -> [ArrivedFile] {
        let root = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let urls = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: includingHidden ? [] : .skipsHiddenFiles)?.allObjects as? [URL] ?? []
        return try urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.map { url in
            let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
            return ArrivedFile(path: String(path.dropFirst(root.count).drop { $0 == "/" }), hash: try sha256(of: url), size: Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1))
        }
    }
}

/// SHA-256 read straight from the file, apart from `FileTransfer`.
nonisolated func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 8 << 20) }), !chunk.isEmpty {
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// A test card with shots, RAW and JPEG pairs, sidecars and clips, made from the app's sample shots,
/// one clip padded past 50 MB.
nonisolated struct RealCard {
    let url: URL
    /// Card files by path relative to the card, with their hashes.
    let files: [String: String]

    static let bigClip = "TST_0090.MOV"
    static let bigClipSize = 55_000_000

    /// `onlyMedia` leaves the sidecars, RAW files and a clip's extras out, as for Photos.
    static func make(onlyMedia: Bool = false) async throws -> RealCard {
        let url = URL.testFolder.appending(path: "real-\(UUID().uuidString)/SANDCARD", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await TestCardContents.sidecars.fill(url)
        let folder = url.appending(path: "DCIM/100TAKUP", directoryHint: .isDirectory)
        if onlyMedia {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where !["JPG", "MOV"].contains(file.pathExtension) {
                try FileManager.default.removeItem(at: file)
            }
        }
        try pad(folder.appending(path: bigClip), to: bigClipSize)
        return RealCard(url: url, files: try hashes(in: url))
    }

    /// With a `free` box at its end, which players skip, of bytes that never repeat in a way a short
    /// or shifted copy could match.
    private static func pad(_ clip: URL, to size: Int) throws {
        let handle = try FileHandle(forUpdating: clip)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let box = size - Int(end)
        try handle.write(contentsOf: withUnsafeBytes(of: UInt32(box).bigEndian) { Data($0) } + Data("free".utf8))
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var left = box - 8
        while left > 0 {
            var words = [UInt64](repeating: 0, count: min(left, 4 << 20) / 8 + 1)
            for index in words.indices {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                words[index] = state
            }
            let chunk = words.withUnsafeBytes { Data($0) }.prefix(left)
            try handle.write(contentsOf: chunk)
            left -= chunk.count
        }
    }

    private static func hashes(in card: URL) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try ArrivedFile.all(in: card, includingHidden: false).map { ($0.path, $0.hash) })
    }

    /// Whether every file is still there as it was.
    var isIntact: Bool { (try? Self.hashes(in: url)) == files }
    var isErased: Bool { files.keys.allSatisfy { !url.appending(path: $0).fileExists } }
    var hashes: [String] { files.values.sorted() }
}

/// One whole import, with the app's own importer, of a `RealCard` to a real destination.
@MainActor
final class RealImport {
    let card: RealCard
    let live: LiveDestination
    let importer: Importer
    private let rejects: RejectMemory
    private let index: URL

    /// Starts with no imports of other tests' about.
    init(_ card: RealCard, to destination: Destination, store: @escaping @Sendable (Destination) -> any NASStore) throws {
        try #require(Sandbox.root != nil && !Sandbox.isTestMode)
        for folder in [ImportRecord.folder, ImportRecord.staging, RejectedBin.root] where folder.fileExists {
            try FileManager.default.removeItem(at: folder)
        }
        self.card = card
        live = LiveDestination(destination, testMode: false, makeStore: store)
        let scratch = URL.testFolder.appending(path: "import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        rejects = RejectMemory(fileURL: scratch.appending(path: "rejects.json"))
        index = scratch.appending(path: "index.json")
        importer = Importer(target: { [live] in live.target(for: $0) }, retryDelay: .milliseconds(200), eraseSetting: { .afterUpload },
                            notify: { _, _ in }, ejectsCard: { false }, eject: { _ in true })
    }

    var store: any NASStore { live.current.store }
    var job: ImportRecord? { importer.jobs.first }
    var stopped: UploadProblem? { if case .stopped(let problem) = importer.activity { problem } else { nil } }

    /// Copies the card here and leaves it, or has it erased once everything is uploaded and checked.
    /// With `readsCard`, it's uploaded straight from the card, as on a device without room to copy it.
    func run(erasing: Bool, readsCard: Bool = false) async throws {
        importer.startWorking()
        let library = NASIndex(live: live, cacheURL: index)
        await library.refresh()
        let session = CardSession(library: library, rejects: rejects, target: { [live] in live.current })
        await session.open(card.url)
        try #require(!session.items.isEmpty, "The card didn't open")
        var plan = ImportPlan(session: session, target: live.current)
        if readsCard { plan.macFreeBytes = 2_000_000_000 }
        try #require(plan.readsCard == readsCard && plan.hasRoomOnMac)
        importer.start(plan, eraseMode: .afterUpload)
        try await until("the card is copied", timeout: .seconds(120)) { importer.step != .copying }
        try #require(importer.step == .choosing, "Copying ended in \(importer.step)")
        importer.finish(erasing ? .eraseWhenUploaded : .leave)
    }

    var isDone: Bool { importer.pendingJobs.isEmpty && importer.activity == .idle && !importer.waitsToErase }

    /// Everything uploaded and checked, and the card erased if it was to be. With `retrying`, a stop
    /// is retried as the app does when the network changes, which a server on this machine never
    /// makes it do. Once anything is gone from the card, all of it must be at the destination already,
    /// as `arrived` lists it.
    func untilDone(timeout: Duration = .seconds(240), retrying: Bool = false, arrived: (() async throws -> [ArrivedFile])? = nil,
                   sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + timeout
        var retried = ContinuousClock.now
        var checkedErase = false
        while !isDone {
            try #require(ContinuousClock.now < deadline, "The import didn't finish (\(importer.activity)): \(states)", sourceLocation: sourceLocation)
            if retrying, stopped != nil, ContinuousClock.now - retried > .seconds(1) {
                importer.retryAll()
                retried = .now
            }
            if let arrived, !checkedErase, card.files.keys.contains(where: { !card.url.appending(path: $0).fileExists }) {
                checkedErase = true
                expectArrived(try await arrived(), of: card, all: true, sourceLocation: sourceLocation)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Stopped for want of the destination or the user.
    @discardableResult
    func untilStopped(timeout: Duration = .seconds(120)) async throws -> UploadProblem {
        try await until("uploading stops", timeout: timeout, every: .milliseconds(50)) { stopped != nil }
        return try #require(stopped)
    }

    func retire() async { await importer.retire() }

    /// What the import's record says of each file, for a failure's message.
    var states: String { job?.entries.map { "\($0.originalName): \($0.state)" }.joined(separator: ", ") ?? "no import" }
}

/// The files of `card` at a destination, as `arrived` lists them, apart from `others` there before.
/// Every one that has a name the photo library would see must be whole: partial copies only ever have
/// hidden names.
@MainActor
func expectArrived(_ arrived: [ArrivedFile], of card: RealCard, all: Bool, ignoring others: Set<String> = [], sourceLocation: SourceLocation = #_sourceLocation) {
    let named = arrived.filter { !$0.isHidden && !others.contains($0.path) }
    let known = Set(card.hashes)
    for file in named where !known.contains(file.hash) {
        Issue.record("\(file) isn't any card file whole", sourceLocation: sourceLocation)
    }
    if all {
        #expect(named.map(\.hash).sorted() == card.hashes, "Not every card file arrived once: \(named.map(\.path).sorted())", sourceLocation: sourceLocation)
    }
}

@MainActor
func expectNoPartials(_ arrived: [ArrivedFile], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(arrived.filter(\.isPartial).isEmpty, "Partial copies were left: \(arrived.filter(\.isPartial))", sourceLocation: sourceLocation)
}

/// A destination on the share given, importing to `folder` in it.
nonisolated func smbDestination(share: String, folder: String) -> Destination {
    var settings = NASSettings()
    settings.homeAddress = "nas.invalid"
    settings.share = share
    settings.importFolder = folder
    return Destination(smb: settings)
}

extension FaultProxy {
    /// A folder of the server's `share` folder for one test, as the share's path for it.
    func freshFolder(in share: String) async throws -> String {
        let name = "Run-\(UUID().uuidString)"
        try await send("mkdir \(share)/\(name)")
        return name
    }

    /// What's in `folder` of the server's `share` folder, by paths relative to it.
    func files(in share: String, folder: String) async throws -> [ArrivedFile] {
        try await files(in: share).filter { $0.path.hasPrefix("\(folder)/") }.map {
            ArrivedFile(path: String($0.path.dropFirst(folder.count + 1)), hash: $0.hash, size: $0.size)
        }
    }
}
