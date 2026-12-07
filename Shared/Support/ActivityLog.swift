import Foundation
import OSLog

/// What the app did to cards, this Mac and the NAS, kept so a problem can be traced afterwards.
/// Each line goes to the unified log and to `~/Library/Logs/Takeup/Activity.log`, since the
/// unified log drops older entries within days and doesn't keep info-level messages at all.
nonisolated enum ActivityLog {
    /// One for as long as the app runs: what's done with sample shots is in it too, between lines saying so.
    static let folder = Sandbox.launchRoot?.appending(path: "Logs", directoryHint: .isDirectory)
        ?? URL.homeDirectory.appending(path: "Library/Logs/Takeup", directoryHint: .isDirectory)
    static let file = folder.appending(path: "Activity.log")
    /// Above this the log moves to `Activity.1.log`, and older ones up to `Activity.\(keptLogs).log`.
    private static let maxBytes = 10_000_000
    private static let keptLogs = 5

    private static let queue = DispatchQueue(label: "com.keeganjones.Takeup.activity-log")
    /// Local time with its offset, e.g. `2026-11-20T11:10:33.726-05:00`.
    private static let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
    static func note(_ category: String, _ message: LogMessage) {
        Logger(category: category).notice("\(message.full, privacy: .public)")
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
        Logger(category: category).error("\(message.full, privacy: .public)")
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
        queue.sync {
            let manager = FileManager.default
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            if let size = try? manager.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int, size > maxBytes {
                func older(_ n: Int) -> URL { folder.appending(path: "Activity.\(n).log") }
                try? manager.removeItem(at: older(keptLogs))
                for n in stride(from: keptLogs - 1, through: 1, by: -1) {
                    try? manager.moveItem(at: older(n), to: older(n + 1))
                }
                try? manager.moveItem(at: file, to: older(1))
            }
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: file)
            }
        }
    }
}
