import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A share that says what it's asked for.
nonisolated private final class WatchedNAS: NASStore {
    let base: MountedNAS
    private let listings = Mutex<[String]>([])
    private let onSent: @Sendable () -> Void
    var listed: [String] { listings.withLock { $0 } }

    init(_ base: MountedNAS, onSent: @escaping @Sendable () -> Void = {}) {
        self.base = base
        self.onSent = onSent
    }

    var isConnected: Bool { base.isConnected }
    func connect() async throws { try await base.connect() }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
    func contents(of folder: String) async throws -> [NASItem] {
        listings.withLock { $0.append(folder) }
        return try await base.contents(of: folder)
    }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await base.upload(file, to: path, hash: hash, progress: progress)
        onSent()
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}

extension ImporterEraseTests {
    private func importer(to store: WatchedNAS) -> Importer {
        Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, eraseSetting: { .never }, notify: { _, _ in })
    }

    /// Listing takes about 1 ms a file over SMB, and the folder grows with each shot.
    @Test func sendingAShotDoesNotListEverythingInItsFolder() async throws {
        try connectNAS()
        for n in 4...8 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        let store = WatchedNAS(MountedNAS(root: nas, importFolder: NAS.importFolder))
        let importer = importer(to: store)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        importer.startWorking()
        try await until("the upload finishes") { importer.history.count == 1 }
        #expect(store.listed.count <= 1)
        await importer.retire()
    }

    /// As when this device is full: the file arrived, and only saying so failed.
    @Test func aRecordThatCannotBeSavedIsNotBlamedOnTheNAS() async throws {
        try connectNAS()
        let folder = ImportRecord.folder.path(percentEncoded: false)
        func allow(_ mode: Int) { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder) }
        let store = WatchedNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), onSent: {
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        })
        defer { allow(0o755) }
        let importer = importer(to: store)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        importer.startWorking()
        try await until("uploads stop or finish") { if case .stopped = importer.activity { true } else { importer.history.count == 1 } }
        #expect(importer.activity != .stopped(.needsAttention(NAS.destination.notAllowedMessage)))
        #expect(importer.history.count == 1)
        #expect(ImportRecord.all().first?.isFinished == false)
        allow(0o755)
        importer.nudge()
        try await until("the record is saved") { ImportRecord.all().first?.isFinished == true }
        await importer.retire()
    }
}

extension ImporterEraseTests {
    @Test func copiesHereAreKeptForAWhileAfterTheirImportFinishes() async throws {
        try connectNAS()
        let importer = importer()
        importer.startWorking()
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        try await until("the upload finishes") { importer.history.count == 1 && importer.activity == .idle }
        let job = try #require(importer.history.first)
        // Old ones are removed each time it wakes with nothing to do.
        for _ in 0..<10 {
            importer.nudge()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(job.entries.count == 3)
        #expect(job.entries.allSatisfy { job.stagedURL(of: $0).fileExists })
        await importer.retire()
    }

    /// After a relaunch the record on disk would be what counts, and it may still rely on them.
    @Test func copiesHereAreKeptWhileTheirRecordCannotBeSaved() async throws {
        var record = ImportRecord(id: UUID(), started: .distantPast, cardName: "SANDCARD", shots: 1, rejectedShots: 0, entries: [])
        record.entries = [ImportRecord.Entry(shot: "A", folder: "", originalName: "A.JPG", size: 1, hash: "x", state: .uploaded)]
        record.finished = .now.addingTimeInterval(-Double(Importer.keptDays + 2) * 86_400)
        record.pendingErase = CardErase(card: card, mode: .afterUpload, destination: NAS.destination, shots: [], checksCardFiles: false) { _ in .nowhere }
        try record.save()
        let folder = ImportRecord.folder.path(percentEncoded: false)
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder) }
        try allow(0o555)
        defer { try? allow(0o755) }

        let importer = importer(setting: { .never })
        importer.startWorking()
        // Since the launch, which removes old ones too.
        let copy = record.stagingFolder.appending(path: "A.JPG")
        try FileManager.default.createDirectory(at: record.stagingFolder, withIntermediateDirectories: true)
        try Data([1]).write(to: copy)
        try await until("erasing is called off") { importer.history.first?.card == .notErased }
        for _ in 0..<10 {
            importer.nudge()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(ImportRecord.all().first?.pendingErase != nil)
        #expect(copy.fileExists)

        try allow(0o755)
        try await until("they're removed") {
            importer.nudge()
            return !copy.fileExists
        }
        #expect(ImportRecord.all().first?.card == .notErased)
        await importer.retire()
    }
}
