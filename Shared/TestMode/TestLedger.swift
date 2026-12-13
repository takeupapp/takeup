// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import CryptoKit
import Foundation
import Synchronization

/// Everything Test Mode has put at one destination and not taken away again. What isn't in here is never
/// deleted.
///
/// A line is added before each file is sent and once it has arrived, so that after a quit or a crash the
/// file is known of whichever side of it that came.
nonisolated final class TestLedger: Sendable {
    struct File: Codable, Equatable, Sendable {
        /// From the share or folder's top, as the store itself has it.
        let path: String
        let size: Int64
        let hash: String
        /// False from before it's sent until it has arrived.
        var hasArrived = false
        /// Whether an earlier try at sending it was cut off, which can have left part of it behind.
        var wasCutOff = false
        /// Why it couldn't be removed, though it's still Test Mode's.
        var problem: String?

        var folder: String { (path as NSString).deletingLastPathComponent }
        var name: String { (path as NSString).lastPathComponent }
    }

    struct Folder: Codable, Equatable, Sendable {
        let path: String
        /// What the marker in it holds, which says it's still the folder that was written to.
        let id: String
        /// Not there before.
        let isMade: Bool
        var isMarked = false
        /// Its marker is being taken away, after which the folder goes too.
        var isClosing = false
    }

    private enum Event: Codable {
        case destination(Destination)
        case folder(Folder)
        case marked(path: String)
        case closing(path: String)
        case closed(path: String)
        case sending(File)
        case arrived(path: String)
        case stuck(path: String, problem: String)
        case gone(path: String)
        case removing(Bool)
    }

    private struct State {
        var files: [String: File] = [:]
        var folders: [String: Folder] = [:]
        /// Folders whose marker has gone, until another one is in place.
        var replaced: [String: Folder] = [:]
        /// Being removed, which carries on after a quit.
        var isRemoving = false
        var isSaved = false
    }

    let destination: Destination
    private let url: URL
    private let state: Mutex<State>

    init(_ destination: Destination, at url: URL) {
        self.destination = destination
        self.url = url
        state = Mutex(State())
    }

    /// Nil if it doesn't say what destination it's about, without which there's nothing to be done with it.
    init?(reading url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var state = State(), destination: Destination?
        state.isSaved = true
        // One cut off by a crash as it was written is left out: it was the last.
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let event = try? JSONDecoder().decode(Event.self, from: line) else { continue }
            if case .destination(let found) = event { destination = found } else { Self.apply(event, to: &state) }
        }
        guard let destination else { return nil }
        self.destination = destination
        self.url = url
        self.state = Mutex(state)
    }

    var files: [File] { state.withLock { $0.files.values.sorted { $0.path < $1.path } } }
    /// Innermost first, as they can be removed.
    var folders: [Folder] { state.withLock { $0.folders.values.sorted { ($0.path.count, $0.path) > ($1.path.count, $1.path) } } }
    var isEmpty: Bool { state.withLock { $0.files.isEmpty && $0.folders.isEmpty } }
    var isRemoving: Bool { state.withLock { $0.isRemoving } }
    func file(_ path: String) -> File? { state.withLock { $0.files[path] } }
    func folder(_ path: String) -> Folder? { state.withLock { $0.folders[path] } }

    func add(_ folder: Folder) throws { try note(.folder(folder)) }
    func marked(_ path: String) throws { try note(.marked(path: path)) }
    func closing(_ path: String) throws { try note(.closing(path: path)) }
    func closed(_ path: String) throws { try note(.closed(path: path)) }
    func sending(_ path: String, size: Int64, hash: String) throws { try note(.sending(File(path: path, size: size, hash: hash))) }
    func arrived(_ path: String) throws { try note(.arrived(path: path)) }
    func stuck(_ path: String, _ problem: String) throws { try note(.stuck(path: path, problem: problem)) }
    func gone(_ path: String) throws { try note(.gone(path: path)) }
    func setRemoving(_ isRemoving: Bool) throws {
        if self.isRemoving != isRemoving { try note(.removing(isRemoving)) }
    }

    /// Forgets everything, leaving it all where it is.
    func forget() {
        state.withLock { state in
            try? FileManager.default.removeItem(at: url)
            state = State()
        }
    }

    /// Deletes the file once there's nothing left in it.
    func discardIfEmpty() {
        state.withLock { state in
            guard state.files.isEmpty, state.folders.isEmpty else { return }
            try? FileManager.default.removeItem(at: url)
            state = State()
        }
    }

    private func note(_ event: Event) throws {
        try state.withLock { state in
            if !state.isSaved {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.line(.destination(destination)).write(to: url, options: .atomic)
                state.isSaved = true
            }
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seekToEnd()
            // After one cut off partway, this starts afresh.
            try file.write(contentsOf: Data("\n".utf8) + Self.line(event))
            try file.synchronize()
            Self.apply(event, to: &state)
        }
    }

    private static func line(_ event: Event) throws -> Data { try JSONEncoder().encode(event) }

    private static func apply(_ event: Event, to state: inout State) {
        switch event {
        case .destination: break
        case .folder(let folder):
            if let old = state.folders[folder.path], old.id != folder.id, old.isMarked { state.replaced[folder.path] = old }
            if state.replaced[folder.path]?.id == folder.id { state.replaced[folder.path] = nil }
            state.folders[folder.path] = folder
        case .marked(let path):
            state.folders[path]?.isMarked = true
            // It's another folder, and what was in it before isn't Test Mode's. Those inside it have markers of their own.
            if state.replaced.removeValue(forKey: path) != nil { state.files = state.files.filter { $0.value.folder != path } }
        case .closing(let path): state.folders[path]?.isClosing = true
        case .closed(let path): state.folders[path] = nil
        case .sending(var file):
            file.wasCutOff = state.files[file.path] != nil
            state.files[file.path] = file
        case .arrived(let path): state.files[path]?.hasArrived = true
        case .stuck(let path, let problem): state.files[path]?.problem = problem
        case .gone(let path): state.files[path] = nil
        case .removing(let isRemoving): state.isRemoving = isRemoving
        }
    }
}

/// The ledgers of every destination Test Mode has been used with, kept with its other data.
nonisolated final class TestLedgers: Sendable {
    /// Beside what `AppPaths` keeps, which moves with sample shots.
    static let shared = TestLedgers(folder: (Sandbox.launchRoot ?? FileManager.default.temporaryDirectory)
        .appending(path: "Application Support/Test Files", directoryHint: .isDirectory))

    /// Names this device's folder among the test files, e.g. `Mac-3F2A1C`.
    let device: String
    private let folder: URL
    private let ledgers: Mutex<[String: TestLedger]>

    init(folder: URL) {
        self.folder = folder
        let name = folder.appending(path: "device")
        if let saved = try? String(contentsOf: name, encoding: .utf8), TestArea.isPlain(saved), !saved.contains("/") {
            device = saved
        } else {
            device = "\(Device.name)-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(device.utf8).write(to: name, options: .atomic)
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        ledgers = Mutex(Dictionary(files.filter { $0.pathExtension == "jsonl" }.compactMap { file in
            TestLedger(reading: file).map { ($0.destination.key(testMode: true), $0) }
        }, uniquingKeysWith: { a, _ in a }))
    }

    func ledger(for destination: Destination) -> TestLedger {
        let key = destination.key(testMode: true)
        return ledgers.withLock { ledgers in
            if let known = ledgers[key] { return known }
            let name = FileTransfer.hex(SHA256.hash(data: Data(key.utf8))).prefix(16)
            let url = folder.appending(path: "\(name).jsonl")
            // One that couldn't be read is still the only record there is.
            if url.fileExists {
                let aside = folder.appending(path: "\(name)-\(UUID().uuidString.prefix(6)).unreadable")
                ActivityLog.problem("test", "A record of test files couldn't be read, so they'll stay where they are; it's now \(aside.lastPathComponent)")
                try? FileManager.default.moveItem(at: url, to: aside)
            }
            let ledger = TestLedger(destination, at: url)
            ledgers[key] = ledger
            return ledger
        }
    }

    /// Those with anything in them.
    var all: [TestLedger] {
        ledgers.withLock { $0.sorted { $0.key < $1.key }.map(\.value) }.filter { !$0.isEmpty }
    }
}
#endif
