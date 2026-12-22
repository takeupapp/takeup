// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A finished import opened from the Imports panel, shown read-only: what went to the NAS, and
/// the rejects still in the Rejected bin, which can be recovered.
nonisolated struct PastImport: Equatable {
    let job: ImportRecord.ID
    let cardName: String
    let started: Date
    /// The import's folder in the Rejected bin; nil if it set nothing aside, or it's emptied.
    let bin: URL?
    /// When the bin empties this import's rejects.
    let expires: Date?
    let rejected: Set<MediaItem.ID>
    /// Shots recovered from the bin since, and whether they're on the NAS yet.
    let notes: [MediaItem.ID: String]
    /// The uploads of those shots, and whether each had finished.
    let recoveries: [ImportRecord.ID: Bool]
    /// Imported shots that can't be shown: neither this device's copies nor the NAS are at hand.
    let hiddenShots: Int
    /// Where it went.
    var destination = NAS.destination
    /// e.g. "on the NAS", or "on the NAS or on Samsung T7" when part of it was sent elsewhere.
    var located = NAS.destination.located
    var wentToSeveral = false

    var daysLeft: Int? {
        expires.map { Self.days(until: $0) }
    }

    /// Counted by date, so what's kept 30 days has 30 left all through the first.
    static func days(until expires: Date, from now: Date = .now, calendar: Calendar = .current) -> Int {
        max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expires)).day ?? 0)
    }

    /// The shots of `job`: those it imported, read from the NAS; those recovered from its bin
    /// since; and the rejects still in the bin. A reject an earlier import from the same card
    /// already set aside (the card was left as it was, so it came round again) is that import's,
    /// and is left out here.
    @concurrent
    static func load(
        _ job: ImportRecord, bin: URL?, recoveries: [ImportRecord], earlierBins: [URL] = [],
        metadata: ShotMetadata = .shared
    ) async -> (PastImport, [MediaItem]) {
        var stores: [String: (any NASStore)?] = [:]
        func store(for destination: Destination?) async -> (any NASStore)? {
            let target = NAS.target(for: destination)
            if let known = stores[target.key] { return known }
            let found = await target.store.checkConnected() && target.store.fileURL(of: "") != nil ? target.store : nil
            stores[target.key] = .some(found)
            return found
        }
        let card = URL(filePath: "/Volumes/\(job.cardName)", directoryHint: .isDirectory)

        // This device's own copies, kept a few days after importing, then the NAS where it's
        // mounted. The iPad reaches the NAS over SMB, which has no files to read directly.
        var imported: [String: [CardFile]] = [:]
        for entry in job.entries {
            let kept = job.stagedURL(of: entry)
            var url = kept.fileExists ? kept : nil
            if url == nil, let path = entry.nasPath { url = await store(for: job.destination(of: entry))?.fileURL(of: path) }
            // Showing one that's online only would download it.
            guard let url, !FolderStore.isOnlineOnly(url) else { continue }
            imported[entry.shot, default: []].append(CardFile(url: url, size: entry.size))
        }
        // A sidecar imported for a shot that was there already is shown with that shot's copy.
        for (shot, files) in imported where files.allSatisfy(\.isSidecar) {
            var copies: Set<URL> = []
            for entry in job.entries where entry.shot == shot {
                if let path = entry.beside, let url = await store(for: job.destination(of: entry))?.fileURL(of: path) { copies.insert(url) }
            }
            let found = copies.filter { $0.fileExists && !FolderStore.isOnlineOnly($0) }
                .map { CardFile(url: $0, size: $0.fileSize ?? 0) }
            imported[shot] = found.isEmpty ? nil : found + files
        }
        let hiddenShots = Set(job.entries.map(\.shot)).count - imported.count
        var recovered: [String: [CardFile]] = [:]
        var uploading: Set<String> = []
        for record in recoveries {
            for entry in record.entries {
                let url: URL
                if let path = entry.nasPath, entry.state != .staged {
                    guard let onNAS = await store(for: record.destination(of: entry))?.fileURL(of: path), !FolderStore.isOnlineOnly(onNAS) else { continue }
                    url = onNAS
                } else {
                    url = record.stagedURL(of: entry)
                    uploading.insert(entry.shot)
                }
                recovered[entry.shot, default: []].append(CardFile(url: url, size: entry.size))
            }
        }
        let recoveredPaths = Set(recovered.keys.map(Self.resolved))
        let inBin = bin.map { bin in
            CardScanner.list(roots: [bin], relativeTo: bin).groups.filter { group in
                // As written first: a path resolves differently once its folder is gone, as when
                // the bin is emptied meanwhile.
                recovered[group.key] == nil && !recoveredPaths.contains(Self.resolved(group.key))
                    && !earlierBins.contains { (try? RejectedBin.holds(group.value, from: bin, in: $0)) == true }
            }
        } ?? [:]

        // Prefixed with the import, so two imports of one card never share a shot's identity.
        let prefix = "\(job.id.uuidString):"
        let importedItems = await items(imported, base: card, prefix: prefix, metadata: metadata).map(\.item)
        let recoveredItems = await items(recovered, base: bin ?? card, prefix: prefix, metadata: metadata)
        let rejectedItems = await items(inBin, base: bin ?? card, prefix: prefix, metadata: metadata).map(\.item)
        var notes: [MediaItem.ID: String] = [:]
        for (shot, item) in recoveredItems {
            notes[item.id] = uploading.contains(shot) ? "Recovered · Uploading" : "Recovered"
        }
        let all = Self.distinct(importedItems + recoveredItems.map(\.item) + rejectedItems)
            .sorted { ($0.captureDate, $0.stem) < ($1.captureDate, $1.stem) }
        let past = PastImport(
            job: job.id, cardName: job.cardName, started: job.started, bin: bin,
            expires: bin.flatMap(RejectedBin.expiry(of:)), rejected: Set(rejectedItems.map(\.id)),
            notes: notes, recoveries: Self.progress(of: recoveries), hiddenShots: hiddenShots, destination: job.destination ?? NAS.destination,
            located: job.located, wentToSeveral: job.places.count > 1
        )
        return (past, all)
    }

    /// One shot for each identity, the first of them, as the grid and its tiles need.
    static func distinct(_ items: [MediaItem]) -> [MediaItem] {
        var seen: Set<MediaItem.ID> = []
        return items.filter { seen.insert($0.id).inserted }
    }

    static func progress(of recoveries: [ImportRecord]) -> [ImportRecord.ID: Bool] {
        Dictionary(uniqueKeysWithValues: recoveries.map { ($0.id, $0.isFinished) })
    }

    /// A shot's path names no file (it has no extension), so its folder is what gets resolved.
    private static func resolved(_ path: String) -> String {
        let url = URL(filePath: path)
        return url.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: url.lastPathComponent).path(percentEncoded: false)
    }

    /// Several at a time, as reading each shot's metadata off the NAS is the slow part.
    private static func items(
        _ groups: [String: [CardFile]], base: URL, prefix: String, metadata: ShotMetadata
    ) async -> [(shot: String, item: MediaItem)] {
        await CardScanner.items(groups, base: base, remembering: metadata, width: Concurrently.nasWidth).read.map { shot, item in
            (shot, MediaItem(
                id: prefix + item.id, stem: item.stem, files: item.files, kind: item.kind,
                captureDate: item.captureDate, displayFile: item.displayFile, aspectRatio: item.aspectRatio,
                duration: item.duration, exifDate: item.exifDate, exifSubsecond: item.exifSubsecond, drive: item.drive
            ))
        }
    }
}
