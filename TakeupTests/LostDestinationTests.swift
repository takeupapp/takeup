import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A destination that went out of reach, counting what it's asked for.
nonisolated private final class LostNAS: NASStore {
    private let lookups = Mutex(0)
    var asked: Int { lookups.withLock { $0 } }
    var isConnected: Bool { false }
    func connect() async throws { throw UploadProblem.NotConnected() }
    func connectForReading() async {}
    func item(at path: String) async throws -> NASItem? {
        lookups.withLock { $0 += 1 }
        throw UploadProblem.NotConnected()
    }
    func contents(of folder: String) async throws -> [NASItem] { throw UploadProblem.NotConnected() }
    func fingerprint(of path: String) async throws -> String { throw UploadProblem.NotConnected() }
    func hash(of path: String) async throws -> String { throw UploadProblem.NotConnected() }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
    func fileURL(of path: String) -> URL? { nil }
}

struct LostDestinationTests {
    /// The whole check is done again once it's back.
    @Test func checkingACardStopsOnceTheDestinationIsLost() async throws {
        let bench = try Bench()
        let files = try (1...5).map { try bench.cardFile("\($0).RAF", Bench.bytes(UInt8($0))) }
        let store = LostNAS()
        let verdict = await bench.check(files.map { [$0] }, .afterUpload, store: store,
                                        basis: Dictionary(uniqueKeysWithValues: files.map { ($0.url, .atDestination("Camera/\($0.url.lastPathComponent)")) }))
        #expect(verdict.lostDestination)
        #expect(verdict.erasable.isEmpty)
        #expect(store.asked == 1)
    }

    /// A file that can't be read shows whether it was: reading a card of big files takes most of an hour.
    @Test func aCardFileIsNotReadWhenItsCopyCannotBeReached() async throws {
        let bench = try Bench()
        let file = try bench.cardFile("A.RAF", Bench.bytes(1))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.url.path(percentEncoded: false))
        let verdict = await bench.check([[file]], .now, store: LostNAS(), basis: [file.url: .atDestination("Camera/A.RAF")])
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.kept.map(\.reason) == [.copyMissing])
    }
}
