import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A mounted share or drive that stops answering, which no call to it can be got back from.
@Suite(.serialized)
struct StalledShareTests {
    private let bench = FolderBench()

    /// Holds whatever waits for it until it's opened.
    nonisolated private final class Gate: Sendable {
        private let isOpen = Flag()
        let waiting = Mutex(0)
        func open() { isOpen.set(true) }
        func wait() {
            waiting.withLock { $0 += 1 }
            while !isOpen.isSet { Thread.sleep(forTimeInterval: 0.01) }
        }
    }

    /// Whether anything else runs on Swift's threads while `call` is made more times than there are any.
    /// Released from a queue, as this can't go on either if nothing else does.
    private func othersRun(whileStuck call: @escaping @Sendable () async -> Void, release: @escaping @Sendable () -> Void) async throws -> Bool {
        let isReleased = Flag()
        DispatchQueue(label: "StalledShareTests.release").asyncAfter(deadline: .now() + 3) {
            isReleased.set(true)
            release()
        }
        let calls = Task { await Concurrently.map(Array(0..<32)) { _ in await call() } }
        try await Task.sleep(for: .milliseconds(500))
        let ran = await Task.detached(priority: Task.currentPriority) { !isReleased.isSet }.value
        _ = await calls.value
        return ran
    }

    /// Opening a pipe waits for someone to write to it.
    @Test func readingAFileLeavesTheRestOfTheAppRunning() async throws {
        let root = try bench.folder("Photos")
        let pipe = root.appending(path: "A.RAF").path(percentEncoded: false)
        try #require(mkfifo(pipe, 0o600) == 0)
        let writer = Mutex<Int32>(-1)
        defer { writer.withLock { if $0 >= 0 { close($0) } } }
        let nas = MountedNAS(root: root)
        #expect(try await othersRun(whileStuck: { _ = try? await nas.fingerprint(of: "A.RAF") }, release: { writer.withLock { $0 = open(pipe, O_RDWR | O_NONBLOCK) } }))
    }

    @Test(arguments: [true, false])
    func lookingInAFolderLeavesTheRestOfTheAppRunning(lists: Bool) async throws {
        let place = try bench.place()
        try Data([1]).write(to: try bench.folder("Photos").appending(path: "A.RAF"))
        let gate = Gate()
        let store = FolderStore(place: place, isOnlineOnly: { _ in gate.wait(); return false })
        #expect(try await othersRun(whileStuck: {
            if lists { _ = try? await store.contents(of: "") } else { _ = try? await store.item(at: "A.RAF") }
        }, release: { gate.open() }))
        #expect(gate.waiting.withLock { $0 } == 32)
    }

    /// More than Dispatch gives its shared queues threads for.
    @Test func everyStuckCallIsGivenUpOn() async throws {
        let gate = Gate()
        let calls = Task {
            await Concurrently.map(Array(0..<100), width: 100) { _ in
                do {
                    try await Concurrently.watching(stallLimit: .milliseconds(500)) { _ in gate.wait() }
                    return false
                } catch { return error is Concurrently.Stalled }
            }
        }
        let gaveUp = await Concurrently.value(of: calls, within: .seconds(10))
        gate.open()
        _ = await calls.value
        #expect(gaveUp == Array(repeating: true, count: 100))
    }

    /// Each call given up on leaves a thread behind.
    @Test func littleMoreIsAskedOfAShareOnceItHasStalled() async throws {
        let folders = Dictionary(uniqueKeysWithValues: (0..<200).map { n in
            ("\(n)", FolderListing(modified: .distantPast, files: ["A.RAF": 1], subfolders: []))
        }).merging(["": FolderListing(modified: .distantPast, files: [:], subfolders: (0..<200).map(String.init))]) { a, _ in a }
        let index = Stalling()
        let (kept, _) = await NASIndex.update(folders, from: "", in: index)
        #expect(Set(kept.keys) == Set(folders.keys))
        #expect(index.asked <= Concurrently.nasWidth + 1)

        let check = Stalling()
        let target = NAS.Target(destination: Destination(), key: "stalling-\(UUID().uuidString)", store: check)
        let card = CardFile(url: try bench.file("A.RAF", Data([1])), size: 1)
        let found = await NASCheck.run((0..<200).map { NASCheck.Request(file: card, candidates: ["\($0)/A.RAF"]) }, at: target)
        #expect(found.isEmpty)
        #expect(check.asked <= Concurrently.nasWidth)
    }

    /// Answers for its top folder, then nothing.
    nonisolated private final class Stalling: NASStore {
        private let calls = Mutex(0)
        var asked: Int { calls.withLock { $0 } }
        private func stall() async throws -> Never {
            calls.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(50))
            throw Concurrently.Stalled(limit: .milliseconds(50))
        }
        var isConnected: Bool { true }
        func connect() async throws {}
        func connectForReading() async {}
        func item(at path: String) async throws -> NASItem? {
            if path.isEmpty { return NASItem(name: "", isDirectory: true, size: 0, modified: .distantPast) }
            try await stall()
        }
        func contents(of folder: String) async throws -> [NASItem] { try await stall() }
        func fingerprint(of path: String) async throws -> String { try await stall() }
        func hash(of path: String) async throws -> String { try await stall() }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws { try await stall() }
        func fileURL(of path: String) -> URL? { nil }
    }

    /// Asked every few seconds for as long as it's away, by the uploader and by whatever shows it.
    @Test func aPlaceIsNotAskedAgainUntilTheCheckGivenUpOnReturns() async throws {
        let place = try bench.place()
        let root = try bench.folder("Photos")
        #if os(macOS)
        let remote = try #require(URL(string: "smb://me@nas.local/Media"))
        #endif
        func stores() -> [any NASStore] {
            var stores: [any NASStore] = [FolderStore(place: place), MountedNAS(root: root)]
            #if os(macOS)
            stores.append(MountedShare(share: "Media", addresses: ["nas.local"], user: "me", importFolder: "", addressesToTry: { [] }, mount: { _ in },
                                       mounts: { [SMBMount(mountPoint: root, remote: remote)] }))
            #endif
            return stores
        }
        let gate = Gate()
        for key in Set(stores().compactMap(\.probed)) {
            await #expect(throws: Concurrently.Stalled.self) {
                try await Concurrently.probing(key, limit: .milliseconds(200)) { gate.wait() }
            }
        }
        let started = ContinuousClock.now
        for store in stores() {
            #expect(await !store.checkConnected())
            await #expect(throws: Concurrently.Stalled.self) { try await store.connect() }
        }
        #expect(.now - started < .seconds(10))
        // Another place has nothing to do with it.
        #expect(await MountedNAS(root: try bench.folder("Elsewhere")).checkConnected())

        gate.open()
        for store in stores() {
            for _ in 0..<500 where await !store.checkConnected() { try await Task.sleep(for: .milliseconds(10)) }
            #expect(await store.checkConnected())
            try await store.connect()
        }
    }

    @Test func aPastImportDoesNotWaitForAPlaceKnownToHaveStalled() async throws {
        let place = try bench.place()
        try Data([1]).write(to: try bench.folder("Photos").appending(path: "A.RAF"))
        var entry = ImportRecord.Entry(shot: "/CARD/A", folder: "", originalName: "A.RAF", size: 1, hash: "x", state: .uploaded)
        entry.nasName = "A.RAF"
        var job = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: [entry])
        job.destination = Destination(kind: .folder, folder: place)
        let metadata = ShotMetadata(fileURL: bench.root.appending(path: "metadata.json"))
        let probed = try #require(FolderStore(place: place).probed)
        let gate = Gate()
        await #expect(throws: Concurrently.Stalled.self) {
            try await Concurrently.probing(probed, limit: .milliseconds(200)) { gate.wait() }
        }
        #expect(await PastImport.load(job, bin: nil, recoveries: [], metadata: metadata).0.hiddenShots == 1)

        gate.open()
        for _ in 0..<500 where await !FolderStore(place: place).checkConnected() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await PastImport.load(job, bin: nil, recoveries: [], metadata: metadata).0.hiddenShots == 0)
    }

    /// As when a share is mounted again at the same path, and the call stuck on the old one stays stuck.
    @Test func aPlaceThatIsBackIsFoundThoughTheOldCheckNeverReturns() async throws {
        let gate = Gate()
        let key = UUID().uuidString
        func ask(again: Duration, _ work: @escaping @Sendable () -> Void) async throws {
            try await Concurrently.probing(key, limit: .milliseconds(200), again: again, work)
        }
        await #expect(throws: Concurrently.Stalled.self) { try await ask(again: .seconds(60)) { gate.wait() } }
        let asked = Flag()
        await #expect(throws: Concurrently.Stalled.self) { try await ask(again: .seconds(60)) { asked.set(true) } }
        #expect(!asked.isSet)

        // Still away at the next try, which the interval is then counted from.
        try await Task.sleep(for: .milliseconds(500))
        await #expect(throws: Concurrently.Stalled.self) { try await ask(again: .milliseconds(500)) { gate.wait() } }
        #expect(gate.waiting.withLock { $0 } == 2)
        await #expect(throws: Concurrently.Stalled.self) { try await ask(again: .seconds(60)) { asked.set(true) } }
        #expect(!asked.isSet)

        try await Task.sleep(for: .milliseconds(500))
        try await ask(again: .milliseconds(500)) { asked.set(true) }
        #expect(asked.isSet)
        // Nothing is held against it any more.
        try await ask(again: .seconds(60)) {}
        gate.open()
    }

    /// One that's slow, as a drive spinning up, is waited for by everyone.
    @Test func aCheckStillUnderWayRefusesNoOther() async throws {
        let gate = Gate()
        let key = UUID().uuidString
        let slow = Task { try await Concurrently.probing(key) { gate.wait(); return true } }
        for _ in 0..<500 where gate.waiting.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await Concurrently.probing(key) { true })
        gate.open()
        #expect(try await slow.value)
    }

    /// Setup asks from the main actor.
    @Test func aFolderIsMadeOffTheMainThread() async throws {
        let root = try bench.folder("Photos")
        let asked = Mutex<[Bool]>([])
        let store = Watched(base: MountedNAS(root: root)) { asked.withLock { $0.append(Thread.isMainThread) } }
        try await NASFolders.make("Camera/2026", in: store)
        #expect(root.appending(path: "Camera/2026").fileExists)
        #expect(asked.withLock { $0 } == [false])
    }

    nonisolated private struct Watched: NASStore {
        let base: MountedNAS
        let onURL: @Sendable () -> Void
        var isConnected: Bool { base.isConnected }
        func connect() async throws {}
        func connectForReading() async {}
        func item(at path: String) async throws -> NASItem? { try await base.item(at: path) }
        func contents(of folder: String) async throws -> [NASItem] { try await base.contents(of: folder) }
        func fingerprint(of path: String) async throws -> String { try await base.fingerprint(of: path) }
        func hash(of path: String) async throws -> String { try await base.hash(of: path) }
        func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {}
        func fileURL(of path: String) -> URL? {
            onURL()
            return base.fileURL(of: path)
        }
    }

    /// However long it takes in all.
    @Test func aBigFolderSaysItIsGettingSomewhere() throws {
        let root = try bench.folder("Photos")
        for n in 1...500 { try Data(count: n).write(to: root.appending(path: "\(n).RAF")) }
        var checkIns = 0
        let items = try MountedNAS.contents(of: root) { checkIns += 1 }
        #expect(items.count == 500)
        #expect(checkIns == 500)
        #expect(throws: (any Error).self) { try MountedNAS.contents(of: root.appending(path: "Elsewhere")) }
        #expect(throws: CancellationError.self) { try MountedNAS.contents(of: root) { throw CancellationError() } }
    }
}
