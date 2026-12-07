import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A destination that stops answering while a card is checked against it before erasing.
struct StalledEraseTests {
    /// Holds everything in `stuck` until it's let go.
    nonisolated final class StuckNAS: NASStore {
        enum Call { case fileURL, copiesStayHere }
        let base: MountedNAS
        let stuck: Set<Call>
        /// Paths whose contents can't be had.
        let unreadable: Set<String>
        let error: any Error
        let isReleased = Flag()
        let isAway = Flag()
        let asked = Mutex<[String]>([])
        let hashed = Mutex<[String]>([])

        init(_ base: MountedNAS, stuck: Set<Call> = [], unreadable: Set<String> = [], error: any Error = Concurrently.Stalled(limit: .seconds(60))) {
            self.base = base
            self.stuck = stuck
            self.unreadable = unreadable
            self.error = error
        }

        private func wait(_ call: Call) {
            while stuck.contains(call), !isReleased.isSet { Thread.sleep(forTimeInterval: 0.01) }
        }

        var isConnected: Bool { !isAway.isSet && base.isConnected }
        func connect() async throws {}
        func connectForReading() async {}
        var copiesStayHere: Bool {
            wait(.copiesStayHere)
            return false
        }
        func item(at path: String) async throws -> NASItem? {
            asked.withLock { $0.append(path) }
            return try await base.item(at: path)
        }
        func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
        func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
        func hash(of path: String) async throws -> String {
            hashed.withLock { $0.append(path) }
            if unreadable.contains(path) { throw error }
            return try await base.hash(of: path)
        }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
        func fileURL(of path: String) -> URL? {
            wait(.fileURL)
            return base.fileURL(of: path)
        }
    }

    private let bench: Bench
    private let shots: [[CardFile]]

    /// Three shots on the card, each with the same file at the destination.
    init() throws {
        bench = try Bench()
        var shots: [[CardFile]] = []
        for n in 1...3 {
            shots.append([try bench.cardFile("\(n).RAF", Bench.bytes(UInt8(n)))])
            try bench.write(Bench.bytes(UInt8(n)), to: "Camera/\(n).RAF", in: bench.nas)
        }
        self.shots = shots
    }

    private var atDestination: [URL: CardErase.Basis] {
        Dictionary(uniqueKeysWithValues: shots.joined().map { ($0.url, .atDestination("Camera/\($0.url.lastPathComponent)")) })
    }

    private func check(
        _ mode: EraseMode, _ store: StuckNAS, uploads: StuckNAS? = nil, keepsUnanswered: Bool = false, shots: [[CardFile]]? = nil, entries: [ImportRecord.Entry] = [], basis: [URL: CardErase.Basis]
    ) async -> CardEraser.Verdict {
        let erase = CardErase(card: bench.card, mode: mode, destination: Destination(), shots: shots ?? self.shots, checksCardFiles: false) { basis[$0.url] ?? .nowhere }
        return await CardEraser.check(erase, against: .init(
            entries: entries, staging: bench.staging, uploads: uploads ?? store, destination: store, bins: [], stallLimit: .milliseconds(300)
        ), keepsUnanswered: keepsUnanswered)
    }

    /// Nil if it's still waiting after a good while, when the store is let go.
    private func verdict(letting go: StuckNAS, _ check: @escaping @Sendable () async -> CardEraser.Verdict) async -> CardEraser.Verdict? {
        let checking = Task { await check() }
        let verdict = await Concurrently.value(of: checking, within: .seconds(10))
        go.isReleased.set(true)
        _ = await checking.value
        return verdict
    }

    @Test func findingWhereACopyIsIsGivenUpOn() async throws {
        let store = StuckNAS(MountedNAS(root: bench.nas), stuck: [.fileURL])
        let basis = atDestination
        let verdict = try #require(await verdict(letting: store) { await check(.afterUpload, store, basis: basis) })
        #expect(verdict.erasable.isEmpty)
        #expect(verdict.lostDestination)
    }

    /// Shots `1` to `count` of a few bytes, each with its copy at the destination.
    private func small(_ count: Int) throws -> (shots: [[CardFile]], basis: [URL: CardErase.Basis]) {
        let shots = try (1...count).map { n in
            try bench.write(Data([UInt8(n)]), to: "Small/\(n).RAF", in: bench.nas)
            return [try bench.cardFile("\(n).RAF", Data([UInt8(n)]))]
        }
        return (shots, Dictionary(uniqueKeysWithValues: shots.joined().map { ($0.url, .atDestination("Small/\($0.url.lastPathComponent)")) }))
    }

    private func small(_ numbers: any Sequence<Int>) -> Set<String> { Set(numbers.map { "Small/\($0).RAF" }) }
    private func names(_ numbers: [Int]) -> [String] { numbers.map { "\($0).RAF" } }

    @Test func oneBadCopyKeepsNoOtherShotOnTheCard() async throws {
        let store = StuckNAS(MountedNAS(root: bench.nas), unreadable: ["Camera/1.RAF"])
        let verdict = await check(.now, store, basis: atDestination)
        #expect(verdict.kept.map(\.reason) == [.copyMissing])
        #expect(verdict.erasable.joined().map(\.lastPathComponent) == names([2, 3]))
    }

    /// Each question can take a minute. What doesn't need the destination is still erased.
    @Test(arguments: [true, false])
    func erasingNowAsksNothingMoreAfterThreeTimeoutsInARow(stalls: Bool) async throws {
        let (shots, found) = try small(6)
        var basis = found
        let store = StuckNAS(MountedNAS(root: bench.nas), unreadable: small(1...3), error: stalls ? Concurrently.Stalled(limit: .seconds(60)) : POSIXError(.ETIMEDOUT))
        let staged = shots[5][0]
        basis[staged.url] = .imported(entry: 0)
        let entry = try bench.entry(staged, state: .staged)
        try bench.write(Data([6]), to: entry.stagedPath, in: bench.staging)
        let verdict = await check(.now, store, shots: shots, entries: [entry], basis: basis)
        #expect(Set(store.asked.withLock { $0 }) == small(1...3))
        #expect(verdict.kept.map(\.reason) == Array(repeating: .copyMissing, count: 5))
        #expect(verdict.erasable.joined().map(\.lastPathComponent) == names([6]))
    }

    /// Even one that keeps the shot on the card.
    @Test func anyAnswerStartsTheTimeoutsAgain() async throws {
        let (shots, basis) = try small(9)
        try bench.write(Data([99]), to: "Small/3.RAF", in: bench.nas)
        try FileManager.default.removeItem(at: bench.nas.appending(path: "Small/6.RAF"))
        let store = StuckNAS(MountedNAS(root: bench.nas), unreadable: small([1, 2, 4, 5, 7, 8]))
        let verdict = await check(.now, store, shots: shots, basis: basis)
        #expect(verdict.kept.count == 8)
        #expect(verdict.erasable.joined().map(\.lastPathComponent) == names([9]))
    }

    /// Neither says what it is, as a NAS on the iPad.
    @Test func eachDestinationHasTimeoutsOfItsOwn() async throws {
        let (shots, found) = try small(6)
        var basis = found
        let entries = try shots.prefix(4).joined().map { try bench.entry($0, state: .uploaded) }
        for (index, file) in shots.prefix(4).joined().enumerated() {
            basis[file.url] = .imported(entry: index)
            try bench.write(Data([UInt8(index + 1)]), to: "Camera/\(index + 1).RAF", in: bench.nas)
        }
        let uploads = StuckNAS(MountedNAS(root: bench.nas), unreadable: Set(["Camera/1.RAF", "Camera/2.RAF", "Camera/3.RAF"]))
        let destination = StuckNAS(MountedNAS(root: bench.nas))
        let verdict = await check(.now, destination, uploads: uploads, shots: shots, entries: entries, basis: basis)
        #expect(!uploads.asked.withLock { $0 }.contains("Camera/4.RAF"))
        #expect(verdict.erasable.joined().map(\.lastPathComponent) == names([5, 6]))
    }

    /// However many answers come in between, ten minutes is the most that's spent waiting.
    @Test func aDestinationIsAskedNothingMoreAfterTenTimeoutsInAll() async throws {
        let (shots, basis) = try small(22)
        let store = StuckNAS(MountedNAS(root: bench.nas), unreadable: small(stride(from: 1, through: 21, by: 2)))
        let verdict = await check(.now, store, shots: shots, basis: basis)
        #expect(Set(store.asked.withLock { $0 }) == small(1...19))
        #expect(verdict.erasable.joined().map(\.lastPathComponent) == names([2, 4, 6, 8, 10, 12, 14, 16, 18]))
    }

    /// Read back when it was uploaded, but perhaps changed by a cloud service's app since.
    @Test(arguments: [EraseMode.now, .afterUpload])
    func aCopyWhoseWhereaboutsAreNotSaidIsComparedWhole(mode: EraseMode) async throws {
        let store = StuckNAS(MountedNAS(root: bench.nas), stuck: [.copiesStayHere])
        let entries = try shots.joined().map { try bench.entry($0, state: .uploaded, checkedWhole: true) }
        let basis = Dictionary(uniqueKeysWithValues: shots.joined().enumerated().map { ($1.url, CardErase.Basis.imported(entry: $0)) })
        try bench.write(Bench.bytes(9), to: "Camera/1.RAF", in: bench.nas)
        let verdict = try #require(await verdict(letting: store) { await check(mode, store, keepsUnanswered: mode == .afterUpload, entries: entries, basis: basis) })
        #expect(verdict.kept.map(\.reason) == [.copyDiffers])
        #expect(verdict.erasable.joined().map(\.lastPathComponent) == ["2.RAF", "3.RAF"])
    }

    @Test func aShotThatGoesUnansweredIsWaitedForThenKept() async throws {
        let store = StuckNAS(MountedNAS(root: bench.nas), unreadable: ["Camera/1.RAF"])
        let first = await check(.afterUpload, store, basis: atDestination)
        #expect(first.lostDestination)
        #expect(first.wentUnanswered)
        #expect(first.erasable.isEmpty)

        let last = await check(.afterUpload, store, keepsUnanswered: true, basis: atDestination)
        #expect(!last.lostDestination)
        #expect(last.kept.map(\.reason) == [.copyMissing])
        #expect(last.erasable.joined().map(\.lastPathComponent) == ["2.RAF", "3.RAF"])

        // Gone after all.
        store.isAway.set(true)
        let away = await check(.afterUpload, store, keepsUnanswered: true, basis: atDestination)
        #expect(away.lostDestination)
        #expect(away.erasable.isEmpty)
    }
}

struct UnansweredChecksTests {
    @Test func theCountIsOnlyOfOneImportsCardAndDestinations() {
        func subject(card: String = "CARD", volume: String? = "A", uploads: String = "nas", confirmed: String = "nas") -> Importer.UnansweredChecks.Subject {
            let erase = CardErase(card: URL(filePath: "/nowhere/\(card)"), volume: volume, mode: .afterUpload, destination: Destination(), shots: [], checksCardFiles: false) { _ in .nowhere }
            return .init(erase, uploads: uploads, confirmed: confirmed)
        }
        let id = UUID()
        func count(_ other: Importer.UnansweredChecks.Subject, of asked: UUID? = nil, after change: (inout Importer.UnansweredChecks) -> Void = { _ in }) -> Int {
            var checks = Importer.UnansweredChecks()
            checks.note(3, id, of: subject())
            change(&checks)
            return checks.take(asked ?? id, of: other)
        }
        #expect(count(subject()) == 3)
        #expect(count(subject(card: "OTHER")) == 0)
        #expect(count(subject(volume: "B")) == 0)
        #expect(count(subject(volume: nil)) == 0)
        #expect(count(subject(uploads: "drive")) == 0)
        #expect(count(subject(confirmed: "drive")) == 0)
        #expect(count(subject(), of: UUID()) == 0)
        // Called off, or a check that ended some other way in between.
        #expect(count(subject(), after: { $0.forget(id) }) == 0)
        #expect(count(subject(), after: { _ = $0.take(id, of: subject()) }) == 0)
        // Nor does going back to the first card bring it back.
        #expect(count(subject(), after: { _ = $0.take(id, of: subject(card: "OTHER")) }) == 0)
    }
}

/// Takes every upload, then no longer answers about one of them.
nonisolated private final class PatchyNAS: NASStore {
    let base: MountedNAS
    let name: String
    /// The question about it, counted from the first after it's uploaded, at which the connection goes too.
    let dropsAt: Int?
    /// As `SMBNAS` does with every request that times out, until it's asked to connect again.
    let disconnects: Bool
    let isAway = Flag()
    private let isDisconnected = Flag()
    private let questions = Mutex<Int?>(nil)
    var asked: Int { questions.withLock { $0 } ?? 0 }

    init(_ base: MountedNAS, name: String, dropsAt: Int?, disconnects: Bool) {
        self.base = base
        self.name = name
        self.dropsAt = dropsAt
        self.disconnects = disconnects
    }

    var isConnected: Bool { !isAway.isSet && !isDisconnected.isSet && base.isConnected }
    func connect() async throws {
        await connectForReading()
        if !isConnected { throw UploadProblem.NotConnected() }
    }
    func connectForReading() async { if !isAway.isSet { isDisconnected.set(false) } }
    func item(at path: String) async throws -> NASItem? {
        let question: Int? = path.hasSuffix(name) ? questions.withLock { $0 = $0.map { $0 + 1 }; return $0 } : nil
        guard let question else { return try await base.item(at: path) }
        if question == dropsAt { isAway.set(true) }
        guard disconnects else { throw Concurrently.Stalled(limit: .seconds(60)) }
        isDisconnected.set(true)
        throw POSIXError(.ETIMEDOUT)
    }
    func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
    func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
    func hash(of path: String) async throws -> String { try await base.hash(of: path) }
    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await base.upload(file, to: path, hash: hash, progress: progress)
        if path.hasSuffix(name) { questions.withLock { $0 = 0 } }
    }
    func fileURL(of path: String) -> URL? { base.fileURL(of: path) }
}

extension ImporterEraseTests {
    /// One question is put when the upload's fingerprint is remembered, and then one in each check. The
    /// fourth check goes on without the shot.
    @Test(arguments: [(dropsAt: nil, asked: 5), (dropsAt: 3, asked: 7)] as [(dropsAt: Int?, asked: Int)], [false, true])
    func aShotTheDestinationNeverAnswersAboutIsLeftAfterThreeChecks(_ drop: (dropsAt: Int?, asked: Int), disconnects: Bool) async throws {
        try connectNAS()
        let store = PatchyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), name: "DSCF0001.JPG", dropsAt: drop.dropsAt, disconnects: disconnects)
        let importer = Importer(seesCards: true, target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, eraseSetting: { .afterUpload }, notify: { _, _ in })
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        importer.startWorking()
        for _ in 0..<1500 where importer.history.first?.card == nil {
            if case .stopped = importer.activity {
                if store.asked < drop.asked { #expect(left == [1, 2, 3]) }
                store.isAway.set(false)
                importer.nudge()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        // A check cut off by the connection going starts the count again.
        #expect(store.asked == drop.asked)
        #expect(importer.history.first?.card == .erased)
        #expect(left == [1])
    }
}
