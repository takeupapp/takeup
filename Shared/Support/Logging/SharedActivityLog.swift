// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreTransferable
import Foundation
import Synchronization

/// The activity log and Apple's recent crash and hang reports, as one zip. Made when the
/// share sheet asks for it, and only on this device.
nonisolated struct SharedActivityLog: Transferable {
    var folder = ActivityLog.folder

    private static let name = "Takeup Activity Log"
    private static let zips = URL.temporaryDirectory.appending(path: "Shared Activity Logs", directoryHint: .isDirectory)

    /// The current log and the one before it, so a problem just after the log moved on is still
    /// in what's sent.
    private var logs: [URL] {
        ["Activity.log", "Activity.1.log"].map { folder.appending(path: $0) }.filter(\.fileExists)
    }

    private var reportsFolder: URL { folder.appending(path: "MetricKit", directoryHint: .isDirectory) }
    private var reports: [URL] { MetricKitFiles.toShare(in: reportsFolder) }

    var isEmpty: Bool { logs.isEmpty && reports.isEmpty }

    /// The reports' folder rather than each report, as Finder opens a window for every folder
    /// files are selected in.
    var filesInFinder: [URL] { logs + (reports.isEmpty ? [] : [reportsFolder]) }

    /// A file's URL, as the Mac's Mail, Messages and AirDrop refuse a `FileRepresentation` or
    /// `DataRepresentation` of a zip.
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { log in
            do {
                return try log.recentZip()
            } catch {
                ActivityLog.problem("app", "Couldn't prepare the activity log for sharing: \(localized: error)")
                throw error
            }
        }
    }

    private static let latest = Mutex<(folder: URL, zip: URL, made: ContinuousClock.Instant)?>(nil)

    /// The share sheet asks several times each time it's opened, so a zip just made does again.
    func recentZip() throws -> URL {
        try Self.latest.withLock { latest in
            if let latest, latest.folder == folder, latest.zip.fileExists, ContinuousClock.now - latest.made < .seconds(30) {
                return latest.zip
            }
            let zip = try makeZip()
            latest = (folder, zip, .now)
            return zip
        }
    }

    /// Leaves out any file that can't be read, and throws if none can.
    func makeZip() throws -> URL {
        let manager = FileManager.default
        let work = Self.zips.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let contents = work.appending(path: Self.name, directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: contents) }
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)

        var problem: (any Error)?
        var added = 0
        func add(_ files: [URL], to destination: URL) throws {
            guard !files.isEmpty else { return }
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in files {
                do {
                    try Data(contentsOf: file).write(to: destination.appending(path: file.lastPathComponent))
                    added += 1
                } catch {
                    problem = error
                }
            }
        }
        try add(logs, to: contents)
        // The log calls the reports by this path.
        try add(reports, to: contents.appending(path: "MetricKit", directoryHint: .isDirectory))
        guard added > 0 else { throw problem ?? CocoaError(.fileNoSuchFile) }

        let zip = work.appending(path: "\(Self.name).zip")
        // Coordinating a folder `forUploading` hands over a zip of it, deleted when the block returns.
        var coordination: NSError?
        var copied = Result<Void, any Error>.success(())
        NSFileCoordinator().coordinate(readingItemAt: contents, options: .forUploading, error: &coordination) { zipped in
            copied = Result { try manager.copyItem(at: zipped, to: zip) }
        }
        if let coordination { throw coordination }
        try copied.get()
        return zip
    }

    /// Deletes zips made over a day ago. Whatever they were sent to may still read newer ones.
    static func clearOld(now: Date = .now) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: zips, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            guard let made = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(made) > 24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
