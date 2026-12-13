// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension Importer {
    // MARK: The Rejected bin

    /// Bin folders of earlier imports from a card of the same name, still holding rejects.
    func earlierRejectFolders(before job: ImportRecord) -> [URL] {
        history
            .filter { $0.cardName == job.cardName && $0.started < job.started && $0.recoveredFrom == nil }
            .compactMap(RejectedBin.folder(of:))
    }

    /// Uploads of rejects recovered from `job`.
    func recoveries(of job: ImportRecord) -> [ImportRecord] {
        jobs.filter { $0.recoveredFrom == job.id }
    }

    /// Links to `reject` from `staged` and returns its hash. The one file then has two names, which is how
    /// what a quit leaves behind is known to be in the bin still.
    @concurrent
    private static func stage(_ reject: URL, at staged: URL) async throws -> String {
        do {
            try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: reject, to: staged)
        } catch {
            return try FileTransfer.copyVerified(reject, to: staged, keepsDate: true)
        }
        return try FileTransfer.hash(of: staged)
    }

    /// Uploads rejected shots from `job`'s bin folder like any import: put into staging, then
    /// sent to the NAS and checked there. They leave the bin once they're on the NAS.
    func recover(_ shots: [MediaItem], from job: ImportRecord, bin: URL) async throws {
        guard !isRetired else { throw CancellationError() }
        var record = ImportRecord(
            id: UUID(), started: .now, cardName: job.cardName,
            shots: shots.count, rejectedShots: 0, entries: []
        )
        record.recoveredFrom = job.id
        let destination = target(nil).destination
        record.destination = destination
        var recovered: [String] = []
        Self.note("Recovering \(shots.count) rejected \(shots.count == 1 ? "shot" : "shots") from \(bin.lastPathComponent)")
        do {
            try record.beginStaging()
            for shot in shots {
                let folder = destination.importFolder(for: shot.captureDate)
                let suffix = record.stagedSuffix(for: shot.files.map { ($0.url.lastPathComponent, folder) }, shot: shot.stem)
                for file in shot.files {
                    let name = file.url.lastPathComponent
                    let stagedName = record.stagedName(for: name, suffix: suffix, shot: shot.stem, in: folder)
                    let staged = record.stagingFolder.appending(path: NASPath.join(folder, stagedName ?? name))
                    let hash = try await Self.stage(file.url, at: staged)
                    recovered.append(file.url.path(within: RejectedBin.root))
                    record.entries.append(ImportRecord.Entry(
                        shot: shot.shotPath,
                        folder: folder,
                        originalName: name,
                        size: file.size,
                        hash: hash,
                        state: .staged,
                        stagedName: stagedName,
                        day: ImportLayout.day(of: shot.captureDate)
                    ))
                    Self.note("Recovered from the Rejected bin and staged: \(bin.lastPathComponent)/\(file.url.lastPathComponent) (SHA-256 \(hash.prefix(16)))")
                }
            }
            record.recoveredFiles = recovered
            try record.finishStaging()
            try record.save()
        } catch {
            Self.problem("Recovering rejects from \(bin.lastPathComponent) failed, so nothing was changed: \(error)")
            record.discard()
            throw error
        }
        jobs.insert(record, at: 0)
        nudge()
    }
}
