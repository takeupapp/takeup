import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A share some files never reach.
nonisolated final class PickyNAS: NASStore {
    let base: MountedNAS
    private let failing: Mutex<[String: POSIXErrorCode]>
    private let tried = Mutex<[String]>([])

    init(_ base: MountedNAS, failing: [String: POSIXErrorCode]) {
        self.base = base
        self.failing = Mutex(failing)
    }

    var attempts: [String] { tried.withLock { $0 } }
    func accept(_ name: String) { failing.withLock { $0[name] = nil } }

    var isConnected: Bool { base.isConnected }
    func connect() async throws { try await base.connect() }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let name = (path as NSString).lastPathComponent
        tried.withLock { $0.append(name) }
        if let code = failing.withLock({ $0[name] }) { throw POSIXError(code) }
        try await base.upload(file, to: path, hash: hash, progress: progress)
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}

extension ImporterEraseTests {
    private func importer(to store: PickyNAS) -> Importer {
        Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { _, _ in })
    }

    private func staged(_ importer: Importer) -> [String] {
        importer.jobs.first?.entries.filter { $0.state == .staged }.map(\.originalName) ?? []
    }

    @Test func aFileThatKeepsFailingHoldsUpNoOther() async throws {
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: ["DSCF0001.JPG": .EIO])
        let importer = importer(to: store)
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        try await until("uploads stop") { if case .stopped = importer.activity { true } else { false } }
        #expect(staged(importer) == ["DSCF0001.JPG"])
        guard case .stopped(let problem) = importer.activity else { return }
        #expect(problem.message.hasPrefix("DSCF0001.JPG hasn't reached the NAS."))
        #expect(store.attempts == ["DSCF0001.JPG", "DSCF0001.JPG", "DSCF0001.JPG", "DSCF0002.JPG", "DSCF0003.JPG"])
        // Not everything is there, so nothing goes from the card.
        #expect(left == [1, 2, 3])

        // Looking again for something else doesn't send it again at once.
        importer.nudge()
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.attempts.count == 5)

        store.accept("DSCF0001.JPG")
        importer.retryAll()
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(left == [])
    }

    /// As of a NAS that answers but takes nothing.
    @Test func aDestinationThatTakesNothingIsNotSentEveryFile() async throws {
        try connectNAS()
        for n in 4...8 { try Bench.bytes(UInt8(n)).write(to: shot(n)) }
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: Dictionary(uniqueKeysWithValues: (1...8).map { ("DSCF000\($0).JPG", .EIO) }))
        let importer = importer(to: store)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        importer.startWorking()
        try await until("uploads stop") { if case .stopped = importer.activity { true } else { false } }
        #expect(Set(store.attempts).count == 3)
        await importer.retire()
    }

    /// One that looks like the connection going, so nothing else is tried until later, starts with the rest then.
    @Test func afterALostConnectionTheFileInHandGoesLast() async throws {
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: ["DSCF0001.JPG": .ETIMEDOUT])
        let importer = importer(to: store)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        importer.startWorking()
        try await until("uploads stop") { if case .stopped = importer.activity { true } else { false } }
        #expect(Set(store.attempts) == ["DSCF0001.JPG"])
        importer.nudge()
        try await until("the others are sent") { staged(importer) == ["DSCF0001.JPG"] }
        await importer.retire()
    }
}
