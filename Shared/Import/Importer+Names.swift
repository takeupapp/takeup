// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension Importer {
    /// The name of `entry` that goes with the one another file of its shot was saved under.
    nonisolated static func name(of entry: ImportRecord.Entry, with sent: ImportRecord.Entry) -> String {
        let stem = (entry.shot as NSString).lastPathComponent
        let suffix = SidecarName.suffix(from: sent.originalName, to: sent.nasName ?? sent.originalName, shot: stem)
        return SidecarName.adding(suffix, to: entry.originalName, shot: stem)
    }

    /// `_1` if the copy `entry` goes beside is `DSCF0001_1`, as another shot had its name; empty if it
    /// has its own.
    nonisolated private static func suffixBeside(_ entry: ImportRecord.Entry) -> String {
        guard let beside = entry.beside else { return "" }
        let saved = ((beside as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let stem = saved.range(of: (entry.shot as NSString).lastPathComponent, options: [.anchored, .caseInsensitive]) else { return "" }
        let suffix = saved[stem.upperBound...]
        return suffix.wholeMatch(of: /(_[0-9]+)+/) == nil ? "" : String(suffix)
    }

    /// The names a shot's files take on the NAS: their own, unless one is taken by a different
    /// file, when the whole shot gets the first free `_1`, `_2`… so its files stay paired. A name
    /// held by the same file (an interrupted earlier upload) counts as already sent. Files of the
    /// shot sent before an interruption keep the names they were given, and the rest of a shot that's
    /// partly there already goes by the name it has there.
    ///
    /// A different sidecar under the shot's name means a different shot, unless the shot itself is
    /// there. Then it has been edited, or was, and `freeName` keeps both edits.
    @concurrent
    static func nasNames(for entries: [ImportRecord.Entry], at store: any NASStore) async throws -> [String] {
        // A sidecar goes beside the copy its shot already has there, and one sent without its shot has
        // nothing to be paired with.
        func isFixed(_ entry: ImportRecord.Entry) -> Bool { entry.isSidecar && entry.beside != nil }
        func adding(_ suffix: String, to entry: ImportRecord.Entry) -> String {
            SidecarName.adding(suffix, to: entry.originalName, shot: (entry.shot as NSString).lastPathComponent)
        }
        guard entries.contains(where: { !$0.isSidecar }) else { return entries.map { $0.nasName ?? adding(suffixBeside($0), to: $0) } }
        if let sent = entries.first(where: { $0.nasName != nil && !$0.isSidecar }) ?? entries.first(where: { $0.nasName != nil && !isFixed($0) }) {
            return entries.map { $0.nasName ?? (isFixed($0) ? adding(suffixBeside($0), to: $0) : name(of: $0, with: sent)) }
        }
        func suffixedNames(_ suffix: String) -> [String] {
            entries.map { adding(isFixed($0) ? suffixBeside($0) : suffix, to: $0) }
        }
        func clash(_ names: [String], shotIsThere: Bool) async throws -> Bool {
            var shotIsThere = shotIsThere, sidecarDiffers = false
            for (entry, name) in zip(entries, names) where !isFixed(entry) {
                let path = NASPath.join(entry.folder, name)
                // Each looked up, as listing the folder takes longer with every shot sent to it.
                guard try await store.item(at: path) != nil else { continue }
                let isSame = try await sameFile(entry, as: path, at: store)
                if entry.isSidecar {
                    if !isSame { sidecarDiffers = true }
                } else if isSame {
                    shotIsThere = true
                } else {
                    return true
                }
            }
            return sidecarDiffers && !shotIsThere
        }
        var names = suffixedNames(entries.first { !$0.isSidecar && $0.beside != nil }.map(suffixBeside) ?? "")
        guard try await clash(names, shotIsThere: entries.contains { !$0.isSidecar && $0.beside != nil }) else { return names }
        var n = 1
        repeat {
            names = suffixedNames("_\(n)")
            n += 1
        } while try await clash(names, shotIsThere: false)
        note("A different file already has the name \(entries.map(\.originalName).joined(separator: " + ")) on the NAS, so this shot is saved as \(names.joined(separator: " + "))")
        return names
    }

    /// `name`, or the first suffixed one, that is either free or held by `entry`'s own contents,
    /// and which of the two it is. Only a file compared whole here counts as already sent: one
    /// that turns up under a free name afterwards is something else's.
    /// A shot partly sent before an interruption keeps its name for the rest of its files, which
    /// something else may have taken since. A sidecar that differs from its shot's own keeps the
    /// shot's name, with a number after it.
    @concurrent
    static func freeName(_ name: String, for entry: ImportRecord.Entry, at store: any NASStore) async throws -> (name: String, holdsEntry: Bool) {
        var candidate = name
        var n = 1
        while try await store.item(at: NASPath.join(entry.folder, candidate)) != nil {
            if try await sameFile(entry, as: NASPath.join(entry.folder, candidate), at: store) { return (candidate, true) }
            candidate = entry.isSidecar ? SidecarName.numbered(name, n + 1) : suffixed([name], from: n) { _ in false }[0]
            n += 1
        }
        return (candidate, false)
    }

    /// Whether `nas` holds `entry`'s contents, read whole: it then counts as uploaded, after which
    /// the copy here and the card's may both go.
    nonisolated private static func sameFile(_ entry: ImportRecord.Entry, as nas: String, at store: any NASStore) async throws -> Bool {
        // One that's online only isn't downloaded to compare: the copy goes beside it.
        guard let item = try await store.item(at: nas), item.size == entry.size, !item.isOnlineOnly else { return false }
        return try await store.hash(of: nas) == entry.hash
    }

    /// `names` with the first `_n` suffix under which none of them is taken.
    nonisolated static func suffixed(_ names: [String], from first: Int = 1, taken: (String) -> Bool) -> [String] {
        var n = first
        while true {
            let candidates = names.map { name in
                let url = URL(filePath: name)
                return "\(url.deletingPathExtension().lastPathComponent)_\(n).\(url.pathExtension)"
            }
            if !candidates.contains(where: taken) { return candidates }
            n += 1
        }
    }
}
