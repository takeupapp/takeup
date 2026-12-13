// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Confirms card files against their copies on the NAS itself. A copy counts when a fresh listing
/// shows it at the same size and its store's fingerprint (for SMB, a sample of its start, middle
/// and end, so the EXIF header too) matches the card file's.
///
/// Opening a file over SMB is most of the cost (measured: about 40 ms a file, against about 1 ms
/// a file to list a folder), so each NAS file's fingerprint is remembered with its size and
/// modification date, per destination, and only read again once either changes.
nonisolated enum NASCheck {
    struct Request: Sendable {
        let file: CardFile
        /// Paths relative to the share that might hold a copy.
        let candidates: [String]
    }

    /// One shot's files, each with where its copies might be.
    struct Shot: Sendable {
        let item: MediaItem
        let candidates: [URL: [String]]
    }

    /// The copy at `target` of each of the shots' files that has one. A sidecar's counts only beside
    /// a copy of its own shot: cameras use each name again, and another shot's edit can be the same
    /// to the byte.
    @concurrent
    static func run(_ shots: [Shot], at target: NAS.Target = NAS.target(for: nil)) async -> [URL: String] {
        func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        func requests(_ shot: Shot, _ files: [CardFile]) -> [Request] {
            files.map { Request(file: $0, candidates: shot.candidates[$0.url] ?? []) }
        }
        var found = await run(shots.flatMap { shot in requests(shot, shot.item.files.filter { !$0.isSidecar }) }, at: target)

        struct Sidecar {
            let request: Request
            let owners: [Request]
            let beside: Set<String>
        }
        let sidecars = shots.flatMap { shot in
            shot.item.files.filter(\.isSidecar).map { file in
                let owners = requests(shot, shot.item.owners(of: file))
                let beside = Set(owners.compactMap { found[$0.file.url].map(folder) })
                let near = beside.union(owners.flatMap(\.candidates).map(folder))
                let candidates = (shot.candidates[file.url] ?? []).filter { near.contains(folder($0)) }
                return Sidecar(
                    request: Request(file: file, candidates: candidates.filter { beside.contains(folder($0)) } + candidates.filter { !beside.contains(folder($0)) }),
                    owners: owners, beside: beside
                )
            }
        }
        let copies = await run(sidecars.map(\.request), at: target)
        for sidecar in sidecars {
            guard let copy = copies[sidecar.request.file.url] else { continue }
            if !sidecar.beside.contains(folder(copy)) {
                // The shot is in two places, and this is beside the copy that wasn't looked at.
                let there = sidecar.owners.map { Request(file: $0.file, candidates: $0.candidates.filter { folder($0) == folder(copy) }) }
                guard await !run(there, at: target).isEmpty else { continue }
            }
            found[sidecar.request.file.url] = copy
        }
        return found
    }

    /// The copy at `target` of each requested file that has one. Nothing is confirmed away from
    /// the NAS.
    @concurrent
    static func run(_ requests: [Request], at target: NAS.Target = NAS.target(for: nil)) async -> [URL: String] {
        let requests = requests.filter { !$0.candidates.isEmpty }
        guard !requests.isEmpty, await target.store.checkConnected() else { return [:] }

        // Each call given up on leaves a thread behind, so nothing more is asked after the first.
        let hasStalled = Flag()
        let folders = Set(requests.flatMap { $0.candidates.map { ($0 as NSString).deletingLastPathComponent } })
        let listings = await Concurrently.map(Array(folders)) { folder in (folder, await stamps(in: folder, at: target, hasStalled)) }
        var found: [String: Stamp] = [:]
        for (folder, listing) in listings {
            for (name, stamp) in listing { found[NASPath.join(folder, name)] = stamp }
        }
        let stamps = found

        let results = await Concurrently.map(requests) { request -> (URL, String)? in
            let present = request.candidates.compactMap { path in
                stamps[path].flatMap { $0.size == request.file.size ? (path, $0) : nil }
            }
            guard !present.isEmpty, let card = try? target.store.localFingerprint(of: request.file.url) else { return nil }
            for (path, stamp) in present {
                guard let copy = await fingerprint(of: path, stamp: stamp, at: target, hasStalled), target.store.isSame(copy, as: card) else { continue }
                return (request.file.url, path)
            }
            return nil
        }
        samples.save()
        if hasStalled.isSet { ActivityLog.problem("nas", "The check was cut short as \(target.key) stopped answering, so files there may be shown as new") }
        return Dictionary(results.compactMap { $0 }, uniquingKeysWith: { a, _ in a })
    }

    /// Records the fingerprint of a file just uploaded to `path` at `target`, from its staged
    /// copy here, so the first check of it costs no read of the NAS. `saveRemembered` keeps it.
    static func remember(_ path: String, fingerprintOf staged: URL, at target: NAS.Target) async {
        guard let item = try? await target.store.item(at: path),
              let fingerprint = try? target.store.localFingerprint(of: staged) else { return }
        samples.set(path, at: target.key, SampleCache.Entry(stamp: Stamp(size: item.size, modified: item.modified), fingerprint: fingerprint))
    }

    /// Apart from `remember`, as it writes the fingerprints of the whole library: 61 ms for 17,000.
    @concurrent
    static func saveRemembered() async { samples.save() }

    struct Stamp: Codable, Hashable, Sendable {
        let size: Int64
        let modified: Date
    }

    private static var samples: SampleCache { perPlace.value }
    private static let perPlace = PerPlace { SampleCache() }

    private static func fingerprint(of path: String, stamp: Stamp, at target: NAS.Target, _ hasStalled: Flag) async -> String? {
        if let known = samples.get(path, at: target.key), known.stamp == stamp { return known.fingerprint }
        guard let fingerprint = await ask(unless: hasStalled, { try await target.store.fingerprint(of: path) }) else { return nil }
        samples.set(path, at: target.key, SampleCache.Entry(stamp: stamp, fingerprint: fingerprint))
        return fingerprint
    }

    private static func ask<T>(unless hasStalled: Flag, _ question: () async throws -> T) async -> T? {
        guard !hasStalled.isSet else { return nil }
        do {
            return try await question()
        } catch {
            if error is Concurrently.Stalled { hasStalled.set(true) }
            return nil
        }
    }

    /// File names in a folder on the share with their sizes and modification dates, in one listing.
    private static func stamps(in folder: String, at target: NAS.Target, _ hasStalled: Flag) async -> [String: Stamp] {
        let contents = await ask(unless: hasStalled) { try await target.store.contents(of: folder) } ?? []
        var stamps: [String: Stamp] = [:]
        for item in contents where !item.isDirectory {
            stamps[item.name] = Stamp(size: item.size, modified: item.modified)
        }
        return stamps
    }
}

/// Fingerprints of NAS files by destination key (`Destination.key(testMode:)`), then path, saved
/// between launches. One saved before destinations existed, by path alone, isn't read: which share
/// it came from can't be told.
nonisolated final class SampleCache: Sendable {
    struct Entry: Codable, Sendable {
        let stamp: NASCheck.Stamp
        let fingerprint: String
    }

    private struct State {
        var entries: [String: [String: Entry]]
        var hasChanged = false
    }

    private let state: Mutex<State>
    /// Held from taking what to write until it's written, so an older save never lands on a newer one.
    private let saving = Mutex(())
    private let url: URL

    init(url: URL = AppPaths.support.appending(path: "nas-samples.json")) {
        self.url = url
        state = Mutex(State(entries: JSONFile.read([String: [String: Entry]].self, from: url) ?? [:]))
    }

    func get(_ path: String, at destination: String) -> Entry? { state.withLock { $0.entries[destination]?[path] } }
    func set(_ path: String, at destination: String, _ entry: Entry) {
        state.withLock { state in
            state.entries[destination, default: [:]][path] = entry
            state.hasChanged = true
        }
    }

    func save() {
        saving.withLock { _ in
            let changed = state.withLock { state -> [String: [String: Entry]]? in
                guard state.hasChanged else { return nil }
                state.hasChanged = false
                return state.entries
            }
            guard let changed else { return }
            do { try JSONFile.write(changed, to: url) } catch { state.withLock { $0.hasChanged = true } }
        }
    }
}
