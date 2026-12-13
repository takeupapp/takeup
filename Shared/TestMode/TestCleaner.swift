// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation

/// Takes away what Test Mode put at a destination, once nothing needs it any more. It works from the ledger
/// alone, and the stores make sure of each file before it's deleted; see `TestFilesStore`.
@Observable
final class TestCleaner {
    static let keepsKey = "keepsTestFiles"

    enum State: Equatable {
        case idle
        case removing(from: Destination)
        /// Tried again by itself.
        case waiting(for: Destination)
    }

    /// Test files at a destination now.
    struct Batch: Equatable, Identifiable {
        let id: String
        let destination: Destination
        let files: Int
        let bytes: Int64
        /// Why some couldn't be removed.
        let problems: [String]
    }

    /// What was done at a destination.
    struct Report: Equatable, Identifiable {
        var id: String { destination.key(testMode: true) }
        let destination: Destination
        var files = 0
        var bytes: Int64 = 0
        /// Left where they are for good, with why.
        var left: [String] = []
        var foldersLeft = 0

        var isEmpty: Bool { files == 0 && left.isEmpty && foldersLeft == 0 }
    }

    private(set) var state = State.idle
    private(set) var filesDone = 0
    private(set) var filesToDo = 0
    private(set) var progress = 0.0
    private(set) var batches: [Batch] = []
    /// Since the last import began, or until dismissed.
    private(set) var reports: [Report] = []

    /// Called once files have gone, as the index of the destination is out of date.
    @ObservationIgnored var onRemoved: () -> Void = {}
    @ObservationIgnored private let ledgers: TestLedgers
    @ObservationIgnored private let target: (Destination) -> NAS.Target
    @ObservationIgnored private let keeps: () -> Bool
    @ObservationIgnored private var underWay: [String: Report] = [:]
    /// Couldn't be removed since Takeup opened, so left until it's asked for or next opened.
    @ObservationIgnored private var stuck: Set<String> = []
    @ObservationIgnored private var failures = 0

    private static let folderWait: Duration = .seconds(15)
    private static let nasWait: Duration = .seconds(60)
    private static let longestWait: Duration = .seconds(960)

    init(ledgers: TestLedgers = .shared, target: @escaping (Destination) -> NAS.Target = { [live = NAS.live] in live.target(for: $0) },
         keeps: @escaping () -> Bool = { Sandbox.defaults.bool(forKey: TestCleaner.keepsKey) }) {
        self.ledgers = ledgers
        self.target = target
        self.keeps = keeps
        refresh()
    }

    var isRemoving: Bool { if case .removing = state { true } else { false } }

    /// Whether there's anything to remove without being asked again.
    var hasWork: Bool {
        // The ledgers aren't observed, and change with these.
        _ = (state, batches)
        return ledgers.all.contains(where: isDue)
    }

    private func isDue(_ ledger: TestLedger) -> Bool {
        ledger.isRemoving || !keeps() && (ledger.files.isEmpty || ledger.files.contains { !isStuck($0, in: ledger) })
    }

    private func isStuck(_ file: TestLedger.File, in ledger: TestLedger) -> Bool { file.problem != nil && stuck.contains("\(ledger.destination.key(testMode: true))/\(file.path)") }

    func refresh() {
        let found = ledgers.all.compactMap { ledger -> Batch? in
            let files = ledger.files
            guard !files.isEmpty else { return nil }
            return Batch(id: ledger.destination.key(testMode: true), destination: ledger.destination, files: files.count,
                         bytes: files.reduce(0) { $0 + $1.size }, problems: Array(Set(files.compactMap(\.problem))).sorted())
        }
        if found != batches { batches = found }
    }

    func dismissReports() { reports = [] }

    /// Leaves everything at a destination where it is, as when that isn't coming back.
    func forget(_ key: String) {
        ledgers.all.first { $0.destination.key(testMode: true) == key }?.forget()
        ActivityLog.note("test", "Forgot the test files at \(key), which stay there")
        underWay[key] = nil
        if case .waiting = state { state = .idle }
        refresh()
    }

    /// Has everything removed, kept files and those that couldn't be before included. It's done by the next `tidy`.
    func removeAll() {
        for ledger in ledgers.all {
            do { try ledger.setRemoving(true) } catch {
                ActivityLog.problem("test", "Couldn't note that the test files are to be removed: \(error)")
            }
        }
    }

    /// Removes what's due wherever `isFree` says nothing relies on it, for as long as it does. Returns when to
    /// try again, if a destination couldn't be reached.
    func tidy(isFree: (_ key: String) -> Bool) async -> Duration? {
        guard TestFiles.mayBeRemoved else { return nil }
        defer { refresh() }
        refresh()
        var wait: Duration?
        var waitingFor: Destination?
        for ledger in ledgers.all where isDue(ledger) {
            let key = ledger.destination.key(testMode: true)
            guard isFree(key) else { continue }
            do {
                guard try await clean(ledger, while: { isFree(key) }) else { continue }
            } catch {
                ActivityLog.problem("test", "Test files can't be removed from \(key) now: \(error)")
                waitingFor = waitingFor ?? ledger.destination
                wait = min(wait ?? Self.longestWait, (ledger.destination.kind == .folder ? Self.folderWait : Self.nasWait) * (1 << min(failures, 4)))
            }
        }
        failures = waitingFor == nil ? 0 : failures + 1
        state = waitingFor.map(State.waiting) ?? .idle
        return wait
    }

    /// True once everything due is gone, and false if it was stopped first. Throws if the destination can't be reached.
    private func clean(_ ledger: TestLedger, while isFree: () -> Bool) async throws -> Bool {
        let key = ledger.destination.key(testMode: true)
        guard let store = target(ledger.destination).store as? TestStore, store.ledger === ledger else { throw UploadProblem.NotConnected() }
        // As the files went, not as Settings may spell it now.
        let base = store.base, area = TestArea(ledger.destination, device: store.area.device)
        try TestFaults.asking()
        try await base.connectInBackground()
        guard isFree() else { return false }

        let files = ledger.files.filter { ledger.isRemoving || !isStuck($0, in: ledger) }
        state = .removing(from: ledger.destination)
        filesDone = 0
        filesToDo = files.count
        progress = 0
        // A quit partway carries on from here, even if files are to be kept from now on.
        try ledger.setRemoving(true)
        if !files.isEmpty { ActivityLog.note("test", "Removing \(files.count) test files from \(key)") }
        var hasRemoved = false
        defer { if hasRemoved { onRemoved() } }
        let total = files.reduce(0) { $0 + $1.size }
        var done: Int64 = 0
        for file in files {
            guard isFree() else { return false }
            try await TestFaults.removing()
            if try await remove(file, from: base, in: area, noting: ledger, key) { hasRemoved = true }
            filesDone += 1
            done += file.size
            progress = total > 0 ? Double(done) / Double(total) : 1
        }
        for folder in ledger.folders {
            guard isFree() else { return false }
            try await close(folder, at: base, in: area, noting: ledger, key)
        }
        try ledger.setRemoving(false)
        ledger.discardIfEmpty()
        if let report = underWay.removeValue(forKey: key), !report.isEmpty {
            reports.removeAll { $0.destination.key(testMode: true) == key }
            reports.append(report)
            ActivityLog.note("test", "Removed \(report.files) test files from \(key); left \(report.left.count) files and \(report.foldersLeft) folders")
            Announcer.say(report.summary)
        }
        return true
    }

    private func remove(_ file: TestLedger.File, from base: any TestFilesStore, in area: TestArea, noting ledger: TestLedger, _ key: String) async throws -> Bool {
        var report = underWay[key] ?? Report(destination: ledger.destination)
        defer { underWay[key] = report }
        guard let folder = ledger.folder(file.folder), area.holds(file.path) else {
            report.left.append("\(file.name): its folder isn't the one Test Mode used")
            try ledger.gone(file.path)
            return false
        }
        let marker = TestMarker(folder, device: area.device)
        let outcome: TestRemoval
        do {
            var found = try await base.removeTestFile(file, in: marker)
            // A share's dates and sizes can be out of date for a moment, and what's left now is left for good.
            if found == .changed { found = try await base.removeTestFile(file, in: marker) }
            outcome = found
            if !file.hasArrived || file.wasCutOff { try await base.removeCutOffCopies(of: file, in: marker) }
        } catch {
            if error is UploadProblem.NotConnected || error is Concurrently.Stalled { throw error }
            guard await base.checkConnected() else { throw UploadProblem.NotConnected() }
            ActivityLog.problem("test", "Couldn't remove \(file.path): \(error)")
            stuck.insert("\(key)/\(file.path)")
            try ledger.stuck(file.path, error.localizedDescription)
            return false
        }
        switch outcome {
        case .removed:
            ActivityLog.note("test", "Removed the test file \(file.path)")
            report.files += 1
            report.bytes += file.size
        case .missing: break
        case .changed: report.left.append("\(file.name): it has changed since")
        case .elsewhere: report.left.append("\(file.name): its folder isn't the one Test Mode used")
        case .onlineOnly:
            stuck.insert("\(key)/\(file.path)")
            try ledger.stuck(file.path, "Some are online only. Download them, then try again.")
            return false
        }
        if outcome != .removed, outcome != .missing { ActivityLog.problem("test", "Left \(file.path), as it's \(public: outcome)") }
        try ledger.gone(file.path)
        return outcome == .removed
    }

    private func close(_ folder: TestLedger.Folder, at base: any TestFilesStore, in area: TestArea, noting ledger: TestLedger, _ key: String) async throws {
        let inside = folder.path.isEmpty ? "" : "\(folder.path)/"
        // Files that couldn't be removed need their folder's marker.
        guard !ledger.files.contains(where: { $0.path.hasPrefix(inside) }), !ledger.folders.contains(where: { $0.path != folder.path && $0.path.hasPrefix(inside) }) else { return }
        guard area.holds(folder.path) else { return try ledger.closed(folder.path) }
        let marker = TestMarker(folder, device: area.device)
        try ledger.closing(folder.path)
        // Only the topmost can have been something else's.
        let isOurs = folder.isMade || folder.path != area.own || !ledger.destination.isTestFolderVisible
        let isGone: Bool
        do {
            isGone = try await base.removeTestFolder(marker, isOurs: isOurs, isClosing: folder.isClosing || !folder.isMarked)
        } catch {
            if error is UploadProblem.NotConnected || error is Concurrently.Stalled { throw error }
            guard await base.checkConnected() else { throw UploadProblem.NotConnected() }
            ActivityLog.problem("test", "Couldn't remove the test folder \(folder.path): \(error)")
            isGone = false
        }
        // Other devices' files are beside this one's.
        if !isGone, isOurs, folder.path != area.own {
            ActivityLog.note("test", "Left the test folder \(folder.path), as something else is in it")
            underWay[key, default: Report(destination: ledger.destination)].foldersLeft += 1
        }
        try ledger.closed(folder.path)
    }
}

extension TestCleaner.Report {
    /// e.g. "Removed 24 test files (1.2 GB) from the “Photos” folder."
    var summary: String {
        files == 0 ? "No test files were removed from \(destination.phrase)."
            : "Removed \(files) test \(files == 1 ? "file" : "files") (\(bytes.formatted(.byteCount(style: .file)))) from \(destination.phrase)."
    }
    var notes: [String] {
        var notes: [String] = []
        if !left.isEmpty { notes.append("\(left.count) \(left.count == 1 ? "file was" : "files were") left there: \(left.prefix(3).joined(separator: "; "))\(left.count > 3 ? "; and more" : "").") }
        if foldersLeft > 0 { notes.append("\(foldersLeft) \(foldersLeft == 1 ? "folder was" : "folders were") left there, as something else is in \(foldersLeft == 1 ? "it" : "them"), such as Finder's own hidden files.") }
        return notes
    }
}
#endif
