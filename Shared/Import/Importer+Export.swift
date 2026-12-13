// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension Importer {
    // MARK: Exporting

    func exportNote(for imports: Set<ImportRecord.ID>) -> String? {
        export.flatMap { $0.kept == nil && $0.imports == imports ? Self.note(on: $0) : nil }
    }

    func exportNote(for kept: KeptCopies) -> String? {
        export.flatMap { $0.kept == kept.id ? Self.note(on: $0) : nil }
    }

    private static func note(on export: Export) -> String {
        export.total > 0 ? "Exporting \(export.done) of \(export.total) files" : "Exporting"
    }

    /// Copies every file of `imports` that's still on this device into the folder at `url`, in the
    /// layout's subfolders, each read back and checked. Never replaces a file, and changes nothing about
    /// the imports. Ones whose records can't be read are copied as they were staged.
    func export(_ imports: Set<ImportRecord.ID>, to url: URL) async throws -> Exported {
        try await run(Export(imports: imports), to: url) {
            let records = self.jobs.filter { imports.contains($0.id) }
            var shots: [[StagedCopy]] = []
            for record in records { shots += await Self.stagedCopies(of: record) }
            for id in imports.subtracting(records.map(\.id)) { shots += await Self.copies(in: ImportRecord.stagingFolder(of: id)) }
            return shots
        }
    }

    /// The same for what a failed import left, in the card's own folders.
    func export(_ kept: KeptCopies, to url: URL) async throws -> Exported {
        try await run(Export(kept: kept.id), to: url) { await Self.copies(in: kept.folder) }
    }

    private func run(_ new: Export, to url: URL, _ shots: @escaping () async -> [[StagedCopy]]) async throws -> Exported {
        guard export == nil, !isRetired, place == SampleShots.place else { throw CancellationError() }
        export = new
        updateKeepAwake()
        let work = Task { try await copyOut(new, to: url, shots) }
        exporting = work
        defer {
            export = nil
            exporting = nil
            updateKeepAwake()
            if activity == .idle { onIdle() }
        }
        return try await work.value
    }

    private func copyOut(_ what: Export, to url: URL, _ list: () async -> [[StagedCopy]]) async throws -> Exported {
        let place = try await Self.place(at: url, cards: cards)
        let store = FolderStore(place: place)
        let shots = await list()
        var result = Exported(total: shots.joined().count, folder: place.phrase)
        export?.total = result.total
        Self.note("Exporting \(result.total) files of \(what.kept ?? what.imports.map(\.uuidString).sorted().joined(separator: ", ")) to \(url.path(percentEncoded: false))")
        var inARow = 0
        for shot in shots {
            guard !isRetired else { break }
            do {
                try await Self.export(shot, to: store) { self.export?.done += 1 }
                result.copied += shot.count
                inARow = 0
            } catch {
                result.copied += error.copied
                result.problem = result.problem ?? error.underlying.localizedDescription
                Self.problem("Couldn't export \(shot.map(\.entry.originalName).joined(separator: " + ")): \(String(describing: error.underlying))")
                inARow += 1
                guard inARow < Self.failuresInARow, await store.checkConnected() else { break }
            }
        }
        Self.note("Exported \(result.copied) of \(result.total) files")
        return result
    }

    /// A staged file, and the entry it's exported as: in its subfolder, and not sent anywhere yet.
    private struct StagedCopy: Sendable {
        let file: URL
        let entry: ImportRecord.Entry
    }

    private struct PartlyExported: Error {
        let copied: Int
        let underlying: any Error
    }

    @concurrent
    private static func place(at url: URL, cards: [URL]) async throws -> FolderPlace {
        let place = try FolderAccess.choose(url, card: cards.first)
        if let refusal = await refusal(for: place, cards: cards) { throw refusal }
        return place
    }

    /// Those sent already too, as where they went may be what's gone.
    @concurrent
    private static func stagedCopies(of record: ImportRecord) async -> [[StagedCopy]] {
        let copies = record.entries.compactMap { entry -> StagedCopy? in
            let file = record.stagedURL(of: entry)
            guard file.fileExists || entry.state == .staged else { return nil }
            return StagedCopy(file: file, entry: ImportRecord.Entry(
                shot: entry.shot, folder: record.subfolder(of: entry), originalName: entry.originalName, size: entry.size, hash: entry.hash, state: .staged
            ))
        }
        return Dictionary(grouping: copies, by: \.entry.shot).sorted { $0.key < $1.key }.map(\.value)
    }

    /// Whatever is in `folder`, as there's no record to go by.
    @concurrent
    private static func copies(in folder: URL) async -> [[StagedCopy]] {
        let files = CardCopies.files(in: folder)
        let copies = files.map { file -> StagedCopy in
            let path = file.path(within: folder)
            // An edit named for one file of its shot, as `DSCF0001.RAF.xmp`, goes with that file.
            let named = file.deletingPathExtension()
            let shot = SidecarName.isSidecar(path) && files.contains(named) ? named.deletingPathExtension() : named
            return StagedCopy(file: file, entry: ImportRecord.Entry(
                shot: shot.path(percentEncoded: false), folder: (path as NSString).deletingLastPathComponent,
                originalName: file.lastPathComponent, size: file.fileSize ?? 0, hash: "", state: .staged
            ))
        }
        return Dictionary(grouping: copies, by: \.entry.shot).sorted { $0.key < $1.key }.map(\.value)
    }

    @concurrent
    private static func export(_ shot: [StagedCopy], to store: FolderStore, copied: @MainActor () -> Void) async throws(PartlyExported) {
        var done = 0
        do {
            var entries = shot.map(\.entry)
            for index in entries.indices where entries[index].hash.isEmpty {
                let entry = entries[index]
                entries[index] = ImportRecord.Entry(shot: entry.shot, folder: entry.folder, originalName: entry.originalName, size: entry.size,
                                                    hash: try FileTransfer.hash(of: shot[index].file), state: .staged)
            }
            let names = try await nasNames(for: entries, at: store)
            for (index, name) in names.enumerated() {
                let free = try await freeName(name, for: entries[index], at: store)
                if !free.holdsEntry {
                    try await store.upload(shot[index].file, to: NASPath.join(entries[index].folder, free.name), hash: entries[index].hash) { _ in }
                }
                done += 1
                await copied()
            }
        } catch {
            throw PartlyExported(copied: done, underlying: error)
        }
    }
}
