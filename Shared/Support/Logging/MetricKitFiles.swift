import Foundation

/// MetricKit's reports, kept whole beside the activity log.
nonisolated enum MetricKitFiles {
    static let folder = ActivityLog.folder.appending(path: "MetricKit", directoryHint: .isDirectory)

    enum Kind: String, CaseIterable {
        case metrics, diagnostics
    }

    private static let keptFor: TimeInterval = 30 * 24 * 60 * 60
    private static let keptOfEachKind = 30
    private static let sharedReports = 10
    /// Before zipping. With two full logs that's 30 MB, which zips to a fraction of what Mail can send.
    private static let sharedBytes = 10_000_000

    /// Saves `json`, clears old reports and returns its path relative to the log folder.
    @discardableResult
    static func save(_ json: Data, kind: Kind, in folder: URL = folder, now: Date = .now) -> String {
        let stamp = now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Several often arrive at once.
        var name = "\(stamp) \(kind.rawValue).json"
        var copy = 2
        while folder.appending(path: name).fileExists {
            name = "\(stamp) (\(copy)) \(kind.rawValue).json"
            copy += 1
        }
        try? json.write(to: folder.appending(path: name))
        clearOld(in: folder, now: now)
        return "MetricKit/\(name)"
    }

    static func clearOld(in folder: URL = folder, now: Date = .now) {
        for kind in Kind.allCases {
            for (index, report) in reports(kind, in: folder).enumerated()
            where index >= keptOfEachKind || now.timeIntervalSince(report.date) > keptFor {
                try? FileManager.default.removeItem(at: report.url)
            }
        }
    }

    /// The latest crashes, hangs and overuse, newest first. The daily usage is left out, as the
    /// log already has what's useful in it.
    static func toShare(in folder: URL = folder, now: Date = .now) -> [URL] {
        var bytes = 0
        return reports(.diagnostics, in: folder)
            .filter { now.timeIntervalSince($0.date) <= keptFor }
            .prefix(sharedReports)
            .filter {
                guard bytes + $0.size <= sharedBytes else { return false }
                bytes += $0.size
                return true
            }
            .map(\.url)
    }

    private static func reports(_ kind: Kind, in folder: URL) -> [(url: URL, date: Date, size: Int)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(" \(kind.rawValue).json") }
            .compactMap { url in
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                      let date = values.contentModificationDate, let size = values.fileSize else { return nil }
                return (url, date, size)
            }
            .sorted { $0.date > $1.date }
    }
}
