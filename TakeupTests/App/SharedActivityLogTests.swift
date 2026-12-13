// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreTransferable
import Foundation
import Testing
@testable import Takeup

/// One at a time, as `recentZip()` remembers only the latest.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SharedActivityLogTests {
    private let folder = URL.testFolder.appending(path: "log-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var reports: URL { folder.appending(path: "MetricKit", directoryHint: .isDirectory) }
    private let now = Date.now
    private let day: TimeInterval = 24 * 60 * 60

    init() throws {
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
    }

    @discardableResult
    private func report(_ name: String, daysOld: Double = 0, bytes: Int = 10) throws -> URL {
        let url = reports.appending(path: name)
        try Data(repeating: 32, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysOld * day)], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }

    private func log(_ name: String = "Activity.log", _ text: String = "a line\n") throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }
    private func left() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: reports.path(percentEncoded: false))) }

    private func isZip(_ url: URL) throws -> Bool { try Data(contentsOf: url).starts(with: [0x50, 0x4B, 0x03, 0x04]) }
    /// A zip lists its entries' names uncompressed.
    private func zip(_ url: URL, holds name: String) throws -> Bool { try Data(contentsOf: url).range(of: Data(name.utf8)) != nil }

    // MARK: Choosing

    @Test func sharesOnlyRecentDiagnosticsNewestFirst() throws {
        try report("b diagnostics.json", daysOld: 2)
        try report("a diagnostics.json", daysOld: 1)
        try report("old diagnostics.json", daysOld: 31)
        try report("a metrics.json")
        try report("notes.txt")
        #expect(names(MetricKitFiles.toShare(in: reports, now: now)) == ["a diagnostics.json", "b diagnostics.json"])
    }

    @Test func sharesAtMostTenReports() throws {
        for n in 0..<14 { try report("\(n) diagnostics.json", daysOld: Double(n)) }
        #expect(names(MetricKitFiles.toShare(in: reports, now: now)) == (0..<10).map { "\($0) diagnostics.json" })
    }

    @Test func leavesOutAReportThatWouldBeTooBigToEmail() throws {
        try report("a diagnostics.json", daysOld: 1, bytes: 6_000_000)
        try report("b diagnostics.json", daysOld: 2, bytes: 6_000_000)
        try report("c diagnostics.json", daysOld: 3, bytes: 1_000_000)
        #expect(names(MetricKitFiles.toShare(in: reports, now: now)) == ["a diagnostics.json", "c diagnostics.json"])
    }

    // MARK: Saving and clearing

    @Test func reportsArrivingTogetherAreAllKept() throws {
        let saved = (0..<3).map { MetricKitFiles.save(Data("\($0)".utf8), kind: .diagnostics, in: reports, now: now) }
        #expect(Set(saved).count == 3)
        for (n, path) in saved.enumerated() {
            #expect(try String(contentsOf: folder.appending(path: path), encoding: .utf8) == "\(n)")
        }
        #expect(MetricKitFiles.toShare(in: reports).count == 3)
    }

    @Test func clearsOldReportsButNothingElse() throws {
        try report("new diagnostics.json", daysOld: 29)
        try report("old diagnostics.json", daysOld: 31)
        try report("new metrics.json", daysOld: 29)
        try report("old metrics.json", daysOld: 31)
        try report("notes.txt", daysOld: 90)
        MetricKitFiles.clearOld(in: reports, now: now)
        #expect(try left() == ["new diagnostics.json", "new metrics.json", "notes.txt"])
    }

    @Test func savingKeepsTheNewestThirtyOfEachKind() throws {
        for n in 0..<35 {
            try report("\(n) diagnostics.json", daysOld: Double(n) / 10 + 0.1)
            try report("\(n) metrics.json", daysOld: Double(n) / 10 + 0.1)
        }
        MetricKitFiles.save(Data("{}".utf8), kind: .diagnostics, in: reports)
        let left = try left()
        #expect(left.count { $0.hasSuffix(" diagnostics.json") } == 30)
        #expect(left.contains("28 diagnostics.json") && !left.contains("29 diagnostics.json"))
        #expect(left.count { $0.hasSuffix(" metrics.json") } == 30)
        #expect(left.contains("29 metrics.json") && !left.contains("30 metrics.json"))
    }

    // MARK: Sharing

    @Test func zipsTheLogsAndReports() throws {
        _ = try log()
        _ = try log("Activity.1.log")
        _ = try log("Activity.2.log")
        try report("a diagnostics.json")
        try report("a metrics.json")
        let shared = SharedActivityLog(folder: folder)
        let zip = try shared.makeZip()
        #expect(zip.lastPathComponent == "Takeup Activity Log.zip")
        #expect(try isZip(zip))
        #expect(try self.zip(zip, holds: "Takeup Activity Log/Activity.log"))
        #expect(try self.zip(zip, holds: "Takeup Activity Log/Activity.1.log"))
        #expect(try self.zip(zip, holds: "Takeup Activity Log/MetricKit/a diagnostics.json"))
        #expect(try !self.zip(zip, holds: "Activity.2.log"))
        #expect(try !self.zip(zip, holds: "metrics.json"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: zip.deletingLastPathComponent().path(percentEncoded: false)) == ["Takeup Activity Log.zip"])
        #expect(names(shared.filesInFinder) == ["Activity.log", "Activity.1.log", "MetricKit"])
    }

    @Test func sharesTheLogAloneWithoutReports() throws {
        _ = try log()
        try FileManager.default.removeItem(at: reports)
        let shared = SharedActivityLog(folder: folder)
        #expect(!shared.isEmpty)
        #expect(names(shared.filesInFinder) == ["Activity.log"])
        let zip = try shared.makeZip()
        #expect(try isZip(zip))
        #expect(try !self.zip(zip, holds: "MetricKit"))
    }

    @Test func leavesOutWhatCannotBeRead() throws {
        _ = try log()
        let unreadable = try report("locked diagnostics.json")
        try report("a diagnostics.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path(percentEncoded: false))
        let zip = try SharedActivityLog(folder: folder).makeZip()
        #expect(try self.zip(zip, holds: "Activity.log"))
        #expect(try self.zip(zip, holds: "a diagnostics.json"))
        #expect(try !self.zip(zip, holds: "locked diagnostics.json"))
    }

    @Test func nothingToShare() throws {
        let shared = SharedActivityLog(folder: folder.appending(path: "Missing", directoryHint: .isDirectory))
        #expect(shared.isEmpty)
        #expect(shared.filesInFinder.isEmpty)
        #expect(throws: (any Error).self) { try shared.makeZip() }
    }

    /// Two full logs and as many reports as are sent: well under what mail services accept (about 20 MB).
    @Test func theLargestZipCanBeEmailed() throws {
        var text = ""
        while text.utf8.count < 10_000_000 {
            text += "2026-12-02T11:10:33.\(Int.random(in: 100...999))-05:00  import  Copied DSCF\(Int.random(in: 1000...9999)).RAF (\(Int.random(in: 10_000_000...90_000_000)) bytes), hash \(UUID().uuidString)\n"
        }
        _ = try log("Activity.log", text)
        _ = try log("Activity.1.log", text)
        var json = ""
        while json.utf8.count < 1_000_000 {
            json += "{\"binaryUUID\":\"\(UUID().uuidString)\",\"offsetIntoBinaryTextSegment\":\(Int.random(in: 1000...9_000_000)),\"address\":\(Int.random(in: 4_000_000_000...8_000_000_000))},\n"
        }
        for n in 0..<10 { try Data(json.utf8.prefix(1_000_000)).write(to: reports.appending(path: "\(n) diagnostics.json")) }
        #expect(MetricKitFiles.toShare(in: reports).count == 10)
        let zip = try SharedActivityLog(folder: folder).makeZip()
        #expect(try #require(zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) < 15_000_000)
    }

    @Test func aZipJustMadeIsUsedAgainUnlessItsGone() throws {
        _ = try log()
        let shared = SharedActivityLog(folder: folder)
        let first = try shared.recentZip()
        #expect(try shared.recentZip() == first)
        try FileManager.default.removeItem(at: first)
        #expect(try shared.recentZip().fileExists)
    }

    /// The zip has to reach the share sheet as a file's URL; see `SharedActivityLog.transferRepresentation`.
    @Test func isOfferedAsAFile() async throws {
        _ = try log()
        let provider = NSItemProvider()
        provider.register(SharedActivityLog(folder: folder))
        #expect(provider.registeredTypeIdentifiers.contains("public.file-url"))
        let url = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL?, any Error>) in
            _ = provider.loadTransferable(type: URL.self) { continuation.resume(with: $0.map(Optional.some)) }
        }
        #expect(try isZip(#require(url)))
    }
}
