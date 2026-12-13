// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import OSLog

/// What the app did to cards, this Mac and the NAS, kept so a problem can be traced afterwards.
/// Each line goes to the unified log and to `~/Library/Logs/Takeup/Activity.log`, since the
/// unified log drops older entries within days and doesn't keep info-level messages at all.
/// The unified log is copied into every sysdiagnose, so it gets each line as an error report
/// would, without the names of files, folders, cards and NASes.
nonisolated enum ActivityLog {
    /// One for as long as the app runs: what's done with sample shots is in it too, between lines saying so.
    static let folder = Sandbox.launchRoot?.appending(path: "Logs", directoryHint: .isDirectory)
        ?? URL.homeDirectory.appending(path: "Library/Logs/Takeup", directoryHint: .isDirectory)
    static let file = folder.appending(path: "Activity.log")
    /// Only used on `queue`.
    private static let log = RotatingLog(folder: folder, maxBytes: 10_000_000, kept: 5)

    private static let queue = DispatchQueue(label: "com.keeganjones.Takeup.activity-log")
    /// Local time with its offset, e.g. `2026-11-20T11:10:33.726-05:00`.
    private static let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
    static func note(_ category: String, _ message: LogMessage) {
        Logger(category: category).notice("\(message.redacted, privacy: .public)")
        append("\(category)  \(message.full)")
        ErrorReporting.breadcrumb(category, message, isProblem: false)
    }

    static func noteLaunch() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        note("app", "Launched version \(public: version) (\(public: build)) on \(public: Device.system)")
    }

    /// Also sent as an error report, as most problems are never reported by the people who hit them.
    static func problem(_ category: String, _ message: LogMessage) {
        Logger(category: category).error("\(message.redacted, privacy: .public)")
        append("\(category)  ERROR  \(message.full)")
        ErrorReporting.breadcrumb(category, message, isProblem: true)
        ErrorReporting.report(category, message)
    }

    /// Runs `work`, noting when it takes longer than `expected`, and while it's still going,
    /// so an operation that never finishes shows in the log too.
    static func timed<T>(
        _ category: String, _ what: LogMessage, expected: Duration,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async rethrows -> T {
        let started = ContinuousClock.now
        let watcher = Task.detached(priority: .utility) {
            var wait = expected
            while true {
                try await Task.sleep(for: wait)
                note(category, "\(what) is still going after \(public: (ContinuousClock.now - started).formattedSeconds)")
                wait = max(wait * 2, .seconds(30))
            }
        }
        defer {
            watcher.cancel()
            let took = ContinuousClock.now - started
            if took > expected { note(category, "\(what) took \(public: took.formattedSeconds), more than the \(public: expected.formattedSeconds) expected") }
        }
        return try await work()
    }

    private static func append(_ text: String) {
        guard !ProcessInfo.isRunningTests else { return }
        let line = "\(Date.now.formatted(timestamp))  \(text)\n"
        // Written before returning, so the lines just before the app is killed aren't lost with it.
        queue.sync { log.append(Data(line.utf8)) }
    }
}

/// A log file that moves aside once it's over `maxBytes`, to `Activity.1.log`, and older ones up
/// to `Activity.\(kept).log`. Kept open between lines. Not safe to use from more than one thread
/// at a time.
nonisolated final class RotatingLog: @unchecked Sendable {
    private let folder: URL
    private let maxBytes: Int
    private let kept: Int
    private var open: (handle: FileHandle, bytes: Int)?

    var file: URL { folder.appending(path: "Activity.log") }

    init(folder: URL, maxBytes: Int, kept: Int) {
        self.folder = folder
        self.maxBytes = maxBytes
        self.kept = kept
    }

    func append(_ line: Data) {
        if let open, open.bytes > maxBytes || !isStillThere(open.handle) {
            try? open.handle.close()
            self.open = nil
        }
        if open == nil { open = opened() }
        guard let handle = open?.handle else { return }
        guard (try? handle.write(contentsOf: line)) != nil else {
            try? handle.close()
            open = nil
            return
        }
        open?.bytes += line.count
    }

    private func opened() -> (handle: FileHandle, bytes: Int)? {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if let size = try? manager.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int, size > maxBytes {
            func older(_ n: Int) -> URL { folder.appending(path: "Activity.\(n).log") }
            try? manager.removeItem(at: older(kept))
            for n in stride(from: kept - 1, through: 1, by: -1) {
                try? manager.moveItem(at: older(n), to: older(n + 1))
            }
            try? manager.moveItem(at: file, to: older(1))
        }
        if !file.fileExists { manager.createFile(atPath: file.path(percentEncoded: false), contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: file), let end = try? handle.seekToEnd() else { return nil }
        return (handle, Int(end))
    }

    /// Not once it's been thrown away or moved, after which lines written to it would be lost.
    private func isStillThere(_ handle: FileHandle) -> Bool {
        var held = stat(), named = stat()
        guard fstat(handle.fileDescriptor, &held) == 0, stat(file.path(percentEncoded: false), &named) == 0 else { return false }
        return held.st_ino == named.st_ino && held.st_dev == named.st_dev
    }
}
